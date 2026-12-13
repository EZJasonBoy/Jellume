import 'package:flutter/foundation.dart';

import '../core/api.dart';
import '../core/continuation.dart';
import '../core/models.dart';

/// Keeps the supplied order, or discovers episodes for a single-item entry.
class PlaybackQueue extends ChangeNotifier {
  final MediaApi api;
  final MediaItem initial;
  List<MediaItem> items;
  late String currentId = initial.id;
  RequestScope _scope = RequestScope();
  bool loading = false, _disposed = false;
  Object? error;

  PlaybackQueue(this.api, this.initial, List<MediaItem> supplied)
    : items = List.unmodifiable(supplied);

  bool get hasContext => items.length > 1 || initial.isEpisode;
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
