import 'dart:convert';
import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:http/http.dart' as http;
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/main.dart';
import 'package:jellume/player/gesture_surface.dart';
import 'package:jellume/player/player_page.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/servers.dart';
import 'package:jellume/ui/detail.dart';
import 'package:jellume/ui/browse.dart';
import 'package:jellume/ui/home.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'iOS native: login, home, pagination, detail, decode, controls, resume and settings',
    (tester) async {
      MediaKit.ensureInitialized();
      await Glass.initialize();
      final prefs = await SharedPreferences.getInstance();
      final app = AppState(prefs);
      await app.load();
      final originalServers = [...app.servers];
      final originalSettings = {...app.settings};
      final originalActive = app.activeId;
      addTearDown(() async {
        await app.saveServers(originalServers);
        app.settings = originalSettings;
        await prefs.setString('settings', jsonEncode(originalSettings));
        if (originalActive != null) {
          await prefs.setString('activeServer', originalActive);
        }
      });
      // Test-only in-memory starting view. Native login and token persistence still
      // use the production HTTP and Keychain implementations; original data is restored.
      app.servers = [];
      app.activeId = null;
      app.settings = {...AppState.defaults, 'language': 'zh-Hans'};
      await http.get(Uri.parse('http://127.0.0.1:5277/fixture/reset'));
      await tester.pumpWidget(JellumeApp(app: app));
      Future<void> frames([int count = 6]) async {
        for (var i = 0; i < count; i++) {
          await tester.pump(const Duration(milliseconds: 200));
        }
      }

      Future<void> waitFor(Finder finder) async {
        for (var i = 0; i < 100 && finder.evaluate().isEmpty; i++) {
          await tester.pump(const Duration(milliseconds: 200));
        }
        expect(finder, findsWidgets);
      }

      Future<void> capture(String name, [int count = 6]) async {
        await frames(count);
        final bytes = await binding.takeScreenshot(name);
        await http.post(
          Uri.parse('http://127.0.0.1:5277/fixture/screenshot/$name'),
          headers: {'Content-Type': 'image/png'},
          body: bytes,
        );
        expect(tester.takeException(), isNull);
      }

      await frames();
      await capture('01-servers-empty');
      await tester.tap(find.text('添加服务器').last);
      await frames();
      await tester.enterText(find.byType(TextFormField).at(0), '本地合成影院');
      await tester.enterText(
        find.byType(TextFormField).at(1),
        'http://localhost:5277/proxy',
      );
      await tester.enterText(find.byType(TextFormField).at(2), 'fixture');
      await tester.enterText(find.byType(TextFormField).at(3), 'fixture');
      FocusManager.instance.primaryFocus?.unfocus();
      await frames();
      await tester.ensureVisible(find.text('连接服务器'));
      await tester.tap(find.text('连接服务器'));
      await frames();
      expect(find.textContaining('连接到 http://localhost:5277'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(GlassConfirmation),
          matching: find.textContaining('/proxy'),
        ),
        findsNothing,
      );
      expect(app.servers, isEmpty);
      await capture('01-http-consent');
      await tester.tap(find.text('取消'));
      await frames();
      expect(app.servers, isEmpty);
      final beforeConsent = await http.get(
        Uri.parse('http://127.0.0.1:5277/fixture/events'),
      );
      expect(jsonDecode(beforeConsent.body), isEmpty);
      await tester.tap(find.text('连接服务器'));
      await frames();
      await tester.tap(find.text('继续使用 HTTP'));
      await frames();
      for (
        var i = 0;
        i < 100 && find.byType(ServerForm).evaluate().isNotEmpty;
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(find.byType(ServerForm), findsNothing);
      expect(app.servers.length, 1);
      expect(app.active?.hasHttpException, isTrue);
      expect(find.textContaining('HTTP 未加密'), findsOneWidget);
      await capture('02-server-connected');
      await tester.tap(find.text('本地合成影院').first);
      await frames(12);
      await waitFor(find.text('继续观看'));
      await capture('03-home-native');
      final homeScroll = Scrollable.of(
        tester.element(find.text('我的媒体', skipOffstage: false)),
      ).position;
      final homeOffset = homeScroll.pixels;
      await Scrollable.ensureVisible(
        tester.element(find.text('我的媒体', skipOffstage: false)),
      );
      await capture('home-media-sections');
      // Open the full movie library and verify real multi-page requests.
      await tester.tap(find.bySemanticsLabel('电影').first);
      await frames(10);
      await waitFor(find.byType(BrowsePage));
      await waitFor(find.text('74 项'));
      await capture('04-library-native');
      final grid = find
          .descendant(
            of: find.byType(BrowsePage),
            matching: find.byType(CustomScrollView),
          )
          .first;
      for (var i = 0; i < 14; i++) {
        await tester.drag(grid, const Offset(0, -650));
        await frames(3);
      }
      final eventsBefore =
          jsonDecode(
                (await http.get(
                  Uri.parse('http://127.0.0.1:5277/fixture/events'),
                )).body,
              )
              as List;
      expect(
        eventsBefore.where((e) => e['params']?['StartIndex'] == '36'),
        isNotEmpty,
      );
      await tester.tap(find.byType(BackButton).last);
      await frames();
      homeScroll.jumpTo(homeOffset);
      await frames();
      // Home hero directly opens the production detail screen.
      final carousel = find.byType(HeroCarousel);
      await tester.ensureVisible(carousel);
      await tester.tap(
        find.descendant(of: carousel, matching: find.byType(PageView)),
      );
      await frames(10);
      await waitFor(find.byType(DetailPage));
      await capture('05-detail-native');
      final heroImage = find
          .descendant(of: find.byType(FlexibleSpaceBar), matching: find.byType(Artwork))
          .first;
      final heroBounds = tester.getRect(heroImage);
      final backBounds = tester.getRect(find.byType(GlassBackButton));
      expect(heroBounds.top, closeTo(0, .1));
      expect(heroBounds.contains(backBounds.center), isTrue);
      final statusInset = MediaQuery.paddingOf(
        tester.element(find.byType(DetailPage)),
      ).top;
      expect(backBounds.top, greaterThanOrEqualTo(statusInset));
      final title = find
          .descendant(
            of: find.byType(DetailPage),
            matching: find.byType(SelectableText),
          )
          .first;
      final detailScroll = Scrollable.of(tester.element(title)).position;
      detailScroll.jumpTo(heroBounds.height / 3);
      await capture('detail-hero-mid-scroll');
      expect(tester.getRect(heroImage).bottom, closeTo(tester.getTopLeft(title).dy - 8, 1));
      detailScroll.jumpTo(heroBounds.height + 100);
      await capture('detail-floating-back');
      expect(tester.getRect(find.byType(GlassBackButton)), backBounds);
      await Scrollable.ensureVisible(tester.element(title));
      await capture('detail-media-sections');
      expect(
        tester.getBottomLeft(find.byType(GlassBackButton)).dy,
        lessThanOrEqualTo(tester.getTopLeft(title).dy),
      );
      final play = find.byType(FilledButton).first;
      await tester.ensureVisible(play);
      await tester.tap(play);
      await frames(15);
      await waitFor(find.byType(Video));
      await frames(20);
      await capture('06-player-native-decoding');
      if (find.text('播放失败').evaluate().isNotEmpty) {
        final page = tester.state(find.byType(PlayerPage));
        debugPrint('Playback error observed: $page');
      }
      expect(find.text('播放失败'), findsNothing);
      // Fading controls stay mounted while ignoring taps.
      Finder button(String label) => find
          .byWidgetPredicate(
            (widget) => widget is IconButton && widget.tooltip == label,
            description: label,
          )
          .hitTestable();

      Future<Finder> playerControl(String label) async {
        final control = button(label);
        if (control.evaluate().isEmpty) {
          await tester.tap(find.byType(PlaybackGestureSurface));
          await waitFor(control);
        }
        return control;
      }

      Future<void> checkPlayerMenu(String screenshot) async {
        await tester.tap(await playerControl('更多播放设置'));
        final close = find.descendant(
          of: find.widgetWithText(SheetHeader, '播放设置'),
          matching: button('关闭'),
        );
        await waitFor(close);
        await capture(screenshot, 2);
        await tester.tap(close);
        await frames(3);
        expect(find.byType(SheetHeader), findsNothing);
      }

      await checkPlayerMenu('07-player-menu-native');
      await tester.tap(await playerControl('横竖屏切换'));
      await frames(8);
      final size = MediaQuery.sizeOf(tester.element(find.byType(PlayerPage)));
      expect(size.width, greaterThan(size.height));
      await playerControl('更多播放设置');
      await capture('11-player-landscape-native', 2);
      await checkPlayerMenu('12-menu-landscape-native');
      await tester.tap(await playerControl('关闭播放'));
      await frames(12);
      expect(find.byType(PlayerPage), findsNothing);
      expect(
        app.userData.values.any(
          (v) => (v['PlaybackPositionTicks'] as num? ?? 0) > 50000000,
        ),
        true,
      );
      await capture('08-resume-updated');
      final events =
          jsonDecode(
                (await http.get(
                  Uri.parse('http://127.0.0.1:5277/fixture/events'),
                )).body,
              )
              as List;
      expect(events.where((e) => e['kind'] == 'media'), isNotEmpty);
      for (
        var i = 0;
        i < 30 && !events.any((e) => e['path'] == '/Sessions/Playing/Stopped');
        i++
      ) {
        await frames(2);
      }
      final finalEvents =
          jsonDecode(
                (await http.get(
                  Uri.parse('http://127.0.0.1:5277/fixture/events'),
                )).body,
              )
              as List;
      expect(
        finalEvents.where((e) => e['path'] == '/Sessions/Playing'),
        isNotEmpty,
      );
      expect(
        finalEvents.where(
          (e) =>
              e['path'] == '/Sessions/Playing/Stopped' &&
              (e['position'] as num? ?? 0) > 0,
        ),
        isNotEmpty,
      );
      // "View all" must request the complete collection rather than repackage
      // the twelve preview cards already loaded by the detail page.
      await tester.scrollUntilVisible(
        find.text('类似作品'),
        450,
        scrollable: find
            .descendant(
              of: find.byType(DetailPage),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      final allSimilar = find.descendant(
        of: find.widgetWithText(Row, '类似作品').first,
        matching: find.widgetWithText(TextButton, '查看全部'),
      );
      await Scrollable.ensureVisible(tester.element(allSimilar), alignment: .5);
      await frames(2);
      await tester.tap(allSimilar.hitTestable());
      await waitFor(find.byType(BrowsePage));
      await waitFor(find.text('72 项'));
      expect(
        tester
            .widget<Ambient>(
              find
                  .descendant(
                    of: find.byType(BrowsePage),
                    matching: find.byType(Ambient),
                  )
                  .first,
            )
            .image,
        isNotNull,
      );
      await capture('20-detail-full-collection');
      final collectionScroll = find
          .descendant(
            of: find.byType(BrowsePage),
            matching: find.byType(CustomScrollView),
          )
          .first;
      for (var i = 0; i < 26 && find.text('远方的故事 74').evaluate().isEmpty; i++) {
        await tester.drag(collectionScroll, const Offset(0, -650));
        await frames(2);
      }
      expect(find.text('远方的故事 74'), findsWidgets);
      final collectionEvents =
          jsonDecode(
                (await http.get(
                  Uri.parse('http://127.0.0.1:5277/fixture/events'),
                )).body,
              )
              as List;
      expect(
        collectionEvents.where(
          (e) =>
              '${e['path']}'.endsWith('/Similar') &&
              e['params']['Limit'] == null,
        ),
        isNotEmpty,
      );
      await tester.tap(find.byType(BackButton).last);
      await frames();
      await tester.tap(find.byType(BackButton).last);
      await frames();
      // The Duo's vertical bar presents only the icon.
      await tester.tap(find.byIcon(CupertinoIcons.gear).hitTestable().last);
      await frames();
      await capture('09-settings-native');
      await tester.ensureVisible(find.text('弹幕'));
      await frames();
      await tester.tap(find.text('弹幕').hitTestable());
      await frames();
      expect(find.text('启用弹幕'), findsOneWidget);
      await capture('10-danmaku-settings-native');
      expect(tester.takeException(), isNull);
    },
    timeout: const Timeout(Duration(minutes: 8)),
  );
}
