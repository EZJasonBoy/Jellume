import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';

/// Resolved libmpv demuxer cache plan for a playback session.
class PlayerCachePlan {
  final int requestedBytes;
  final int totalBytes;
  final int forwardBytes;
  final int backBytes;
  final bool onDisk;
  final String? cacheDirectory;

  const PlayerCachePlan({
    required this.requestedBytes,
    required this.totalBytes,
    required this.forwardBytes,
    required this.backBytes,
    required this.onDisk,
    this.cacheDirectory,
  });

  /// Returns ordered mpv properties to apply before opening media.
  ///
  /// When enabling disk caching, `demuxer-cache-dir` is set before
  /// `cache-on-disk` so libmpv never attempts to create a file in `/tmp`.
  Map<String, String> toMpvProperties() {
    if (onDisk) {
      final dir = cacheDirectory;
      assert(dir != null && dir.isNotEmpty);
      return <String, String>{
        'cache': 'yes',
        'demuxer-cache-dir': dir!,
        'cache-on-disk': 'yes',
        'demuxer-max-bytes': '$forwardBytes',
        'demuxer-max-back-bytes': '$backBytes',
      };
    }
    return <String, String>{
      'cache': 'yes',
      'cache-on-disk': 'no',
      'demuxer-cache-dir': '',
      'demuxer-max-bytes': '$forwardBytes',
      'demuxer-max-back-bytes': '$backBytes',
    };
  }
}

/// Pure policy calculations for mobile player demuxer caching.
///
/// Small budgets stay in RAM to avoid flash wear; larger budgets move to a
/// session-scoped disk cache directory with a free-space reserve so libmpv
/// cannot exhaust native RAM or device storage. Both limits scale together
/// when the full requested budget is unavailable.
class PlayerCachePolicy {
  static const int bytesPerMB = 1024 * 1024;
  static const int minCacheMB = 1;
  static const int maxCacheMB = 8192;
  static const int memoryCacheThresholdMB = 256;
  static const int diskFreeReserveBytes = 1024 * bytesPerMB;

  static int clampMB(int requestedMB) =>
      requestedMB.clamp(minCacheMB, maxCacheMB);

  static int totalMB(int forwardMB, int backMB) =>
      clampMB(forwardMB) + clampMB(backMB);

  /// Conservative `PlayerConfiguration.bufferSize` used while constructing
  /// `Player`. Because `media_kit` assigns `bufferSize` to both
  /// `demuxer-max-bytes` and `demuxer-max-back-bytes`, halving the capped RAM
  /// budget keeps pre-configuration total memory within [memoryCacheThresholdMB].
  static int initialBufferBytes(int requestedMB) {
    final safeTotalBytes =
        math.min(clampMB(requestedMB), memoryCacheThresholdMB) * bytesPerMB;
    return math.max(1, safeTotalBytes ~/ 2);
  }

  /// Resolves the effective RAM or disk cache plan.
  static PlayerCachePlan resolve({
    required int forwardMB,
    required int backMB,
    String? cacheDirectory,
    int? availableDiskBytes,
  }) {
    final clampedMB = totalMB(forwardMB, backMB);
    final requestedBytes = clampedMB * bytesPerMB;
    final ramLimitBytes = memoryCacheThresholdMB * bytesPerMB;

    var onDisk = false;
    String? effectiveDir;
    var totalBytes = requestedBytes;

    if (clampedMB > memoryCacheThresholdMB) {
      final hasDir = cacheDirectory != null && cacheDirectory.isNotEmpty;
      if (!hasDir) {
        // Disk directory could not be prepared: cap safely in RAM instead of
        // letting libmpv silently allocate gigabytes of native memory.
        totalBytes = ramLimitBytes;
      } else if (availableDiskBytes != null) {
        final usableDiskBytes = availableDiskBytes - diskFreeReserveBytes;
        if (usableDiskBytes <= ramLimitBytes) {
          totalBytes = ramLimitBytes;
        } else {
          onDisk = true;
          effectiveDir = cacheDirectory;
          totalBytes = math.min(requestedBytes, usableDiskBytes);
        }
      } else {
        onDisk = true;
        effectiveDir = cacheDirectory;
        totalBytes = requestedBytes;
      }
    }

    final backBytes = (totalBytes * clampMB(backMB) / clampedMB).round();
    final forwardBytes = totalBytes - backBytes;

    return PlayerCachePlan(
      requestedBytes: requestedBytes,
      totalBytes: totalBytes,
      forwardBytes: forwardBytes,
      backBytes: backBytes,
      onDisk: onDisk,
      cacheDirectory: effectiveDir,
    );
  }
}

/// Active cache lease owned by a [PlaybackSession].
class PlayerCacheLease {
  final PlayerCachePlan plan;
  final Directory? directory;
  final Future<void> Function() onRelease;
  bool _released = false;

  PlayerCacheLease({
    required this.plan,
    required this.directory,
    required this.onRelease,
  });

  Future<void> release() async {
    if (_released) return;
    _released = true;
    await onRelease();
  }
}

typedef DiskWindowLease = ({
  Directory directory,
  int bytes,
  Future<void> Function() release,
});

/// Manages session-scoped libmpv disk cache directories and stale cleanup.
class PlayerCacheStorage {
  static final PlayerCacheStorage instance = PlayerCacheStorage();
  static const MethodChannel _storageChannel = MethodChannel(
    'app.altriayu.jellume/storage',
  );

  final Future<Directory> Function() _rootDirectory;
  final Future<int?> Function(String path) _availableBytes;
  final Set<String> _activePaths = <String>{};
  int _sequence = 0;

  PlayerCacheStorage({
    Future<Directory> Function()? rootDirectory,
    Future<int?> Function(String path)? availableBytes,
  }) : _rootDirectory = rootDirectory ?? _defaultRootDirectory,
       _availableBytes = availableBytes ?? _defaultAvailableBytes;

  static Future<Directory> _defaultRootDirectory() async =>
      Directory('${(await getApplicationCacheDirectory()).path}/mpv-cache');

  static Future<int?> _defaultAvailableBytes(String path) async {
    try {
      final result = await _storageChannel.invokeMethod<Object?>(
        'availableBytes',
        <String, Object>{'path': path},
      );
      if (result is int && result >= 0) return result;
      return null;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// Prepares a cache plan and, when disk caching is enabled, a dedicated
  /// writable directory for the playback session.
  Future<PlayerCacheLease> prepare({
    required int forwardMB,
    required int backMB,
  }) async {
    if (PlayerCachePolicy.totalMB(forwardMB, backMB) <=
        PlayerCachePolicy.memoryCacheThresholdMB) {
      return PlayerCacheLease(
        plan: PlayerCachePolicy.resolve(forwardMB: forwardMB, backMB: backMB),
        directory: null,
        onRelease: () async {},
      );
    }

    final session = await _createSession();
    final sessionDir = session?.directory;
    final plan = PlayerCachePolicy.resolve(
      forwardMB: forwardMB,
      backMB: backMB,
      cacheDirectory: sessionDir?.path,
      availableDiskBytes: session?.freeBytes,
    );

    if (!plan.onDisk || sessionDir == null) {
      if (sessionDir != null) await _release(sessionDir);
      return PlayerCacheLease(
        plan: plan,
        directory: null,
        onRelease: () async {},
      );
    }

    return PlayerCacheLease(
      plan: plan,
      directory: sessionDir,
      onRelease: () => _release(sessionDir),
    );
  }

  Future<({Directory directory, int? freeBytes})?> _createSession() async {
    Directory? sessionDir;
    try {
      final root = await _rootDirectory();
      await root.create(recursive: true);
      final name =
          'session-${DateTime.now().microsecondsSinceEpoch}-${++_sequence}';
      sessionDir = Directory('${root.path}/$name');
      _activePaths.add(sessionDir.path);
      await sessionDir.create(recursive: true);
    } catch (_) {
      if (sessionDir != null) {
        _activePaths.remove(sessionDir.path);
        await _deleteQuietly(sessionDir);
      }
      return null;
    }

    int? freeBytes;
    try {
      freeBytes = await _availableBytes(sessionDir.path);
    } catch (_) {
      freeBytes = null;
    }

    return (directory: sessionDir, freeBytes: freeBytes);
  }

  Future<void> _release(Directory directory) async {
    _activePaths.remove(directory.path);
    await _deleteQuietly(directory);
  }

  Future<DiskWindowLease?> prepareDiskWindow(int requestedMiB) async {
    final session = await _createSession();
    if (session == null) return null;
    final available =
        (session.freeBytes ?? 0) - PlayerCachePolicy.diskFreeReserveBytes;
    final bytes = math.min(
      requestedMiB * PlayerCachePolicy.bytesPerMB,
      available,
    );
    if (bytes < PlayerCachePolicy.bytesPerMB) {
      await _release(session.directory);
      return null;
    }
    return (
      directory: session.directory,
      bytes: bytes,
      release: () => _release(session.directory),
    );
  }

  /// Deletes leftover cache entries from previous runs without touching any
  /// directory owned by an active session.
  Future<void> cleanupStale() async {
    try {
      final root = await _rootDirectory();
      if (!await root.exists()) return;
      await for (final entity in root.list()) {
        if (_activePaths.contains(entity.path)) continue;
        await _deleteQuietly(entity);
      }
    } catch (_) {
      // Cache cleanup is best-effort and must never block app startup.
    }
  }

  static Future<void> _deleteQuietly(FileSystemEntity entity) async {
    try {
      if (await entity.exists()) {
        await entity.delete(recursive: true);
      }
    } on FileSystemException {
      // OS cache eviction or delayed mpv teardown may race cleanup.
    }
  }
}

/// Applies [plan] to a `media_kit` [Player] when backed by libmpv.
Future<void> applyPlayerCachePlan(
  Player? player,
  PlayerCachePlan plan, {
  Future<void> Function(String name, String value)? setProperty,
}) async {
  final setter =
      setProperty ?? (player == null ? null : _nativePropertySetter(player));
  if (setter == null) return;
  for (final entry in plan.toMpvProperties().entries) {
    await setter(entry.key, entry.value);
  }
}

Future<void> Function(String name, String value)? _nativePropertySetter(
  Player player,
) {
  final platform = player.platform;
  if (platform is NativePlayer) {
    return (name, value) => platform.setProperty(name, value);
  }
  return null;
}
