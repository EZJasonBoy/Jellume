import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/home_controller.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/pagination.dart';
import 'package:jellume/main.dart';
import 'package:jellume/ui/browse.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/detail.dart';
import 'package:jellume/ui/page_visibility.dart';
import 'support/fixture_api.dart';

void main() {
  testWidgets('opening a music album lists its audio tracks', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final music = MediaItem({
      'Id': 'music',
      'Type': 'CollectionFolder',
      'CollectionType': 'music',
    });
    final album = MediaItem({
      'Id': 'album',
      'Name': 'Album',
      'Type': 'MusicAlbum',
      'ParentId': music.id,
    });
    final track = MediaItem({
      'Id': 'track',
      'Name': 'Track',
      'Type': 'Audio',
      'ParentId': album.id,
    });
    final api = FixtureApi()
      ..onQuery = (params, _) async {
        final types = string(params['IncludeItemTypes']).split(',');
        final items = [
          for (final item in [album, track])
            if (item.parentId == params['ParentId'] &&
                types.contains(item.type))
              item,
        ];
        return MediaPage(items, items.length);
      };
    final app = FixtureApp(await SharedPreferences.getInstance(), api);
    addTearDown(app.dispose);
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: MaterialApp(
          home: BrowsePage(
            server: fixtureServer,
            title: 'Music',
            container: music,
            libraryRoot: true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(api.calls.single.params['IncludeItemTypes'], 'MusicAlbum');
    await tester.tap(find.widgetWithText(MediaCard, 'Album'));
    await tester.pumpAndSettle();
    expect(api.calls.last.params['ParentId'], album.id);
    expect(api.calls.last.params['IncludeItemTypes'], 'Audio');
    expect(find.widgetWithText(MediaCard, 'Track'), findsOneWidget);
    expect(find.text('没有符合条件的媒体'), findsNothing);
  });
  test(
    'Emby album tracks use music genres even with a collection type',
    () async {
      final album = MediaItem({
        'Id': 'album',
        'Type': 'MusicAlbum',
        'CollectionType': 'music',
      });
      final api = MediaApi(
        Server.fromJson({...fixtureServer.toJson(), 'protocol': 'emby'}),
      );
      addTearDown(api.close);
      final filters = await http.runWithClient(
        () => api.filters(album.id, libraryTypes(album), RequestScope()),
        () => MockClient((request) async {
          final uri = request.url;
          final musicGenres =
              uri.path == '/proxy/MusicGenres' &&
              uri.queryParameters['ParentId'] == album.id &&
              uri.queryParameters['IncludeItemTypes'] == 'Audio';
          return http.Response(musicGenres ? '[{"Name":"Jazz"}]' : '[]', 200);
        }),
      );
      expect(filters['Genres'], ['Jazz']);
    },
  );
  test(
    'full detail collections page beyond preview and refetch on refresh',
    () async {
      var calls = 0;
      final pager = MediaPager(
        fullCollectionPages((scope) async {
          calls++;
          return MediaPage(
            List.generate(calls == 1 ? 81 : 75, (i) => media('item-$i')),
            81,
          );
        }),
        batchSize: 36,
      );
      await pager.load();
      expect(pager.items.length, 36);
      await pager.load();
      await pager.load();
      expect(pager.items.length, 81);
      expect(calls, 1);
      expect(pager.complete, true);
      await pager.load(refresh: true);
      expect(pager.items.length, 36);
      expect(pager.total, 75);
      expect(calls, 2);
      pager.dispose();
    },
  );
  testWidgets(
    'a favorite card can reopen its actions after switching the browse mode',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final api = FixtureApi(),
          app = FixtureApp(await SharedPreferences.getInstance(), FixtureApi());
      final state = FixtureApp(app.preferences, api);
      var favorite = false;
      api.onQuery = (params, _) async => MediaPage(
        params['Filters'] == 'IsFavorite' && !favorite
            ? []
            : [media('Alpha', favorite: favorite)],
        1,
      );
      await tester.pumpWidget(
        AppScope(
          state: state,
          child: MaterialApp(
            home: BrowsePage(
              server: fixtureServer,
              title: '电影',
              container: library,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.longPress(find.byType(MediaCard).first);
      await tester.pumpAndSettle();
      favorite = true;
      await tester.tap(find.text('收藏').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('视图'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(CheckedPopupMenuItem<String>, '收藏'));
      await tester.pumpAndSettle();
      await tester.longPress(find.byType(MediaCard).first);
      await tester.pumpAndSettle();
      expect(find.text('取消收藏'), findsOneWidget);
      favorite = false;
      await tester.tap(find.text('取消收藏'));
      await tester.pumpAndSettle();
      expect(find.byType(MediaCard), findsNothing);
    },
  );
  test(
    'media patches are isolated when an existing connection changes account or token',
    () async {
      SharedPreferences.setMockInitialValues({});
      final app = FixtureApp(
        await SharedPreferences.getInstance(),
        FixtureApi(),
      );
      final item = media('same-id');
      app.updateUserData(fixtureServer, item, {'IsFavorite': true});
      expect(app.current(fixtureServer, item).favorite, true);
      final replacement = Server.fromJson({
        ...fixtureServer.toJson(),
        'userId': 'another-user',
        'token': 'new-token',
      });
      app.servers = [replacement];
      expect(app.current(replacement, item).favorite, false);
      app.updateUserData(fixtureServer, item, {'Played': true});
      expect(app.current(replacement, item).played, false);
      app.updateUserData(replacement, item, {'Played': true});
      expect(app.current(replacement, item).played, true);
      final renewed = Server.fromJson({
        ...replacement.toJson(),
        'token': 'renewed-token',
      });
      app.servers = [renewed];
      expect(app.current(renewed, item).played, false);
      app.dispose();
    },
  );
  testWidgets(
    'retained navigation is capped at twenty pages and still returns to the shell',
    (tester) async {
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          navigatorObservers: [BrowseRouteObserver()],
          home: const Text('root'),
        ),
      );
      for (var i = 0; i < 25; i++) {
        unawaited(
          navigator.currentState!.push(
            MaterialPageRoute<void>(builder: (_) => Text('page-$i')),
          ),
        );
        await tester.pumpAndSettle();
      }
      expect(find.byType(Text, skipOffstage: false), findsNWidgets(20));
      for (var i = 0; i < 19; i++) {
        navigator.currentState!.pop();
        await tester.pumpAndSettle();
      }
      expect(find.text('root'), findsOneWidget);
      expect(navigator.currentState!.canPop(), false);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('server backdrop is cached only while an Android sheet moves', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    final ready = Glass.shadersReady;
    Glass.shadersReady = true;
    addTearDown(() => Glass.shadersReady = ready);
    SharedPreferences.setMockInitialValues({});
    final app = FixtureApp(await SharedPreferences.getInstance(), FixtureApi())
      ..settings['defaultModule'] = 1;
    app.servers = [
      fixtureServer,
      for (var i = 0; i < 10; i++)
        Server.fromJson({...fixtureServer.toJson(), 'id': 'fixture-$i'}),
    ];
    addTearDown(app.dispose);
    await tester.pumpWidget(JellumeApp(app: app));
    await tester.pumpAndSettle();
    final shell = tester.element(find.byType(MobileShell));
    final backdrop = NavigationActivity.of(shell)!.sheetBackdrop;
    expect(
      find.descendant(
        of: find.byType(MobileShell),
        matching: find.byWidgetPredicate(
          (w) => w is SnapshotWidget && identical(w.controller, backdrop),
        ),
      ),
      findsOneWidget,
    );
    final list = find.descendant(
      of: find.byType(ReorderableListView),
      matching: find.byType(Scrollable),
    );
    final scroll = tester.state<ScrollableState>(list).position;
    scroll.jumpTo(75);
    await tester.pumpAndSettle();
    expect(backdrop.allowSnapshotting, isFalse);

    Future<void> expectMovingThenSettled() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 45));
      expect(backdrop.allowSnapshotting, isTrue);
      await tester.pumpAndSettle();
      expect(backdrop.allowSnapshotting, isFalse);
    }

    await tester.tap(find.byTooltip('服务器操作').hitTestable().first);
    await expectMovingThenSettled();
    // Editing replaces an exiting actions sheet with the form immediately.
    await tester.tap(find.text('编辑服务器'));
    await expectMovingThenSettled();
    final field = find.byType(TextFormField).first;
    await tester.enterText(field, 'Edited fixture');
    final form = tester.state<FormFieldState<String>>(field);
    // Start in the sheet's side gutter, outside the form's scroll view.
    final grip =
        tester.getTopLeft(find.byType(BottomSheet)) + const Offset(4, 35);
    final drag = await tester.startGesture(grip);
    await drag.moveBy(const Offset(0, 25));
    await tester.pump(const Duration(milliseconds: 80));
    await drag.moveBy(const Offset(0, 25));
    await tester.pump(const Duration(milliseconds: 80));
    expect(backdrop.allowSnapshotting, isTrue);
    await drag.up();
    await tester.pumpAndSettle();
    expect(backdrop.allowSnapshotting, isFalse);
    expect(tester.state(field), same(form));
    expect(form.value, 'Edited fixture');

    await tester.tap(find.byTooltip('关闭'));
    await expectMovingThenSettled();
    expect(find.byType(BottomSheet), findsNothing);
    expect(tester.state<ScrollableState>(list).position, same(scroll));
    expect(scroll.pixels, 75);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  test(
    'refresh retains items, deduplicates presses, resumes the original operation and rejects late responses',
    () async {
      final refresh = Completer<MediaPage>(), resumed = Completer<MediaPage>();
      var calls = 0;
      final scopes = <RequestScope>[];
      final pager = MediaPager((offset, scope) {
        scopes.add(scope);
        calls++;
        return calls == 1
            ? Future.value(MediaPage([media('old')], 1))
            : calls == 2
            ? refresh.future
            : resumed.future;
      });
      await pager.load();
      final pending = pager.load(refresh: true),
          duplicate = pager.load(refresh: true);
      expect(identical(pending, duplicate), true);
      expect(pager.items.single.id, 'old');
      expect(pager.refreshing, true);
      pager.pause();
      expect(scopes.last.cancelled, true);
      final restarted = pager.resume();
      expect(calls, 3);
      refresh.complete(MediaPage([media('stale')], 1));
      await pending;
      expect(pager.items.single.id, 'old');
      resumed.complete(MediaPage([media('fresh')], 1));
      await restarted;
      expect(pager.items.single.id, 'fresh');
      expect(pager.refreshing, false);
      pager.dispose();
    },
  );
  test(
    'removing a favorite restarts a pending page at the corrected server offset',
    () async {
      final oldPage = Completer<MediaPage>();
      final offsets = <int>[];
      final pager = MediaPager((offset, scope) {
        offsets.add(offset);
        if (offsets.length == 1) {
          return Future.value(MediaPage([media('a'), media('b')], 4));
        }
        if (offsets.length == 2) return oldPage.future;
        return Future.value(MediaPage([media('c'), media('d')], 3));
      });
      await pager.load();
      final old = pager.load();
      pager.removeWhere((i) => i.id == 'a');
      await drain();
      oldPage.complete(MediaPage([media('stale')], 4));
      await old;
      expect(offsets, [0, 2, 1]);
      expect(pager.items.map((i) => i.id), ['b', 'c', 'd']);
      expect(pager.total, 3);
      expect(pager.offset, 3);
      expect(pager.complete, true);
      pager.dispose();
    },
  );
  test(
    'home refresh retains row identity, does not blank old media, and updates the selected backdrop',
    () async {
      final api = FixtureApi(), home = HomeController(FixtureApi());
      home.dispose();
      final controller = HomeController(api);
      await controller.refresh();
      final old = controller.rows['movies'];
      controller.selectHero(old!.items.last);
      expect(controller.hero!.id, 'Beta');
      final replacement = Completer<MediaPage>();
      api.onQuery = (p, s) => replacement.future;
      final job = controller.refresh();
      await drain();
      expect(identical(controller.rows['movies'], old), true);
      expect(old.items.first.id, 'Alpha');
      expect(old.refreshing, true);
      replacement.complete(MediaPage([media('Beta'), media('Gamma')], 2));
      await job;
      expect(controller.hero!.id, 'Beta');
      expect(controller.loading, false);
      controller.dispose();
    },
  );
  test(
    'a hidden home cancels discovery and resends it only on reactivation',
    () async {
      final api = FixtureApi();
      final first = Completer<MediaPage>();
      var viewCalls = 0;
      api.onViews = (scope) {
        viewCalls++;
        return viewCalls == 1
            ? first.future
            : Future.value(MediaPage([library], 1));
      };
      final home = HomeController(api);
      final pending = home.refresh();
      home.setActive(false);
      expect(api.calls.single.scope.cancelled, true);
      first.complete(
        MediaPage([
          MediaItem({'Id': 'stale', 'Type': 'CollectionFolder'}),
        ], 1),
      );
      await pending;
      expect(home.libraries, isEmpty);
      home.setActive(true);
      await drain();
      expect(viewCalls, 2);
      expect(home.libraries.single.id, 'movies');
      expect(home.rows['movies']!.items.length, 2);
      home.dispose();
    },
  );
  test(
    'wire count preserves pagination offsets when malformed rows are filtered',
    () {
      final page = MediaPage.parse({
        'Items': [
          {'Name': 'missing-id'},
          {'Id': 'valid'},
        ],
        'TotalRecordCount': 3,
      });
      expect(page.rawCount, 2);
      expect(page.items.single.id, 'valid');
    },
  );
  testWidgets(
    'classification, sort transaction, combined filters and favorite removal use the real browse widgets',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final api = FixtureApi(),
          app = FixtureApp(await SharedPreferences.getInstance(), FixtureApi());
      final state = FixtureApp(app.preferences, api);
      final navigator = GlobalKey<NavigatorState>(),
          observer = BrowseRouteObserver();
      await tester.pumpWidget(
        AppScope(
          state: state,
          child: MaterialApp(
            navigatorKey: navigator,
            navigatorObservers: [observer],
            builder: (context, child) =>
                NavigationActivity(observer: observer, child: child!),
            home: BrowsePage(
              server: fixtureServer,
              title: '电影',
              container: library,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Alpha'), findsOneWidget);
      await tester.tap(find.byTooltip('视图'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(CheckedPopupMenuItem<String>, '类型与风格'));
      await tester.pumpAndSettle();
      expect(find.text('科幻'), findsOneWidget);
      await tester.tap(find.text('科幻'));
      await tester.pumpAndSettle();
      expect(
        api.calls.where((c) => c.kind == 'query').last.params['Genres'],
        '科幻',
      );
      await tester.tap(find.byTooltip('视图'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(CheckedPopupMenuItem<String>, '收藏'));
      await tester.pumpAndSettle();
      expect(
        api.calls.where((c) => c.kind == 'query').last.params['Filters'],
        'IsFavorite',
      );
      final old = media('Alpha', favorite: true);
      state.updateUserData(fixtureServer, old, {'IsFavorite': false});
      await tester.pumpAndSettle();
      expect(find.text('Alpha'), findsNothing);
      expect(find.text('Beta'), findsOneWidget);
      await tester.tap(find.text('↑ 名称'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('添加日期'));
      await tester.tap(find.byTooltip('关闭').last);
      await tester.pumpAndSettle();
      expect(
        find.text('↑ 名称'),
        findsOneWidget,
      ); // Closing does not apply a partial choice.
      await tester.tap(find.text('↑ 名称'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('添加日期'));
      await tester.ensureVisible(find.text('降序'));
      await tester.tap(find.text('降序'));
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
      final query = api.calls.where((c) => c.kind == 'query').last.params;
      expect(query['SortBy'], 'DateCreated');
      expect(query['SortOrder'], 'Descending');
      expect(query['Genres'], '科幻');
      final filterChip = find.widgetWithText(ActionChip, '筛选').hitTestable();
      expect(filterChip, findsOneWidget);
      await tester.tap(filterChip);
      await tester.pumpAndSettle();
      expect(find.text('筛选媒体'), findsOneWidget);
      await tester.tap(find.text('2025'));
      await tester.tap(find.text('应用筛选'));
      await tester.pumpAndSettle();
      expect(
        api.calls.where((c) => c.kind == 'query').last.params['Years'],
        '2025',
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets(
    'search cancelled by a tab switch resumes the submitted query instead of showing an empty result',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final api = FixtureApi(),
          app = FixtureApp(await SharedPreferences.getInstance(), FixtureApi());
      final state = FixtureApp(app.preferences, api);
      final slow = Completer<MediaPage>();
      var searches = 0;
      api.onQuery = (p, scope) {
        if (p.containsKey('SearchTerm')) {
          searches++;
          if (searches == 1) return slow.future;
        }
        return Future.value(MediaPage([media('found')], 1));
      };
      state.settings['defaultModule'] = 2;
      await tester.pumpWidget(JellumeApp(app: state));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'needle');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();
      await tester.tap(find.text('设置').last);
      await tester.pumpAndSettle();
      expect(
        api.calls.where((c) => c.kind == 'query').first.scope.cancelled,
        true,
      );
      slow.complete(MediaPage([media('stale')], 1));
      await tester.pump();
      await tester.tap(find.text('搜索').last);
      await tester.pumpAndSettle();
      expect(searches, 3);
      expect(
        api.calls
            .where((c) => c.kind == 'query')
            .map((c) => c.params['IncludeItemTypes'])
            .toList(),
        ['Movie,Series,BoxSet', 'Movie,Series,BoxSet', 'Episode,MusicAlbum'],
      );
      expect(find.text('found'), findsOneWidget);
      expect(find.text('stale'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets(
    '320px and enlarged system text keep media metadata inside its grid cells',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final app = FixtureApp(
        await SharedPreferences.getInstance(),
        FixtureApi(),
      );
      tester.view.physicalSize = const Size(320, 760);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: MaterialApp(
            home: BrowsePage(
              server: fixtureServer,
              title: '很长的媒体库名称',
              container: library,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Alpha'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets(
    'selecting a person queries top-level media without individual TV episodes',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final api = FixtureApi();
      final seriesItem = MediaItem({
        'Id': 'series-1',
        'Name': '群星之间',
        'Type': 'Series',
      });
      final episodeItem = MediaItem({
        'Id': 'episode-1',
        'Name': '第 1 次启航',
        'Type': 'Episode',
        'SeriesName': '群星之间',
        'IndexNumber': 1,
      });
      api.onQuery = (params, _) async {
        final types = string(params['IncludeItemTypes']).split(',');
        final items = [
          seriesItem,
          episodeItem,
        ].where((item) => types.contains(item.type)).toList();
        return MediaPage(items, items.length);
      };
      final app = FixtureApp(await SharedPreferences.getInstance(), api);
      addTearDown(app.dispose);
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: MaterialApp(
            home: Scaffold(
              body: PersonCard(
                person: const {
                  'Id': 'person-1',
                  'Name': '测试演员',
                  'Type': 'Actor',
                },
                server: fixtureServer,
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byType(PersonCard));
      await tester.pumpAndSettle();
      final query = api.calls.where((c) => c.kind == 'query').single.params;
      expect(query['PersonIds'], 'person-1');
      final types = string(query['IncludeItemTypes']).split(',');
      expect(types, containsAll(['Movie', 'Series']));
      expect(types, isNot(contains('Episode')));
      expect(find.text('群星之间'), findsOneWidget);
      expect(find.text('第 1 次启航'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
