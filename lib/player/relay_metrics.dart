import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

/// One original stream or HLS route. Times share the playback attempt's
/// monotonic clock. Keep only aggregates, never requests, addresses or bytes.
final class RelayMetrics {
  RelayMetrics(this.now);
  final int Function() now;
  final _active = <RelayRead>{};
  int _gets = 0, _heads = 0, _playlists = 0, _segments = 0, _busy = 0;
  int _peak = 0, _redirects = 0, _crossOrigin = 0, _ranges = 0, _ignored = 0;
  int _retries = 0, _timeouts = 0, _transportErrors = 0, _httpErrors = 0;
  int _maxConnect = 0, _maxHeaders = 0, _maxGap = 0, _maxForward = 0;
  int _maxPlaylist = 0, _upstreamBytes = 0, _outputBytes = 0;
  int _maxBodyWait = 0;
  ({int input, int output}) get bytes =>
      (input: _upstreamBytes, output: _outputBytes);
  int? _request, _connected, _headers, _playlist, _input, _output, _lastInput;
  int? _lastOutput, _lastStatus, _failedStatus, _failedAt;
  int? _lastReply, _lastBadReply, _errno;
  int _rejected = 0;
  RelayStep? _failedStep;
  String? _failure;
  bool _closed = false;

  RelayRead begin({
    required bool get,
    required bool playlist,
    required bool hls,
    required bool Function() current,
  }) {
    final start = now();
    _request ??= start;
    if (get) {
      _gets++;
      if (playlist) {
        _playlists++;
      } else if (hls) {
        _segments++;
      }
    } else {
      _heads++;
    }
    final read = RelayRead._(this, start, playlist, current);
    _active.add(read);
    _peak = math.max(_peak, _active.length);
    return read;
  }

  void busy() => _busy++;

  void close() {
    _closed = true;
    _active.clear();
  }

  Map<String, Object> snapshot() {
    final at = now();
    final live = _active.where((read) => read._current());
    final oldest = live.firstOrNull;
    return {
      'get': _gets,
      'head': _heads,
      'playlists': _playlists,
      'segments': _segments,
      'active': live.length,
      'peak_active': _peak,
      'busy': _busy,
      if (oldest != null) ...{
        'oldest_step': oldest.step.name,
        'oldest_step_ms': at - oldest._stepAt,
      },
      'range_requests': _ranges,
      'range_ignored': _ignored,
      'range_retries': _retries,
      'redirects': _redirects,
      'cross_origin_redirects': _crossOrigin,
      'last_http': ?_lastStatus,
      'http_errors': _httpErrors,
      'last_bad_http': ?_failedStatus,
      'last_relay_http': ?_lastReply,
      'last_bad_relay_http': ?_lastBadReply,
      'relay_rejections': _rejected,
      'errno': ?_errno,
      'transport_errors': _transportErrors,
      'timeouts': _timeouts,
      'last_error': ?_failure,
      'error_step': ?_failedStep?.name,
      'error_at_ms': ?_failedAt,
      'first_request_ms': ?_request,
      'first_connection_ms': ?_connected,
      'first_headers_ms': ?_headers,
      'first_playlist_ready_ms': ?_playlist,
      'first_media_input_ms': ?_input,
      'first_media_output_ms': ?_output,
      if (_lastInput case final t?) 'since_input_ms': at - t,
      if (_lastOutput case final t?) 'since_output_ms': at - t,
      'max_open_url_ms': _maxConnect,
      'max_headers_wait_ms': _maxHeaders,
      'max_playlist_ms': _maxPlaylist,
      'max_body_wait_ms': _maxBodyWait,
      'max_input_gap_ms': _maxGap,
      'max_forward_ms': _maxForward,
      // Round partial transfers to avoid reporting exact file sizes.
      'input_mib': _upstreamBytes ~/ 1048576,
      'output_mib': _outputBytes ~/ 1048576,
    };
  }
}

enum RelayStep { admitted, connect, headers, redirect, playlist, body, forward }

/// Keep parallel reads independent. In particular, a gap between two
/// unrelated index probes is not a gap in a continuous media transfer.
final class RelayRead {
  RelayRead._(this._metrics, this._stepAt, this._playlist, this._current);
  final bool Function() _current;
  final RelayMetrics _metrics;
  final bool _playlist;
  RelayStep step = RelayStep.admitted;
  int _stepAt;
  int? _lastChunk;

  void _enter(RelayStep next, int at) {
    step = next;
    _stepAt = at;
  }

  void connecting(bool range) {
    if (range) _metrics._ranges++;
    _lastChunk = null;
    _enter(RelayStep.connect, _metrics.now());
  }

  void connected() {
    if (!_current()) return;
    final m = _metrics;
    final t = m.now();
    m._connected ??= t;
    m._maxConnect = math.max(m._maxConnect, t - _stepAt);
    _enter(RelayStep.headers, t);
  }

  void headers(int status, {required bool range}) {
    final m = _metrics;
    if (m._closed || !_current()) return;
    final t = m.now();
    m._headers ??= t;
    m._maxHeaders = math.max(m._maxHeaders, t - _stepAt);
    if (status >= 100 && status <= 599) {
      m._lastStatus = status;
      if (status >= 400) {
        m._failedStatus = status;
        m._httpErrors++;
      }
    }
    if (range && status == 200) m._ignored++;
    _enter(_playlist ? RelayStep.playlist : RelayStep.body, t);
  }

  void redirect(bool crossOrigin) {
    if (!_current()) return;
    _metrics._redirects++;
    if (crossOrigin) _metrics._crossOrigin++;
    _enter(RelayStep.redirect, _metrics.now());
  }

  void playlistReady() {
    if (!_current()) return;
    final m = _metrics;
    final t = m.now();
    m._playlist ??= t;
    m._maxPlaylist = math.max(m._maxPlaylist, t - _stepAt);
  }

  void input(int bytes) {
    final m = _metrics;
    if (m._closed || bytes == 0 || !_current()) return;
    final t = m.now();
    if (_lastChunk case final previous?) {
      m._maxGap = math.max(m._maxGap, t - previous);
    } else {
      m._maxBodyWait = math.max(m._maxBodyWait, t - _stepAt);
    }
    _lastChunk = t;
    m._input ??= t;
    m._lastInput = t;
    m._upstreamBytes += bytes;
    if (step != RelayStep.forward) _enter(RelayStep.forward, t);
  }

  void output(int bytes) {
    final m = _metrics;
    if (m._closed || bytes == 0 || !_current()) return;
    final t = m.now();
    m._output ??= t;
    m._lastOutput = t;
    m._outputBytes += bytes;
    if (step == RelayStep.forward) {
      m._maxForward = math.max(m._maxForward, t - _stepAt);
    }
    _enter(RelayStep.body, t);
  }

  // The server can return success for an invalid playlist or range.
  void reply(int status) {
    if (!_current() || status < 100 || status > 599) return;
    final m = _metrics;
    m._lastReply = status;
    if (status >= 400) {
      m._lastBadReply = status;
      if (status == HttpStatus.badGateway) m._rejected++;
    }
  }

  void retry() => _metrics._retries++;

  void failed(Object error) {
    final m = _metrics;
    if (m._closed || !_current()) return;
    m._transportErrors++;
    if (error is TimeoutException) m._timeouts++;
    m._failedStep = step;
    m._failedAt = m.now();
    m._errno = switch (error) {
      SocketException(osError: OSError(errorCode: final code))
          when code >= -255 && code <= 255 =>
        code,
      _ => null,
    };
    m._failure = switch (error) {
      TimeoutException() => 'timeout',
      TlsException() => 'tls',
      SocketException() => 'socket',
      HttpException(message: 'Media range stalled') => 'rangeStalled',
      HttpException(
        message: 'Stale or invalid media range' ||
            'Invalid original media range',
      ) =>
        'range',
      HttpException() => 'httpStream',
      FileSystemException() => 'disk',
      FormatException(
        message: 'Invalid media continuation' || 'Oversized media range',
      ) =>
        'range',
      FormatException() when _playlist => 'playlist',
      FormatException() => 'invalidData',
      _ => 'stream',
    };
  }

  void finish() => _metrics._active.remove(this);
}
