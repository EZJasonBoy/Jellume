import 'package:flutter/foundation.dart';

import '../core/api.dart';
import '../core/continuation.dart';
import '../core/models.dart';

/// A unique season number can fill a gap in the queue, never in server data.
final class EpisodeWithSeasonHint extends MediaItem {
  EpisodeWithSeasonHint(MediaItem episode, this.seasonId)
    : super(episode.data, latestWatchedEpisode: episode.latestWatchedEpisode);

  @override
  final String seasonId;
}

/// Keeps the supplied order, or discovers episodes for a single-item entry.
class PlaybackQueue extends ChangeNotifier {
  final MediaApi api;
  final MediaItem initial;
  List<MediaItem> items;
  late String currentId = initial.id;
  final _confirmedSeasons = <String, String>{};
  RequestScope _scope = RequestScope();
  bool loading = false, _disposed = false;
  Object? error;

  PlaybackQueue(this.api, this.initial, List<MediaItem> supplied)
    : items = List.unmodifiable(supplied) {
    _rememberSeason(initial);
  }

  // Retain only the parent ID from a full lookup. Keep the queue's order,
  // progress and media URLs independent of the lifetime of that response.
  void _rememberSeason(MediaItem item) {
    if (!item.isEpisode || item is EpisodeWithSeasonHint) return;
    final season = item.seasonId;
    if (season.isEmpty) return;
    // A partial lookup can give just ParentId for an episode directly
    // under its series. In that case only the index knows the series ID.
    if (item.seriesId.isEmpty &&
        season == item.parentId &&
        items.any((entry) => entry.id == item.id && entry.seriesId == season)) {
      return;
    }
    _confirmedSeasons[item.id] = season;
  }

  String _seasonOf(MediaItem item) =>
      _confirmedSeasons[item.id] ?? item.seasonId;

  bool get hasContext => items.length > 1 || initial.isEpisode;

  /// The picker is scoped to one season. Keep the original queue intact for
  /// previous/next and automatic continuation across seasons.
  List<MediaItem> seasonEpisodes(MediaItem playing) {
    if (!playing.isEpisode) return const [];
    final indexed = items.where((item) => item.id == playing.id).firstOrNull;
    final current = indexed == null || identical(playing, indexed)
        ? playing
        : MediaItem({
            ...indexed.data,
            ...playing.data,
            if (playing.seriesId.isEmpty) 'SeriesId': indexed.seriesId,
          });
    // The merged record may have no season, even when the queue knows it
    // from the series' season list. Prefer any actual ID or parent.
    final resolved = _seasonOf(current);
    final season = resolved.isEmpty ? indexed?.seasonId ?? '' : resolved;
    final number = current.seasonNumber;
    final episodes = <String, MediaItem>{};
    for (final item in items) {
      if (item.id == current.id) {
        episodes[item.id] = current;
        continue;
      }
      if (!item.isAvailableEpisode || item.id.isEmpty) continue;
      if (item.seriesId.isNotEmpty &&
          current.seriesId.isNotEmpty &&
          item.seriesId != current.seriesId) {
        continue;
      }
      final id = _seasonOf(item);
      final matches = season.isNotEmpty && id.isNotEmpty
          ? season == id
          : current.seriesId.isNotEmpty &&
                current.seriesId == item.seriesId &&
                number != null &&
                number == item.seasonNumber;
      if (matches) episodes.putIfAbsent(item.id, () => item);
    }
    episodes[current.id] = current;
    return episodes.values.toList(growable: false);
  }

  MediaItem? adjacent(int direction) {
    final index = items.indexWhere((item) => item.id == currentId);
    final target = index + direction;
    if (loading ||
        error != null ||
        index < 0 ||
        target < 0 ||
        target >= items.length) {
      return null;
    }
    return items[target];
  }

  Future<void> load() async {
    if (_disposed ||
        loading ||
        (items.length > 1 && items.any((item) => item.id == currentId)) ||
        !initial.isEpisode ||
        initial.seriesId.isEmpty) {
      return;
    }
    _scope.cancel();
    final work = _scope = RequestScope();
    loading = true;
    error = null;
    notifyListeners();
    try {
      final incoming = await seriesEpisodes(api, initial.seriesId, work);
      if (_disposed || work.cancelled) return;
      if (!incoming.any((item) => item.id == currentId)) {
        throw const FormatException('剧集列表未包含当前视频');
      }
      items = List.unmodifiable(incoming);
    } catch (e) {
      if (!_disposed && !work.cancelled) error = e;
    } finally {
      if (!_disposed && !work.cancelled) {
        loading = false;
        notifyListeners();
      }
    }
  }

  void select(MediaItem item) {
    _rememberSeason(item);
    currentId = item.id;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _scope.cancel();
    super.dispose();
  }
}
