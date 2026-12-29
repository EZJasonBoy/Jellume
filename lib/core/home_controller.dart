import 'dart:async';

import 'package:flutter/foundation.dart';

import 'api.dart';
import 'models.dart';
import 'pagination.dart';

sealed class HomeSection {
  String get key;
}

enum HomeFeed implements HomeSection {
  resume('resume'),
  next('next'),
  favorites(HomeController.favorites);

  const HomeFeed(this.key);
  @override
  final String key;
}

final class LatestInLibrary implements HomeSection {
  LatestInLibrary(this.library)
    : key = library.id,
      _itemTypes = libraryTypes(library);

  final MediaItem library;
  final String _itemTypes;
  @override
  final String key;
}

class HomeController extends ChangeNotifier {
  static const _heroLimit = 10;
  static const favorites = 'favorites';

  final MediaApi api;
  final PageFetcher? resume;
  List<MediaItem> libraries = [];
  final Map<String, MediaPager> rows = {};
  RequestScope _scope = RequestScope();
  bool active, loading = false, disposed = false;
  bool _refreshPending = false;
  Object? error;
  String? heroId;
  List<MediaItem>? _heroes;
  Map<String, MediaItem> _heroesById = {};
  HomeController(this.api, {this.active = true, this.resume});

  // Continue watching is above the library tiles. The remaining sections
  // share a lazy list whose children must follow their keys across reorders.
  List<HomeSection> _shelves = const [];
  Map<String, int> _shelfIndices = const {};
  List<HomeSection> get shelves => _shelves;
  int? shelfIndex(String key) => _shelfIndices[key];
  Iterable<MapEntry<String, MediaPager>> get sections => rows.entries;

  MediaPager? get resumePager => rows[HomeFeed.resume.key];

  List<MediaItem> get heroes {
    if (_heroes != null) return _heroes!;
    final byId = <String, MediaItem>{};
    final candidates = _shelves.whereType<LatestInLibrary>().expand(
      (section) => rows[section.key]!.items,
    );
    for (final item in candidates) {
      if (item.isContainer) continue;
      byId.putIfAbsent(item.id, () => item);
      if (byId.length == _heroLimit) break;
    }
    _heroesById = byId;
    // Remember the visible fallback even before the first swipe. A later
    // refresh may move that item away from the first position.
    if (!byId.containsKey(heroId)) heroId = byId.keys.firstOrNull;
    // Keep a stable snapshot while a row loads, fails, or the carousel changes
    // selection. Callers must not be able to mutate this cached collection.
    return _heroes = List.unmodifiable(byId.values);
  }

  MediaItem? get hero {
    final items = heroes;
    return _heroesById[heroId] ?? items.firstOrNull;
  }

  void selectHero(MediaItem item) {
    if (heroId == item.id || disposed) return;
    heroId = item.id;
    notifyListeners();
  }

  MediaPager _createPager(HomeSection section) => switch (section) {
    HomeFeed.resume => MediaPager(resume ?? api.resume),
    HomeFeed.next => MediaPager(api.nextUp),
    HomeFeed.favorites => _queryPager(api, const {
      'Filters': 'IsFavorite',
      'IncludeItemTypes': 'Movie,Series,Episode',
    }),
    LatestInLibrary() => _libraryPager(section),
  };

  // BrowsePage can reuse this fetcher beyond the lifetime of the home row.
  static MediaPager _queryPager(MediaApi api, Json filters) => MediaPager(
    (offset, scope) => api.query({
      ...filters,
      'StartIndex': offset,
      'Limit': 24,
      'SortBy': 'DateCreated,SortName',
      'SortOrder': 'Descending,Ascending',
      'GroupItemsIntoCollections': false,
    }, scope),
  );

  MediaPager _libraryPager(LatestInLibrary section) {
    final pager = _queryPager(api, {
      'ParentId': section.key,
      'IncludeItemTypes': section._itemTypes,
    });
    // MediaPager only replaces its items on a content change. Loading and
    // error notifications leave the carousel snapshot intact.
    var items = pager.items;
    pager.addListener(() {
      if (identical(items, pager.items)) return;
      items = pager.items;
      _heroes = null;
      if (!loading && !disposed) notifyListeners();
    });
    return pager;
  }

  void refreshProgress() {
    _reload(resumePager);
    _reload(rows[HomeFeed.next.key]);
  }

  void refreshFavorites(bool Function(MediaItem) isFavorite) {
    final pager = rows[favorites];
    if (pager == null) return;
    final count = pager.items.length;
    pager.removeWhere((item) => !isFavorite(item));
    if (pager.items.length == count ||
        (pager.items.isEmpty && !pager.complete)) {
      _reload(pager);
    }
  }

  void _reload(MediaPager? pager) {
    if (pager == null) return;
    if (pager.refreshing) pager.cancel();
    unawaited(pager.load(refresh: true));
  }

  List<Future<void>> _refreshRows(List<MediaItem> views) {
    final previous = Map.of(rows);
    rows.clear();
    final indices = <String, int>{};
    final shelves = <HomeSection>[];
    final uniqueLibraries = <MediaItem>[];
    for (final section in [
      ...HomeFeed.values,
      ...views.map(LatestInLibrary.new),
    ]) {
      final key = section.key;
      if (rows.containsKey(key)) continue;
      if (section is LatestInLibrary) {
        uniqueLibraries.add(section.library);
        final oldIndex = _shelfIndices[key];
        final old = oldIndex == null ? null : _shelves[oldIndex];
        if (old is LatestInLibrary && old._itemTypes != section._itemTypes) {
          previous.remove(key)?.dispose();
          _heroes = null;
        }
      }
      rows[key] = previous[key] ?? _createPager(section);
      if (section != HomeFeed.resume) {
        indices[key] = shelves.length;
        shelves.add(section);
      }
    }
    // A reordered library can change the carousel before its first page
    // arrives. Otherwise keep the snapshot until a pager replaces its items.
    if (!mapEquals(indices, _shelfIndices)) _heroes = null;
    libraries = uniqueLibraries;
    _shelfIndices = indices;
    _shelves = List.unmodifiable(shelves);
    for (final entry in previous.entries) {
      if (!rows.containsKey(entry.key)) entry.value.dispose();
    }
    // load() notifies synchronously. Install the complete order before any
    // retained pager refreshes its first page with the old cards still shown.
    return [
      for (final row in rows.entries)
        row.value.load(refresh: previous.containsKey(row.key)),
    ];
  }

  Future<void> refresh() async {
    if (disposed || loading) return;
    if (!active) {
      _refreshPending = true;
      return;
    }
    _refreshPending = false;
    _scope.cancel();
    _scope = RequestScope();
    final work = _scope;
    loading = true;
    error = null;
    notifyListeners();
    try {
      final views = await api.views(work);
      work.check();
      if (disposed) return;
      final requests = _refreshRows(views.items);
      notifyListeners();
      await Future.wait(requests);
      work.check();
    } catch (e) {
      if (!work.cancelled && !disposed) error = e;
    } finally {
      if (!work.cancelled && !disposed) {
        loading = false;
        notifyListeners();
      }
    }
  }

  void setActive(bool value) {
    if (disposed || active == value) return;
    active = value;
    if (!value) {
      _refreshPending = loading || _refreshPending;
      _scope.cancel();
      loading = false;
      for (final row in rows.values) {
        row.pause();
      }
    } else {
      final refreshAll = _refreshPending;
      for (final row in rows.values) {
        // A full refresh supersedes any interrupted page.
        if (refreshAll) row.cancel();
        unawaited(row.resume());
      }
      if (refreshAll) unawaited(refresh());
    }
    notifyListeners();
  }

  @override
  void dispose() {
    disposed = true;
    _scope.cancel();
    for (final row in rows.values) {
      row.dispose();
    }
    super.dispose();
  }
}
