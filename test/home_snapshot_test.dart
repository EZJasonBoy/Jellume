import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/home_controller.dart';
import 'package:jellume/core/models.dart';

import 'support/fixture_api.dart';

MediaItem collection(String id) => MediaItem({
  'Id': id,
  'Name': id,
  'Type': 'CollectionFolder',
  'CollectionType': 'movies',
});

class _CountedLibrary extends MediaItem {
  _CountedLibrary(int index) : super(collection('library-$index').data);

  int reads = 0;
  @override
  String get id {
    reads++;
    return super.id;
  }
}

void main() {
  test('discovery and reordering scale linearly with library count', () async {
    const count = 80;
    final libraries = List.generate(count, _CountedLibrary.new);
    final api = FixtureApi();
    api.onViews = (_) async => MediaPage(libraries, count);
    final home = HomeController(api);
    addTearDown(home.dispose);

    await home.refresh();
    final first = home.rows['library-0'];
    api.onViews = (_) async => MediaPage(libraries.reversed.toList(), count);
    await home.refresh();
    expect(home.sections.last.key, 'library-0');
    expect(home.sections.last.value, same(first));
    // Count lookups instead of timing the network and test runner.
    final reads = libraries.fold(0, (sum, library) => sum + library.reads);
    expect(reads, lessThanOrEqualTo(count * 2));
  });

  test(
    'only a changed library query replaces its pager and drops old heroes',
    () async {
      final api = FixtureApi();
      var view = library;
      api.onViews = (_) async => MediaPage([view, collection('other')], 2);
      api.onQuery = (params, _) async => params['ParentId'] == view.id
          ? MediaPage([media('movie')], 1)
          : MediaPage([], 0);
      final home = HomeController(api);
      addTearDown(home.dispose);
      await home.refresh();
      final movies = home.rows[view.id]!;
      final other = home.rows['other'];

      view = MediaItem({...view.data, 'Type': 'Folder'});
      await home.refresh();
      expect(home.rows[view.id], same(movies));
      expect(home.heroes.single.id, 'movie');

      view = MediaItem({...view.data, 'CollectionType': 'tvshows'});
      final pending = Completer<MediaPage>();
      api.onQuery = (params, _) async =>
          params['ParentId'] == view.id ? pending.future : MediaPage([], 0);
      final refresh = home.refresh();
      await drain();
      expect(movies.disposed, isTrue);
      expect(home.rows[view.id], isNot(same(movies)));
      expect(home.rows['other'], same(other));
      expect(home.heroes, isEmpty);
      final query = api.calls.lastWhere((c) => c.params['ParentId'] == view.id);
      expect(query.params['IncludeItemTypes'], 'Series');
      expect(query.params['StartIndex'], 0);
      pending.complete(MediaPage([media('series')], 1));
      await refresh;
      expect(home.heroes.single.id, 'series');
    },
  );

  test(
    'a superseded favorites refill cannot change the shelf or heroes',
    () async {
      final api = FixtureApi();
      final stale = Completer<MediaPage>();
      var calls = 0;
      api.onQuery = (params, _) async {
        if (params['Filters'] != 'IsFavorite') {
          return MediaPage([media('hero')], 1);
        }
        return switch (++calls) {
          1 => MediaPage([media('removed', favorite: true)], 2),
          2 => stale.future,
          _ => MediaPage([media('new', favorite: true)], 1),
        };
      };
      final home = HomeController(api);
      addTearDown(home.dispose);
      await home.refresh();
      final snapshot = home.heroes;
      final favorites = home.rows[HomeController.favorites]!;

      home.refreshFavorites((_) => false);
      expect(favorites.items, isEmpty);
      expect(favorites.refreshing, isTrue);
      final interrupted = api.calls.last;
      home.refreshFavorites((_) => true);
      expect(interrupted.scope.cancelled, isTrue);
      expect(api.calls.last.params['StartIndex'], 0);
      await drain();
      stale.complete(MediaPage([media('stale', favorite: true)], 1));
      await drain();
      expect(favorites.items.single.id, 'new');
      expect(home.heroes, same(snapshot));
    },
  );

  test(
    'hero snapshot is immutable, ordered and shared across selections',
    () async {
      final api = FixtureApi();
      api.onViews = (_) async =>
          MediaPage([collection('first'), collection('second')], 2);
      final first = media('duplicate');
      api.onQuery = (params, _) async => params['ParentId'] == 'first'
          ? MediaPage([collection('folder'), first, media('a')], 3)
          : MediaPage([media('duplicate'), media('b')], 2);
      final home = HomeController(api);
      addTearDown(home.dispose);

      await home.refresh();
      final snapshot = home.heroes;
      expect(snapshot.map((item) => item.id), ['duplicate', 'a', 'b']);
      expect(snapshot.first, same(first));
      expect(home.heroes, same(snapshot));
      expect(() => snapshot.clear(), throwsUnsupportedError);
      expect(home.rows['first']!.items, hasLength(3));

      home.selectHero(snapshot.last);
      expect(home.hero, same(snapshot.last));
      expect(home.heroes, same(snapshot));
      expect(home.hero, same(snapshot.last));
    },
  );

  test(
    'carousel shows the first ten unique media items across libraries',
    () async {
      final api = FixtureApi();
      api.onViews = (_) async =>
          MediaPage([collection('first'), collection('second')], 2);
      final first = [
        collection('folder'),
        for (var i = 0; i < 6; i++) media('$i'),
      ];
      final second = [media('5'), for (var i = 6; i < 15; i++) media('$i')];
      api.onQuery = (params, _) async => params['ParentId'] == 'first'
          ? MediaPage(first, first.length)
          : MediaPage(second, second.length);
      final home = HomeController(api);
      addTearDown(home.dispose);

      await home.refresh();
      expect(
        home.heroes.map((item) => item.id),
        List.generate(10, (i) => '$i'),
      );
      expect(home.rows['second']!.items, second);

      home.selectHero(home.heroes.last);
      home.rows['second']!.removeWhere((item) => item.id == '9');
      expect(home.heroes.last.id, '10');
      expect(home.hero, same(home.heroes.first));
    },
  );

  test(
    'unchanged discovery keeps the carousel while a library refresh fails',
    () async {
      final api = FixtureApi();
      final home = HomeController(api);
      addTearDown(home.dispose);
      await home.refresh();
      final snapshot = home.heroes;
      final pending = Completer<MediaPage>();
      api.onQuery = (params, _) async =>
          params.containsKey('ParentId') ? pending.future : MediaPage([], 0);
      final job = home.refresh();
      await drain();
      expect(home.rows[library.id]!.refreshing, isTrue);
      expect(home.heroes, same(snapshot));
      pending.completeError(StateError('temporary fixture failure'));
      await job;
      expect(home.rows[library.id]!.error, isA<StateError>());
      expect(home.heroes, same(snapshot));
    },
  );

  test(
    'pagination invalidates only after success and retains failed retry data',
    () async {
      final api = FixtureApi();
      api.onQuery = (_, _) async => MediaPage([media('a')], 3);
      final home = HomeController(api);
      addTearDown(home.dispose);
      await home.refresh();
      final pager = home.rows[library.id]!;
      final first = home.heroes;
      home.selectHero(first.single);

      final pending = Completer<MediaPage>();
      api.onQuery = (params, _) {
        expect(params['StartIndex'], 1);
        return pending.future;
      };
      final failed = pager.load();
      expect(home.heroes, same(first));
      pending.completeError(StateError('temporary fixture failure'));
      await failed;
      expect(pager.error, isA<StateError>());
      expect(home.heroes, same(first));
      expect(home.hero, same(first.single));

      api.onQuery = (params, _) async {
        expect(params['StartIndex'], 1);
        return MediaPage([media('b'), media('c')], 3);
      };
      await pager.load();
      final next = home.heroes;
      expect(next, isNot(same(first)));
      expect(next.map((item) => item.id), ['a', 'b', 'c']);
      expect(first.map((item) => item.id), ['a']);
      expect(home.hero, same(first.single));
      expect(pager.error, isNull);

      home.selectHero(next[1]);
      pager.removeWhere((item) => item.id == 'b');
      expect(home.heroes.map((item) => item.id), ['a', 'c']);
      expect(home.hero!.id, 'a');
      expect(next.map((item) => item.id), ['a', 'b', 'c']);
    },
  );

  test(
    'library refresh reorders and removes heroes with selection fallback',
    () async {
      final api = FixtureApi();
      var libraries = [collection('first'), collection('second')];
      api.onViews = (_) async => MediaPage(libraries, libraries.length);
      var revision = 0;
      api.onQuery = (params, _) async => MediaPage([
        MediaItem({
          'Id': '${params['ParentId']}-movie',
          'Name': 'Revision $revision',
          'Type': 'Movie',
        }),
      ], 1);
      final home = HomeController(api);
      addTearDown(home.dispose);
      await home.refresh();
      final original = home.heroes;
      home.selectHero(original.last);
      final secondPager = home.rows['second'];

      List<String>? atRefreshStart;
      home.rows['resume']!.addListener(() {
        atRefreshStart ??= home.heroes.map((item) => item.id).toList();
      });
      libraries = libraries.reversed.toList();
      revision++;
      await home.refresh();
      expect(atRefreshStart, ['second-movie', 'first-movie']);
      expect(home.heroes.map((item) => item.id), [
        'second-movie',
        'first-movie',
      ]);
      expect(home.hero!.id, 'second-movie');
      expect(home.hero!.name, 'Revision 1');
      expect(home.hero, isNot(same(original.last)));
      expect(home.rows['second'], same(secondPager));
      expect(original.map((item) => item.id), ['first-movie', 'second-movie']);

      libraries = [collection('first')];
      await home.refresh();
      expect(secondPager!.disposed, isTrue);
      expect(home.heroes.map((item) => item.id), ['first-movie']);
      expect(home.hero!.id, 'first-movie');

      libraries = [collection('third'), collection('first')];
      await home.refresh();
      expect(home.heroes.map((item) => item.id), [
        'third-movie',
        'first-movie',
      ]);
      // The surviving film became the visible selection when the old one
      // disappeared. Prepending a library must keep that film selected.
      expect(home.hero, same(home.heroes.last));
      expect(home.heroId, 'first-movie');

      libraries = [];
      await home.refresh();
      expect(home.heroes, isEmpty);
      expect(home.hero, isNull);
      expect(home.heroId, isNull);
    },
  );

  test(
    'late cancelled page cannot replace the snapshot before resumed data',
    () async {
      final api = FixtureApi();
      api.onQuery = (_, _) async => MediaPage([media('a')], 2);
      final home = HomeController(api);
      addTearDown(home.dispose);
      await home.refresh();
      final snapshot = home.heroes;
      final pager = home.rows[library.id]!;
      final stale = Completer<MediaPage>();
      api.onQuery = (_, _) => stale.future;
      final pending = pager.load();
      home.setActive(false);
      stale.complete(MediaPage([media('stale')], 2));
      await pending;
      expect(home.heroes, same(snapshot));
      expect(home.heroes.single.id, 'a');

      api.onQuery = (_, _) async => MediaPage([media('b')], 2);
      home.setActive(true);
      await drain();
      expect(home.heroes.map((item) => item.id), ['a', 'b']);
      expect(snapshot.single.id, 'a');
    },
  );
}
