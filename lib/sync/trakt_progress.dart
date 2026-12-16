import '../core/models.dart';

/// A movie ID and an episode ID from the same provider can be identical.
/// Never put a series ID into an episode scrobble.
class TraktMedia {
  final String type;
  final Json ids;

  TraktMedia._(this.type, this.ids);

  static TraktMedia? fromItem(MediaItem item) {
    if (item.type != 'Movie' && !item.isAvailableEpisode) return null;
    return parse(
      item.isEpisode ? 'episode' : 'movie',
      item.data['ProviderIds'],
    );
  }

  static TraktMedia? parse(String type, Object? values) {
    if (type != 'movie' && type != 'episode') return null;
    final ids = <String, dynamic>{};
    for (final entry in object(values).entries) {
      final name = entry.key.toLowerCase();
      final value = entry.value.toString().trim().toLowerCase();
      if (name == 'imdb' && RegExp(r'^tt[0-9]{1,14}$').hasMatch(value)) {
        ids[name] = value;
      } else if (name == 'tmdb' ||
          name == 'trakt' ||
          (name == 'tvdb' && type == 'episode')) {
        final id = int.tryParse(value, radix: 10);
        if (id != null && id > 0) ids[name] = id;
      }
    }
    return ids.isEmpty ? null : TraktMedia._(type, Map.unmodifiable(ids));
  }

  Iterable<String> get keys sync* {
    for (final provider in const ['tmdb', 'imdb', 'tvdb', 'trakt']) {
      if (ids.containsKey(provider)) yield '$type.$provider.${ids[provider]}';
    }
  }

  bool matches(TraktMedia other) {
    if (type != other.type) return false;
    var shared = false;
    for (final entry in ids.entries) {
      if (!other.ids.containsKey(entry.key)) continue;
      if (entry.value != other.ids[entry.key]) return false;
      shared = true;
    }
    return shared;
  }

  Json body(double percent) => {
    type: {'ids': ids},
    'progress': percent.clamp(0.0, 100.0),
  };
}

DateTime? traktDate(Object? raw) => DateTime.tryParse(string(raw))?.toUtc();

/// Watch history and a resume point can coexist during a rewatch.
class WatchPoint {
  final double percent;
  final DateTime? at;
  final bool watched;
  final int plays;
  final int runtimeMs;
  final DateTime? lastWatched;

  const WatchPoint({
    required this.percent,
    this.at,
    this.watched = false,
    this.plays = 0,
    this.runtimeMs = 0,
    this.lastWatched,
  });

  factory WatchPoint.server(MediaItem item, {int fallbackRuntimeMs = 0}) {
    final at = traktDate(item.userData['LastPlayedDate']);
    final ticks = item.ticks > 0 ? item.ticks : fallbackRuntimeMs * 10000;
    return WatchPoint(
      percent: ticks > 0
          ? (100 * item.positionTicks / ticks).clamp(0.0, 100.0)
          : 0,
      watched: item.played,
      plays: number(item.userData['PlayCount']).toInt(),
      runtimeMs: ticks ~/ 10000,
      at: at,
      lastWatched: item.played && item.positionTicks == 0 ? at : null,
    );
  }

  WatchPoint measured(Duration position, Duration runtime) => WatchPoint(
    percent: (100 * position.inMicroseconds / runtime.inMicroseconds).clamp(
      0.0,
      100.0,
    ),
    runtimeMs: runtime.inMilliseconds,
    at: at,
    watched: watched,
    plays: plays,
    lastWatched: lastWatched,
  );

  factory WatchPoint.decode(Json data) => WatchPoint(
    percent: number(data['progress']).clamp(0.0, 100.0),
    watched: data['watched'] == true,
    plays: number(data['plays']).toInt(),
    at: traktDate(data['at']),
    lastWatched: traktDate(data['lastWatched']),
    runtimeMs: number(data['runtime']).toInt(),
  );

  Json encode() => {
    'progress': percent,
    'watched': watched,
    'plays': plays,
    'at': ?at?.toUtc().toIso8601String(),
    'lastWatched': ?lastWatched?.toUtc().toIso8601String(),
    'runtime': runtimeMs,
  };

  Duration position(Duration duration) =>
      Duration(microseconds: (duration.inMicroseconds * percent / 100).round());

  bool near(WatchPoint other, int durationMs) =>
      percent == other.percent ||
      durationMs > 0 &&
          ((percent - other.percent).abs() * durationMs / 100) < 15000;

  bool differs(WatchPoint other, int durationMs) =>
      watched != other.watched || !near(other, durationMs);
}

class TraktEntry {
  final TraktMedia media;
  final WatchPoint point;
  final String title;
  const TraktEntry(this.media, this.point, {this.title = ''});

  static TraktEntry? parse(Json row, {required bool history}) {
    final kind = string(row['type']);
    final data = object(row[kind]);
    final media = TraktMedia.parse(kind, data['ids']);
    final at = traktDate(row[history ? 'watched_at' : 'paused_at']);
    final progress = number(row['progress']);
    if (media == null ||
        (!history && (progress <= 0 || progress >= 100)) ||
        (history && at == null)) {
      return null;
    }
    final runtime = number(data['runtime']);
    return TraktEntry(
      media,
      WatchPoint(
        percent: history ? 0 : progress,
        at: at,
        watched: history,
        lastWatched: history ? at : null,
        plays: history ? 1 : 0,
        runtimeMs: runtime > 0 && runtime <= 1440
            ? (runtime * 60000).round()
            : 0,
      ),
      title: string(data['title']),
    );
  }
}

/// Index by every shared external ID. Matching a single ID is insufficient
/// when another known ID explicitly contradicts it.
class TraktIndex {
  final _progress = <String, TraktEntry>{};
  final _history = <String, TraktEntry>{};
  final bool historyAvailable;
  TraktIndex(List<Json> playback, List<Json>? history)
    : historyAvailable = history != null {
    for (final watched in [false, true]) {
      for (final row in watched ? (history ?? const <Json>[]) : playback) {
        final entry = TraktEntry.parse(row, history: watched);
        if (entry != null) put(entry);
      }
    }
  }

  void put(TraktEntry value) {
    for (final key in value.media.keys) {
      final map = value.point.percent > 0 ? _progress : _history;
      final old = map[key]?.point.at;
      if (old == null || value.point.at?.isBefore(old) == false) {
        map[key] = value;
      }
    }
  }

  Iterable<TraktEntry> get paused => _progress.values.toSet().where(
    (entry) => (lookup(entry.media)?.percent ?? 0) > 0,
  );

  bool conflictsWith(TraktMedia media) {
    for (final key in media.keys) {
      for (final entry in [_progress[key], _history[key]]) {
        if (entry != null && !media.matches(entry.media)) return true;
      }
    }
    return false;
  }

  WatchPoint? lookup(TraktMedia media) {
    TraktEntry? find(Map<String, TraktEntry> map) {
      for (final key in media.keys) {
        final entry = map[key];
        if (entry != null && media.matches(entry.media)) return entry;
      }
      return null;
    }

    final progress = find(_progress)?.point;
    final watched = find(_history)?.point;
    if (progress == null) return watched;
    if (watched == null) return progress;
    if (progress.at != null && !watched.at!.isBefore(progress.at!)) {
      return watched;
    }
    return WatchPoint(
      percent: progress.percent,
      at: progress.at,
      runtimeMs: progress.runtimeMs,
      watched: true,
      lastWatched: watched.at,
      plays: watched.plays,
    );
  }
}

enum TraktSource { server, trakt, ask, incompatible, playing }

/// Retain *both* values. Importing a resume point into the UI does not write
/// the server, so the two last acknowledged points can legitimately differ.
class TraktSnapshot {
  final WatchPoint server;
  final WatchPoint? remote;
  final bool useRemote;
  final DateTime syncedAt;
  const TraktSnapshot(this.server, this.remote, this.useRemote, this.syncedAt);

  Json encode() => {
    'server': server.encode(),
    'remote': ?remote?.encode(),
    'useRemote': useRemote,
    'syncedAt': syncedAt.toUtc().toIso8601String(),
  };
  factory TraktSnapshot.decode(Json data) => TraktSnapshot(
    WatchPoint.decode(object(data['server'])),
    data['remote'] == null ? null : WatchPoint.decode(object(data['remote'])),
    data['useRemote'] == true,
    DateTime.parse(data['syncedAt']).toUtc(),
  );
}

bool differentEdition(int localMs, int remoteMs) =>
    localMs > 0 && remoteMs > 0 && (localMs - remoteMs).abs() > remoteMs * .05;

TraktSource mergeTrakt({
  required WatchPoint server,
  required WatchPoint? remote,
  required TraktSnapshot? base,
  required DateTime now,
  bool playing = false,
  DateTime? manualAt,
  DateTime? eventAt,
}) {
  if (playing) return TraktSource.playing;
  final runtime = server.runtimeMs;
  if (runtime <= 0 ||
      differentEdition(runtime, remote?.runtimeMs ?? 0) ||
      differentEdition(runtime, base?.server.runtimeMs ?? 0)) {
    return TraktSource.incompatible;
  }
  // Missing from /sync/playback may mean someone has just pressed play.
  // It never authorizes a deletion on the media server.
  if (remote == null) return TraktSource.server;
  final future = now.add(const Duration(minutes: 2));
  bool credible(DateTime? value) => value != null && !value.isAfter(future);
  final remoteAt = remote.at;
  if (manualAt != null &&
      credible(manualAt) &&
      (!credible(remoteAt) || !remoteAt!.isAfter(manualAt))) {
    return TraktSource.server;
  }
  if (server.near(remote, runtime)) return TraktSource.server;
  if (eventAt != null &&
      credible(eventAt) &&
      credible(remoteAt) &&
      !remoteAt!.isAtSameMomentAs(eventAt)) {
    return remoteAt.isAfter(eventAt) ? TraktSource.trakt : TraktSource.server;
  }
  if (base != null) {
    final localChanged = server.differs(base.server, runtime);
    final remoteChanged =
        base.remote == null || remote.differs(base.remote!, runtime);
    if (!localChanged && !remoteChanged) {
      return base.useRemote ? TraktSource.trakt : TraktSource.server;
    }
    if (!localChanged) return TraktSource.trakt;
    if (!remoteChanged) return TraktSource.server;
  } else if (server.percent == 0 && !server.watched && manualAt == null) {
    return TraktSource.trakt;
  }
  final localAt = manualAt ?? server.at;
  // LastPlayedDate is sometimes only the time playback began. A stale or
  // unchanged date cannot order two conflicting edits.
  if (credible(localAt) &&
      credible(remoteAt) &&
      (base?.server.at == null || localAt!.isAfter(base!.server.at!))) {
    final delta = remoteAt!.difference(localAt!);
    if (delta.abs() > const Duration(minutes: 2)) {
      return delta.isNegative ? TraktSource.server : TraktSource.trakt;
    }
    if ((server.percent - remote.percent).abs() * runtime / 100 <= 300000 &&
        server.watched == remote.watched) {
      return TraktSource.server;
    }
  }
  return TraktSource.ask;
}
