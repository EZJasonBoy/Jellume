import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/continuation.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/player/queue.dart';
import 'package:jellume/ui/detail_episodes.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

MediaItem _episode(int season, int number, [Json extra = const {}]) =>
    MediaItem({
      'Id': 's$season-$number',
      'Type': 'Episode',
      'SeriesId': 'show',
      'ParentIndexNumber': season,
      'IndexNumber': number,
      ...extra,
    });

class _SeriesApi extends FixtureApi {
  final pages = <(String?, int)>[];
  final lookups = <RequestScope>[];
  final catalog = [_episode(1, 1), _episode(2, 1)];
  Completer<MediaPage>? index;
  Completer<MediaPage>? page;
  late RequestScope pageScope;

  @override
  Future<MediaPage> queueEpisodes(String id, int offset, RequestScope scope) {
    lookups.add(scope);
    return index?.future ?? Future.value(MediaPage(catalog, catalog.length));
  }

  @override
  Future<MediaPage> episodes(
    String id,
    String? season,
    int offset,
    RequestScope scope,
  ) {
    pages.add((season, offset));
    pageScope = scope;
    final n = int.parse(season!.substring(1));
    return page?.future ??
        Future.value(MediaPage([_episode(n, offset + 1)], 2));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _SeriesApi api;
  late FixtureApp app;
  late DetailEpisodes episodes;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    api = _SeriesApi();
    app = FixtureApp(await SharedPreferences.getInstance(), api);
    addTearDown(app.dispose);
    episodes = DetailEpisodes(app, fixtureServer, 'show', [
      for (final season in [0, 1, 2])
        MediaItem({'Id': 's$season', 'IndexNumber': season}),
    ]);
    addTearDown(episodes.dispose);
  });

  test(
    'progress selects a season, playback retains raw shelf and index records',
    () async {
      final indexed = api.catalog.last;
      api.catalog.add(_episode(3, 1, {'SeriesId': 'other'}));
      app.updateUserData(fixtureServer, indexed, {
        'PlaybackPositionTicks': 100,
      });
      episodes.load();
      expect(await episodes.pending, isTrue);
      expect(api.pages, [('s1', 0), ('s2', 0)]);
      expect(episodes.target, same(episodes.pager!.items.single));
      expect(episodes.target!.positionTicks, 0);
      expect(episodes.displayTarget!.positionTicks, 100);
      expect(episodes.queueFor(episodes.target!), [api.catalog.first, indexed]);
    },
  );

  test(
    'index failure leaves the first playable season page available on retry',
    () async {
      api.index = Completer<MediaPage>();
      api.page = Completer<MediaPage>();
      episodes.load();
      api.index!.completeError(TimeoutException('index'));
      api.page!.completeError(TimeoutException('page'));
      await episodes.pending;
      expect(episodes.target, isNull);
      expect(episodes.pager!.error, isA<TimeoutException>());
      api.index = Completer<MediaPage>();
      api.page = null;
      episodes.retry();
      api.index!.completeError(TimeoutException('index'));
      await episodes.pending;
      expect(api.pages, [('s1', 0), ('s1', 0)]);
      expect(episodes.pager!.error, isNull);
      expect(episodes.target!.id, 's1-1');
      expect(episodes.queueFor(episodes.target!), isEmpty);
    },
  );

  test('a filtered first page still advances by its raw count', () async {
    app.settings['smartContinuation'] = false;
    final first = api.page = Completer<MediaPage>();
    episodes.load();
    api.page = null;
    first.complete(MediaPage([], 2, rawCount: 1));
    await episodes.pending;
    expect(api.pages, [('s0', 0), ('s0', 1)]);
    expect(episodes.target!.id, 's0-2');
    expect(episodes.displayTarget, isNull);
    expect(episodes.scrollTarget, isNull);
  });

  test('an indexed target is playable while an empty shelf refills', () async {
    final target = _episode(1, 25);
    api.catalog
      ..clear()
      ..add(target);
    final first = api.page = Completer<MediaPage>();
    episodes.load();
    final refresh = episodes.pending;
    await drain();
    expect(episodes.target, isNull);
    final second = api.page = Completer<MediaPage>();
    first.complete(
      MediaPage.parse({
        'Items': List.filled(24, {'Type': 'Episode'}),
        'TotalRecordCount': 25,
      }),
    );
    await drain();
    expect(api.pages, [('s1', 0), ('s1', 24)]);
    expect(episodes.pager!.loading, isTrue);
    expect(episodes.target, same(target));
    expect(episodes.pending, isNull);
    expect(await refresh, isTrue);
    second.complete(MediaPage([_episode(1, 25)], 25));
    await drain();
    expect(episodes.pager!.items.single.id, target.id);
    expect(episodes.queueFor(target), [target]);
  });

  test('a restarted index can publish before a resumed refill', () async {
    final oldIndex = api.index = Completer<MediaPage>();
    final first = api.page = Completer<MediaPage>();
    episodes.load();
    final interrupted = episodes.pending;
    final oldPage = api.page = Completer<MediaPage>();
    first.complete(MediaPage([], 2, rawCount: 1));
    await drain();
    episodes.pause();
    expect(api.lookups.single.cancelled, isTrue);
    api.index = null;
    final refill = api.page = Completer<MediaPage>();
    episodes.resume();
    await drain();
    expect(api.pages, [('s1', 0), ('s1', 1), ('s1', 1)]);
    expect(episodes.pager!.loading, isTrue);
    expect(episodes.target, same(api.catalog.first));
    expect(episodes.pending, isNull);

    oldIndex.complete(MediaPage([api.catalog.last], 1));
    oldPage.completeError(TimeoutException('stale'));
    expect(await interrupted, isFalse);
    refill.complete(MediaPage([api.catalog.first], 2));
    await drain();
    expect(episodes.season.id, 's1');
    expect(episodes.pager!.error, isNull);
    expect(episodes.pager!.items, [api.catalog.first]);
  });

  Future<void> failRefill(int total) async {
    final first = api.page = Completer<MediaPage>();
    episodes.load();
    final second = api.page = Completer<MediaPage>();
    first.complete(MediaPage([], total, rawCount: 24));
    await drain();
    second.completeError(TimeoutException('refill'));
    await drain();
  }

  test(
    'a slow index waits for the retried refill without restarting',
    () async {
      final index = api.index = Completer<MediaPage>();
      await failRefill(49);
      final pending = episodes.pending;
      final retry = api.page = Completer<MediaPage>();
      episodes.retry();
      episodes.retry(); // A second tap before the error action disappears.
      index.complete(MediaPage([], 0));
      await drain();
      expect(api.lookups, hasLength(1));
      expect(episodes.pending, same(pending));

      final last = api.page = Completer<MediaPage>();
      retry.complete(MediaPage([], 49, rawCount: 24));
      await drain();
      expect(api.pages.map((page) => page.$2), [0, 24, 24, 48]);
      expect(episodes.pending, same(pending));
      final target = _episode(1, 49);
      last.complete(MediaPage([target], 49));
      expect(await pending, isTrue);
      expect(episodes.target, same(target));
    },
  );

  for (final (smart, indexed) in [
    (true, true),
    (true, false),
    (false, false),
  ]) {
    final season = smart ? 's1' : 's0';
    MediaItem prepareTarget(int number) {
      app.settings['smartContinuation'] = smart;
      final target = _episode(smart ? 1 : 0, number);
      api.catalog
        ..clear()
        ..addAll([if (indexed) target]);
      return target;
    }

    test(
      'retry keeps the filtered offset (smart=$smart, indexed=$indexed)',
      () async {
        final target = prepareTarget(25);
        await failRefill(25);
        final pager = episodes.pager!;
        expect(pager.items, isEmpty);
        expect(pager.error, isA<TimeoutException>());

        final retry = api.page = Completer<MediaPage>();
        episodes.retry();
        expect(api.pages, [(season, 0), (season, 24), (season, 24)]);
        expect(episodes.pager, same(pager));
        expect(episodes.target, indexed ? same(target) : isNull);
        final refresh = episodes.pending;
        expect(refresh, indexed ? isNull : isNotNull);
        retry.complete(MediaPage([target], 25));
        if (!indexed) expect(await refresh, isTrue);
        await drain();
        expect(pager.error, isNull);
        expect(pager.offset, 25);
        expect(pager.items, [target]);
        expect(episodes.target, same(target));
        expect(api.lookups, hasLength(smart ? 1 : 0));
      },
    );

    test(
      'an empty shelf resumes at its offset (smart=$smart, indexed=$indexed)',
      () async {
        final target = prepareTarget(3);
        final first = api.page = Completer<MediaPage>();
        episodes.load();
        final pager = episodes.pager!;
        final stale = api.page = Completer<MediaPage>();
        first.complete(MediaPage([], 3, rawCount: 1));
        await drain();
        expect(episodes.target, indexed ? same(target) : isNull);
        final interrupted = episodes.pending;
        episodes.pause();
        final resumed = api.page = Completer<MediaPage>();
        episodes.resume();
        stale.complete(MediaPage([_episode(9, 1)], 3));
        await drain();
        expect(api.pages, [(season, 0), (season, 1), (season, 1)]);
        expect(episodes.pager, same(pager));
        expect(pager.items, isEmpty);
        if (!indexed) expect(await interrupted, isFalse);

        final last = api.page = Completer<MediaPage>();
        resumed.complete(MediaPage([], 3, rawCount: 1));
        await drain();
        expect(api.pages.last, (season, 2));
        final refresh = episodes.pending;
        expect(refresh, indexed ? isNull : isNotNull);
        last.complete(MediaPage([target], 3));
        await drain();
        if (!indexed) expect(await refresh, isTrue);
        expect(pager.items, [target]);
        expect(episodes.target, same(target));
        expect(api.lookups, hasLength(smart ? 1 : 0));
      },
    );
  }

  test('returning to a season finds a number-only continuation', () async {
    final resume = _episode(1, 25, {
      'UserData': {'PlaybackPositionTicks': 100},
    });
    final other = _episode(1, 2, {'SeasonId': 's2'});
    api.catalog
      ..clear()
      ..addAll([resume, other]);
    episodes.load();
    await episodes.pending;
    expect(episodes.target, same(resume));
    episodes.selectSeason('s2');
    await episodes.pending;
    expect(episodes.target, same(other));
    app.updateUserData(fixtureServer, other, {'PlaybackPositionTicks': 100});
    episodes.selectSeason('s1');
    await episodes.pending;
    expect(episodes.target, same(resume));
    expect(api.lookups, hasLength(1));
  });

  test('manual selection never guesses over a conflicting season id', () async {
    final other = _episode(1, 25, {'SeasonId': 'unlisted'});
    final byParent = _episode(1, 26, {'ParentId': 's2'});
    api.catalog
      ..clear()
      ..addAll([other, byParent]);
    episodes.load();
    await episodes.pending;
    episodes.selectSeason('s2');
    await episodes.pending;
    expect(episodes.target, same(byParent));
    episodes.selectSeason('s1');
    await episodes.pending;
    expect(episodes.target, same(episodes.pager!.items.single));
    expect(episodes.target!.id, 's1-1');
  });

  test(
    'manual selection and playback distinguish a season parent from the series',
    () async {
      final unlisted = _episode(2, 25, {'ParentId': 'other-season'});
      final byNumber = _episode(2, 26, {'ParentId': 'show'});
      final exact = _episode(2, 27, {'SeasonId': 's2', 'ParentId': 's1'});
      final nextSeason = _episode(3, 1);
      api.catalog
        ..clear()
        ..addAll([unlisted, byNumber, exact, nextSeason]);
      episodes.load();
      await episodes.pending;
      // Automatic navigation still falls back to the first numbered season.
      expect(episodes.season.id, 's2');
      expect(episodes.target, same(unlisted));

      episodes.selectSeason('s2');
      await episodes.pending;
      final target = episodes.target!;
      expect(target, same(byNumber));
      app.updateUserData(fixtureServer, target, {'PlaybackPositionTicks': 100});
      final queue = PlaybackQueue(api, target, episodes.queueFor(target));
      addTearDown(queue.dispose);
      await queue.load();
      final visible = queue.seasonEpisodes(target);
      expect(visible.map((e) => e.id), [byNumber.id, exact.id]);
      expect(app.current(fixtureServer, visible.first).positionTicks, 100);
      expect(byNumber.seasonId, isEmpty);
      final projected = queue.items[1];
      expect(projected.data, same(byNumber.data));
      expect(projected.seasonId, 's2');
      expect(queue.items, [unlisted, projected, exact, nextSeason]);
      expect(queue.adjacent(-1), same(unlisted));
      expect(queue.adjacent(1), same(exact));
      expect(queue.seasonEpisodes(unlisted), [unlisted]);
      queue.select(exact);
      expect(queue.seasonEpisodes(exact), [projected, exact]);
      expect(queue.adjacent(1), same(nextSeason));
      expect(nextEpisode(queue.items, exact), same(nextSeason));
      expect(api.lookups, hasLength(1));
    },
  );

  test(
    'a full episode parent supersedes a season inferred from a complete shelf',
    () async {
      app.settings['smartContinuation'] = false;
      final byNumber = _episode(2, 1);
      final other = _episode(2, 2, {'ParentId': 'other-season'});
      final exact = _episode(2, 3, {'SeasonId': 's2'});
      api.page = Completer<MediaPage>()
        ..complete(MediaPage([byNumber, other, exact], 3));
      episodes.selectSeason('s2');
      await episodes.pending;
      final target = episodes.target!;
      final queue = PlaybackQueue(api, target, episodes.queueFor(target));
      addTearDown(queue.dispose);
      expect(queue.seasonEpisodes(target).map((e) => e.id), [
        target.id,
        exact.id,
      ]);
      final full = _episode(2, 1, {'ParentId': 'other-season'});
      queue.select(exact);
      queue.select(full);
      expect(queue.seasonEpisodes(full).map((e) => e.id), [full.id, other.id]);
      queue.select(other);
      expect(queue.seasonEpisodes(other).map((e) => e.id), [full.id, other.id]);
      queue.select(exact);
      expect(queue.seasonEpisodes(exact), [exact]);
      expect(queue.adjacent(-1), same(other));
      expect(queue.items.map((e) => e.id), [byNumber.id, other.id, exact.id]);
      expect(episodes.pager!.items, [byNumber, other, exact]);
      expect(byNumber.seasonId, isEmpty);
    },
  );

  test(
    'manual selection needs an id for ambiguous or absent numbers',
    () async {
      final model = DetailEpisodes(app, fixtureServer, 'show', [
        MediaItem({'Id': 's1', 'IndexNumber': 1}),
        MediaItem({'Id': 's2', 'IndexNumber': 1}),
        MediaItem({'Id': 's3'}),
      ]);
      addTearDown(model.dispose);
      final numbered = _episode(1, 25);
      final exact = _episode(1, 26, {'SeasonId': 's2'});
      final unnumbered = _episode(1, 27, {'SeasonId': 's3'});
      api.catalog
        ..clear()
        ..addAll([numbered, exact, unnumbered]);
      model.load();
      await model.pending;
      expect(model.target, same(numbered));
      expect(model.season.id, 's1');
      model.selectSeason('s2');
      await model.pending;
      expect(model.target, same(exact));
      expect(model.queueFor(exact), [numbered, exact, unnumbered]);
      model.selectSeason('s3');
      await model.pending;
      expect(model.target, same(unnumbered));
      model.selectSeason('s1');
      await model.pending;
      expect(model.target, same(model.pager!.items.single));
    },
  );

  test(
    'explicit season identifiers take precedence over a conflicting number',
    () async {
      for (final fields in [
        {'SeasonId': 's2', 'ParentId': 's1'},
        {'ParentId': 's2'},
        {'SeasonId': 'unlisted', 'ParentId': 's2'},
      ]) {
        final target = _episode(1, 40, fields);
        api.catalog
          ..clear()
          ..add(target);
        episodes.load();
        await episodes.pending;
        expect(episodes.season.id, 's2');
        expect(episodes.target, same(target));
        expect(episodes.pager!.items.single.id, 's2-1');
      }
    },
  );

  test(
    'manual selection cancels lookup until history changes on resume',
    () async {
      api.index = Completer<MediaPage>();
      episodes.load();
      final lookup = episodes.pending;
      episodes.selectSeason('s2');
      expect(api.lookups.single.cancelled, isTrue);
      await episodes.pending;
      api.index!.complete(MediaPage(api.catalog, 2));
      expect(await lookup, isFalse);
      expect(episodes.target!.id, 's2-1');
      episodes.pause();
      episodes.resume();
      expect(api.pages, [('s1', 0), ('s2', 0)]);
      episodes.pause();
      app.updateUserData(fixtureServer, api.catalog.first, {
        'PlaybackPositionTicks': 100,
      });
      episodes.resume();
      await episodes.pending;
      expect(api.lookups, hasLength(2));
      expect(episodes.target!.id, 's1-1');
    },
  );

  test(
    'pause resumes an append at its offset and ignores the old response',
    () async {
      app.settings['smartContinuation'] = false;
      episodes.load();
      await episodes.pending;
      expect(api.lookups, isEmpty);
      final pager = episodes.pager!;
      expect(episodes.queueFor(episodes.target!), isEmpty);
      final stale = api.page = Completer<MediaPage>();
      episodes.prefetch();
      final old = api.pageScope;
      episodes.pause();
      expect(old.cancelled, isTrue);
      episodes.prefetch();
      expect(api.pages, [('s0', 0), ('s0', 1)]);
      api.page = null;
      episodes.resume();
      stale.complete(MediaPage([_episode(9, 1)], 2));
      await drain();
      expect(episodes.pager, same(pager));
      expect(api.pages, [('s0', 0), ('s0', 1), ('s0', 1)]);
      expect(episodes.queueFor(episodes.target!).map((e) => e.id), [
        's0-1',
        's0-2',
      ]);
    },
  );

  test(
    'a different account cannot publish the pending page or index',
    () async {
      api.index = Completer<MediaPage>();
      api.page = Completer<MediaPage>();
      episodes.load();
      app.servers = [];
      api.index!.complete(MediaPage([api.catalog.last], 1));
      api.page!.complete(MediaPage([api.catalog.first], 1));
      expect(await episodes.pending, isFalse);
      // The stale index can finish before the independent page response.
      await drain();
      expect(episodes.target, isNull);
      expect(episodes.pager!.items, isEmpty);
      expect(episodes.pager!.error, isNull);
      expect(api.pageScope.cancelled, isTrue);
      expect(api.pages, [('s1', 0)]);
    },
  );

  test(
    'full-season pages keep the selection but check the login on each request',
    () async {
      final fetch = episodes.seasonPages;
      episodes.selectSeason('s2');
      await episodes.pending;
      episodes.pause();
      app.servers = [
        Server.fromJson({...fixtureServer.toJson(), 'name': 'renamed'}),
      ];
      final scope = RequestScope();
      expect((await fetch(0, scope)).items.single.id, 's0-1');
      app.servers = [
        Server.fromJson({...fixtureServer.toJson(), 'userId': 'other'}),
      ];
      await expectLater(fetch(24, scope), throwsA(isA<Cancelled>()));
      expect(api.pages, [('s2', 0), ('s0', 0)]);
    },
  );

  test('cancelling the full-season request leaves the shelf active', () async {
    episodes.load();
    await episodes.pending;
    final fetch = episodes.seasonPages;
    final page = api.page = Completer<MediaPage>();
    final scope = RequestScope();
    final result = fetch(24, scope);
    scope.cancel();
    page.complete(MediaPage([_episode(1, 25)], 25));
    await expectLater(result, throwsA(isA<Cancelled>()));
    await expectLater(fetch(48, scope), throwsA(isA<Cancelled>()));
    expect(api.pages, [('s1', 0), ('s1', 24)]);
    expect(episodes.pager!.active, isTrue);
  });

  for (final fail in [false, true]) {
    test(
      'full-season pages discard a stale ${fail ? 'error' : 'response'}',
      () async {
        final fetch = episodes.seasonPages;
        episodes.pause();
        final page = api.page = Completer<MediaPage>();
        final result = fetch(24, RequestScope());
        expect(api.pages, [('s0', 24)]);
        app.servers = [
          Server.fromJson({...fixtureServer.toJson(), 'token': 'new'}),
        ];
        if (fail) {
          page.completeError(TimeoutException('stale'));
        } else {
          page.complete(MediaPage([_episode(0, 25)], 25));
        }
        await expectLater(result, throwsA(isA<Cancelled>()));
      },
    );
  }
}
