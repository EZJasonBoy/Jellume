import 'package:flutter/foundation.dart';

import '../core/api.dart';
import '../core/continuation.dart';
import '../core/models.dart';
import '../core/pagination.dart';
import '../core/state.dart';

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
  Future<void>? _shelfReady;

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

  // The full-season route owns its scope and keeps the selection it opened
  // with, even while the detail shelf is paused.
  PageFetcher get seasonPages {
    final seasonId = _season.id;
    return (offset, scope) async {
      final api = _app.api(_checkLogin(scope));
      try {
        return await api.episodes(_seriesId, seasonId, offset, scope);
      } finally {
        _checkLogin(scope);
      }
    };
  }

  Server _checkLogin(RequestScope scope) {
    scope.check();
    final active = _app.active;
    if (active == null || !server.sameLogin(active)) throw const Cancelled();
    return active;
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
    final firstPage = _trackShelf(pager, pager.resume());
    if (_pending != null) _pending = _resolve(_scope, firstPage);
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
    if (!_active || pager == null || pager.loading) return;
    if (pager.offset == 0) {
      load();
      return;
    }
    final firstPage = _trackShelf(pager, pager.load());
    if (_target == null && _pending == null) {
      _pending = _resolve(_scope, firstPage);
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

  Future<bool> _resolve(RequestScope work, Future<void>? firstPage) async {
    // A completed lookup (even an empty one) survives a paused shelf refill.
    if (_locate && _series == null) {
      final index = await _index(work);
      if (!_isCurrent(work)) return false;
      _series = index;
    }
    final preferred = _indexedTarget();
    if (_automatic && !_browsing && preferred != null) {
      final season = _automaticSeason(preferred);
      if (season != null && season.id != _season.id) {
        firstPage = _startSeason(season);
        notifyListeners();
      }
    }
    // An indexed episode is playable even if the strip still needs more pages.
    // A retry may have replaced the failed refill while the index was loading.
    await (preferred == null ? _shelfReady : firstPage);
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

  Future<void>? _startSeason(MediaItem season) {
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
    return _trackShelf(pager, pager.load());
  }

  // A filtered page can advance the server offset without filling the shelf.
  Future<void>? _trackShelf(MediaPager pager, Future<void> request) {
    _shelfReady = pager.items.isEmpty ? _fillShelf(pager, request) : null;
    return pager.offset == 0 ? request : null;
  }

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
    return _choose(_automatic ? series : series.where(_inSelectedSeason));
  }

  // Automatic navigation can still locate a known parent or the first season
  // with that number when the server omits a season from its list.
  MediaItem? _automaticSeason(MediaItem episode) =>
      _seasonsById[episode.seasonId] ??
      _seasonsById[episode.parentId] ??
      _seasonsByNumber[episode.seasonNumber]?.first;

  String? _inferredSeasonId(MediaItem episode) {
    if (episode.seasonId.isNotEmpty ||
        !episode.isEpisode ||
        episode.seriesId != _seriesId) {
      return null;
    }
    return _seasonsByNumber[episode.seasonNumber]?.singleOrNull?.id;
  }

  bool _inSelectedSeason(MediaItem episode) =>
      episode.seasonId == _season.id ||
      _inferredSeasonId(episode) == _season.id;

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

  List<MediaItem> _queueSource(MediaItem item) {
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

  List<MediaItem> queueFor(MediaItem item) {
    final items = _queueSource(item);
    // A number-only queue already groups correctly. In a mixed queue, carry
    // the same unambiguous season as manual selection into the player.
    if (item.seasonId.isEmpty && items.every((e) => e.seasonId.isEmpty)) {
      return items;
    }
    return [
      for (final episode in items)
        if (_inferredSeasonId(episode) case final id?)
          _QueueEpisode(episode, id)
        else
          episode,
    ];
  }

  @override
  void dispose() {
    _scope.cancel();
    _pager?.dispose();
    super.dispose();
  }
}

// Keep inferred IDs out of the server data. A later full episode record may
// supply a real season parent, which takes precedence over this fallback.
class _QueueEpisode extends MediaItem {
  _QueueEpisode(MediaItem episode, this.seasonId)
    : super(episode.data, latestWatchedEpisode: episode.latestWatchedEpisode);

  @override
  final String seasonId;
}
