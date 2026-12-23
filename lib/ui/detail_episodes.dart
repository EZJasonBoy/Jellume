import 'package:flutter/foundation.dart';

import '../core/api.dart';
import '../core/continuation.dart';
import '../core/models.dart';
import '../core/pagination.dart';
import '../core/state.dart';

typedef _SeasonLoad = ({Future<void>? firstPage, Future<void>? shelf});

/// Selection and playback for one series. The shelf listens to the pager
/// separately so appending a page doesn't rebuild the detail header.
class DetailEpisodes extends ChangeNotifier {
  DetailEpisodes(this._app, this.server, this._seriesId, this.seasons)
    : _season = seasons.first {
    for (final season in seasons) {
      _seasonsById[season.id] = season;
      final number = season.episodeNumber;
      if (number != null) (_seasonsByNumber[number] ??= []).add(season);
    }
  }

  final AppState _app;
  final Server server;
  final String _seriesId;
  final List<MediaItem> seasons;
  final _seasonsById = <String, MediaItem>{};
  final _seasonsByNumber = <int, List<MediaItem>>{};
  MediaItem _season;
  MediaItem? _target;
  MediaPager? _pager;
  List<MediaItem>? _series;
  RequestScope _scope = RequestScope();
  int? _historyRevision;
  bool _automatic = true;
  bool _browsing = false;
  Future<bool>? _pending;

  bool get _smart => _app.flag('smartContinuation');
  bool get _locate => _automatic && _smart;
  bool get _active => !_scope.cancelled && _app.active == server;
  bool _isCurrent(RequestScope work) => work == _scope && _active;

  MediaItem get season => _season;
  MediaPager? get pager => _pager;
  MediaItem? get target => _target;
  MediaItem? get displayTarget {
    final target = _target;
    return _smart && target != null ? _app.current(server, target) : null;
  }

  MediaItem? get scrollTarget =>
      _active && _smart && !_browsing ? _target : null;

  // The full-season route owns a separate pager for this exact selection.
  PageFetcher get seasonPages {
    final api = _app.api(server);
    final seasonId = _season.id;
    return (offset, scope) => api.episodes(_seriesId, seasonId, offset, scope);
  }

  /// True only if this specific refresh finishes without being superseded.
  Future<bool>? get pending => _pending;

  void pause() {
    _scope.cancel();
    _pager?.pause();
  }

  void resume() {
    if (_app.active != server) return;
    final pager = _pager;
    if (pager == null || _historyRevision != _app.historyRevision(server)) {
      _automatic = true;
      load();
      return;
    }
    _scope = RequestScope();
    final pages = _seasonLoad(pager, pager.resume());
    if (_pending != null) _pending = _resolve(_scope, pages);
  }

  void selectSeason(String id) {
    final season = _seasonsById[id];
    if (!_active || season == null) return;
    _season = season;
    _automatic = false;
    load();
  }

  void markBrowsing() => _browsing = true;

  void prefetch() {
    final pager = _pager;
    if (_active && pager != null && pager.canPrefetch) pager.load();
  }

  void retry() {
    final pager = _pager;
    if (!_active || pager == null) return;
    if (pager.items.isEmpty) {
      load();
    } else {
      pager.load();
    }
  }

  void load() {
    if (_app.active != server) return;
    _scope.cancel();
    _scope = RequestScope();
    _historyRevision = _app.historyRevision(server);
    _browsing = false;
    _target = null;
    if (_locate) {
      _series = null;
      _season =
          seasons.where((s) => (s.episodeNumber ?? 0) > 0).firstOrNull ??
          _season;
    }
    // The first page is usable even while the cross-season lookup is pending.
    _pending = _resolve(_scope, _startSeason(_season));
    notifyListeners();
  }

  Future<bool> _resolve(RequestScope work, _SeasonLoad pages) async {
    // A completed lookup (even an empty one) survives a paused shelf refill.
    if (_locate && _series == null) {
      final index = await _index(work);
      if (!_isCurrent(work)) return false;
      _series = index;
    }
    final preferred = _indexedTarget();
    if (_automatic && !_browsing && preferred != null) {
      final season = _seasonFor(preferred);
      if (season != null && season.id != _season.id) {
        pages = _startSeason(season);
        notifyListeners();
      }
    }
    // An indexed episode is playable even if the strip still needs more pages.
    await (preferred == null ? pages.shelf : pages.firstPage);
    if (!_isCurrent(work)) return false;
    final items = _pager!.items;
    _target = switch (preferred) {
      null => _pageTarget(items),
      final target when _automatic =>
        items.where((item) => item.id == target.id).firstOrNull ?? target,
      _ => preferred,
    };
    _pending = null;
    notifyListeners();
    return true;
  }

  Future<List<MediaItem>> _index(RequestScope work) async {
    try {
      final (all, _) = await (
        seriesEpisodes(_app.api(server), _seriesId, work),
        _app.trakt.preload(server, work),
      ).wait;
      return all.where((e) => e.seriesId == _seriesId).toList();
    } catch (_) {
      // A failed index still leaves the selected season playable.
      return const [];
    }
  }

  _SeasonLoad _startSeason(MediaItem season) {
    _pager?.dispose();
    _season = season;
    final fetch = seasonPages;
    final pager = _pager = MediaPager((offset, scope) async {
      try {
        return await fetch(offset, scope);
      } finally {
        // Suppress both stale rows and stale errors on an account change.
        if (!scope.cancelled && _app.active != server) pause();
      }
    }, batchSize: MediaApi.episodePageSize);
    return _seasonLoad(pager, pager.load());
  }

  // A filtered page can advance the server offset without filling the shelf.
  _SeasonLoad _seasonLoad(MediaPager pager, Future<void> request) => (
    firstPage: pager.offset == 0 ? request : null,
    shelf: pager.items.isEmpty ? _fillShelf(pager, request) : null,
  );

  Future<void> _fillShelf(MediaPager pager, Future<void> request) async {
    final work = _scope;
    await request;
    // No strip exists to prefetch if every item in a page lacked an id.
    while (_isCurrent(work) &&
        !pager.disposed &&
        pager.canPrefetch &&
        pager.items.isEmpty) {
      await pager.load();
    }
  }

  MediaItem? _indexedTarget() {
    final series = _series;
    if (!_smart || series == null) return null;
    if (_automatic) return _choose(series);
    return _choose(series.where((e) => _seasonFor(e)?.id == _season.id));
  }

  MediaItem? _seasonFor(MediaItem episode) {
    final id = string(episode.data['SeasonId']);
    final match = _seasonsById[id] ?? _seasonsById[episode.parentId];
    if (match != null) return match;
    final numbered = _seasonsByNumber[episode.seasonNumber];
    // Automatic navigation keeps the first match. Manual selection requires
    // an unambiguous number and no conflicting season id.
    if (_automatic) return numbered?.first;
    return id.isEmpty ? numbered?.singleOrNull : null;
  }

  // Compare projected progress, but pass the raw server record to playback.
  MediaItem? _choose(Iterable<MediaItem> items) {
    final choice = continuationTarget(
      items.map((e) => _app.current(server, e)),
    );
    if (choice == null) return null;
    return items.where((e) => e.id == choice.id).firstOrNull;
  }

  MediaItem? _pageTarget(List<MediaItem> items) {
    if (_smart) {
      final choice = _choose(items);
      if (choice != null) return choice;
    }
    return items.where((e) => !_app.current(server, e).played).firstOrNull ??
        items.firstOrNull;
  }

  List<MediaItem> queueFor(MediaItem item) {
    final series = _series;
    if (item.isEpisode &&
        _smart &&
        series != null &&
        series.any((e) => e.id == item.id)) {
      return series;
    }
    final pager = _pager;
    return pager != null && pager.complete ? pager.items : const [];
  }

  @override
  void dispose() {
    _scope.cancel();
    _pager?.dispose();
    super.dispose();
  }
}
