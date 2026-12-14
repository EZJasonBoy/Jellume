import 'dart:async';

import 'package:flutter/foundation.dart';

import 'api.dart';
import 'models.dart';

typedef PageFetcher = Future<MediaPage> Function(
  int offset,
  RequestScope scope,
);

typedef BoundedPageFetcher = Future<MediaPage> Function(
  int offset,
  int limit,
  RequestScope scope,
);

/// Runs multiple server-paginated queries sequentially inside one [MediaPager]
/// stream, exhausting each phase before advancing to the next.
PageFetcher chainedPages(
  List<BoundedPageFetcher> phases, {
  int batchSize = 36,
}) {
  assert(phases.isNotEmpty);
  assert(batchSize > 0);
  var committedEnds = <int>[];
  return (offset, scope) async {
    scope.check();
    final ends = offset == 0 ? <int>[] : List<int>.of(committedEnds);
    var phaseIndex = 0;
    var localOffset = offset;
    while (phaseIndex < ends.length && localOffset >= ends[phaseIndex]) {
      localOffset -= ends[phaseIndex];
      phaseIndex++;
    }
    if (phaseIndex < ends.length) {
      ends.removeRange(phaseIndex, ends.length);
    }

    final items = <MediaItem>[];
    var rawCount = 0;
    var remaining = batchSize;
    int? total;
    var hasMore = false;

    while (phaseIndex < phases.length && remaining > 0) {
      final page = await phases[phaseIndex](localOffset, remaining, scope);
      scope.check();
      items.addAll(page.items);
      final consumed = page.rawCount;
      rawCount += consumed;
      final nextLocalOffset = localOffset + consumed;
      final exhausted =
          consumed == 0 ||
          (page.total != null
              ? nextLocalOffset >= page.total!
              : consumed < remaining);
      if (exhausted) {
        if (phaseIndex < phases.length - 1) {
          ends.add(nextLocalOffset);
          phaseIndex++;
          localOffset = 0;
          remaining -= consumed;
          if (remaining <= 0) {
            hasMore = true;
          }
        } else {
          final prefixTotal = ends.fold<int>(0, (sum, n) => sum + n);
          total = prefixTotal + nextLocalOffset;
          hasMore = false;
          break;
        }
      } else {
        if (phaseIndex == phases.length - 1 && page.total != null) {
          final prefixTotal = ends.fold<int>(0, (sum, n) => sum + n);
          total = prefixTotal + page.total!;
        }
        hasMore = true;
        break;
      }
    }

    committedEnds = ends;
    return MediaPage(items, total, rawCount: rawCount, hasMore: hasMore);
  };
}

/// Similar endpoints support fetching the entire collection. Keep that
/// full result separate from its bounded grid presentation, and refetch on a
/// refresh instead of reusing the twelve preview cards from the detail page.
PageFetcher fullCollectionPages(
  Future<MediaPage> Function(RequestScope) fetch, {
  int batchSize = 36,
}) {
  List<MediaItem>? items;
  return (offset, scope) async {
    scope.check();
    if (offset == 0 || items == null) {
      final page = await fetch(scope);
      scope.check();
      items = List.of(page.items);
    }
    final current = items!;
    return _CollectionPage(
      current.skip(offset).take(batchSize).toList(),
      current,
    );
  };
}

class _CollectionPage extends MediaPage {
  final List<MediaItem> all;
  _CollectionPage(List<MediaItem> page, this.all) : super(page, all.length);
}

/// Keeps the server offset separate from the deduplicated presentation. Pausing
/// retains the interrupted operation, including whether it was a refresh.
class MediaPager extends ChangeNotifier {
  final PageFetcher fetch;
  final int batchSize;
  List<MediaItem> items = [];
  int offset = 0;
  int? total;
  bool loading = false, refreshing = false, disposed = false;
  bool _exhausted = false;
  bool _failedRefresh = false;
  int _unproductivePages = 0;

  bool get complete => _exhausted && error == null;
  bool get canPrefetch => active && !loading && !complete && error == null;

  List<MediaItem>? _collection;
  bool _active = true;
  bool? _pendingRefresh;
  Object? error;
  RequestScope _scope = RequestScope();
  int _generation = 0;
  Future<void>? _job;
  MediaPager(this.fetch, {this.batchSize = 24});

  bool get active => _active;
  bool get interrupted => _pendingRefresh != null;
  Future<void> load({bool refresh = false}) {
    if (disposed) return Future.value();
    // All callers (including empty panes and home shelves) retry the failed
    // operation. A failed refresh must never append to the stale snapshot.
    refresh = refresh || _failedRefresh;
    if (!_active) {
      _pendingRefresh = (_pendingRefresh ?? false) || refresh;
      return Future.value();
    }
    if (loading) {
      if (!refresh || refreshing) return _job ?? Future.value();
      _cancel();
    }
    if (complete && !refresh) return Future.value();
    _pendingRefresh = null;
    loading = true;
    refreshing = refresh;
    error = null;
    _failedRefresh = false;
    final generation = _generation;
    final scope = _scope;
    // Set the job before notifying: listeners may synchronously request the
    // same page, and must join this operation rather than start another one.
    final completer = Completer<void>();
    _job = completer.future;
    notifyListeners();
    () async {
      try {
        final page = await fetch(refresh ? 0 : offset, scope);
        if (disposed || generation != _generation || scope.cancelled) return;
        _applyPage(page, refresh: refresh);
      } catch (e) {
        if (!disposed && generation == _generation && !scope.cancelled) {
          error = e;
          _failedRefresh = refresh;
        }
      } finally {
        if (!disposed && generation == _generation && !scope.cancelled) {
          loading = false;
          refreshing = false;
          _job = null;
          notifyListeners();
        }
        completer.complete();
      }
    }();
    return completer.future;
  }

  void _applyPage(MediaPage page, {required bool refresh}) {
    _collection = page is _CollectionPage ? page.all : null;
    final previous = refresh ? <MediaItem>[] : items;
    final ids = previous.map((item) => item.id).toSet();
    final incoming = page.items.where((item) => ids.add(item.id)).toList();
    items = [...previous, ...incoming];
    offset = (refresh ? 0 : offset) + page.rawCount;
    total = page.total;

    // A whole batch may collapse into one already displayed series. A known
    // total bounds the walk. Without one, stop a server ignoring StartIndex.
    _unproductivePages = incoming.isEmpty
        ? (refresh ? 1 : _unproductivePages + 1)
        : 0;
    final more =
        page.hasMore ??
        (total != null ? offset < total! : page.rawCount >= batchSize);
    _exhausted =
        page.rawCount <= 0 ||
        !more ||
        (_unproductivePages >= 3 && (total == null || offset >= total!));
  }

  void _cancel() {
    _generation++;
    _scope.cancel();
    _scope = RequestScope();
    loading = false;
    refreshing = false;
    _job = null;
  }

  void cancel() {
    if (disposed) return;
    final changed = loading;
    _pendingRefresh = null;
    _cancel();
    if (changed) notifyListeners();
  }

  void pause() {
    if (!_active || disposed) return;
    _active = false;
    if (loading) {
      _pendingRefresh = refreshing;
      _cancel();
      notifyListeners();
    }
  }

  Future<void> resume() {
    if (disposed) return Future.value();
    _active = true;
    final pending = _pendingRefresh;
    if (pending != null) return load(refresh: pending);
    return Future.value();
  }

  /// A server-side filtered item was removed. An in-flight page uses a now
  /// stale offset, so restart that page from the adjusted offset as well.
  void removeWhere(bool Function(MediaItem) predicate) {
    if (disposed) return;
    final next = items.where((i) => !predicate(i)).toList();
    final removed = items.length - next.length;
    final collection = _collection;
    final oldCount = collection?.length;
    collection?.removeWhere(predicate);
    final totalRemoved = oldCount == null
        ? removed
        : oldCount - collection!.length;
    if (totalRemoved == 0 && removed == 0) return;
    final interrupted = loading ? refreshing : _pendingRefresh;
    _cancel();
    items = next;
    offset = (offset - removed).clamp(0, offset);
    if (total != null) total = (total! - totalRemoved).clamp(0, total!);
    if (total != null) _exhausted = offset >= total!;
    _pendingRefresh = interrupted;
    notifyListeners();
    if (_active && interrupted != null) unawaited(resume());
  }

  @override
  void dispose() {
    disposed = true;
    _scope.cancel();
    super.dispose();
  }
}
