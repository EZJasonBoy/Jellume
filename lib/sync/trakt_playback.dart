part of 'trakt_coordinator.dart';

/// This lease spans decoder retries, track changes and bitrate changes.
/// A new episode receives a new lease, even on the same player route.
class TraktPlayback {
  final TraktCoordinator _owner;
  final TraktPlan plan;
  final String _key;
  TraktPlayback._(this._owner, this.plan) : _key = plan.media.keys.first;

  bool? _playing;
  bool _finished = false;
  bool get _current =>
      !_finished && _owner._sessions[_key] == this && _owner.isCurrent(plan);

  void update(Duration position, Duration duration, {required bool playing}) {
    if (!_current || _playing == playing || (_playing == null && !playing)) {
      return;
    }
    _playing = playing;
    _emit(playing ? 'start' : 'pause', position, duration);
  }

  void _emit(String action, Duration position, Duration duration) {
    if (!_owner.record ||
        duration <= Duration.zero ||
        differentEdition(duration.inMilliseconds, plan.server.runtimeMs)) {
      return;
    }
    final percent = (position.inMicroseconds * 100 / duration.inMicroseconds)
        .clamp(0.0, 100.0);
    if (action == 'start' && !plan.online) return;
    if (action == 'pause' && percent < 1) return;
    final event = TraktEvent(
      plan.media,
      action,
      WatchPoint(
        percent: percent,
        at: _owner.api.now().toUtc(),
        runtimeMs: duration.inMilliseconds,
        watched: plan.server.watched,
        plays: plan.server.plays,
        lastWatched: plan.server.lastWatched,
      ),
      itemId: plan._itemId,
    );
    if (action != 'start' && percent >= 1) {
      final store = _owner._store!;
      store.enqueue(event);
      unawaited(_owner._save(store));
    }
    if (plan.online) unawaited(_owner._queue(event));
  }

  void finish(Duration position, Duration duration, {required bool completed}) {
    if (!_current) return;
    if (_playing != null) {
      _emit('stop', completed ? duration : position, duration);
    }
    _finished = true;
    _owner._sessions.remove(_key);
    _owner._schedule();
  }
}

extension TraktPlaybackSync on TraktCoordinator {
  TraktPlayback? begin(TraktPlan? plan, Duration duration) {
    if (plan == null ||
        !isCurrent(plan) ||
        !enabled ||
        plan.source == TraktSource.ask ||
        plan.source == TraktSource.incompatible ||
        differentEdition(duration.inMilliseconds, plan.server.runtimeMs)) {
      return null;
    }
    final key = plan.media.keys.first;
    final store = _store!;
    store.manual.remove(key);
    if (plan.online && !store.pending.containsKey(key)) {
      store.acknowledge(
        key,
        TraktSnapshot(
          plan.server,
          plan.remote,
          plan.source == TraktSource.trakt,
          api.now().toUtc(),
        ),
      );
      unawaited(_save(store));
    }
    return _sessions[key] = TraktPlayback._(this, plan);
  }

  Future<void> _queue(TraktEvent event, {bool retry = false}) {
    final scope = _scope;
    final store = _store!;
    final id = event.media.keys.first;
    bool current() =>
        !scope.cancelled &&
        !_disposed &&
        record &&
        identical(_active(), _server) &&
        store.manual[id] == null &&
        (!retry || (store.pending[id] == event && !_sessions.containsKey(id)));
    return _sending = _sending.then((_) async {
      if (!current()) return;
      try {
        if (retry) {
          if (_index?.historyAvailable != true ||
              _index!.conflictsWith(event.media)) {
            return;
          }
          final remote = _index?.lookup(event.media);
          if (remote != null) {
            if (remote.at == null ||
                differentEdition(event.point.runtimeMs, remote.runtimeMs)) {
              return;
            }
            // Trakt may round a history timestamp down to a whole second.
            final sameWatch =
                remote.lastWatched != null &&
                remote.lastWatched!.difference(event.observed).abs() <
                    const Duration(seconds: 1);
            if (!remote.at!.isBefore(event.observed) ||
                sameWatch ||
                (remote.near(event.point, event.point.runtimeMs) &&
                    !event.addsHistory)) {
              // A later viewing may have moved *backwards*. Acknowledging
              // that choice locally avoids replaying the old write forever.
              store.acknowledge(
                id,
                TraktSnapshot(
                  event.localPoint,
                  remote,
                  true,
                  api.now().toUtc(),
                ),
              );
              store.pending.remove(id);
              await _save(store);
              return;
            }
          }
        }
        final point = event.point;
        final Json response;
        if (retry && event.addsHistory) {
          await api.addWatch(event.media, event.observed, scope);
          response = {'action': 'scrobble'};
        } else {
          response = await api.scrobble(
            event.action,
            event.media.body(point.percent),
            scope,
          );
        }
        if (!current()) return;
        if (event.action == 'start') return;
        final action = response['action'];
        if (action != 'scrobble' && action != 'pause') {
          throw TraktFailure.unavailable;
        }
        final watched = action == 'scrobble';
        final remote = WatchPoint(
          percent: watched ? 0 : number(response['progress'], point.percent),
          at: event.observed,
          runtimeMs: point.runtimeMs,
          watched: watched || point.watched,
          lastWatched: watched ? event.observed : point.lastWatched,
          plays: point.plays + (watched ? 1 : 0),
        );
        _index?.put(TraktEntry(event.media, remote));
        store.acknowledge(
          id,
          TraktSnapshot(event.localPoint, remote, false, api.now().toUtc()),
        );
        if (store.pending[id] == event) store.pending.remove(id);
        lastError = null;
        await _save(store);
        if (!scope.cancelled) _changed();
      } catch (error) {
        if (!current()) return;
        if (error is ApiException &&
            ((error.status == 409 && event.action == 'stop') ||
                (error.status == 422 && event.point.percent < 1))) {
          if (store.pending[id] == event) store.pending.remove(id);
          await _save(store);
        } else {
          _failed(error);
        }
      } finally {
        if (!scope.cancelled) _schedule();
      }
    });
  }

  @visibleForTesting
  Future<void> get drained async {
    await _sending;
    await _store?.flushed;
  }
}
