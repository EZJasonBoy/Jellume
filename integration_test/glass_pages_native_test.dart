import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/main.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/detail.dart';
import 'package:jellume/ui/library_poster_export_page.dart';
import 'package:jellume/ui/servers.dart';
import 'package:jellume/ui/settings.dart';
import 'package:jellume/ui/sync_page.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as liquid;
import 'package:shared_preferences/shared_preferences.dart';

import '../test/support/fixture_api.dart';

class _GlassFixtureApi extends FixtureApi {
  @override
  Future<MediaPage> query(Json params, RequestScope scope) {
    if (params['Ids'] == 'series') {
      return Future.value(MediaPage([
        MediaItem({
          'Id': 'series',
          'Name': '合成剧集',
          'Type': 'Series',
          'ProductionYear': 2021,
        }),
      ], 1));
    }
    if (params['Filters'] != 'IsPlayed') return super.query(params, scope);
    final episodes = [
      for (var n = 1; n <= 16; n++)
        MediaItem({
          'Id': 'ep-$n',
          'Type': 'Episode',
          'Name': '合成单集 $n',
          'SeriesId': 'series',
          'SeriesName': '合成剧集',
          'ParentIndexNumber': 2,
          'IndexNumber': n,
          'UserData': {'Played': true},
        }),
    ];
    final items = params['ParentId'] == 'series'
        ? episodes
        : [media('合成电影'), ...episodes];
    return Future.value(MediaPage(items, items.length));
  }

  @override
  Future<MediaPage> resume(int start, RequestScope scope) async =>
      MediaPage([media('Continue fixture')], 1);

  @override
  Future<MediaItem> item(String id, RequestScope scope) async => id == 'series'
      ? MediaItem({'Id': id, 'Type': 'Series', 'Name': '合成剧集'})
      : media(id);

  @override
  Future<MediaPage> seasons(String id, RequestScope scope) async => MediaPage([
    for (final n in [1, 2])
      MediaItem({'Id': 's$n', 'Name': '第 $n 季', 'Type': 'Season'}),
  ], 2);

  @override
  Future<MediaPage> queueEpisodes(String id, int offset, RequestScope scope) async =>
      MediaPage([], 0);

  @override
  Future<MediaPage> episodes(
    String id,
    String? season,
    int offset,
    RequestScope scope,
  ) async => MediaPage([media('Episode $season')], 1);

  @override
  Future<MediaPage> similar(
    String id,
    RequestScope scope, {
    int? limit,
  }) async => MediaPage([], 0);
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('glass routes, tabs, modal forms and settings controls', (
    tester,
  ) async {
    await Glass.initialize();
    expect(Glass.shadersReady, isTrue);
    SharedPreferences.setMockInitialValues({});
    final app = FixtureApp(
      await SharedPreferences.getInstance(),
      _GlassFixtureApi(),
    );
    app.settings['themeMode'] = 'dark';
    addTearDown(app.dispose);
    await tester.pumpWidget(JellumeApp(app: app));
    await tester.pumpAndSettle();
    if (Platform.isAndroid) {
      await binding.convertFlutterSurfaceToImage();
      await tester.pumpAndSettle();
    }
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));

    Future<void> capture(String name) async {
      await tester.pumpAndSettle();
      // Allow the platform compositor to present the settled route before
      // reading its surface (the sheet's entrance animation may still be visible).
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 400)),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      await binding.takeScreenshot('liquid-$name');
    }

    Future<void> route(Widget page, String name) async {
      unawaited(navigator.push(MaterialPageRoute<void>(builder: (_) => page)));
      await capture(name);
      navigator.pop();
      await tester.pumpAndSettle();
    }

    final resume = find.text('继续观看');
    expect(resume.hitTestable(), findsOneWidget);
    expect(
      tester.getTopLeft(resume).dy,
      lessThan(tester.getTopLeft(find.text('我的媒体', skipOffstage: false)).dy),
    );
    await capture('home-resume');
    final tabBar = find.byType(liquid.GlassTabBar);
    final navigation = tester.widget<liquid.GlassTabBar>(tabBar);
    expect(navigation.selectedIndex, 0);
    final bar = tester.getRect(tabBar);
    final vertical = navigation.followsVerticalBar &&
        liquid.GlassVerticalBar.maybeOf(tester.element(tabBar)) != null;
    // The vertical strip only paints icons. The bottom bar paints each
    // label twice, once under the lens. Use the actual slot in either case.
    Rect tabSlot(String label) {
      final target = find.descendant(
        of: tabBar,
        matching: vertical ? find.bySemanticsLabel(label) : find.text(label),
      );
      return tester.getRect(target.last);
    }

    Future<void> selectTab(String label, AppModule module) async {
      await tester.tapAt(tabSlot(label).center);
      await tester.pumpAndSettle();
      expect(
        tester.widget<liquid.GlassTabBar>(tabBar).selectedIndex,
        module.index,
      );
    }

    final title = tester.getRect(find.text('Continue fixture'));
    final view = tester.view;
    double safeBottom() =>
        (view.physicalSize.height - view.viewPadding.bottom) /
        view.devicePixelRatio;
    if (vertical) {
      final strip = tabSlot('首页').expandToInclude(tabSlot('设置'));
      expect(
        title.right < strip.left || title.left > strip.right,
        isTrue,
        reason: 'title $title, side controls $strip',
      );
      expect(title.bottom, lessThan(safeBottom()));
    } else {
      expect(title.bottom, lessThan(bar.top));
    }
    final gesture = await tester.startGesture(tabSlot('首页').center);
    await tester.pump(const Duration(milliseconds: 150));
    await gesture.moveTo(tabSlot('搜索').center);
    await capture('navigation-drag-dark');
    await gesture.up();
    await tester.pumpAndSettle();
    expect(tester.widget<liquid.GlassTabBar>(tabBar).selectedIndex, 2);
    await app.setSetting('themeMode', 'light');
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Alpha');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(MediaCard, 'Alpha'), findsOneWidget);
    await capture('search');
    await tester.tap(find.widgetWithText(MediaCard, 'Alpha'));
    await capture('detail-back');
    expect(find.byType(DetailPage), findsOneWidget);
    final more = find.byTooltip('更多操作');
    final backRect = tester.getRect(find.byType(GlassBackButton));
    expect(tester.getRect(more).center.dy, closeTo(backRect.center.dy, .5));
    expect(find.byTooltip('收藏'), findsNothing);
    for (final label in ['收藏', '取消收藏']) {
      await tester.tap(more);
      await tester.pumpAndSettle();
      final action = find.widgetWithText(ListTile, label);
      await tester.ensureVisible(action);
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
    }
    expect(
      app.fixture.calls.where((c) => c.kind == 'favorite').map((c) => c.params['value']),
      [true, false],
    );
    await tester.tap(find.byType(GlassBackButton));
    await tester.pumpAndSettle();
    expect(find.byType(DetailPage), findsNothing);
    expect(tester.widget<liquid.GlassTabBar>(tabBar).selectedIndex, 2);
    await selectTab('记录', AppModule.history);
    await capture('history');
    final seriesHistory = find.widgetWithText(MediaCard, '合成剧集');
    final movieHistory = find.widgetWithText(MediaCard, '合成电影');
    Rect coverOf(Finder card) => tester.getRect(
      find.descendant(of: card, matching: find.byType(AspectRatio)).first,
    );
    expect(seriesHistory, findsOneWidget);
    expect(tester.widget<MediaCard>(seriesHistory).landscape, isFalse);
    final movieCover = coverOf(movieHistory);
    final seriesCover = coverOf(seriesHistory);
    expect(seriesCover.top, movieCover.top);
    expect(seriesCover.left, greaterThan(movieCover.right));
    expect(
      tester.getTopLeft(find.text('合成剧集')).dy,
      greaterThan(seriesCover.bottom),
    );
    final seriesYear = find.descendant(
      of: seriesHistory,
      matching: find.text('2021'),
    );
    final progress = find.text('观看到第2季第1集');
    expect(
      tester.getTopLeft(progress).dy,
      greaterThan(tester.getBottomLeft(seriesYear).dy),
    );
    await tester.tap(seriesHistory);
    await capture('series-history');
    final historyTitle = find.text('合成剧集 · 观看记录');
    final historyBack = find.byType(GlassBackButton);
    expect(historyTitle, findsOneWidget);
    expect(
      tester.widget<MediaCard>(find.widgetWithText(MediaCard, '合成单集 1'))
          .landscape,
      isTrue,
    );
    expect(find.text('合成电影'), findsNothing);
    expect(find.textContaining('第2季第1集'), findsOneWidget);
    final backBounds = tester.getRect(historyBack);
    final titleBounds = tester.getRect(historyTitle);
    final historyScroll = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    historyScroll.jumpTo(24);
    await capture('series-history-fading');
    expect(tester.getRect(historyBack), backBounds);
    expect(tester.getRect(historyTitle), titleBounds);
    historyScroll.jumpTo(160);
    await capture('series-history-scrolled');
    expect(tester.getRect(historyBack), backBounds);
    expect(historyTitle.hitTestable(), findsNothing);
    historyScroll.jumpTo(0);
    await tester.pumpAndSettle();
    expect(tester.getRect(historyTitle), titleBounds);
    await tester.tap(historyBack);
    await tester.pumpAndSettle();
    expect(seriesHistory, findsOneWidget);
    await selectTab('服务器', AppModule.servers);
    await tester.tap(find.byTooltip('添加服务器'));
    await capture('server-form');
    expect(find.byType(ServerForm), findsOneWidget);
    expect(
      tester.getBottomLeft(find.text('连接服务器')).dy,
      lessThan(safeBottom()),
    );
    await tester.tap(find.text('Emby'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<GlassOptionButton>(
            find.widgetWithText(GlassOptionButton, 'Emby'),
          )
          .selected,
      isTrue,
    );
    await tester.tap(find.text('连接服务器'));
    await tester.pumpAndSettle();
    expect(
      find.text('请输入有效的 HTTP 或 HTTPS 服务器地址，不含账号、参数或片段'),
      findsOneWidget,
    );
    expect(find.text('请输入用户名'), findsOneWidget);
    navigator.pop();
    await tester.pumpAndSettle();
    expect(find.byType(ServerForm), findsNothing);
    await tester.tap(find.byTooltip('服务器操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除连接'));
    await capture('confirm');
    expect(find.byType(GlassConfirmation), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(app.servers.single.id, fixtureServer.id);
    await selectTab('设置', AppModule.settings);
    await capture('settings');
    await tester.tap(find.text('字幕').first);
    await tester.pumpAndSettle();
    final toggle = find.byType(liquid.GlassSwitch).first;
    final initial = app.flag('rememberSubtitle');
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(app.flag('rememberSubtitle'), !initial);
    await capture('settings-subtitles');
    await tester.tap(find.byType(GlassBackButton));
    await tester.pumpAndSettle();
    expect(find.byType(liquid.GlassSwitch), findsNothing);

    final series = await app.fixture.item('series', RequestScope());
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => DetailPage(server: fixtureServer, initial: series),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final picker = find.byType(GlassPicker<String>);
    await tester.ensureVisible(picker);
    await tester.tap(picker);
    await capture('season-picker');
    await tester.tap(find.text('第 2 季'));
    await tester.pumpAndSettle();
    expect(find.text('Episode s2'), findsWidgets);
    navigator.pop();
    await tester.pumpAndSettle();

    await app.setSetting('themeMode', 'dark');
    await tester.pumpAndSettle();
    for (final key in settingGroups.keys) {
      await route(SettingsDetail(group: key), 'settings-$key-dark');
    }
    await app.setSetting('themeMode', 'light');
    await tester.pumpAndSettle();
    await route(const SyncPage(), 'sync');
    await route(
      LibraryPosterExportPage(server: fixtureServer, library: library),
      'export',
    );
    expect(find.text('IPTV'), findsNothing);
    expect(find.text('文件'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
  });
}
