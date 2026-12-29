import 'dart:math' as math;

import 'mpv_metrics.dart';

/// Symptom names describe observations, not inferred causes. UI timing and
/// the decoder and renderer counters are deliberately separate signals.
enum PlaybackSymptom {
  startupPending,
  slowStart,
  slowSeek,
  rebuffer,
  noProgress,
  slowProgress,
  videoPending,
  recovery,
  decoderDrops,
  outputDrops,
  presentationDelay,
  avDrift,
  uiJank,
  eventLoopLag,
}

/// One foreground interval of a single Android TV route. The caller supplies
/// monotonic milliseconds and discards this instance on cancellation.
final class PlaybackHealth {
  PlaybackHealth({required int start, bool resumed = false})
    : _start = start,
      _tick = start,
      _progressAt = start,
      _baselineFromOpen = !resumed;

  int _start, _tick, _progressAt;
  bool _baselineFromOpen, _started = false, _paused = false;
  int? _seek, _wait, _recovery, _noVideo, _lastPosition;
  int? _motionStart, _motionPosition;
  double? _motionRate;
  int _recentWait = 0, _lastSeekMs = 0;
  final _shortWaits = <int>[];
  MpvMetrics? _previous;
  int? _sampleTime;
  final _drops = <({int at, int decoder, int output})>[];
  bool _activeTick = false;
  int _driftSamples = 0;
  int _revision = 0;
  int get revision => _revision;
  final _recent = <({int at, Map<String, Object> fields})>[];
  ({int input, int output})? _lastTraffic;
  final _lastReport = <PlaybackSymptom, int>{};
  final _frames = _FlutterFrames();
  Map<String, Object> _window = const {};
  Map<String, Object> get window => _window;

  void frame(int buildUs, int rasterUs, int budgetUs) {
    if (!_paused) _frames.add(buildUs, rasterUs, budgetUs);
  }

  void _resetMotion(int now) {
    _revision++;
    _recent.clear();
    _lastTraffic = null;
    _progressAt = now;
    _motionStart = _motionPosition = _lastPosition = null;
    _previous = null;
    _sampleTime = null;
    _drops.clear();
    _activeTick = false;
    _baselineFromOpen = false;
    _driftSamples = 0;
    _frames.clear();
  }

  void suspend(int now) {
    _resetMotion(now);
    _paused = true;
    _seek = _wait = _recovery = _noVideo = null;
    _recentWait = _lastSeekMs = 0;
    _shortWaits.clear();
  }

  void seek(int now) {
    _resetMotion(now);
    _noVideo = _wait = null;
    _recentWait = _lastSeekMs = 0;
    _shortWaits.clear();
    _seek = now;
  }

  /// Buffer edges come directly from media_kit so short repeated waits
  /// between two polls are still counted.
  void buffering(int now, bool value) {
    if (!_started || _paused || _seek != null || _recovery != null) return;
    if (value) {
      _wait ??= now;
      _noVideo = null;
    } else if (_wait case final start?) {
      final duration = now - start;
      _recentWait = math.max(_recentWait, duration);
      if (duration >= 300) _shortWaits.add(now);
      _wait = null;
      _progressAt = now;
      _motionStart = null;
    }
  }

  void position(int now, int positionMs) {
    if (!_started || _paused || _wait != null || _recovery != null) return;
    final previous = _lastPosition;
    _lastPosition = positionMs;
    if (previous == null || positionMs <= previous) return;
    _progressAt = now;
    if (_seek case final start?) {
      _lastSeekMs = now - start;
      _seek = null;
    }
  }

  /// Returns at most one event per tick. Other concurrent symptoms stay in
  /// the same snapshot, so one transfer suffices for correlated problems.
  PlaybackSymptom? sample({
    required int now,
    required bool loading,
    required bool playing,
    required bool bufferingNow,
    required int? firstProgress,
    required int positionMs,
    required double rate,
    required bool videoPending,
    required bool recovering,
    MpvMetrics? mpv,
    int? bufferAheadMs,
    int? cacheKiBs,
    ({int input, int output})? traffic,
  }) {
    final elapsed = now - _tick;
    final wasActive = _activeTick;
    final lateTick = _activeTick && elapsed >= 1600;
    _tick = now;
    final signals = <PlaybackSymptom>[];
    if (recovering) {
      if (_recovery == null) {
        suspend(now);
        _recovery = now;
      }
      if (now - _recovery! < 3000) return null;
      signals.add(PlaybackSymptom.recovery);
    } else if (!loading && !playing) {
      suspend(now);
      return null;
    } else if (_paused) {
      _start = _progressAt = now;
      _paused = false;
      _recovery = null;
    }

    if (!recovering && !_started && _seek == null) {
      final progress = firstProgress;
      if (!loading && progress != null) {
        _started = true;
        _progressAt = now;
        if (progress - _start >= 3000) signals.add(PlaybackSymptom.slowStart);
      } else if (now - _start >= 5000) {
        signals.add(PlaybackSymptom.startupPending);
      }
    }
    if (!recovering && (_started || _seek != null)) {
      // User seeks are measured until the clock advances *after* the jump.
      if (!_started && _seek != null && firstProgress != null) _started = true;
      buffering(now, bufferingNow || mpv?.waiting == true);
      _shortWaits.removeWhere((at) => now - at > 30000);
      if (_seek != null || _lastSeekMs > 0) {
        if ((_seek != null && now - _seek! >= 2500) || _lastSeekMs >= 2500) {
          signals.add(PlaybackSymptom.slowSeek);
        }
      } else if (_wait != null || _recentWait > 0) {
        if ((_wait != null && now - _wait! >= 1250) ||
            _recentWait >= 1250 ||
            _shortWaits.length >= 3) {
          signals.add(PlaybackSymptom.rebuffer);
        }
      } else if (playing && mpv?.seeking != true) {
        if (now - _progressAt >= 2500) {
          signals.add(PlaybackSymptom.noProgress);
        } else if (_slowMotion(now, positionMs, rate)) {
          signals.add(PlaybackSymptom.slowProgress);
        }
      }
      // A completed seek or rebuffer can be in this same sample. Start the
      // output timer as soon as playback is eligible to show video again.
      if (videoPending &&
          playing &&
          _seek == null &&
          _wait == null &&
          mpv?.seeking != true) {
        _noVideo ??= now;
        if (now - _noVideo! >= 5000) {
          signals.add(PlaybackSymptom.videoPending);
        }
      } else {
        _noVideo = null;
      }
    }

    _drops.removeWhere((sample) => now - sample.at > 10000);
    final frames = _frames.take();
    final sampleMs = now - (_sampleTime ?? _start);
    Map<String, int> delta = const {};
    if (mpv != null && !recovering) {
      delta = mpv.deltas(_previous);
      // On a fresh load libmpv counters start at zero. Do not make that
      // assumption after a pause, background interval or user seek.
      if (_baselineFromOpen) {
        final counts = mpv.snapshot();
        for (final key in MpvMetrics.counters.values) {
          if (counts[key] case final int n) delta[key] = n;
        }
      }
      _baselineFromOpen = false;
      _previous = mpv;
      _sampleTime = now;
      if (playing && _seek == null && !mpv.seeking) {
        final decoder = delta['decoder_drops'] ?? 0;
        final output = delta['output_drops'] ?? 0;
        if (decoder > 0 || output > 0) {
          _drops.add((at: now, decoder: decoder, output: output));
        }
        if (decoder > 0 && _decoderDrops >= 3) {
          signals.add(PlaybackSymptom.decoderDrops);
        }
        if (output > 0 && _outputDrops >= 3) {
          signals.add(PlaybackSymptom.outputDrops);
        }
        if ((delta['mistimed'] ?? 0) + (delta['delayed'] ?? 0) >= 3) {
          signals.add(PlaybackSymptom.presentationDelay);
        }
        _driftSamples = (mpv.avSyncMs?.abs() ?? 0) >= 200
            ? _driftSamples + 1
            : 0;
        if (_driftSamples >= 2) signals.add(PlaybackSymptom.avDrift);
      }
    }
    _activeTick = _started && playing && _seek == null && !recovering;
    if (_activeTick) {
      if (wasActive && frames.jank) signals.add(PlaybackSymptom.uiJank);
      if (lateTick) signals.add(PlaybackSymptom.eventLoopLag);
    }

    // A snapshot after a stall can already show a full buffer. Keep a
    // short trend in memory without ever recording media times or offsets.
    if (!recovering) {
      final last = _lastTraffic;
      _lastTraffic = traffic;
      _recent.removeWhere((point) => now - point.at > 6000);
      if (_recent.length >= 6) _recent.removeAt(0);
      int speed(int bytes) => (bytes * 1000 / elapsed / 32768).round() * 32;
      _recent.add((
        at: now,
        fields: {
          if (frames.fields['flutter_slow']! > 0) ...frames.fields,
          if (bufferAheadMs != null)
            'ahead_ms': bufferAheadMs.clamp(0, 3600000) ~/ 250 * 250,
          if (cacheKiBs != null) 'cache_kib_s': cacheKiBs ~/ 32 * 32,
          if (elapsed > 0 &&
              last != null &&
              traffic != null &&
              traffic.input >= last.input &&
              traffic.output >= last.output) ...{
            'relay_in_kib_s': speed(traffic.input - last.input),
            'relay_out_kib_s': speed(traffic.output - last.output),
          },
          'waiting': _wait != null,
          'demux_ms': ?mpv?.cacheMs,
          'video_mbps': ?mpv?.videoMbps,
          'av_sync_ms': ?mpv?.avSyncMs,
          'decoder_drops': ?delta['decoder_drops'],
          'output_drops': ?delta['output_drops'],
        },
      ));
    }

    final symptom = signals.where((signal) {
      final last = _lastReport[signal];
      return last == null ||
          (signal != PlaybackSymptom.slowStart && now - last >= 60000);
    }).firstOrNull;
    if (symptom != null) {
      for (final signal in signals) {
        _lastReport[signal] = now;
      }
      _window = {
        'signals': signals.map((s) => s.name).join(','),
        'poll_ms': elapsed,
        if (_recent.isNotEmpty)
          'recent': [
            for (final point in _recent)
              {'age_ms': now - point.at, ...point.fields},
          ],
        if (_drops.isNotEmpty) ...{
          'decoder_drops_10s': _decoderDrops,
          'output_drops_10s': _outputDrops,
        },
        'no_progress_ms': now - _progressAt,
        'rebuffer_ms': _wait != null ? now - _wait! : _recentWait,
        'waits_30s': _shortWaits.length,
        'seek_ms': _seek != null ? now - _seek! : _lastSeekMs,
        if (_recovery != null) 'recovery_ms': now - _recovery!,
        if (_noVideo != null) 'video_pending_ms': now - _noVideo!,
        if (mpv != null) 'counter_window_ms': sampleMs,
        for (final entry in delta.entries) '${entry.key}_delta': entry.value,
        ...frames.fields,
      };
    }
    _recentWait = _lastSeekMs = 0;
    return symptom;
  }

  int get _decoderDrops => _drops.fold(0, (count, e) => count + e.decoder);
  int get _outputDrops => _drops.fold(0, (count, e) => count + e.output);

  bool _slowMotion(int now, int position, double rate) {
    if (_motionStart == null || _motionRate != rate) {
      _motionStart = now;
      _motionPosition = position;
      _motionRate = rate;
      return false;
    }
    final elapsed = now - _motionStart!;
    if (elapsed < 4000) return false;
    final advanced = position - _motionPosition!;
    _motionStart = now;
    _motionPosition = position;
    return advanced > 0 && advanced < elapsed * rate * .5;
  }
}

final class _FlutterFrames {
  int count = 0, slow = 0, build = 0, raster = 0;

  void add(int buildUs, int rasterUs, int budgetUs) {
    count++;
    if (buildUs > budgetUs || rasterUs > budgetUs) slow++;
    build = math.max(build, buildUs);
    raster = math.max(raster, rasterUs);
  }

  void clear() => count = slow = build = raster = 0;

  ({bool jank, Map<String, int> fields}) take() {
    final result = (
      jank:
          (slow >= 4 && slow * 4 >= count) || math.max(build, raster) >= 120000,
      fields: {
        'flutter_frames': count,
        'flutter_slow': slow,
        'max_build_ms': build ~/ 1000,
        'max_raster_ms': raster ~/ 1000,
      },
    );
    clear();
    return result;
  }
}
