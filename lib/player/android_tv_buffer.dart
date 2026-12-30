import 'dart:async';
import 'dart:math' as math;

import '../core/models.dart';
import 'player_cache.dart';

enum _BufferStage { idle, startup, playback }

/// The TV player's time targets never increase the cache lease or allocate
/// another video buffer. mpv can resume early at EOF or its byte limit.
class AndroidTvBuffer {
  AndroidTvBuffer({required this.read, required this.write});

  final Future<String> Function(String) read;
  final Future<void> Function(String, String) write;

  static const _initial = 'cache-pause-initial';
  static const _wait = 'cache-pause-wait';
  static const _ahead = 'cache-secs';
  static const _startup = {_wait: '2.5', _initial: 'yes'};

  static bool applies(
    Json source, {
    required bool transcode,
    required bool audio,
  }) =>
      !transcode &&
      !audio &&
      source['IsInfiniteStream'] != true &&
      string(source['LiveStreamId']).isEmpty;

  static int aheadSeconds(
    Json media,
    PlayerCachePlan plan,
    Map<String, Object> device,
  ) {
    // Unknown memory gets the conservative cap without delaying playback.
    final limited =
        device.isEmpty ||
        device['low_ram'] == true ||
        device['low_memory'] == true ||
        number(device['ram_gib'], 99) <= 2;
    final ceiling = limited ? 30 : 60;
    final bitrate = number(media['Bitrate']);
    if (!bitrate.isFinite || bitrate < 1) return ceiling;
    // Static originals include all interleaved tracks. Round up so average
    // metadata bitrate doesn't leave a partial second of the budget unused.
    return (plan.forwardBytes * 8 / bitrate).ceil().clamp(5, ceiling);
  }

  final _original = <String, String>{};
  Future<void> _pending = Future.value();
  int _revision = 0;
  _BufferStage _stage = _BufferStage.idle;
  bool _active = false;
  int _healthySamples = 0;
  bool _shortStart = false;
  double? _previousRate;
  bool _shortRecovery = false;
  int get startupTargetMs => _shortStart ? 1500 : 2500;

  int _reset() {
    _stage = _BufferStage.idle;
    _shortStart = false;
    _healthySamples = 0;
    _previousRate = null;
    _shortRecovery = false;
    return ++_revision;
  }

  Future<void> configure(int? aheadSeconds) async {
    final revision = _reset();
    await _pending;
    if (revision != _revision) return;
    if (aheadSeconds == null) {
      if (_active) await _apply(_original, revision);
      _active = false;
      return;
    }
    for (final key in const [_ahead, _wait, _initial]) {
      if (!_original.containsKey(key)) {
        final value = await read(key);
        if (revision != _revision) return;
        if (value.isNotEmpty) _original[key] = value;
      }
    }
    _active = true;
    await _apply({_ahead: '$aheadSeconds', ..._startup}, revision);
    if (revision == _revision) _stage = _BufferStage.startup;
  }

  Future<void> _apply(Map<String, String> settings, int revision) async {
    for (final entry in settings.entries) {
      if (revision != _revision) return;
      if (_original.containsKey(entry.key)) await write(entry.key, entry.value);
    }
  }

  // A long negotiation or cue lookup can dominate startup even when the
  // subsequent stream is fast. Require two consecutive half-second samples
  // with headroom before shortening only this initial wait.
  void sample({
    required int elapsedMs,
    required bool videoReady,
    required num bitrate,
    required int bytesPerSecond,
  }) {
    if (_stage != _BufferStage.startup || _shortStart) return;
    if (!videoReady ||
        elapsedMs < 5000 ||
        !bitrate.isFinite ||
        bitrate <= 0 ||
        bytesPerSecond * 8 < bitrate * 1.25) {
      _healthySamples = 0;
      return;
    }
    if (++_healthySamples < 2) return;
    _shortStart = true;
    _queue(const {_wait: '1.5'});
  }

  // Near EOF, a full five seconds can exceed the estimated deficit for
  // the entire rest of the video. Use the slower of two live samples and
  // keep an extra second of margin. Never shorten a complete outage.
  void recoverySample({
    required int remainingMs,
    required num bitrate,
    required int bytesPerSecond,
  }) {
    if (_stage != _BufferStage.playback || _shortRecovery) return;
    if (remainingMs <= 0 ||
        remainingMs > 30000 ||
        !bitrate.isFinite ||
        bitrate <= 0 ||
        bytesPerSecond <= 0) {
      _previousRate = null;
      return;
    }
    final previous = _previousRate;
    final rate = _previousRate = bytesPerSecond * 8 / bitrate;
    if (previous == null) return;
    final ratio = math.min(previous, rate);
    if (ratio >= 1) return;
    final deficit = remainingMs * (1 - ratio);
    final halfSeconds = ((deficit + 1000) / 500).ceil().clamp(5, 10);
    if (halfSeconds == 10) return;
    _shortRecovery = true;
    _queue({_wait: (halfSeconds / 2).toString()});
  }

  void endWait() {
    _previousRate = null;
    if (!_shortRecovery) return;
    _shortRecovery = false;
    _queue(const {_wait: '5'});
  }

  void _queue(Map<String, String> settings) {
    final revision = _revision;
    _pending = _pending
        .then((_) => _apply(settings, revision))
        .catchError((Object _) {});
  }

  /// Called once the playback clock advances beyond the opening/restore
  /// position. User seeks shouldn't incur the five-second underrun target.
  void advanced() {
    if (_stage != _BufferStage.startup) return;
    _stage = _BufferStage.playback;
    _queue(const {_initial: 'no', _wait: '5'});
  }

  Future<void> restart() async {
    if (!_active) return;
    final revision = _reset();
    await _pending;
    await _apply(_startup, revision);
    if (revision == _revision) _stage = _BufferStage.startup;
  }

  Future<void> retire() {
    _reset();
    return _pending;
  }
}
