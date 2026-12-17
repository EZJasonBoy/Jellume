import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/api.dart';
import '../core/models.dart';
import 'trakt_api.dart';
import 'trakt_progress.dart';
import 'trakt_store.dart';

part 'trakt_home.dart';
part 'trakt_metadata.dart';
part 'trakt_playback.dart';

class TraktPlan {
  final TraktMedia media;
  final String _itemId;
  final WatchPoint server;
  final WatchPoint? remote;
  final TraktSource source;
  final bool online;
  final int _generation;
  // Some Emby libraries expose an absolute position but no duration on
  // either the item or its media sources. Keep that position unscaled.
  final Duration? _unmeasuredPosition;
  const TraktPlan._(
    this.media,
    this._itemId,
    this.server,
    this.remote,
    this.source,
    this.online,
    this._generation,
    this._unmeasuredPosition,
  );

  bool get needsRuntime => _unmeasuredPosition != null;

  Duration get position {
    final duration = Duration(milliseconds: server.runtimeMs);
    if (source == TraktSource.trakt) return remote!.position(duration);
    return _unmeasuredPosition ?? server.position(duration);
  }

  TraktPlan choose(TraktSource choice) => TraktPlan._(
    media,
    _itemId,
    server,
    remote,
    choice,
    online,
    _generation,
    _unmeasuredPosition,
  );

  /// A Trakt runtime is sufficient for a preview, never for scrobbling.
  /// Recompute the local percentage using the measured duration before
  /// acknowledging a snapshot. A different cut keeps the server position.
  TraktPlan? measured(Duration duration) {
    if (source == TraktSource.incompatible ||
        differentEdition(duration.inMilliseconds, server.runtimeMs)) {
      return null;
    }
    final local = _unmeasuredPosition;
    if (local == null) return this;
    if (duration.inMilliseconds <= 0 ||
        local > duration ||
        differentEdition(duration.inMilliseconds, remote?.runtimeMs ?? 0)) {
      return null;
    }
    return TraktPlan._(
      media,
      _itemId,
      server.measured(local, duration),
      remote,
      source,
      online,
      _generation,
      null,
    );
  }
}

/// One connection per device, with separate opt-in, snapshots and retries for
/// each media server user. The coordinator never writes through a MediaApi.
class TraktCoordinator extends ChangeNotifier {
  TraktCoordinator(this._preferences, this.api, this._active, this._mediaApi);
  final SharedPreferences _preferences;
  final TraktApi api;
  final Server? Function() _active;
  final MediaApi Function(Server) _mediaApi;
  TraktAccount? get account => api.account;
  Server? _server;
  TraktStore? _store;
  RequestScope _scope = RequestScope();
  RequestScope? _login;
  int _generation = 0;
  bool _disposed = false, _foreground = false;
  int revision = 0, progressRevision = 0;
  DateTime? lastSync;
  Object? lastError;
  TraktIndex? _index;
  Future<TraktIndex>? _loading;
  Timer? _retry;
  Future<void> _sending = Future.value();
  final _sessions = <String, TraktPlayback>{};
  bool get enabled => _store?.enabled == true;
  bool get recordPreference => _store?.record ?? true;
  bool get resumePreference => _store?.resume ?? true;
  bool get record => enabled && _store!.record;
  bool get resume => enabled && _store!.resume;
  int get pending => _store?.pending.length ?? 0;
  bool appliesTo(Server server) =>
      (resume || record) &&
      !_disposed &&
      identical(_server, server) &&
      identical(_active(), server);
  bool isCurrent(TraktPlan plan) =>
      !_disposed &&
      plan._generation == _generation &&
      identical(_active(), _server);

  Future<void> load() async {
    try {
      await api.restore();
      select();
    } catch (_) {
      lastError = TraktFailure.storage;
    }
  }

  void _invalidate() {
    _scope.cancel();
    _scope = RequestScope();
    _login?.cancel();
    _login = null;
    _generation++;
    _index = null;
    _loading = null;
    _sessions.clear();
    _retry?.cancel();
    _retry = null;
    lastSync = null;
    lastError = null;
    revision++;
    progressRevision++;
  }

  void select() {
    _invalidate();
    final server = _server = _active();
    final user = account;
    _store = user == null || server == null
        ? null
        : TraktStore(_preferences, user, server);
    _schedule();
  }

  Future<void> connect({
    required String clientId,
    required RequestScope scope,
    required ValueChanged<TraktDeviceCode> onCode,
  }) async {
    final server = _active();
    _login?.cancel();
    _login = scope;
    try {
      await api.authorize(
        clientId: clientId.trim(),
        scope: scope,
        onCode: onCode,
      );
      scope.check();
      if (_disposed || _active() != server) throw const Cancelled();
      _login = null;
      select();
      await _store?.configure(enabled: true);
    } finally {
      if (identical(_login, scope)) _login = null;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> configure({bool? enabled, bool? record, bool? resume}) async {
    final store = _store;
    if (store == null || !identical(_active(), _server)) {
      throw const Cancelled();
    }
    await store.configure(enabled: enabled, record: record, resume: resume);
    if (!identical(store, _store) || _disposed) return;
    _invalidate();
    _schedule();
    notifyListeners();
  }

  Future<bool> disconnect() async {
    final old = _store;
    _invalidate();
    _store = null;
    notifyListeners();
    try {
      await old?.flushed;
      final revoked = await api.disconnect();
      await TraktStore.clear(_preferences);
      return revoked;
    } finally {
      if (!_disposed) {
        select();
        notifyListeners();
      }
    }
  }

  void setForeground(bool foreground) {
    _foreground = foreground;
    _retry?.cancel();
    _retry = null;
    if (foreground) _schedule(immediate: true);
  }

  void _schedule({bool immediate = false}) {
    if (_disposed ||
        !_foreground ||
        _retry != null ||
        !record ||
        pending == 0 ||
        api.requiresLogin) {
      return;
    }
    _retry = Timer(immediate ? Duration.zero : const Duration(minutes: 1), () {
      _retry = null;
      unawaited(sync().catchError((Object _) {}));
    });
  }

  void _changed() {
    progressRevision++;
    if (!_disposed) notifyListeners();
  }

  void _failed(Object error) {
    if (_disposed || error is Cancelled) return;
    lastError = error is TraktFailure ? error : TraktFailure.unavailable;
    _changed();
  }

  Future<TraktIndex> _pull({bool force = false}) {
    final previous = _index;
    if (!force &&
        previous != null &&
        lastSync != null &&
        api.now().difference(lastSync!) < const Duration(seconds: 30)) {
      return Future.value(previous);
    }
    final scope = _scope;
    return _loading ??= () async {
      try {
        Object? historyError;
        Future<List<Json>?> historySincePending() async {
          DateTime? oldest;
          for (final event in _store!.pending.values) {
            if (oldest == null || event.observed.isBefore(oldest)) {
              oldest = event.observed;
            }
          }
          try {
            return await api.recentHistory(scope, through: oldest);
          } catch (error) {
            scope.check();
            historyError = error;
            return null;
          }
        }

        final (playback, history) = await (
          api.playback(scope),
          historySincePending(),
        ).wait;
        scope.check();
        if (!identical(_server, _active())) throw const Cancelled();
        final index = TraktIndex(playback, history);
        _index = index;
        if (history == null) {
          // Pauses are still useful for resuming, but the lack of history
          // cannot establish that a queued watch is safe to replay.
          _failed(historyError ?? TraktFailure.unavailable);
        } else {
          lastSync = api.now().toUtc();
          lastError = null;
        }
        _changed();
        return index;
      } catch (error) {
        if (!scope.cancelled) _failed(error);
        rethrow;
      } finally {
        if (scope == _scope) _loading = null;
      }
    }();
  }

  // Replaying an old pause gives it a new paused_at on Trakt. Check the
  // current server too, in case another client has played without Trakt.
  void _discardSuperseded(Iterable<MediaItem> items) {
    final store = _store;
    if (store == null || store.pending.isEmpty) return;
    var changed = false;
    for (final item in items) {
      final media = TraktMedia.fromItem(item);
      if (media == null) continue;
      final key = media.keys.first;
      final event = store.pending[key];
      if (event == null ||
          event.addsHistory ||
          _sessions.containsKey(key) ||
          event.serverItemId != item.id ||
          !event.media.matches(media)) {
        continue;
      }
      final latest = WatchPoint.server(item);
      final at = latest.at;
      if (at == null ||
          at.isAfter(api.now()) ||
          at.difference(event.observed) <= const Duration(minutes: 2) ||
          latest.runtimeMs <= 0 ||
          differentEdition(latest.runtimeMs, event.point.runtimeMs) ||
          !latest.differs(event.point, latest.runtimeMs)) {
        continue;
      }
      store.pending.remove(key);
      changed = true;
    }
    if (changed) unawaited(_save(store));
  }

  Future<void> _checkQueuedPositions(
    TraktStore store,
    RequestScope scope,
  ) async {
    final ids = {
      for (final event in store.pending.values)
        if (!event.addsHistory &&
            !_sessions.containsKey(event.media.keys.first))
          ?event.serverItemId,
    };
    if (ids.isEmpty) return;
    final lookup = RequestScope.linked([scope]);
    try {
      final page = await _mediaApi(_server!)
          .query({
            'Ids': ids.join(','),
            'Fields': 'ProviderIds',
            'EnableUserData': true,
            'EnableImages': false,
            'Limit': ids.length,
          }, lookup)
          .timeout(const Duration(seconds: 3));
      scope.check();
      if (identical(_active(), _server)) _discardSuperseded(page.items);
    } catch (_) {
      scope.check();
      // Trakt may be reachable even if this particular library is offline.
      // The check against Trakt's own history and pauses is still mandatory.
    } finally {
      lookup.cancel();
    }
  }

  /// Manual sync and foreground recovery both pull before considering a retry.
  Future<void> sync() async {
    final store = _store;
    final scope = _scope;
    if ((!record && !resume) || store == null) return;
    final queued = store.pending.values.toList();
    try {
      final index = await _pull(force: true);
      scope.check();
      if (record && index.historyAvailable) {
        await _checkQueuedPositions(store, scope);
        scope.check();
        for (final event in queued) {
          scope.check();
          if (_sessions.containsKey(event.media.keys.first)) continue;
          await _queue(event, retry: true);
        }
      }
      scope.check();
      revision++;
      _changed();
    } finally {
      _schedule();
    }
  }

  void mark(Server server, MediaItem item) {
    if (!appliesTo(server)) return;
    final id = TraktMedia.fromItem(item)?.keys.first;
    if (id == null) return;
    final store = _store!;
    store.manual.remove(id);
    store.manual[id] = api.now().toUtc();
    if (store.manual.length > 512) store.manual.remove(store.manual.keys.first);
    store.pending.remove(id);
    store.snapshots.remove(id);
    unawaited(_save(store));
  }

  Future<void> _save(TraktStore store) async {
    try {
      await store.save();
    } catch (_) {
      if (identical(_store, store)) _failed(TraktFailure.storage);
    }
  }

  TraktPlan? _resolve(Server server, MediaItem item, {bool online = false}) {
    if (!appliesTo(server)) return null;
    final media = TraktMedia.fromItem(item);
    if (media == null) return null;
    if (_index?.conflictsWith(media) == true) return null;
    final store = _store!;
    final key = media.keys.first;
    final base = store.snapshots[key];
    final remote = _index == null ? base?.remote : _index!.lookup(media);
    final missingRuntime = item.ticks <= 0;
    final estimate =
        missingRuntime &&
            resume &&
            remote != null &&
            remote.percent > 0 &&
            remote.runtimeMs > 0 &&
            item.positionTicks <= remote.runtimeMs * 10000
        ? remote.runtimeMs
        : 0;
    var local = WatchPoint.server(item, fallbackRuntimeMs: estimate);
    final markedAt = store.manual[key];
    final manual =
        markedAt != null &&
            local.at != null &&
            local.percent > 0 &&
            local.at!.isAfter(markedAt) &&
            !local.at!.isAfter(api.now().add(const Duration(minutes: 2)))
        ? null
        : markedAt;
    final pending = store.pending[key]?.localPoint;
    final event =
        pending != null &&
        (local.at == null || !pending.at!.isBefore(local.at!)) &&
        !differentEdition(local.runtimeMs, pending.runtimeMs);
    if (event) local = pending;
    var source = mergeTrakt(
      server: local,
      remote: remote,
      base: base,
      now: api.now(),
      playing: _sessions.containsKey(key),
      manualAt: manual,
      eventAt: event ? pending.at : null,
    );
    if (source == TraktSource.incompatible &&
        missingRuntime &&
        local.runtimeMs == 0 &&
        (remote == null || remote.percent == 0 || !resume)) {
      // With no remote pause to apply, first views and rewatches can still
      // be recorded once the player learns the duration.
      source = TraktSource.server;
    }
    if (!resume && (source == TraktSource.trakt || source == TraktSource.ask)) {
      source = TraktSource.server;
    }
    return TraktPlan._(
      media,
      item.id,
      local,
      remote,
      source,
      online,
      _generation,
      !missingRuntime
          ? null
          : event
          ? local.position(Duration(milliseconds: local.runtimeMs))
          : Duration(microseconds: item.positionTicks ~/ 10),
    );
  }

  MediaItem preview(Server server, MediaItem local) {
    if (!resume || !appliesTo(server)) return local;
    final plan = _resolve(server, local);
    if (plan == null ||
        (plan.source != TraktSource.trakt &&
            plan.source != TraktSource.server)) {
      return local;
    }
    final point = plan.source == TraktSource.trakt ? plan.remote! : plan.server;
    final ticks = plan.position.inMicroseconds * 10;
    if ((local.positionTicks - ticks).abs() < 10) return local;
    return local.withUserData({
      'PlaybackPositionTicks': ticks,
      'PlayedPercentage': point.percent,
      'LastPlayedDate': ?point.at?.toUtc().toIso8601String(),
    });
  }

  Future<void> preload(Server server, RequestScope scope) async {
    if (!appliesTo(server) || !resume) return;
    try {
      await _pull().timeout(const Duration(seconds: 3));
    } catch (_) {
      // Unavailable Trakt must not make the media server unavailable.
    }
    scope.check();
  }

  Future<TraktPlan?> prepare(
    Server server,
    MediaItem item,
    RequestScope scope, {
    bool restart = false,
  }) async {
    if (!appliesTo(server) ||
        TraktMedia.fromItem(item) == null ||
        (!resume && !record)) {
      return null;
    }
    final generation = _generation;
    scope.check();
    _discardSuperseded([item]);
    var online = false;
    try {
      await _pull(force: true).timeout(const Duration(seconds: 3));
      online = true;
    } catch (_) {
      // Offline playback can still use the last acknowledged position.
    }
    scope.check();
    if (generation != _generation || !appliesTo(server)) {
      throw const Cancelled();
    }
    final plan = _resolve(server, item, online: online);
    if (plan == null || plan.source == TraktSource.playing) return null;
    if (restart && plan.source != TraktSource.incompatible) {
      return plan.choose(TraktSource.server);
    }
    return plan;
  }

  @override
  void dispose() {
    _disposed = true;
    _invalidate();
    api.dispose();
    super.dispose();
  }
}
