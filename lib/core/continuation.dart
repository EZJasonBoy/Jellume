import 'api.dart';
import 'models.dart';

Future<List<MediaItem>> seriesEpisodes(
  MediaApi api,
  String seriesId,
  RequestScope scope,
) async {
  final ids = <String>{};
  final items = <MediaItem>[];
  var offset = 0;
  while (true) {
    scope.check();
    final result = await api.queueEpisodes(seriesId, offset, scope);
    scope.check();
    final before = ids.length;
    items.addAll(
      result.items.where((item) => item.id.isNotEmpty && ids.add(item.id)),
    );
    offset += result.rawCount;
    if (result.rawCount == 0 ||
        (result.total != null
            ? offset >= result.total!
            : result.rawCount < 100)) {
      break;
    }
    if (ids.length == before) throw const FormatException('服务器返回的媒体列表无效');
  }
  return items;
}

bool _regular(MediaItem item) =>
    item.isEpisode &&
    (item.seasonNumber ?? 0) > 0 &&
    (item.episodeNumber ?? 0) > 0 &&
    item.data['LocationType'] != 'Virtual' &&
    item.data['IsMissing'] != true &&
    item.data['IsVirtualItem'] != true;

int _compare(MediaItem a, MediaItem b) {
  final bySeason = a.seasonNumber!.compareTo(b.seasonNumber!);
  return bySeason != 0
      ? bySeason
      : a.episodeNumber!.compareTo(b.episodeNumber!);
}

MediaItem? nextEpisode(Iterable<MediaItem> items, MediaItem current) {
  if (!_regular(current) || current.seriesId.isEmpty) return null;
  MediaItem? next;
  for (final item in items) {
    if (_regular(item) &&
        item.seriesId == current.seriesId &&
        item.id != current.id &&
        _compare(item, current) > 0 &&
        (next == null || _compare(item, next) < 0)) {
      next = item;
    }
  }
  return next;
}

MediaItem? continuationTarget(Iterable<MediaItem> items) {
  final episodes = items.where(_regular).toList()..sort(_compare);
  MediaItem? latest;
  DateTime? lastDate;
  for (final item in episodes) {
    if (!item.played && item.positionTicks == 0) continue;
    final date = DateTime.tryParse(string(item.userData['LastPlayedDate']));
    if (date != null && (lastDate == null || date.isAfter(lastDate))) {
      latest = item;
      lastDate = date;
    }
  }
  if (latest == null) {
    return episodes
            .where((item) => !item.played && item.positionTicks > 0)
            .firstOrNull ??
        episodes.where((item) => !item.played).firstOrNull ??
        episodes.firstOrNull;
  }
  if (!latest.played && latest.positionTicks > 0) return latest;
  return episodes
          .skipWhile((item) => item != latest)
          .where((item) => !item.played)
          .firstOrNull ??
      episodes.where((item) => !item.played).firstOrNull ??
      episodes.firstOrNull;
}

Json playbackHistoryPatch({
  required Duration position,
  required Duration duration,
  required bool completed,
  required DateTime watchedAt,
}) => {
  'Played': completed,
  'PlaybackPositionTicks': completed ? 0 : position.inMicroseconds * 10,
  'LastPlayedDate': watchedAt.toUtc().toIso8601String(),
  if (completed)
    'PlayedPercentage': 100.0
  else if (duration > Duration.zero)
    'PlayedPercentage':
        (position.inMicroseconds / duration.inMicroseconds * 100).clamp(0, 100),
};
