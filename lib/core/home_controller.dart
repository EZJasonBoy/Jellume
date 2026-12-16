import 'dart:async';

import 'package:flutter/foundation.dart';

import 'api.dart';
import 'models.dart';
import 'pagination.dart';

class HomeController extends ChangeNotifier {
  static const _heroLimit = 10;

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
  final Map<String, List<MediaItem>> _heroRows = {};
  Map<String, MediaItem> _heroesById = {};
  HomeController(this.api, {this.active = true, this.resume});

  static const favorites = 'favorites';
  List<String> get _keys => [
    'resume',
    'next',
    favorites,
    ...libraries.map((l) => l.id),
  ];

  Iterable<MapEntry<String, MediaPager>> get sections sync* {
    for (final key in _keys) {
      if (rows.containsKey(key)) yield MapEntry(key, rows[key]!);
    }
  }

  List<MediaItem> get heroes {
    if (_heroes != null) return _heroes!;
    final byId = <String, MediaItem>{};
    _heroRows.clear();
    for (final entry in sections) {
      if (entry.key == 'resume' ||
          entry.key == 'next' ||
          entry.key == favorites) {
        continue;
      }
      _heroRows[entry.key] = entry.value.items;
      for (final item in entry.value.items) {
        if (byId.length == _heroLimit) break;
        if (!item.isContainer) byId.putIfAbsent(item.id, () => item);
      }
    }
    _heroesById = byId;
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

  PageFetcher _fetcher(MediaApi api, String key, MediaItem? library) {
    if (key == 'resume') return resume ?? api.resume;
    if (key == 'next') return api.nextUp;
    final favorite = key == favorites;
    return (offset, scope) => api.query({
      if (favorite) 'Filters': 'IsFavorite' else 'ParentId': key,
      'IncludeItemTypes': favorite
          ? 'Movie,Series,Episode'
          : libraryTypes(library!),
      'StartIndex': offset,
      'Limit': 24,
      'SortBy': 'DateCreated,SortName',
      'SortOrder': 'Descending,Ascending',
      'GroupItemsIntoCollections': false,
    }, scope);
  }

  void _rowChanged(String key, MediaPager pager) {
    // MediaPager replaces its items list only when media actually changes.
    // Loading/error notifications do not require scanning every library again.
    if (key != 'resume' &&
        key != 'next' &&
        key != favorites &&
        !identical(_heroRows[key], pager.items)) {
      _heroes = null;
      if (!loading && !disposed) notifyListeners();
    }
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
      libraries = views.items;
      // Discovery may remove or reorder libraries even if retained rows keep
      // the same items until their refresh requests complete.
      _heroes = null;
      final keys = _keys;
      for (final key in rows.keys.where((k) => !keys.contains(k)).toList()) {
        rows.remove(key)!.dispose();
      }
      final requests = <Future<void>>[];
      for (final key in keys) {
        final existing = rows[key];
        if (existing == null) {
          final pager = MediaPager(
            _fetcher(api, key, libraries.where((l) => l.id == key).firstOrNull),
          );
          pager.addListener(() => _rowChanged(key, pager));
          rows[key] = pager;
          requests.add(pager.load());
        } else {
          // Preserve the pager, foreground cards and scroll controller while
          // replacing its first page. Do not append a pagination spinner.
          requests.add(existing.load(refresh: true));
        }
      }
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
    } else if (_refreshPending) {
      // refresh() owns replacement of all rows; resume their activity without
      // launching interrupted pages that it is about to replace.
      for (final row in rows.values) {
        row.cancel();
        unawaited(row.resume());
      }
      unawaited(refresh());
    } else {
      for (final row in rows.values) {
        unawaited(row.resume());
      }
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
