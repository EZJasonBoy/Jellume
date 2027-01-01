import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';

/// Formats a byte-per-second cache throughput rate such as `100 KB/s` or `2.6 MB/s`.
String formatCacheSpeed(int bytesPerSecond) {
  if (bytesPerSecond <= 0) return '0 KB/s';
  if (bytesPerSecond < 1024) return '$bytesPerSecond B/s';
  final kb = bytesPerSecond / 1024;
  if (kb.round() < 1024) return '${kb.round()} KB/s';
  final mb = bytesPerSecond / (1024 * 1024);
  if (mb < 1023.95) return '${mb.toStringAsFixed(1)} MB/s';
  final gb = bytesPerSecond / (1024 * 1024 * 1024);
  return '${gb.toStringAsFixed(1)} GB/s';
}

/// Parses libmpv's `cache-speed` property (bytes per second) into a non-negative integer.
int parseCacheSpeed(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return 0;
  final parsed = double.tryParse(trimmed);
  if (parsed == null || !parsed.isFinite || parsed <= 0) return 0;
  return parsed.round();
}

/// Samples relay traffic or polls libmpv without racing player teardown.
class CacheSpeedMonitor {
  final Future<String> Function(String property)? readProperty;
  final Duration interval;
  final ValueNotifier<int> bytesPerSecond = ValueNotifier<int>(0);
  Timer? _timer;
  Future<void>? _inFlight;
  int _generation = 0;
  bool _running = false;
  bool _closed = false;
  bool _disposed = false;

  CacheSpeedMonitor({
    this.readProperty,
    this.interval = const Duration(milliseconds: 500),
  });

  factory CacheSpeedMonitor.forPlayer(
    Player player, {
    Duration interval = const Duration(milliseconds: 500),
  }) {
    final platform = player.platform;
    return CacheSpeedMonitor(
      readProperty: platform is NativePlayer
          ? (name) => platform.getProperty(name)
          : null,
      interval: interval,
    );
  }

  /// One counter per relay. A stalled origin must display zero even while
  /// libmpv still reports the last completed read's speed.
  void startRelay(
    ({int bytes, int atMs}) Function() received, {
    Duration window = Duration.zero,
    void Function(int bytesPerSecond)? onSample,
  }) {
    if (_closed || _disposed || _running) return;
    _running = true;
    final initial = received();
    final sample = RelaySpeedSample(
      initial.bytes,
      initial.atMs,
      window: window,
    );
    _timer = Timer.periodic(interval, (_) {
      // Measure at the socket worker. A late UI tick can receive several
      // samples together and must not imply a burst of network traffic.
      final current = received();
      final speed = sample.update(current.bytes, current.atMs);
      onSample?.call(speed);
      if (bytesPerSecond.value != speed) bytesPerSecond.value = speed;
    });
  }

  void start() {
    if (_closed || _disposed || _running || readProperty == null) return;
    _running = true;
    final generation = ++_generation;
    _schedulePoll(generation);
    _timer = Timer.periodic(interval, (_) => _schedulePoll(generation));
  }

  void reset() {
    _running = false;
    _generation++;
    _timer?.cancel();
    _timer = null;
    if (!_disposed && bytesPerSecond.value != 0) {
      bytesPerSecond.value = 0;
    }
  }

  void _schedulePoll(int generation) {
    if (_closed ||
        _disposed ||
        !_running ||
        generation != _generation ||
        _inFlight != null) {
      return;
    }
    final reader = readProperty;
    if (reader == null) return;
    _inFlight = _pollOnce(reader, generation).whenComplete(() {
      _inFlight = null;
    });
  }

  Future<void> _pollOnce(
    Future<String> Function(String property) reader,
    int generation,
  ) async {
    try {
      final raw = await reader('cache-speed');
      if (_closed || _disposed || !_running || generation != _generation) {
        return;
      }
      final next = parseCacheSpeed(raw);
      if (bytesPerSecond.value != next) {
        bytesPerSecond.value = next;
      }
    } catch (_) {
      if (!_closed && !_disposed && _running && generation == _generation) {
        if (bytesPerSecond.value != 0) {
          bytesPerSecond.value = 0;
        }
      }
    }
  }

  /// Stops polling and waits for any in-flight native property read to finish
  /// before the caller disposes libmpv.
  Future<void> stop() async {
    _closed = true;
    _running = false;
    _generation++;
    _timer?.cancel();
    _timer = null;
    if (!_disposed && bytesPerSecond.value != 0) {
      bytesPerSecond.value = 0;
    }
    final pending = _inFlight;
    if (pending != null) {
      try {
        await pending;
      } catch (_) {}
    }
  }

  void dispose() {
    if (_disposed) return;
    _closed = true;
    _running = false;
    _generation++;
    _timer?.cancel();
    _timer = null;
    _disposed = true;
    bytesPerSecond.dispose();
  }
}

class RelaySpeedSample {
  RelaySpeedSample(int bytes, int ms, {Duration window = Duration.zero})
    : _windowMs = window.inMilliseconds,
      _history = [(bytes: bytes, atMs: ms)];
  final int _windowMs;
  final List<({int bytes, int atMs})> _history;

  int update(int bytes, int ms) {
    final last = _history.last;
    if (ms <= last.atMs || bytes < last.bytes) {
      _history.clear();
    }
    // Keep at least the previous sample across a delayed timer tick. With
    // no window, Android's buffering logic still sees each individual tick.
    while (_history.length > 1 && _history.first.atMs < ms - _windowMs) {
      _history.removeAt(0);
    }
    _history.add((bytes: bytes, atMs: ms));
    final elapsed = ms - _history.first.atMs;
    final delta = bytes - _history.first.bytes;
    return elapsed <= 0 || delta <= 0
        ? 0
        : delta * Duration.millisecondsPerSecond ~/ elapsed;
  }
}
