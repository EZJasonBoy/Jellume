import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/ui/browse.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

Future<FixtureApp> _openLibrary(
  WidgetTester tester, {
  FixtureApi? fixture,
  bool appleTv = false,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(960, 540);
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final app = FixtureApp(
    await SharedPreferences.getInstance(),
    fixture ?? FixtureApi(),
  );
  addTearDown(app.dispose);
  await tester.pumpWidget(
    AppScope(
      state: app,
      child: TvMode(
        enabled: true,
        appleTv: appleTv,
        lightweightRendering: !appleTv,
        child: MaterialApp(
          theme: tvTheme(
            ThemeData(
              platform: appleTv ? TargetPlatform.iOS : TargetPlatform.android,
            ),
            lightweightRendering: !appleTv,
          ),
          scrollBehavior: const TvScrollBehavior(),
          home: BrowsePage(
            server: fixtureServer,
            title: '电影',
            container: library,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return app;
}

Finder get _filterTrigger => find.ancestor(
  of: find.text('筛选'),
  matching: find.byWidgetPredicate(
    (widget) => widget is ButtonStyleButton || widget is ActionChip,
  ),
);

bool _focused(Finder target) {
  final focused = FocusManager.instance.primaryFocus?.context;
  return find
      .ancestor(
        of: find.byElementPredicate((element) => identical(element, focused)),
        matching: target,
      )
      .evaluate()
      .isNotEmpty;
}

Future<void> _key(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key, platform: 'android');
  await tester.pumpAndSettle();
}

Future<void> _openFrom(WidgetTester tester, Finder trigger) async {
  for (var i = 0; i < 16 && !_focused(trigger); i++) {
    await _key(tester, LogicalKeyboardKey.tab);
  }
  expect(_focused(trigger), isTrue);
  await _key(tester, LogicalKeyboardKey.select);
}

void main() {
  const down = LogicalKeyboardKey.arrowDown;
  const select = LogicalKeyboardKey.select;

  testWidgets('TV keeps episode focus when a later page contains a movie', (
    tester,
  ) async {
    await _openLibrary(tester);
    final episode = MediaItem({'Id': 'A', 'Name': 'A', 'Type': 'Episode'});
    tester
        .state<NavigatorState>(find.byType(Navigator))
        .push(
          MaterialPageRoute<void>(
            builder: (_) => BrowsePage(
              server: fixtureServer,
              title: 'Continue',
              pageSize: 2,
              fetch: (offset, _) async => offset == 0
                  ? MediaPage([episode, episode], 3)
                  : MediaPage([media('Movie')], 3),
            ),
          ),
        );
    await tester.pumpAndSettle();
    await _key(tester, down);
    final cards = find.byType(MediaCard);
    expect(cards, findsOneWidget);
    expect(_focused(cards.first), isTrue);
    final focus = FocusManager.instance.primaryFocus;

    final pager = tester.widget<PagerFooter>(find.byType(PagerFooter)).pager;
    await pager.load();
    await tester.pumpAndSettle();
    expect(cards, findsNWidgets(2));
    expect(_focused(cards.first), isTrue);
    expect(FocusManager.instance.primaryFocus, same(focus));
    await _key(tester, down);
    expect(_focused(cards.last), isTrue);
  });

  testWidgets('TV falls back to sort or refresh and restores focus on pop', (
    tester,
  ) async {
    final app = await _openLibrary(tester);
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    final refresh = find.byWidgetPredicate(
      (widget) => widget is IconButton && widget.tooltip == '刷新',
    );
    expect(_focused(refresh), isTrue);

    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) =>
            const BrowsePage(server: fixtureServer, title: 'Person'),
      ),
    );
    await tester.pumpAndSettle();
    final sort = find.widgetWithText(OutlinedButton, '名称');
    expect(_focused(sort), isTrue);
    expect(_filterTrigger, findsNothing);

    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => BrowsePage(
          server: fixtureServer,
          title: 'Continue',
          fetch: app.fixture.resume,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(_focused(refresh), isTrue);
    expect(find.byTooltip('视图'), findsNothing);
    await _key(tester, select);
    expect(app.fixture.calls.where((c) => c.kind == 'resume'), hasLength(2));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(_focused(sort), isTrue);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(_focused(refresh), isTrue);
  });

  testWidgets(
    'TV filter search restores focus and applies only on confirmation',
    (tester) async {
      final app = await _openLibrary(tester);
      final trigger = _filterTrigger;
      final search = find.byType(TvKeyboardTarget);
      final year = find.widgetWithText(FilterChip, '2026');
      await _openFrom(tester, trigger);
      expect(_focused(search), isTrue);
      await _key(tester, select);
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        '2026',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(_focused(search), isTrue);
      await _key(tester, down);
      expect(_focused(find.widgetWithText(CheckboxListTile, '仅看收藏')), isTrue);
      await _key(tester, select);
      await _key(tester, down);
      expect(_focused(year), isTrue);
      await _key(tester, select);
      await _key(tester, down);
      expect(_focused(find.widgetWithText(FilledButton, '应用筛选')), isTrue);
      await _key(tester, select);
      expect(_focused(trigger), isTrue);
      final query = app.fixture.calls
          .lastWhere((c) => c.kind == 'query')
          .params;
      expect(query['Years'], '2026');
      expect(query['Filters'], 'IsFavorite');

      await _key(tester, select);
      await _key(tester, down);
      await _key(tester, select);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(_focused(trigger), isTrue);
      await _key(tester, select);
      expect(
        tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        isTrue,
      );
      expect(
        find.descendant(
          of: find.byType(FilterSheet),
          matching: find.text('2026'),
        ),
        findsOneWidget,
      );
    },
  );

  for (final appleTv in [false, true]) {
    final platform = appleTv ? 'Apple TV' : 'Android TV';
    final keymap = appleTv ? 'ios' : 'android';
    final activate = appleTv ? LogicalKeyboardKey.enter : select;
    testWidgets(
      '$platform restores filter retry focus without overriding navigation',
      (tester) async {
        const error = FormatException('Fixture');
        final fixture = FixtureApi()..onFilters = (_) async => throw error;
        await _openLibrary(tester, fixture: fixture, appleTv: appleTv);
        await _openFrom(tester, _filterTrigger);
        final retry = find.widgetWithText(FilledButton, '重试');
        final apply = find.widgetWithText(FilledButton, '应用筛选');
        expect(_focused(find.byType(TvKeyboardTarget)), isTrue);
        await _key(tester, down);

        Future<Completer<Json>> startRetry() async {
          expect(_focused(retry), isTrue);
          final pending = Completer<Json>();
          fixture.onFilters = (_) => pending.future;
          await tester.sendKeyEvent(activate, platform: keymap);
          await tester.pump();
          expect(retry, findsNothing);
          expect(find.byType(CircularProgressIndicator), findsOneWidget);
          return pending;
        }

        final first = await startRetry();
        await tester.sendKeyEvent(activate, platform: keymap);
        await tester.pump(const Duration(milliseconds: 100));
        expect(fixture.calls.where((c) => c.kind == 'filters'), hasLength(2));
        first.completeError(error);
        await tester.pumpAndSettle();
        final second = await startRetry();
        await tester.sendKeyEvent(down, platform: keymap);
        await tester.pump();
        expect(_focused(apply), isTrue);
        second.completeError(error);
        await tester.pumpAndSettle();
        expect(retry, findsOneWidget);
        expect(_focused(apply), isTrue);

        await _key(tester, LogicalKeyboardKey.arrowUp);
        final third = await startRetry();
        third.complete({});
        await tester.pumpAndSettle();
        expect(_focused(find.widgetWithText(CheckboxListTile, '仅看收藏')), isTrue);
        expect(fixture.calls.where((c) => c.kind == 'filters'), hasLength(4));
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(_focused(_filterTrigger), isTrue);
      },
    );
  }

  testWidgets(
    'TV filter category scrolls to offscreen choices with directional keys',
    (tester) async {
      final fixture = FixtureApi()
        ..onFilters = (_) async => {
          'Genres': List.generate(48, (index) => 'Genre $index'),
          'Tags': <String>[],
          'Years': <int>[],
        };
      await _openLibrary(tester, fixture: fixture);
      await _openFrom(tester, _filterTrigger);
      await _key(tester, down);
      await _key(tester, down);
      expect(_focused(find.widgetWithText(ListTile, '类型与风格')), isTrue);
      await _key(tester, select);
      for (var i = 0; i < 14; i++) {
        await _key(tester, down);
        final option = find.widgetWithText(FilterChip, 'Genre $i');
        expect(_focused(option), isTrue, reason: 'Genre $i');
        expect(option.hitTestable(), findsOneWidget);
      }
      await _key(tester, select);
      expect(
        tester
            .widget<FilterChip>(find.widgetWithText(FilterChip, 'Genre 13'))
            .selected,
        isTrue,
      );
    },
  );

  testWidgets(
    'TV sort scrolls to the last field and restores the sort trigger',
    (tester) async {
      final app = await _openLibrary(tester);
      final trigger = find.byWidgetPredicate(
        (widget) =>
            widget is Tooltip && widget.message == '排序方式' ||
            widget is ActionChip && widget.tooltip == '排序方式' ||
            widget is IconButton && widget.tooltip == '排序方式',
      );
      await _openFrom(tester, trigger);
      expect(_focused(find.widgetWithText(ListTile, '名称')), isTrue);
      for (final label in librarySorts.values.skip(1)) {
        await _key(tester, down);
        final row = find.widgetWithText(ListTile, label);
        expect(_focused(row), isTrue, reason: label);
        expect(row.hitTestable(), findsOneWidget);
      }
      await _key(tester, select);
      await _key(tester, down);
      if (_focused(find.widgetWithText(ChoiceChip, '升序'))) {
        await _key(tester, LogicalKeyboardKey.arrowRight);
      }
      expect(_focused(find.widgetWithText(ChoiceChip, '降序')), isTrue);
      await _key(tester, select);
      await _key(tester, down);
      expect(_focused(find.widgetWithText(FilledButton, '完成')), isTrue);
      await _key(tester, select);
      expect(_focused(trigger), isTrue);
      final prefs = app.libraryPreference(fixtureServer, library.id);
      expect(prefs['sort'], 'Runtime');
      expect(prefs['order'], 'Descending');
      await _key(tester, select);
      final selected = find.widgetWithText(ListTile, '时长');
      expect(_focused(selected), isTrue);
      expect(selected.hitTestable(), findsOneWidget);
    },
  );
}
