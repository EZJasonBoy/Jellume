part of 'trakt_coordinator.dart';

extension TraktHomeSync on TraktCoordinator {
  /// Supplement the first page with exact library matches. The media server
  /// owns pagination, so a Trakt-only card must never advance its offset.
  Future<MediaPage> home(
    MediaApi mediaApi,
    int offset,
    RequestScope scope,
    MediaItem Function(MediaItem) local,
  ) async {
    final server = mediaApi.server;
    if (!appliesTo(server) || !resume) return mediaApi.resume(offset, scope);
    final generation = _generation;
    final page = await mediaApi.resume(offset, scope);
    scope.check();
    if (generation != _generation) return page;
    _discardSuperseded(page.items);
    final byId = {for (final item in page.items) item.id: item};
    var fresh = false;
    try {
      final index = await _pull(force: offset == 0)
          .timeout(const Duration(seconds: 3));
      scope.check();
      if (generation != _generation) return page;
      fresh = index.historyAvailable;
      if (offset == 0 && index.paused.isNotEmpty) {
        final existing = byId.values.map(TraktMedia.fromItem).nonNulls.toList();
        final wanted = index.paused
            .where((row) => !existing.any((id) => id.matches(row.media)))
            .take(12)
            .toList();
        if (wanted.isNotEmpty) {
          await _supplement(mediaApi, wanted, byId, scope, generation);
        }
      }
    } catch (_) {
      scope.check();
      // The server's own continuation row remains usable on Trakt failure.
    }
    if (generation != _generation || !appliesTo(server)) return page;
    final result = <MediaItem>[];
    final times = <String, DateTime>{};
    final store = _store!;
    var changed = false;
    for (final item in byId.values) {
      final raw = local(item);
      final plan = _resolve(server, raw, online: fresh);
      final merged = preview(server, raw);
      if (plan != null &&
          fresh &&
          !plan.needsRuntime &&
          plan.source != TraktSource.ask &&
          plan.source != TraktSource.playing &&
          plan.source != TraktSource.incompatible) {
        final key = plan.media.keys.first;
        final base = store.snapshots[key];
        final marked = store.manual[key];
        final viewed = plan.server.at;
        if (marked != null &&
            viewed != null &&
            viewed.isAfter(marked) &&
            !viewed.isAfter(api.now()) &&
            plan.server.percent > 0) {
          store.manual.remove(key);
          changed = true;
        }
        if (!store.pending.containsKey(key) && !store.manual.containsKey(key)) {
          final local = plan.server;
          final time = local.at;
          // Only a change to a previously reconciled server position is an
          // upload. A first visit never bulk imports the server's history.
          if (record &&
              base != null &&
              plan.source == TraktSource.server &&
              time != null &&
              time.isAfter(base.syncedAt) &&
              !time.isAfter(api.now()) &&
              !local.near(base.server, local.runtimeMs) &&
              local.percent >= 1 &&
              local.percent < 100 &&
              (plan.remote == null ||
                  !local.near(plan.remote!, local.runtimeMs))) {
            final event = TraktEvent(
              plan.media,
              'pause',
              local,
              itemId: item.id,
            );
            store.enqueue(event);
            unawaited(_queue(event, retry: true));
          } else {
            store.acknowledge(
              key,
              TraktSnapshot(
                local,
                plan.remote,
                plan.source == TraktSource.trakt,
                api.now().toUtc(),
              ),
            );
          }
          changed = true;
        }
      }
      if (merged.positionTicks <= 0 &&
          (plan?.source == TraktSource.trakt || !page.items.contains(item))) {
        continue;
      }
      if (!page.items.contains(item) && plan?.source != TraktSource.trakt) {
        continue;
      }
      result.add(item);
      times[item.id] =
          traktDate(merged.userData['LastPlayedDate']) ??
          DateTime.fromMillisecondsSinceEpoch(0);
    }
    if (changed) unawaited(_save(store));
    final original = {for (final (i, item) in result.indexed) item.id: i};
    result.sort((a, b) {
      final date = times[b.id]!.compareTo(times[a.id]!);
      return date != 0 ? date : original[a.id]!.compareTo(original[b.id]!);
    });
    return MediaPage(
      result,
      page.total,
      rawCount: page.rawCount,
      hasMore: page.hasMore,
    );
  }

  Future<void> _supplement(
    MediaApi mediaApi,
    List<TraktEntry> wanted,
    Map<String, MediaItem> output,
    RequestScope page,
    int generation,
  ) async {
    final scope = RequestScope.linked([page, _scope]);
    final timer = Timer(const Duration(seconds: 3), scope.cancel);
    bool current() =>
        !page.cancelled &&
        !scope.cancelled &&
        generation == _generation &&
        appliesTo(mediaApi.server);
    final emby = mediaApi.server.protocol == 'emby';
    final searches = <Json>[];
    if (emby) {
      final ids = {
        for (final entry in wanted)
          for (final id in entry.media.ids.entries) '${id.key}.${id.value}',
      };
      searches.add({
        'AnyProviderIdEquals': ids.join(','),
        'IncludeItemTypes': 'Movie,Episode',
      });
    } else {
      // Jellyfin doesn't consistently support AnyProviderIdEquals. A title
      // may narrow a search but can never establish an identity.
      final unique = <(String, String)>{};
      for (final entry in wanted) {
        if (entry.title.trim().isEmpty ||
            !unique.add((entry.media.type, entry.title.trim()))) {
          continue;
        }
        searches.add({
          'SearchTerm': entry.title,
          'IncludeItemTypes': entry.media.type == 'movie' ? 'Movie' : 'Episode',
        });
      }
    }
    final candidates = <String, Map<String, MediaItem>>{};
    Future<void> worker() async {
      while (current() && searches.isNotEmpty) {
        final query = searches.removeAt(0);
        try {
          final result = await mediaApi.query({
            ...query,
            'EnableUserData': true,
            'Limit': emby ? 48 : 16,
            'Fields': 'ProviderIds,SeriesName,PrimaryImageAspectRatio',
            'GroupItemsIntoCollections': false,
          }, scope);
          if (!current()) return;
          for (final item in result.items) {
            final id = TraktMedia.fromItem(item);
            if (id == null) continue;
            for (final entry in wanted) {
              if (!id.matches(entry.media)) continue;
              (candidates[entry.media.keys.first] ??= {})[item.id] = item;
            }
          }
        } catch (_) {
          if (!current()) return;
        }
      }
    }

    try {
      await Future.wait([worker(), worker(), worker()])
          .timeout(const Duration(seconds: 3));
    } on TimeoutException {
      // Keep any unambiguous matches that arrived within the budget.
    } finally {
      timer.cancel();
      scope.cancel();
    }
    page.check();
    for (final group in candidates.values) {
      if (group.length == 1) {
        final match = group.values.single;
        output.putIfAbsent(match.id, () => match);
      }
    }
  }
}
