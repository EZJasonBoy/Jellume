import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jellume/main.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/ui/settings_material.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/disconnected_page.dart';
import 'package:jellume/ui/tab_bar_glass.dart';

void main() {
  testWidgets('only live iOS tabs omit the extra bar rim', (tester) async {
    for (final (platform, live, edge) in [
      (TargetPlatform.iOS, true, false),
      (TargetPlatform.iOS, false, true),
      (TargetPlatform.android, true, true),
      (TargetPlatform.android, false, true),
    ]) {
      await tester.pumpWidget(
        MaterialApp(
          themeAnimationDuration: Duration.zero,
          theme: ThemeData(platform: platform),
          home: Center(
            child: TabBarGlass(
              index: 0,
              count: 5,
              liveLens: live,
              child: const SizedBox(width: 350, height: 66),
            ),
          ),
        ),
      );
      final bar = find.byType(TabBarGlass);
      final platter = find.descendant(
        of: bar,
        matching: find.byType(DecoratedBox),
      );
      final box =
          tester.widget<DecoratedBox>(platter).decoration as BoxDecoration;
      expect(box.border != null, edge);
      expect(box.gradient, isNotNull);
      final paints = tester.widgetList<CustomPaint>(
        find.descendant(of: bar, matching: find.byType(CustomPaint)),
      );
      expect(paints.any((p) => p.foregroundPainter != null), edge);
      expect(paints.any((p) => p.painter != null), live);
    }
  });

  testWidgets('settings groups and footer fit above the floating tabs', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(369, 822);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 26, bottom: 24);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final app = AppState(await SharedPreferences.getInstance())
      ..settings['language'] = 'zh-Hans';
    addTearDown(app.dispose);
    await tester.pumpWidget(JellumeApp(app: app));
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置').last);
    await tester.pumpAndSettle();
    expect(
      tester
          .widgetList<SettingsGroup>(find.byType(SettingsGroup))
          .map((group) => group.children.length),
      [3, 3, 5, 1],
    );
    final list = find.ancestor(
      of: find.text('关于'),
      matching: find.byType(ListView),
    );
    expect(tester.getBottomLeft(list).dy, 822);
    expect(
      tester
          .getRect(find.byType(SettingsGroup).last)
          .overlaps(tester.getRect(find.byType(TabBarGlass))),
      isTrue,
    );
    await tester.drag(list, const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(find.text('关于').hitTestable(), findsOneWidget);
    expect(
      tester.getBottomLeft(find.text('Jellume')).dy,
      lessThan(tester.getTopLeft(find.byType(TabBarGlass)).dy),
    );
  });

  testWidgets(
    'empty tabs clear the measured bar and keep only the safe inset on tablet',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 650);
      tester.view.padding = const FakeViewPadding(bottom: 42);
      tester.platformDispatcher.textScaleFactorTestValue = 1.8;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      SharedPreferences.setMockInitialValues({});
      final app = AppState(await SharedPreferences.getInstance())
        ..settings['language'] = 'zh-Hans';
      addTearDown(app.dispose);
      await tester.pumpWidget(JellumeApp(app: app));
      await tester.pumpAndSettle();
      final bar = find.byType(TabBarGlass);
      for (final name in ['首页', '服务器', '搜索', '记录']) {
        await tester.tap(find.descendant(of: bar, matching: find.text(name)));
        await tester.pumpAndSettle();
        final disconnected = name != '记录';
        final pane = disconnected
            ? find.byType(DisconnectedPage)
            : find.byType(FeedbackPane);
        final scroll = tester
            .state<ScrollableState>(
              find
                  .descendant(of: pane, matching: find.byType(Scrollable))
                  .first,
            )
            .position;
        scroll.jumpTo(scroll.maxScrollExtent);
        await tester.pumpAndSettle();
        final inset = disconnected
            ? tester.widget<DisconnectedPage>(pane).bottomInset
            : tester.widget<FeedbackPane>(pane).bottomInset;
        expect(inset, closeTo(650 - tester.getTopLeft(bar).dy + 2, .1));
        expect(
          tester
              .getBottomLeft(
                find.descendant(of: pane, matching: find.byType(FilledButton)),
              )
              .dy,
          lessThan(tester.getTopLeft(bar).dy),
        );
      }
      tester.view.physicalSize = const Size(1024, 768);
      await tester.pumpAndSettle();
      expect(bar, findsNothing);
      expect(
        tester.widget<FeedbackPane>(find.byType(FeedbackPane)).bottomInset,
        42,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('home and search empty states open the add server form', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final app = AppState(await SharedPreferences.getInstance())
      ..settings['language'] = 'zh-Hans';
    addTearDown(app.dispose);
    await tester.pumpWidget(JellumeApp(app: app));
    await tester.pumpAndSettle();
    for (final tab in ['首页', '搜索']) {
      await tester.tap(find.text(tab).last);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '添加服务器'));
      await tester.pumpAndSettle();
      expect(find.text('连接服务器'), findsOneWidget);
      Navigator.pop(tester.element(find.text('连接服务器')));
      await tester.pumpAndSettle();
    }
  });

  testWidgets(
    'narrow mobile shell and server form remain usable with keyboard',
    (tester) async {
      tester.binding.platformDispatcher.localesTestValue = const [
        Locale('zh', 'CN'),
      ];
      addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final app = AppState(await SharedPreferences.getInstance());
      await tester.pumpWidget(JellumeApp(app: app));
      await tester.pumpAndSettle();
      expect(find.text('连接你的媒体世界'), findsOneWidget);
      await tester.tap(find.text('添加服务器').last);
      await tester.pumpAndSettle();
      expect(find.text('连接服务器'), findsOneWidget);
      await tester.enterText(
        find.byType(TextFormField).at(1),
        'https://example.invalid/proxy',
      );
      tester.view.viewInsets = const FakeViewPadding(bottom: 340);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text('连接服务器'));
      expect(tester.takeException(), isNull);
      tester.view.resetViewInsets();
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
