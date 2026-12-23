import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/ui/browse.dart';
import 'package:jellume/ui/components.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

Future<void> _open(
  WidgetTester tester,
  FixtureApi api, [
  BrowsePage? page,
]) async {
  SharedPreferences.setMockInitialValues({});
  final app = FixtureApp(await SharedPreferences.getInstance(), api)
    ..settings['sortFoldersSeparately'] = true;
  addTearDown(app.dispose);
  await tester.pumpWidget(
    AppScope(
      state: app,
      child: MaterialApp(
        home:
            page ??
            BrowsePage(
              server: fixtureServer,
              title: 'Library',
              container: library,
            ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _selectView(WidgetTester tester, String label) async {
  await tester.tap(find.byTooltip('视图'));
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(CheckedPopupMenuItem<String>, label));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('large filter actions wrap within a narrow sheet', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 900);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 3.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await _open(tester, FixtureApi());
    await tester.tap(find.text('筛选'));
    await tester.pumpAndSettle();

    final clear = find.widgetWithText(TextButton, '清空').hitTestable();
    final apply = find.widgetWithText(FilledButton, '应用筛选').hitTestable();
    expect(
      tester.getBottomLeft(clear).dy,
      lessThanOrEqualTo(tester.getTopLeft(apply).dy),
    );
    await tester.tap(clear);
    await tester.tap(apply);
    await tester.pumpAndSettle();
    expect(find.text('应用筛选'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('filters override route defaults but keep a favorites route', (
    tester,
  ) async {
    final api = FixtureApi()
      ..onFilters = (_) async => {
        'Genres': [
          {'Name': '科幻'},
          '冒险',
          '科幻',
        ],
        'Tags': ['精选'],
        'Years': [2026, '2025', 2025],
      };
    await _open(
      tester,
      api,
      BrowsePage(
        server: fixtureServer,
        title: 'Library',
        container: library,
        pageSize: 7,
        params: const {
          'IncludeItemTypes': 'Movie,BoxSet',
          'Filters': 'IsFavorite',
          'Genres': 'Drama',
          'StartIndex': 80,
        },
      ),
    );
    await tester.tap(find.widgetWithText(ActionChip, '筛选'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(CheckboxListTile));
    for (final label in ['科幻', '冒险', '精选', '2025', '2026']) {
      await tester.tap(find.widgetWithText(FilterChip, label));
    }
    await tester.tap(find.text('应用筛选'));
    await tester.pumpAndSettle();

    expect(api.calls.last.params, {
      'ParentId': library.id,
      'IncludeItemTypes': 'Movie,BoxSet',
      'GroupItemsIntoCollections': false,
      'Limit': 7,
      'SortBy': 'IsFolder,SortName',
      'SortOrder': 'Descending,Ascending',
      'Filters': 'IsFavorite',
      'Genres': '科幻|冒险',
      'Tags': '精选',
      'Years': '2025,2026',
      'StartIndex': 0,
    });
    final summary = find.text('科幻 · 冒险 · 精选 · 2025 · 2026 · 仅看收藏');
    await tester.tap(summary);
    await tester.pumpAndSettle();
    expect(
      tester
          .widgetList<FilterChip>(find.byType(FilterChip))
          .where((chip) => chip.selected),
      hasLength(5),
    );
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('清除筛选'));
    await tester.pumpAndSettle();
    expect(api.calls.last.params, api.calls.first.params);
  });

  testWidgets('resuming a facet refresh keeps the latest view and selection', (
    tester,
  ) async {
    final api = FixtureApi();
    await _open(tester, api);
    await _selectView(tester, '类型与风格');
    await tester.enterText(find.byType(TextField), '科幻');
    await tester.pumpAndSettle();
    expect(find.text('冒险'), findsNothing);
    await _selectView(tester, '标签');
    expect(find.text('精选'), findsOneWidget);
    expect(api.calls.map((call) => call.kind), ['query', 'filters']);

    final stale = Completer<Json>();
    api.onFilters = (_) => stale.future;
    await tester.tap(find.byTooltip('刷新'));
    await tester.pump();
    final interrupted = api.calls.last.scope;
    final lifecycle = tester.binding.handleAppLifecycleStateChanged;
    lifecycle(AppLifecycleState.inactive);
    lifecycle(AppLifecycleState.hidden);
    lifecycle(AppLifecycleState.paused);
    api.onFilters = (_) async => {
      'Tags': ['New'],
    };
    lifecycle(AppLifecycleState.hidden);
    lifecycle(AppLifecycleState.inactive);
    lifecycle(AppLifecycleState.resumed);
    expect(interrupted.cancelled, isTrue);
    await tester.pumpAndSettle();
    stale.complete({
      'Tags': ['Stale'],
    });
    await tester.pumpAndSettle();
    expect(find.text('Stale'), findsNothing);
    final abandoned = Completer<Json>();
    api.onFilters = (_) => abandoned.future;
    await tester.tap(find.byTooltip('刷新'));
    await tester.pump();
    final pending = api.calls.last.scope;
    await tester.tap(find.text('New'));
    await tester.pumpAndSettle();
    expect(pending.cancelled, isTrue);
    abandoned.complete({
      'Tags': ['Abandoned'],
    });
    await tester.pumpAndSettle();
    expect(api.calls.where((call) => call.kind == 'query'), hasLength(2));
    expect(api.calls.where((call) => call.kind == 'filters'), hasLength(4));
    expect(api.calls.last.params['Tags'], 'New');
    expect(api.calls.last.params.containsKey('Genres'), isFalse);
    await _selectView(tester, '标签');
    expect(find.widgetWithText(PressableCard, 'New'), findsOneWidget);
    expect(find.text('Abandoned'), findsNothing);
  });

  testWidgets('retrying a failed facet refresh leaves media paused', (
    tester,
  ) async {
    final api = FixtureApi();
    await _open(tester, api);
    await _selectView(tester, '类型与风格');
    api.onFilters = (_) async => throw const FormatException('Fixture');
    await tester.tap(find.byTooltip('刷新'));
    await tester.pumpAndSettle();
    expect(find.text('分类加载失败'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);

    api.onFilters = (_) async => {
      'Genres': ['Sci-Fi', 'Drama'],
    };
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'SCI');
    await tester.pumpAndSettle();
    expect(find.text('Sci-Fi'), findsOneWidget);
    expect(find.text('Drama'), findsNothing);
    await _selectView(tester, '标签');
    expect(find.text('服务器暂无分类信息'), findsOneWidget);
    expect(api.calls.where((call) => call.kind == 'query'), hasLength(1));
  });

  testWidgets('filter sheet retries in place and applies the loaded options', (
    tester,
  ) async {
    final api = FixtureApi()
      ..onFilters = (_) async => throw const FormatException('Fixture');
    await _open(tester, api);
    await tester.tap(find.widgetWithText(ActionChip, '筛选'));
    await tester.pumpAndSettle();
    expect(find.text('筛选加载失败'), findsOneWidget);

    final pending = Completer<Json>();
    api.onFilters = (_) => pending.future;
    final retry = tester.widget<FeedbackPane>(find.byType(FeedbackPane)).retry!;
    await tester.tap(find.text('重试'));
    retry();
    await tester.pump();
    expect(find.text('重试'), findsNothing);
    expect(find.text('筛选加载失败'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsWidgets);
    expect(api.calls.where((call) => call.kind == 'filters'), hasLength(2));
    pending.complete({
      'Genres': ['科幻'],
    });
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(api.calls.where((call) => call.kind == 'filters'), hasLength(2));
    await tester.tap(find.widgetWithText(FilterChip, '科幻'));
    await tester.tap(find.text('应用筛选'));
    await tester.pumpAndSettle();
    expect(api.calls.last.params['Genres'], '科幻');
  });

  testWidgets(
    'empty batches and interrupted refresh keep the first valid layout',
    (tester) async {
      final stale = Completer<MediaPage>();
      final episode = MediaItem({'Id': 'A', 'Name': 'A', 'Type': 'Episode'});
      var starts = 0;
      await _open(
        tester,
        FixtureApi(),
        BrowsePage(
          server: fixtureServer,
          title: 'Continue',
          pageSize: 2,
          fetch: (offset, _) async {
            if (offset == 2) return MediaPage([episode], 5, rawCount: 2);
            if (offset == 4) return MediaPage([media('Movie')], 5);
            return switch (++starts) {
              1 => MediaPage([], 5, rawCount: 2),
              2 => stale.future,
              3 => throw const FormatException('Fixture'),
              _ => MediaPage([media('Fresh')], 1),
            };
          },
        ),
      );
      final pager = tester.widget<PagerFooter>(find.byType(PagerFooter)).pager;
      expect(find.byType(MediaCard), findsNothing);
      await pager.load();
      await tester.pumpAndSettle();
      final first = find.byType(MediaCard).first;
      final card = tester.element(first);
      expect(tester.widget<MediaCard>(first).horizontal, isTrue);
      await pager.load();
      await tester.pumpAndSettle();
      expect(tester.element(first), same(card));

      final pending = pager.load(refresh: true);
      await tester.pump();
      expect(tester.element(first), same(card));
      pager.pause();
      await tester.pumpAndSettle();
      expect(tester.element(first), same(card));
      await pager.resume();
      stale.complete(MediaPage([media('Stale')], 1));
      await pending;
      await tester.pumpAndSettle();
      expect(pager.error, isA<FormatException>());
      expect(tester.element(first), same(card));

      await pager.load();
      await tester.pumpAndSettle();
      expect(find.text('Fresh'), findsOneWidget);
      expect(tester.widget<MediaCard>(first).horizontal, isFalse);
    },
  );

  testWidgets('replacing a favorites query chooses a new opening layout', (
    tester,
  ) async {
    final episode = MediaItem({
      'Id': 'A',
      'Type': 'Episode',
      'UserData': {'IsFavorite': true},
    });
    var calls = 0;
    await _open(
      tester,
      FixtureApi(),
      BrowsePage(
        server: fixtureServer,
        title: 'Favorites',
        params: const {'Filters': 'IsFavorite'},
        fetch: (_, _) async => MediaPage([
          ++calls == 1 ? media('Movie', favorite: true) : episode,
        ], 1),
      ),
    );
    final card = find.byType(MediaCard);
    expect(tester.widget<MediaCard>(card).horizontal, isFalse);
    await tester.tap(find.byTooltip('清除筛选'));
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(tester.widget<MediaCard>(card).horizontal, isTrue);
  });

  for (final latest in [false, true]) {
    testWidgets('custom pages keep their opening layout (latest=$latest)', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(800, 1000);
      addTearDown(tester.view.reset);
      final api = FixtureApi();
      final offsets = <int>[];
      final firstPage = MediaPage.parse({
        'Items': [
          for (final id in ['A', 'A', 'B'])
            {'Id': id, 'Name': id, 'Type': 'Episode'},
          {'Name': 'Missing ID'},
        ],
        'TotalRecordCount': 5,
      });
      await _open(
        tester,
        api,
        BrowsePage(
          server: fixtureServer,
          title: 'Episodes',
          container: library,
          isLatest: latest,
          pageSize: 4,
          fetch: (offset, _) async {
            offsets.add(offset);
            if (offsets.length == 1) return firstPage;
            if (offset == 0) return MediaPage([media('Refreshed')], 1);
            return MediaPage([media('Movie')], 5);
          },
        ),
      );
      expect(find.byTooltip('视图'), findsNothing);
      expect(find.byTooltip('更多操作'), findsNothing);
      expect(find.text('筛选'), findsNothing);
      final cards = find.byType(MediaCard);
      expect(cards, findsNWidgets(2));
      final first = tester.element(cards.first);
      expect(tester.widget<MediaCard>(cards.first).horizontal, !latest);
      await tester.tap(find.text('加载更多'));
      await tester.pumpAndSettle();
      expect(cards, findsNWidgets(3));
      expect(tester.element(cards.first), same(first));
      expect(tester.widget<MediaCard>(cards.last).horizontal, !latest);
      await tester.tap(find.byTooltip('刷新'));
      await tester.pumpAndSettle();
      expect(offsets, [0, 4, 0]);
      expect(tester.widget<MediaCard>(cards).horizontal, isFalse);
      expect(find.text('Refreshed'), findsOneWidget);
      expect(api.calls, isEmpty);
    });
  }
}
