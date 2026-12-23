import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/top_shelf.dart';
import 'package:jellume/l10n/strings.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/home.dart';
import 'package:jellume/ui/library_cover_collage.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

class _HomeApp extends FixtureApp {
  _HomeApp(super.preferences, super.fixture);

  void refreshTrakt() {
    trakt.select();
    notifyListeners();
  }
}

class _TopShelf extends Fake implements TopShelfPublisher {
  final published = <List<MediaItem>>[];

  @override
  void publish(MediaApi api, List<MediaItem> heroes, AppStrings strings) {
    published.add(heroes);
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<_HomeApp> createApp() async {
    final app = _HomeApp(await SharedPreferences.getInstance(), FixtureApi());
    addTearDown(app.dispose);
    return app;
  }

  Future<void> show(
    WidgetTester tester,
    _HomeApp app, {
    bool active = true,
    TopShelfPublisher? topShelf,
  }) async {
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: MaterialApp(
          localizationsDelegates: const [AppStrings.delegate],
          home: Scaffold(
            body: HomePage(
              server: app.active,
              active: active,
              topShelf: topShelf,
              search: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('server selection drops a late response from the old home', (
    tester,
  ) async {
    final app = await createApp();
    final api = app.fixture;
    final other = Server.fromJson({
      ...fixtureServer.toJson(),
      'id': 'other',
      'name': 'Other',
    });
    app.servers.add(other);
    await show(tester, app);
    final stale = Completer<MediaPage>();
    api.onViews = (_) => stale.future;
    final pending = tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    final oldRequest = api.calls.last.scope;
    await tester.tap(find.byTooltip('Select server'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Other'));
    await tester.pumpAndSettle();
    expect(app.active, same(other));

    api.onViews = null;
    api.onQuery = (_, _) async => MediaPage([media('new')], 1);
    await show(tester, app);
    expect(oldRequest.cancelled, isTrue);
    stale.complete(MediaPage([], 0));
    await pending;
    await tester.pumpAndSettle();
    final carousel = tester.widget<HeroCarousel>(find.byType(HeroCarousel));
    expect(carousel.server, same(other));
    expect(carousel.items.single.id, 'new');
  });

  testWidgets('hidden Top Shelf preloads the carousel once then pauses', (
    tester,
  ) async {
    final app = await createApp();
    final api = app.fixture;
    final publisher = _TopShelf();
    await show(tester, app, active: false, topShelf: publisher);
    final carousel = tester.widget<HeroCarousel>(find.byType(HeroCarousel));
    expect(carousel.active, isFalse);
    expect(publisher.published, isNotEmpty);
    expect(publisher.published, everyElement(same(carousel.items)));
    expect(carousel.items.map((item) => item.id), ['Alpha', 'Beta']);

    api.calls.clear();
    app.refreshTrakt();
    await tester.pumpAndSettle();
    expect(api.calls, isEmpty);
    await show(tester, app, topShelf: publisher);
    expect(api.calls.map((call) => call.kind), ['resume', 'next']);
    expect(publisher.published.last, same(carousel.items));
  });

  testWidgets('progress stays subscribed across rebuilds and hidden tabs', (
    tester,
  ) async {
    final app = await createApp();
    final api = app.fixture;
    await show(tester, app);
    api.calls.clear();
    app.refreshTrakt();
    await tester.pumpAndSettle();
    expect(api.calls.map((call) => call.kind), ['resume', 'next']);

    await show(tester, app, active: false);
    api.calls.clear();
    app.updateUserData(fixtureServer, media('played'), {'Played': true});
    await tester.pumpAndSettle();
    app.refreshTrakt();
    await tester.pumpAndSettle();
    expect(api.calls, isEmpty);
    await show(tester, app);
    expect(api.calls.map((call) => call.kind), ['resume', 'next']);
  });

  testWidgets('library previews follow settings without reloading shelves', (
    tester,
  ) async {
    final app = await createApp();
    final api = app.fixture;
    MediaItem withImage(MediaItem item) => MediaItem({
      ...item.data,
      'ImageTags': {'Primary': 'art'},
    });
    final view = withImage(library);
    final poster = withImage(media('poster'));
    api.onViews = (_) async => MediaPage([view], 1);
    api.onQuery = (_, _) async => MediaPage([poster], 1);
    await show(tester, app);
    final tile = find.byType(LibraryTile);
    expect(tester.widget<LibraryTile>(tile).cover, isNull);

    api.calls.clear();
    await app.setSetting('showPreviewImage', true);
    await tester.pumpAndSettle();
    expect(tester.widget<LibraryTile>(tile).cover, api.artwork(view));
    await app.setSetting('libraryCoverSource', 'collage');
    await tester.pumpAndSettle();
    final collage = tester.widget<LibraryCoverCollage>(
      find.byType(LibraryCoverCollage),
    );
    expect(collage.posters, [api.artwork(poster)]);
    expect(api.calls, isEmpty);
  });

  testWidgets('reordered shelves retain their state and use new titles', (
    tester,
  ) async {
    final app = await createApp();
    final api = app.fixture;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 2000);
    addTearDown(tester.view.reset);
    final shows = MediaItem({
      'Id': 'shows',
      'Name': 'TV',
      'Type': 'CollectionFolder',
      'CollectionType': 'tvshows',
    });
    api.onViews = (_) async => MediaPage([library, shows], 2);
    api.onQuery = (params, _) async => params['ParentId'] == 'shows'
        ? MediaPage(List.generate(12, (i) => media('Show $i')), 12)
        : MediaPage([media('Movie')], 1);
    await show(tester, app);

    List<MediaSection> sections() => tester
        .widgetList<MediaSection>(
          find.byType(MediaSection, skipOffstage: false),
        )
        .toList();
    expect(sections().map((s) => s.title), [
      'Continue watching',
      'Up next',
      'Favourite',
      'Latest 电影',
      'Latest TV',
    ]);
    expect(sections().map((s) => s.landscape), [
      true,
      true,
      false,
      false,
      false,
    ]);
    expect(sections().where((s) => s.isFavorites).single.title, 'Favourite');
    expect(sections().where((s) => s.isLatest), hasLength(3));
    final row = find.byKey(const ValueKey('shows'));
    final state = tester.state(row);
    final pager = tester.widget<MediaSection>(row).pager;
    final list = find.descendant(of: row, matching: find.byType(ListView));
    final storageKey =
        tester.widget<ListView>(list).key! as PageStorageKey<Object>;
    expect(storageKey.value, isNot(same(pager)));
    final scroll = find.descendant(of: row, matching: find.byType(Scrollable));
    double offset() => tester.state<ScrollableState>(scroll).position.pixels;
    await tester.drag(scroll, const Offset(-380, 0));
    await tester.pumpAndSettle();
    final before = offset();
    expect(before, greaterThan(0));

    final renamed = MediaItem({...shows.data, 'Name': 'Series'});
    api.onViews = (_) async => MediaPage([renamed, library], 2);
    final refresh = tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh;
    await refresh();
    await tester.pumpAndSettle();

    expect(tester.state(row), same(state));
    expect(offset(), closeTo(before, 0.1));
    expect(sections()[3].pager, same(pager));
    expect(sections()[3].title, 'Latest Series');
    expect(sections().last.title, 'Latest 电影');
    // Force the lazy list to dispose the row, then restore it from PageStorage.
    tester.view.physicalSize = const Size(800, 300);
    await tester.pumpAndSettle();
    expect(state.mounted, isFalse);
    tester.view.physicalSize = const Size(800, 2000);
    await tester.pumpAndSettle();
    expect(tester.widget<ListView>(list).key, storageKey);
    expect(offset(), closeTo(before, 0.1));
    expect(
      api.calls
          .lastWhere((call) => call.params['ParentId'] == 'shows')
          .params['IncludeItemTypes'],
      'Series',
    );

    final changed = MediaItem({...renamed.data, 'CollectionType': 'movies'});
    api.onViews = (_) async => MediaPage([changed, library], 2);
    await refresh();
    await tester.pumpAndSettle();
    expect(tester.widget<ListView>(list).key, isNot(storageKey));
    expect(offset(), 0);
  });
}
