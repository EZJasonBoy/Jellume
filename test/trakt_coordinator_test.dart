import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/sync/trakt_api.dart';
import 'package:jellume/sync/trakt_coordinator.dart';
import 'package:jellume/sync/trakt_progress.dart';
import 'package:jellume/sync/trakt_store.dart';

import 'support/fixture_api.dart';
import 'support/trakt_fixture.dart';

class _Library extends FixtureApi {
  List<MediaItem> items = [];
  @override
  Future<MediaPage> resume(int start, RequestScope scope) async =>
      MediaPage(items, 50, rawCount: 24, hasMore: true);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late TraktFixture server;
  late _Library library;
  late AppState app;
  DateTime ago(int minutes) => server.now.subtract(Duration(minutes: minutes));
  void elapse(int seconds) =>
      server.now = server.now.add(Duration(seconds: seconds));
  Future<TraktPlan?> plan(MediaItem item, {bool restart = false}) =>
      app.trakt.prepare(fixtureServer, item, RequestScope(), restart: restart);
  Future<MediaPage> home([int offset = 0]) => app.trakt.home(
    library,
    offset,
    RequestScope(),
    (item) => app.localItem(fixtureServer, item),
  );
  Future<TraktPlayback> begin() async =>
      app.trakt.begin((await plan(movie()))!, sampleRuntime)!;
  setUp(() async {
    server = TraktFixture()..seed();
    library = _Library();
    app = await server.app();
  });
  tearDown(() async {
    await app.trakt.drained;
    app.dispose();
    library.close();
  });

  test('disabled and unsupported items never contact Trakt', () async {
    expect(await plan(media('no-id')), isNull);
    await app.trakt.configure(enabled: false);
    expect(await plan(movie()), isNull);
    await home();
    await app.trakt.sync();
    expect(server.requests, isEmpty);
    await app.trakt.configure(enabled: true, record: false, resume: false);
    await home();
    await plan(movie());
    await app.trakt.sync();
    expect(server.requests, isEmpty);
  });

  test('a newer server viewing supersedes the stop patch without losing a favorite edit', () async {
    final original = movie(seconds: 600, at: ago(30));
    app.updateUserData(fixtureServer, original, {
      'PlaybackPositionTicks': 9000000000,
      'LastPlayedDate': ago(15).toIso8601String(),
      'IsFavorite': true,
    });
    expect(app.localItem(fixtureServer, original).positionTicks, 9000000000);
    final latest = movie(seconds: 120, at: ago(2));
    final current = app.localItem(fixtureServer, latest);
    expect(current.positionTicks, 1200000000);
    expect(current.favorite, isTrue);
    server.playback.add(paused(ago(8), 55));
    expect((await plan(current))!.position, const Duration(minutes: 2));
    final skewed = movie(seconds: 60, at: ago(-15));
    expect(app.localItem(fixtureServer, skewed).positionTicks, 9000000000);
  });

  test(
    'an ID contradiction suspends both resume and scrobbling for this item',
    () async {
      final local = MediaItem({
        ...movie().data,
        'ProviderIds': {'Tmdb': '101', 'Imdb': 'tt001'},
      });
      final remote = paused(ago(1), 45);
      remote['movie']['ids'] = {'tmdb': 101, 'imdb': 'tt002'};
      server.playback.add(remote);
      expect(await plan(local), isNull);
      expect(app.current(fixtureServer, local).positionTicks, 0);
      expect(server.scrobbles, isEmpty);
    },
  );

  test('cross-server opt-in and independent settings survive switches and restarts', () async {
    final other = Server.fromJson({
      ...fixtureServer.toJson(),
      'id': 'second',
      'userId': 'second-user',
    });
    app.servers.add(other);
    server.playback.add(paused(ago(1), 65));
    final first = await plan(movie());
    expect(first!.position, const Duration(minutes: 39));
    await app.trakt.configure(record: false);
    await app.select(other);
    expect(app.trakt.enabled, isFalse);
    expect(app.trakt.isCurrent(first), isFalse);
    expect(await app.trakt.prepare(other, movie(), RequestScope()), isNull);
    await app.trakt.configure(enabled: true, resume: false);
    expect(app.trakt.record, isTrue);
    expect(
      (await app.trakt.prepare(other, movie(), RequestScope()))!.position,
      Duration.zero,
    );
    await app.select(fixtureServer);
    expect(app.trakt.resume, isTrue);
    expect(app.trakt.record, isFalse);
    final reopened = await server.app(enabled: false);
    addTearDown(reopened.dispose);
    expect(reopened.trakt.enabled, isTrue);
    expect(reopened.trakt.record, isFalse);
    await app.trakt.disconnect();
    expect(app.trakt.account, isNull);
    expect(
      app.preferences.getKeys().where((k) => k.startsWith(TraktStore.prefix)),
      isEmpty,
    );
    expect(await server.secure.read(key: credentialsKey), isNull);
  });

  test('profile identity includes remote server, Trakt account, application and media user', () async {
    for (final changes in [
      {'userId': 'another-user'},
      {'remoteServerId': 'different-server'},
      {'address': 'https://different.invalid/proxy'},
    ]) {
      final other = Server.fromJson({...fixtureServer.toJson(), ...changes});
      expect(
        TraktStore(app.preferences, app.trakt.account!, other).enabled,
        isFalse,
      );
    }
    for (final field in ['uuid', 'client']) {
      await server.secure.write(
        key: credentialsKey,
        value: jsonEncode({
          ...object(jsonDecode(server.credentials())),
          field: 'other-test-value',
        }),
      );
      final other = await server.app(enabled: false);
      expect(other.trakt.enabled, isFalse);
      other.dispose();
    }
  });

  test(
    'late media lookup and token results cannot update another user',
    () async {
      final started = Completer<void>(), release = Completer<void>();
      server.intercept = (r) async {
        if (r.url.path == '/sync/playback') {
          started.complete();
          await release.future;
          return response([paused(ago(1), 60)]);
        }
        return null;
      };
      final pending = expectLater(plan(movie()), throwsA(isA<Cancelled>()));
      await started.future;
      final other = Server.fromJson({...fixtureServer.toJson(), 'id': 'b'});
      app.servers.add(other);
      await app.select(other);
      release.complete();
      await pending;
      expect(app.trakt.lastSync, isNull);
      expect(app.trakt.lastError, isNull);
      expect(app.current(other, movie()).positionTicks, 0);
    },
  );

  test('home keeps server offsets, only supplements unique exact IDs, never bulk uploads', () async {
    library.items = [movie(seconds: 600, at: ago(6))];
    server.playback.addAll([
      paused(ago(1), 65, tmdb: 201),
      paused(ago(9), 12, tmdb: 202),
      paused(ago(4), 70, tmdb: 203),
      paused(ago(3), 35, tmdb: 204, minutes: 105),
    ]);
    library.onQuery = (params, _) async {
      expect(params['SearchTerm'], 'Sample');
      expect(params['Fields'], contains('ProviderIds'));
      return MediaPage([
        movie(id: 'remote', tmdb: 201),
        movie(id: 'same-title', tmdb: 301),
        movie(id: 'duplicate-1', tmdb: 203),
        movie(id: 'duplicate-2', tmdb: 203),
        movie(id: 'different-cut', tmdb: 204),
      ], 5);
    };
    final page = await home();
    expect(page.items.map((i) => i.id), ['remote', 'movie']);
    expect(page.rawCount, 24);
    expect(page.total, 50);
    expect(page.hasMore, isTrue);
    expect(page.items.first.positionTicks, 0);
    expect(
      app.current(fixtureServer, page.items.first).progress,
      closeTo(.65, .0001),
    );
    expect(server.scrobbles, isEmpty);
    final queries = library.calls.length;
    expect((await home(24)).items, hasLength(1));
    expect(library.calls, hasLength(queries));
    expect(server.scrobbles, isEmpty);
  });

  test('server-only updates upload once after a snapshot, no echo on the next refresh', () async {
    library.items = [movie(seconds: 600, at: ago(2))];
    await home();
    expect(server.scrobbles, isEmpty);
    elapse(180);
    library.items = [movie(seconds: 1200, at: ago(1))];
    await home();
    await app.trakt.drained;
    expect(server.scrobbles.single.url.path, '/scrobble/pause');
    expect(
      jsonDecode(server.scrobbles.single.body)['progress'],
      closeTo(100 / 3, .01),
    );
    await home();
    await app.trakt.drained;
    expect(server.scrobbles, hasLength(1));
    expect(app.trakt.pending, 0);
  });

  test(
    'conflicts wait for a decision and a manual restart bypasses the conflict',
    () async {
      final local = movie(seconds: 600, at: ago(1));
      server.playback.add(paused(ago(1), 70));
      final conflict = (await plan(local))!;
      expect(conflict.source, TraktSource.ask);
      expect(app.trakt.begin(conflict, sampleRuntime), isNull);
      expect(
        conflict.choose(TraktSource.trakt).position,
        const Duration(minutes: 42),
      );
      expect(
        conflict.choose(TraktSource.server).position,
        const Duration(minutes: 10),
      );
      expect((await plan(local, restart: true))!.source, TraktSource.server);
      expect(server.scrobbles, isEmpty);
      app.trakt.mark(fixtureServer, local);
      expect((await plan(movie()))!.position, Duration.zero);
      elapse(600);
      server.playback[0] = paused(ago(1), 20);
      expect((await plan(movie()))!.source, TraktSource.trakt);
    },
  );

  test('only transitions generate scrobbles, and the active position cannot be replaced', () async {
    final playback = await begin();
    playback.update(Duration.zero, sampleRuntime, playing: true);
    await app.trakt.drained;
    playback.update(const Duration(seconds: 60), sampleRuntime, playing: true);
    server.playback.add(paused(server.now, 55));
    await app.trakt.sync();
    expect(app.current(fixtureServer, movie()).positionTicks, 0);
    expect(await plan(movie()), isNull);
    elapse(120);
    playback.update(const Duration(minutes: 2), sampleRuntime, playing: false);
    playback.update(const Duration(minutes: 2), sampleRuntime, playing: false);
    await app.trakt.drained;
    elapse(10);
    playback.update(const Duration(minutes: 2), sampleRuntime, playing: true);
    await app.trakt.drained;
    elapse(3600);
    playback.finish(
      const Duration(minutes: 59),
      sampleRuntime,
      completed: true,
    );
    playback.finish(Duration.zero, sampleRuntime, completed: false);
    await app.trakt.drained;
    expect(server.scrobbles.map((r) => r.url.pathSegments.last), [
      'start',
      'pause',
      'start',
      'stop',
    ]);
    expect(server.history, hasLength(1));
    expect(jsonDecode(server.scrobbles.last.body), {
      'movie': {
        'ids': {'tmdb': 101},
      },
      'progress': 100,
    });
    expect(app.trakt.pending, 0);
    final persisted = app.preferences
        .getKeys()
        .map((k) => app.preferences.get(k))
        .join();
    for (final value in [
      'synthetic-access',
      'synthetic-refresh',
      'Sample',
      'fixture.invalid',
      'private-device-token',
    ]) {
      expect(persisted, isNot(contains(value)));
    }
  });

  test('server and provider duration checks, read-only mode and cancelled plans suppress writes', () async {
    server.playback.add(paused(ago(2), 50, minutes: 90));
    final cut = (await plan(movie()))!;
    expect(cut.source, TraktSource.incompatible);
    expect(app.trakt.begin(cut, sampleRuntime), isNull);
    server.playback.clear();
    final first = (await plan(movie()))!;
    expect(app.trakt.begin(first, const Duration(minutes: 80)), isNull);
    await app.trakt.configure(record: false);
    expect(app.trakt.begin(first, sampleRuntime), isNull);
    final playback = await begin();
    playback.update(Duration.zero, sampleRuntime, playing: true);
    playback.finish(sampleRuntime, sampleRuntime, completed: true);
    await app.trakt.drained;
    expect(server.scrobbles, isEmpty);
    expect(app.trakt.pending, 0);
  });

  test(
    'offline events survive restart, then lose to a newer remote rewind',
    () async {
      server.online = false;
      final playback = await begin();
      playback.update(Duration.zero, sampleRuntime, playing: true);
      playback.finish(
        const Duration(minutes: 36),
        sampleRuntime,
        completed: false,
      );
      await app.trakt.drained;
      expect(app.trakt.pending, 1);
      expect(app.current(fixtureServer, movie()).progress, .6);
      final reopened = await server.app(enabled: false);
      addTearDown(reopened.dispose);
      expect(reopened.trakt.pending, 1);
      elapse(7200);
      server.online = true;
      server.playback.add(paused(ago(60), 20));
      await reopened.trakt.sync();
      expect(reopened.trakt.pending, 0);
      expect(server.scrobbles, isEmpty);
      expect(
        reopened.current(fixtureServer, movie(seconds: 2160)).progress,
        .2,
      );
    },
  );

  test('failed writes stay pending, retry pulls first and skips recent duplicate scrobbles', () async {
    final playback = await begin();
    playback.update(Duration.zero, sampleRuntime, playing: true);
    await app.trakt.drained;
    elapse(3600);
    server.online = false;
    playback.finish(sampleRuntime, sampleRuntime, completed: true);
    await app.trakt.drained;
    expect(app.trakt.pending, 1);
    expect(app.trakt.lastError, TraktFailure.unavailable);
    server.online = true;
    server.history.add(watchedAt(server.now));
    elapse(300);
    await app.trakt.sync();
    expect(app.trakt.pending, 0);
    expect(server.scrobbles, hasLength(2));
    expect(server.requests.last.method, 'GET');
  });

  Future<DateTime> offlineWatch() async {
    server.online = false;
    final playback = await begin();
    playback.update(Duration.zero, sampleRuntime, playing: true);
    playback.finish(sampleRuntime, sampleRuntime, completed: true);
    await app.trakt.drained;
    expect(app.trakt.pending, 1);
    expect(app.current(fixtureServer, movie()).positionTicks, 0);
    final watched = server.now;
    elapse(86400);
    server.online = true;
    return watched;
  }

  test('deferred completions use actual UTC viewing time and only add one history entry', () async {
    final at = await offlineWatch();
    await app.trakt.sync();
    expect(app.trakt.pending, 0);
    await app.trakt.sync();
    expect(server.history, [watchedAt(at)]);
    expect(server.scrobbles, isEmpty);
    final sent = server.requests.singleWhere(
      (r) => r.url.path == '/sync/history',
    );
    expect(jsonDecode(sent.body), {
      'movies': [
        {
          'ids': {'tmdb': 101},
          'watched_at': at.toIso8601String(),
        },
      ],
    });
  });

  test('a remote rewatch after an offline completion remains the resume point after retry', () async {
    final watched = await offlineWatch();
    server.playback.add(paused(ago(5), 15));
    final completed = movie(at: watched, watched: true);
    expect((await plan(completed))!.position, const Duration(minutes: 9));
    await app.trakt.sync();
    expect(app.trakt.pending, 0);
    expect(server.requests.where((r) => r.method == 'POST'), isEmpty);
    expect((await plan(completed))!.position, const Duration(minutes: 9));
    final reopened = await server.app(enabled: false);
    addTearDown(reopened.dispose);
    expect(reopened.current(fixtureServer, completed).progress, .15);
  });

  test('a fresh server rewind supersedes an older queued pause before it can be sent', () async {
    server.online = false;
    final playback = await begin();
    playback.update(Duration.zero, sampleRuntime, playing: true);
    playback.finish(
      const Duration(minutes: 36),
      sampleRuntime,
      completed: false,
    );
    await app.trakt.drained;
    expect(app.trakt.pending, 1);
    elapse(3600);
    server.online = true;
    library.items = [movie(seconds: 360, at: ago(10))];
    await home();
    await app.trakt.sync();
    expect(app.trakt.pending, 0);
    expect(server.scrobbles, isEmpty);
    expect(
      (await plan(library.items.single))!.position,
      const Duration(minutes: 6),
    );
  });

  test('retry after a restart checks the original library item before refreshing Trakt', () async {
    server.online = false;
    final playback = await begin();
    playback.update(Duration.zero, sampleRuntime, playing: true);
    playback.finish(
      const Duration(minutes: 30),
      sampleRuntime,
      completed: false,
    );
    await app.trakt.drained;
    final reopened = await server.app(enabled: false);
    addTearDown(reopened.dispose);
    elapse(7200);
    server.online = true;
    final lookup = reopened.api(fixtureServer) as FixtureApi;
    lookup.onQuery = (params, _) async =>
        MediaPage([movie(seconds: 300, at: ago(5))], 1);
    await reopened.trakt.sync();
    expect(lookup.calls.single.params['Ids'], 'movie');
    expect(lookup.calls.single.params['EnableImages'], false);
    expect(reopened.trakt.pending, 0);
    expect(server.scrobbles, isEmpty);
  });

  test('history failure preserves pending writes but leaves unrelated resume points available', () async {
    await offlineWatch();
    server.playback.add(paused(ago(2), 25, tmdb: 123));
    server.intercept = (r) async =>
        r.url.path.endsWith('history/') ? response({}, 503) : null;
    await app.trakt.sync();
    expect(app.trakt.pending, 1);
    expect(app.trakt.lastError, TraktFailure.unavailable);
    expect(app.current(fixtureServer, movie(tmdb: 123)).progress, .25);
    expect(server.history, isEmpty);
    server.intercept = null;
    await app.trakt.sync();
    expect(app.trakt.pending, 0);
    expect(server.history, hasLength(1));
  });

  test(
    'switching accounts cancels a pending library check before uploading',
    () async {
      server.online = false;
      final playback = await begin();
      playback.update(Duration.zero, sampleRuntime, playing: true);
      playback.finish(
        const Duration(minutes: 15),
        sampleRuntime,
        completed: false,
      );
      await app.trakt.drained;
      server.online = true;
      final started = Completer<RequestScope>(), release = Completer<void>();
      (app.api(fixtureServer) as FixtureApi).onQuery = (_, scope) async {
        started.complete(scope);
        await release.future;
        return MediaPage([movie(seconds: 300, at: server.now)], 1);
      };
      final cancelled = expectLater(
        app.trakt.sync(),
        throwsA(isA<Cancelled>()),
      );
      final request = await started.future;
      final other = Server.fromJson({...fixtureServer.toJson(), 'id': 'other'});
      app.servers.add(other);
      await app.select(other);
      expect(request.cancelled, isTrue);
      release.complete();
      await cancelled;
      expect(app.trakt.pending, 0);
      await app.select(fixtureServer);
      expect(app.trakt.pending, 1);
      expect(server.scrobbles, isEmpty);
    },
  );

  test('an offline episode sends only episode identifiers and the original watch time', () async {
    final episode = MediaItem({
      ...movie(id: 'library-episode-id').data,
      'Type': 'Episode',
      'SeriesId': 'library-series-id',
      'ProviderIds': {'Tvdb': '203'},
    });
    server.online = false;
    final session = app.trakt.begin(await plan(episode), sampleRuntime)!;
    session.update(Duration.zero, sampleRuntime, playing: true);
    session.finish(sampleRuntime, sampleRuntime, completed: true);
    final watched = server.now;
    await app.trakt.drained;
    server.online = true;
    elapse(3600);
    server.intercept = (r) async => r.url.path == '/sync/history'
        ? response({
            'added': {'episodes': 1},
          })
        : null;
    await app.trakt.sync();
    final request = server.requests.singleWhere((r) => r.method == 'POST');
    expect(jsonDecode(request.body), {
      'episodes': [
        {
          'ids': {'tvdb': 203},
          'watched_at': watched.toIso8601String(),
        },
      ],
    });
    expect(app.trakt.pending, 0);
    expect((app.api(fixtureServer) as FixtureApi).calls, isEmpty);
  });

  test(
    'a later watch on page two prevents an old completion being added again',
    () async {
      await offlineWatch();
      server.history.addAll(
        List.generate(
          100,
          (index) => {
            ...watchedAt(ago(index)),
            'movie': {
              'ids': {'tmdb': index + 400},
            },
          },
        ),
      );
      server.history.add(watchedAt(ago(101)));
      await app.trakt.sync();
      expect(app.trakt.pending, 0);
      expect(server.requests.last.url.queryParameters['page'], '2');
      expect(server.history, hasLength(101));
      expect(server.requests.where((r) => r.method == 'POST'), isEmpty);
    },
  );

  test('cancelling a page aborts its supplementary library search without cancelling the profile', () async {
    final page = RequestScope();
    final started = Completer<RequestScope>();
    library.onQuery = (_, scope) async {
      started.complete(scope);
      await scope.delay(const Duration(seconds: 6));
      return MediaPage([], 0);
    };
    server.playback.add(paused(ago(1), 47));
    final result = expectLater(
      app.trakt.home(library, 0, page, (i) => i),
      throwsA(isA<Cancelled>()),
    );
    final child = await started.future;
    page.cancel();
    expect(child.cancelled, isTrue);
    await result;
    expect((await plan(movie()))!.source, TraktSource.trakt);
  });
}
