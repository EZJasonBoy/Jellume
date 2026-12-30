import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import '../core/http_transport.dart';
import '../core/network_diagnostics.dart';
import '../core/network_policy.dart';

/// The UI reads the same aggregate fields from local and worker relays.
abstract interface class RelayStats {
  ({int input, int output}) get bytes;
  int get sampledAtMs;
  Map<String, Object> activity();
  Map<String, Object> snapshot();
}

enum RelayRange { full, start, offset, tail, bounded }

// Only these fields cross the worker boundary for an opening HTTP exchange.
// A range is classified in the worker. No offsets, sizes or headers leave it.
typedef RelayOpening = ({
  int number,
  bool get,
  RelayRange range,
  int startMs,
  int? connectMs,
  int? headersMs,
  int? bodyMs,
  int? http,
});

/// One original stream or HLS route. Times share the playback attempt's
/// monotonic clock. Keep only aggregates, never requests, addresses or bytes.
final class RelayMetrics implements RelayStats {
  RelayMetrics(this.now, {this.onOpening});
  final int Function() now;
  @override
  int get sampledAtMs => now();
  final void Function(RelayOpening)? onOpening;
  void Function()? onOutputResumed;
  int _openingCount = 0;
  final _active = <RelayRead>{};
  int _gets = 0, _heads = 0, _playlists = 0, _segments = 0, _busy = 0;
  int _peak = 0, _redirects = 0, _crossOrigin = 0, _ranges = 0, _ignored = 0;
  int _retries = 0, _timeouts = 0, _transportErrors = 0, _httpErrors = 0;
  int _maxConnect = 0, _maxHeaders = 0, _maxGap = 0, _maxForward = 0;
  int _maxPlaylist = 0, _upstreamBytes = 0, _outputBytes = 0;
  int _maxBodyWait = 0;
  int _maxUnpausedGap = 0, _maxPause = 0, _pauses = 0, _pausedMs = 0;
  int _cacheServed = 0, _cacheBypass = 0, _cacheContinuation = 0;
  final _issues = <Map<String, Object>>[];
  String? _lastType;
  @override
  ({int input, int output}) get bytes =>
      (input: _upstreamBytes, output: _outputBytes);
  int? _request, _connected, _headers, _playlist, _input, _output, _lastInput;
  int? _lastOutput, _lastStatus, _failedStatus, _failedAt;
  int? _lastReply, _lastBadReply, _errno;
  int _rejected = 0;
  RelayStep? _failedStep;
  String? _failure, _networkDetail;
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
    final read = RelayRead._(
      this,
      start,
      get,
      playlist,
      hls,
      current,
      _gets + _heads,
    );
    _active.add(read);
    _peak = math.max(_peak, _active.length);
    return read;
  }

  void busy() {
    _busy++;
    _lastReply = _lastBadReply = HttpStatus.serviceUnavailable;
    _record({
      'kind': 'busy',
      'at_ms': now(),
      'relay_http': HttpStatus.serviceUnavailable,
    });
  }

  void _record(Map<String, Object> event) {
    if (_issues.length == 6) _issues.removeAt(1);
    _issues.add(event);
  }

  void close() {
    _closed = true;
    _active.clear();
  }

  // A transfer gap is most interesting while it is still in progress.
  // Compare each live request with itself, never with another HLS segment.
  @override
  Map<String, Object> activity() {
    final at = now();
    final live = _active.where((read) => read._current());
    final oldest = live.firstOrNull;
    return {
      'active': live.length,
      if (oldest != null) ...{
        'oldest_step': oldest.step.name,
        'oldest_step_ms': at - oldest._stepAt,
        'oldest_resource': oldest._resource,
        if (oldest._pausedAt case final start?) 'oldest_paused_ms': at - start,
        if (oldest.step == RelayStep.body)
          'unpaused_input_wait_ms': math.max(
            0,
            (oldest._pausedAt ?? at) -
                (oldest._lastChunk ?? oldest._stepAt) -
                oldest._pausedSinceChunk,
          ),
      },
    };
  }

  @override
  Map<String, Object> snapshot() {
    final at = now();
    final issue = _issues.lastOrNull;
    return {
      'get': _gets,
      'head': _heads,
      'playlists': _playlists,
      'segments': _segments,
      ...activity(),
      'peak_active': _peak,
      'busy': _busy,
      'range_requests': _ranges,
      'range_ignored': _ignored,
      'range_retries': _retries,
      'redirects': _redirects,
      'cross_origin_redirects': _crossOrigin,
      'last_http': ?_lastStatus,
      'last_type': ?_lastType,
      if (issue != null) ...{
        'last_issue': issue['kind']!,
        'issue_age_ms': at - (issue['at_ms'] as int),
        'issues': _issues.toList(),
      },
      'http_errors': _httpErrors,
      'last_bad_http': ?_failedStatus,
      'last_relay_http': ?_lastReply,
      'last_bad_relay_http': ?_lastBadReply,
      'relay_rejections': _rejected,
      'errno': ?_errno,
      'transport_errors': _transportErrors,
      'timeouts': _timeouts,
      'last_error': ?_failure,
      'network_detail': ?_networkDetail,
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
      'max_unpaused_input_gap_ms': _maxUnpausedGap,
      'max_forward_ms': _maxForward,
      'output_pauses': _pauses,
      'output_pause_ms': _pausedMs,
      'max_output_pause_ms': _maxPause,
      if (_cacheServed + _cacheBypass + _cacheContinuation > 0) ...{
        'cache_served': _cacheServed,
        'cache_bypass': _cacheBypass,
        'cache_continuation': _cacheContinuation,
      },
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
  RelayRead._(
    this._metrics,
    this._stepAt,
    this._get,
    this._playlist,
    this._hls,
    this._current,
    this._ordinal,
  );
  final bool Function() _current;
  final RelayMetrics _metrics;
  final bool _get, _playlist, _hls;
  final int _ordinal;
  String get _resource => _playlist
      ? 'playlist'
      : _hls
      ? 'segment'
      : 'media';
  RelayStep step = RelayStep.admitted;
  int _stepAt;
  int? _lastChunk, _pausedAt, _status;
  int _pausedSinceChunk = 0;
  bool _range = false, _hasInput = false, _cached = false, _failed = false;
  String? _type;
  int? _opening, _connectMs, _headersMs;
  int _started = 0;
  RelayRange _rangeKind = RelayRange.full;

  void _emitOpening([int? bodyMs]) {
    final number = _opening;
    if (number == null || _metrics._closed) return;
    _opening = null;
    _metrics.onOpening!((
      number: number,
      get: _get,
      range: _rangeKind,
      startMs: _started,
      connectMs: _connectMs,
      headersMs: _headersMs,
      bodyMs: bodyMs,
      http: _status,
    ));
  }

  void _issue(String kind, {int? reply, String? network}) {
    if (_metrics._closed || !_current()) return;
    final at = _metrics.now();
    _metrics._record({
      'kind': kind,
      'at_ms': at,
      'request': _ordinal,
      'resource': _resource,
      'method': _get ? 'GET' : 'HEAD',
      'range': _range,
      'step': step.name,
      'step_ms': at - _stepAt,
      'http': ?_status,
      'relay_http': ?reply,
      'type': ?_type,
      'network_detail': ?network,
    });
  }

  void rejectedRedirect({required bool limit}) =>
      _issue(limit ? 'redirectLimit' : 'invalidRedirect');

  void cache({required bool served, bool continuation = false}) {
    if (!_current()) return;
    _cached = served;
    if (served) {
      _metrics._cacheServed++;
      if (continuation) _metrics._cacheContinuation++;
    } else {
      _metrics._cacheBypass++;
    }
  }

  void _enter(RelayStep next, int at) {
    step = next;
    _stepAt = at;
  }

  void connecting(bool range, {String? requestedRange}) {
    if (!_current()) return;
    _emitOpening();
    if (range) _metrics._ranges++;
    _range = range;
    _type = null;
    _status = null;
    _lastChunk = null;
    _pausedSinceChunk = 0;
    _enter(RelayStep.connect, _metrics.now());
    if (_metrics.onOpening != null && _metrics._openingCount < 8) {
      _opening = ++_metrics._openingCount;
      _started = _stepAt;
      _connectMs = _headersMs = null;
      _rangeKind = !range
          ? RelayRange.full
          : requestedRange == 'bytes=0-'
          ? RelayRange.start
          : requestedRange?.endsWith('-') == false
          ? RelayRange.bounded
          : RelayRange.offset;
    }
  }

  void connected() {
    if (!_current()) return;
    final m = _metrics;
    final t = m.now();
    m._connected ??= t;
    m._maxConnect = math.max(m._maxConnect, t - _stepAt);
    _connectMs = t - _stepAt;
    _enter(RelayStep.headers, t);
  }

  void headers(
    int status, {
    required bool range,
    String? contentType,
    bool tail = false,
  }) {
    final m = _metrics;
    if (m._closed || !_current()) return;
    final t = m.now();
    m._headers ??= t;
    m._maxHeaders = math.max(m._maxHeaders, t - _stepAt);
    if (status >= 100 && status <= 599) {
      _status = status;
      _type = m._lastType = HttpContentKind.parse(contentType)?.name;
      m._lastStatus = status;
      if (status >= 400) {
        m._failedStatus = status;
        m._httpErrors++;
        _issue('http');
      } else if (_get && (status == 200 || status == 206)) {
        if (const {'html', 'json'}.contains(_type)) _issue('unexpectedType');
        if (!_playlist && _type == 'playlist') _issue('playlistMime');
      }
    }
    if (range && status == 200) m._ignored++;
    if (_opening != null) {
      _headersMs = t - _stepAt;
      if (_rangeKind == RelayRange.offset && tail) {
        _rangeKind = RelayRange.tail;
      }
      if (!_get || _playlist || (status != 200 && status != 206)) {
        _emitOpening();
      }
    }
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
    _hasInput = true;
    if (_lastChunk case final previous?) {
      m._maxGap = math.max(m._maxGap, t - previous);
      m._maxUnpausedGap = math.max(
        m._maxUnpausedGap,
        t - previous - _pausedSinceChunk,
      );
    } else {
      m._maxBodyWait = math.max(m._maxBodyWait, t - _stepAt);
      _emitOpening(t - _stepAt);
    }
    _lastChunk = t;
    _pausedSinceChunk = 0;
    m._input ??= t;
    m._lastInput = t;
    m._upstreamBytes += bytes;
    if (step != RelayStep.forward) _enter(RelayStep.forward, t);
  }

  void output(int bytes) {
    final m = _metrics;
    if (m._closed || bytes == 0 || !_current()) return;
    final t = m.now();
    final previous = m._lastOutput;
    m._output ??= t;
    m._lastOutput = t;
    m._outputBytes += bytes;
    if (step == RelayStep.forward) {
      m._maxForward = math.max(m._maxForward, t - _stepAt);
    }
    _enter(RelayStep.body, t);
    // Publish before mpv can report progress or end a wait. A periodic
    // sample alone can still describe the gap before this exact chunk.
    if (previous == null || t - previous >= 500) m.onOutputResumed?.call();
  }

  // Don't count time when mpv applied backpressure, the origin is still
  // opening, or a seek has already detached this request.
  bool idleAfterInput(Duration duration) =>
      step == RelayStep.body &&
      _current() &&
      _pausedAt == null &&
      _lastChunk != null &&
      _metrics.now() - _lastChunk! - _pausedSinceChunk >=
          duration.inMilliseconds;

  // The server can return success for an invalid playlist or range.
  void reply(int status) {
    if (!_current() || status < 100 || status > 599) return;
    final m = _metrics;
    m._lastReply = status;
    if (_get &&
        !_playlist &&
        !_cached &&
        !_failed &&
        !_hasInput &&
        (status == 200 || status == 206)) {
      _issue('emptyBody', reply: status);
    }
    if (status >= 400) {
      m._lastBadReply = status;
      if (status == HttpStatus.badGateway) m._rejected++;
    }
  }

  void retry() {
    if (!_current()) return;
    _metrics._retries++;
    _issue('rangeRetry');
  }

  void failed(Object error) {
    final m = _metrics;
    if (m._closed || !_current()) return;
    _failed = true;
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
      HttpException(message: 'Invalid STRM media') => 'invalidStrm',
      HttpException(message: 'Short continuation') => 'shortBody',
      HttpException(
        message: 'Stale or invalid media range' ||
            'Invalid original media range' ||
            'Invalid continuation',
      ) =>
        'range',
      HttpException() => 'httpStream',
      FileSystemException() => 'disk',
      FormatException(
        message: 'Invalid media continuation' || 'Oversized media range',
      ) =>
        'range',
      FormatException(
        message: httpPolicyMessage ||
            mediaHttpConsentMessage ||
            'Blocked media address',
      ) =>
        'policy',
      FormatException() when _playlist => 'playlist',
      FormatException() => 'invalidData',
      _ => 'stream',
    };
    m._networkDetail = networkErrorDetail(error);
    _issue(m._failure!, network: m._networkDetail);
  }

  void finish() {
    _emitOpening();
    _resume();
    _metrics._active.remove(this);
  }

  Stream<List<int>> watchOutput(Stream<List<int>> stream) =>
      _ObservedOutput(stream, this);

  void _pause() {
    if (_current()) _pausedAt ??= _metrics.now();
  }

  void _resume() {
    final start = _pausedAt;
    if (start == null) return;
    _pausedAt = null;
    if (!_current() || _metrics._closed) return;
    final elapsed = _metrics.now() - start;
    _pausedSinceChunk += elapsed;
    _metrics._maxPause = math.max(_metrics._maxPause, elapsed);
    _metrics._pausedMs += elapsed;
    _metrics._pauses++;
  }
}

/// Observe the existing sink's demand without introducing another controller,
/// changing chunk boundaries, or touching bytes on the hot path.
final class _ObservedOutput extends StreamView<List<int>> {
  _ObservedOutput(super.stream, this.read);
  final RelayRead read;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> data)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => _OutputSubscription(
    super.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    ),
    read,
  );
}

final class _OutputSubscription implements StreamSubscription<List<int>> {
  _OutputSubscription(this.inner, this.read);
  final StreamSubscription<List<int>> inner;
  final RelayRead read;

  @override
  void pause([Future<void>? resumeSignal]) {
    inner.pause(resumeSignal);
    read._pause();
    if (resumeSignal != null) {
      // The original subscription owns the signal and its error handling.
      unawaited(
        resumeSignal.then<void>(
          (_) => _check(),
          onError: (Object _) => _check(),
        ),
      );
    }
  }

  void _check() {
    if (!inner.isPaused) read._resume();
  }

  @override
  void resume() {
    inner.resume();
    _check();
  }

  @override
  bool get isPaused => inner.isPaused;
  @override
  Future<void> cancel() => inner.cancel();
  @override
  void onData(void Function(List<int>)? handleData) => inner.onData(handleData);
  @override
  void onDone(void Function()? handleDone) => inner.onDone(handleDone);
  @override
  void onError(Function? handleError) => inner.onError(handleError);
  @override
  Future<E> asFuture<E>([E? futureValue]) => inner.asFuture<E>(futureValue);
}
