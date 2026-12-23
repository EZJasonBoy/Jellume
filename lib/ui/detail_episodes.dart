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
    : _season = seasons.first;

  final AppState _app;
  final Server server;
  final String _seriesId;
  final List<MediaItem> seasons;
  MediaItem _season;
  MediaItem? _target;
  MediaPager? _pager;
  List<MediaItem> _series = const [];
  RequestScope _scope = RequestScope();
  int? _historyRevision;
  bool _automatic = true;
  bool _browsing = false;
  Future<bool>? _pending;

  bool get _smart => _app.flag('smartContinuation');
  bool get _locate => _automatic && _smart;
  bool get _active => !_scope.cancelled && _app.active == server;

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
    final changed = _historyRevision != _app.historyRevision(server);
    if (changed) _automatic = true;
    if (changed || (_pending != null && _pager!.items.isEmpty)) {
      load();
      return;
    }
    // Resume the index independently so a slow lookup can't reset the shelf.
    _scope = RequestScope();
    _pager?.resume();
    if (_pending != null) _pending = _resolve(_scope);
  }

  void selectSeason(String id) {
    if (!_active) return;
    _season = seasons.firstWhere((season) => season.id == id);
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
      _series = const [];
      _season =
          seasons.where((s) => (s.episodeNumber ?? 0) > 0).firstOrNull ??
          _season;
    }
    // The first page is usable even while the cross-season lookup is pending.
    _pending = _resolve(_scope, _startSeason(_season));
    notifyListeners();
  }

  Future<bool> _resolve(RequestScope work, [Future<void>? firstPage]) async {
    MediaItem? preferred;
    if (_locate) {
      final index = await _index(work);
      if (work.cancelled || !_active) return false;
      _series = index;
      preferred = _choose(_series);
      if (!_browsing && preferred != null) {
        final season = _seasonFor(preferred);
        if (season != null && season.id != _season.id) {
          firstPage = _startSeason(season);
          notifyListeners();
        }
      }
    }
    await firstPage;
    if (work.cancelled || !_active) return false;
    final items = _pager!.items;
    final target = preferred;
    _target = target == null
        ? _seasonTarget(items)
        : items.where((item) => item.id == target.id).firstOrNull ?? target;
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

  Future<void> _startSeason(MediaItem season) async {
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
    // No strip exists to prefetch if every item in a page lacked an id.
    do {
      await pager.load();
    } while (_active &&
        !pager.disposed &&
        pager.canPrefetch &&
        pager.items.isEmpty);
  }

  bool _belongsTo(MediaItem episode, MediaItem season) =>
      episode.data['SeasonId'] == season.id || episode.parentId == season.id;

  MediaItem? _seasonFor(MediaItem episode) =>
      seasons.where((s) => _belongsTo(episode, s)).firstOrNull ??
      seasons.where((s) => s.episodeNumber == episode.seasonNumber).firstOrNull;

  // Compare projected progress, but pass the raw server record to playback.
  MediaItem? _choose(Iterable<MediaItem> items) {
    final choice = continuationTarget(
      items.map((e) => _app.current(server, e)),
    );
    if (choice == null) return null;
    return items.where((e) => e.id == choice.id).firstOrNull;
  }

  MediaItem? _seasonTarget(List<MediaItem> items) {
    if (_smart) {
      final indexed = _series.where((e) => _belongsTo(e, _season));
      final choice = _choose(indexed) ?? _choose(items);
      if (choice != null) return choice;
    }
    return items.where((e) => !_app.current(server, e).played).firstOrNull ??
        items.firstOrNull;
  }

  List<MediaItem> queueFor(MediaItem item) {
    if (item.isEpisode && _smart && _series.any((e) => e.id == item.id)) {
      return _series;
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
