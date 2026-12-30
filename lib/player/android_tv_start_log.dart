import 'dart:async';

import 'package:flutter/foundation.dart';

import 'media_relay.dart';
import 'mpv_metrics.dart';
import 'playback_diagnostics.dart';
import 'relay_metrics.dart';

typedef TvPlaybackState = ({
  bool playing,
  bool buffering,
  bool surface,
  int startupTargetMs,
  int kibPerSecond,
});

/// A bounded, local logcat trace. No report submission, media metadata,
/// playback positions, URLs, raw mpv values or exception text.
final class AndroidTvStartLog {
  AndroidTvStartLog(
    this.diagnostic, {
    required this.state,
    required this.read,
    this.write = debugPrintSynchronously,
  });

  final PlaybackDiagnostics diagnostic;
  final TvPlaybackState Function() state;
  final Future<String> Function(String) read;
  final void Function(String) write;
  MediaRelay? relay;
  static int _next = 0;
  final _attempt = ++_next;
  bool _disposed = false, _advanced = false;
  Timer? _pending, _stall;
  int? _stallStart;
  int _stalls = 0, _requests = 0;
  Duration? _lastPosition;
  int _unchanged = 0;
  int? _lastChange;
  bool _clockStalled = false;

  void start() {
    _line('begin', _fields());
    _schedule(0);
  }

  void _schedule(int index) {
    const seconds = [3, 6, 10, 15, 30, 60];
    if (index == seconds.length) return;
    final delay = seconds[index] - (index > 0 ? seconds[index - 1] : 0);
    _pending = Timer(Duration(seconds: delay), () {
      _schedule(index + 1);
      unawaited(_sample('pending'));
    });
  }

  void opening(RelayOpening request) {
    if (_disposed || _advanced || _requests >= 8) return;
    _requests++;
    _line('request', {
      'n': request.number,
      'method': request.get ? 'GET' : 'HEAD',
      'range': request.range.name,
      'at_ms': request.startMs,
      'connect_ms': ?request.connectMs,
      'headers_ms': ?request.headersMs,
      'body_ms': ?request.bodyMs,
      'http': ?request.http,
    });
  }

  void advanced() {
    if (_disposed || _advanced) return;
    _advanced = true;
    _pending?.cancel();
    _line('progress', _fields());
  }

  // Audio can advance before a decoder reports the video dimensions.
  void videoReady() {
    if (!_disposed && _advanced && diagnostic.timing.opens == 1) {
      _line('late_video_params', _fields());
    }
  }

  // Some backends stop advancing without a buffering event. Reuse the
  // relay's half-second sample tick. Never print the observed position.
  void sampleClock(Duration? position) {
    if (_disposed || !_advanced) return;
    if (position == null || position != _lastPosition) {
      if (_clockStalled) buffering(false);
      _lastPosition = position;
      _lastChange = diagnostic.timing.now;
      _unchanged = 0;
      return;
    }
    if (_stallStart != null || _stalls >= 4 || ++_unchanged < 5) return;
    _stallStart = _lastChange;
    _clockStalled = true;
    _stalls++;
    unawaited(_sample('no_progress'));
  }

  // Emit a pair only for sustained waits after playback has advanced.
  void buffering(bool active) {
    if (_disposed || !_advanced) return;
    _lastPosition = null;
    _unchanged = 0;
    if (active) {
      if (_stallStart != null || _stalls >= 4) return;
      _stallStart = diagnostic.timing.now;
      _stall = Timer(const Duration(seconds: 1), () {
        _stalls++;
        unawaited(_sample('waiting'));
      });
    } else if (_stallStart case final start?) {
      if (_clockStalled || _stall?.isActive == false) {
        final stats = relay?.metrics?.snapshot();
        _line('wait_end', {
          'wait_ms': diagnostic.timing.now - start,
          for (final key in const [
            'range_retries',
            'max_unpaused_input_gap_ms',
            'max_output_pause_ms',
          ])
            if (stats?[key] case final int n) key: n,
        });
      }
      _stall?.cancel();
      _stallStart = null;
      _clockStalled = false;
    }
  }

  Future<void> _sample(String event) async {
    final timing = diagnostic.timing;
    final opens = timing.opens;
    final stall = _stallStart;
    bool current() =>
        !_disposed &&
        opens == timing.opens &&
        (event == 'pending' ? !_advanced : stall == _stallStart);
    // Read only after mpv initialization. Ignore stale samples on a reload.
    final raw = <String, String>{};
    if (timing.opened) {
      for (final key in const [
        'paused-for-cache',
        'demuxer-cache-duration',
        'seeking',
        'vo-configured',
        'hwdec-current',
        'current-vo',
      ]) {
        if (!current()) return;
        try {
          raw[key] = await read(key);
        } catch (_) {
          // Unavailable during teardown or on older backends.
        }
      }
    }
    if (!current()) return;
    final mpv = MpvMetrics.parse(raw).snapshot();
    _line(event, {
      ..._fields(startup: !_advanced),
      for (final key in const [
        'cache_pause',
        'demux_cache_ms',
        'seeking',
        'vo_configured',
        'hwdec-current',
        'current-vo',
      ])
        key: ?mpv[key],
    });
  }

  Map<String, Object> _fields({bool startup = true}) {
    final timing = diagnostic.timing;
    final times = startup ? timing.snapshot() : const <String, Object>{};
    final negotiation = startup
        ? diagnostic.negotiationFields
        : const <String, Object>{};
    final stats = relay?.metrics;
    final media = stats?.snapshot() ?? const <String, Object>{};
    final player = state();
    return {
      'phase': timing.phase.name,
      for (final key in const [
        'episode_details_ms',
        'resume_check_ms',
        'handover_ms',
        'route_init_ms',
        'queue_ms',
        'retire_ms',
        'quality_ms',
        'negotiation_ms',
        'source_ms',
        'playerSetup_ms',
        'cache_ms',
        'subtitles_ms',
        'surface_ms',
        'relay_ms',
        'decoder_ms',
        'open_at_ms',
        'open_returned_at_ms',
        'resumeDuration_ms',
        'resumeSeek_ms',
        'tracks_ms',
        'first_video_params_ms',
        'first_audio_params_ms',
        'first_progress_ms',
        'buffer_ms',
        'opens',
      ])
        if (times[key] case final int n when n > 0 || key == 'negotiation_ms')
          key: n,
      for (final key in const [
        'negotiation_http',
        'negotiation_headers_at_ms',
        'negotiation_body_ms',
        'negotiation_done_at_ms',
      ])
        if (negotiation[key] case final int n) key: n,
      'resume': ?diagnostic.resumeRequested,
      'transcode': ?diagnostic.requestedTranscode,
      'prebuffer': ?diagnostic.initialPrebuffer,
      'source_mbps': ?diagnostic.sourceMbps,
      'strm': ?relay?.strmRoute?.name,
      'relay_at_ms': ?stats?.sampledAtMs,
      for (final key in const [
        'active',
        'get',
        'first_request_ms',
        'first_headers_ms',
        'first_media_input_ms',
        'first_media_output_ms',
        'last_http',
        'range_retries',
        'redirects',
        'oldest_step_ms',
        'oldest_paused_ms',
        'unpaused_input_wait_ms',
        'max_headers_wait_ms',
        'max_input_gap_ms',
        'max_unpaused_input_gap_ms',
        'max_output_pause_ms',
        'max_forward_ms',
        'input_mib',
        'output_mib',
      ])
        if (media[key] case final int n) key: n,
      for (final step in RelayStep.values)
        if (media['oldest_step'] == step.name) 'step': step.name,
      if (timing.opened) ...{
        'surface': player.surface,
        if (diagnostic.initialPrebuffer == true)
          'startup_target_ms': player.startupTargetMs,
        'playing': player.playing,
        'buffering': player.buffering,
        'speed_kib_s': player.kibPerSecond,
        'decoder': diagnostic.decoder.name,
      },
    };
  }

  void _line(String event, Map<String, Object> fields) {
    // Some Android Flutter engines truncate print() at 1023 bytes. All
    // tokens are ASCII. Split at a field boundary with the same timestamp.
    final prefix = 'JellumeStart attempt=$_attempt';
    final at = diagnostic.timing.now;
    var line = StringBuffer('$prefix event=$event elapsed_ms=$at');
    var part = 1;
    for (final entry in fields.entries) {
      final field = ' ${entry.key}=${entry.value}';
      if (line.length + field.length > 900) {
        write(line.toString());
        line = StringBuffer(
          '$prefix event=detail sample=$event elapsed_ms=$at part=${++part}',
        );
      }
      line.write(field);
    }
    write(line.toString());
  }

  void dispose({bool failed = false}) {
    if (_disposed) return;
    _disposed = true;
    _pending?.cancel();
    _stall?.cancel();
    _lastPosition = null;
    if (!_advanced) _line(failed ? 'failed' : 'stopped', _fields());
    relay = null;
  }
}
