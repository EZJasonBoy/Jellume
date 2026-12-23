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

  for (final latest in [false, true]) {
    testWidgets('custom pages keep their opening layout (latest=$latest)', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(800, 1000);
      addTearDown(tester.view.reset);
      final api = FixtureApi();
      final offsets = <int>[];
      final episodes = [
        for (final id in ['A', 'B'])
          MediaItem({'Id': id, 'Name': id, 'Type': 'Episode'}),
      ];
      await _open(
        tester,
        api,
        BrowsePage(
          server: fixtureServer,
          title: 'Episodes',
          container: library,
          isLatest: latest,
          pageSize: 2,
          fetch: (offset, _) async {
            offsets.add(offset);
            return MediaPage(offset == 0 ? episodes : [media('Movie')], 3);
          },
        ),
      );
      expect(find.byTooltip('视图'), findsNothing);
      expect(find.byTooltip('更多操作'), findsNothing);
      expect(find.text('筛选'), findsNothing);
      final cards = find.byType(MediaCard);
      final first = tester.element(cards.first);
      expect(tester.widget<MediaCard>(cards.first).horizontal, !latest);
      await tester.tap(find.text('加载更多'));
      await tester.pumpAndSettle();
      expect(cards, findsNWidgets(3));
      expect(tester.element(cards.first), same(first));
      expect(tester.widget<MediaCard>(cards.last).horizontal, !latest);
      await tester.tap(find.byTooltip('刷新'));
      await tester.pumpAndSettle();
      expect(offsets, [0, 2, 0]);
      expect(api.calls, isEmpty);
    });
  }
}
