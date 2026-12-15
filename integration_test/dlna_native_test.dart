import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/player/player_page.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/player/status_overlay.dart';
import 'package:jellume/player/transport_controls.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/theme.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'dlna_fixture.dart';

const fixturePort = int.fromEnvironment(
  'JELLUME_FIXTURE_PORT',
  defaultValue: 5277,
);
const server = Server(
  id: 'dlna-fixture',
  name: 'Fixture',
  address: 'http://127.0.0.1:$fixturePort/proxy',
  protocol: 'jellyfin',
  userId: 'fixture-user',
  userName: 'fixture',
  token: 'synthetic-token',
  deviceId: 'dlna-test',
);

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('landscape DLNA discovery, retry, playback handoff and stop', (
    tester,
  ) async {
    MediaKit.ensureInitialized();
    await Glass.initialize();
    final tv = await FixtureRenderer.start();
    addTearDown(tv.close);
    final app = AppState(await SharedPreferences.getInstance());
    app.servers = [server];
    app.activeId = server.id;
    app.settings = {
      ...AppState.defaults,
      'autoHideControlsSeconds': 0,
      'autoFullscreenOnPlay': false,
    };
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      app.dispose();
    });
    final item = await app.api(server).item('episode-0', RequestScope());
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: MaterialApp(
          theme: createAppTheme(const Color(0xff007aff), Brightness.light),
          home: const SizedBox.shrink(),
          initialRoute: '/player',
          routes: {
            '/player': (_) => PlayerPage(
              server: server,
              item: item,
              discoverRenderers: tv.discover,
            ),
          },
        ),
      ),
    );
    final dynamic page = tester.state(find.byType(PlayerPage));
    final session = page.session as PlaybackSession;
    Finder button(String label) =>
        find.byWidgetPredicate((w) => w is IconButton && w.tooltip == label);
    Future<void> wait(bool Function() ready, {String? stage}) async {
      for (int i = 0; i < 200 && !ready(); i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      if (ready()) return;
      final state = session.player.state;
      fail(
        '${stage ?? 'DLNA wait'} timed out: '
        'castButtons=${button('DLNA 投屏').evaluate().length}, '
        'casting=${page.casting != null}, controls=${page.controls}, '
        'size=${tester.view.physicalSize}, compact=${page.playbackWindow.compact}, '
        'position=${state.position}, duration=${state.duration}, '
        'playing=${state.playing}, buffering=${state.buffering}, '
        'lastPosition=${session.lastPosition}, '
        'reportTicks=${session.reportBody()['PositionTicks']}, '
        'tv=${tv.position}, recentCommands=${tv.commands.reversed.take(8)}',
      );
    }

    // Native seeks can land just before a whole second in the 24 fps fixture.
    const fps = 24;
    const ticksPerSecond = 10000000;
    bool atNativePosition(int seconds) =>
        (session.player.state.position - Duration(seconds: seconds))
            .abs()
            .inMicroseconds <=
        Duration.microsecondsPerSecond ~/ fps;

    Future<void> waitForReturn(int seconds) async {
      await wait(
        () =>
            button('DLNA 投屏').evaluate().isNotEmpty &&
            atNativePosition(seconds),
        stage: 'Return from TV at ${seconds}s',
      );
      expect(button('DLNA 投屏'), findsOneWidget);
      expect(session.player.state.playing, isFalse);
      expect(
        session.reportBody()['PositionTicks'],
        closeTo(seconds * ticksPerSecond, ticksPerSecond ~/ fps),
      );
      expect(session.reportBody()['IsPaused'], true);
    }

    var converted = false;
    Future<void> capture(String name) async {
      if (defaultTargetPlatform == TargetPlatform.android && !converted) {
        await binding.convertFlutterSurfaceToImage();
        converted = true;
      }
      await tester.pump();
      const prefix = String.fromEnvironment(
        'CAPTURE_PREFIX',
        defaultValue: 'dlna',
      );
      await binding.takeScreenshot('$prefix-$name');
    }

    bool visible(String text) => find.text(text).evaluate().isNotEmpty;
    await wait(
      () => session.ready && session.player.state.position.inSeconds > 0,
    );
    final cast = find.descendant(
      of: find.byType(PlaybackStatusBadge),
      matching: button('DLNA 投屏'),
    );
    expect(cast.hitTestable(), findsOneWidget);
    await capture('portrait');
    await tester.tap(button('横竖屏切换'));
    await wait(
      () =>
          MediaQuery.orientationOf(tester.element(find.byType(PlayerPage))) ==
          Orientation.landscape,
    );
    expect(cast.hitTestable(), findsOneWidget);
    expect(button('DLNA 投屏'), findsOneWidget);
    final buttons = find.descendant(
      of: find.byType(PlaybackTransportControls),
      matching: find.byType(IconButton),
    );
    expect(
      tester
          .widgetList<IconButton>(buttons)
          .map((w) => w.tooltip)
          .toList()
          .reversed
          .take(2),
      ['横竖屏切换', '更多播放设置'],
    );
    await capture('toolbar');

    await app.setSetting('danmakuInMenu', true);
    await app.setSetting('subtitlesInMenu', true);
    await tester.pump();
    for (final label in ['弹幕', '字幕']) {
      expect(button(label), findsNothing);
    }
    await tester.tap(button('更多播放设置'));
    await tester.pump(const Duration(milliseconds: 400));
    await wait(() => visible('弹幕'));
    expect(find.text('DLNA 投屏'), findsNothing);
    expect(find.text('字幕'), findsOneWidget);
    await tester.tap(find.text('弹幕'));
    await wait(() => app.flag('danmakuEnabled'));
    await tester.pump();
    await tester.tap(find.text('弹幕'));
    await wait(() => !app.flag('danmakuEnabled'));
    await tester.tap(find.text('字幕'));
    await wait(() => visible('搜索字幕'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(button('关闭'));
    await wait(() => visible('弹幕'));
    expect(find.text('DLNA 投屏'), findsNothing);
    await tester.pump(const Duration(milliseconds: 400));
    await capture('menu');
    tv.advertise = false;
    await tester.tap(button('关闭'));
    await tester.pump(const Duration(milliseconds: 450));
    await tester.tap(cast);
    await wait(() => visible('未找到电视。请连接同一 Wi-Fi，并在电视上开启 DLNA。'));
    tv.advertise = true;
    tv.rejectPlay = true;
    await tester.tap(find.text('重新搜索'));
    await wait(() => visible('Fixture TV'));
    expect(find.text('Fixture TV'), findsOneWidget);
    await tester.tap(find.text('Fixture TV'));
    await wait(() => visible('返回播放器'));
    expect(find.textContaining('Play / HTTP 500 / UPnP 701'), findsOneWidget);
    expect(session.player.state.playing, true);
    await tester.tap(find.text('返回播放器'));
    await tester.pump(const Duration(milliseconds: 450));

    // Acknowledge the first seek without applying it, like a decoder that
    // isn't prepared yet. The controller must verify and retry the jump.
    await session.player.pause();
    await session.seek(const Duration(seconds: 18));
    await wait(() => atNativePosition(18), stage: 'Native seek to 18s');
    tv.rejectPlay = false;
    await tester.tap(button('DLNA 投屏'));
    await wait(() => visible('Fixture TV') && visible('重新搜索'));
    await capture('devices');
    await tester.tap(find.text('Fixture TV'));
    await wait(() => visible('正在投屏到 Fixture TV') && !visible('Fixture TV'));
    await capture('connected');
    expect(tv.rangeStatus, 206);
    expect(tv.media!.query, isEmpty);
    expect(session.player.state.playing, false);
    expect(tv.position, '00:00:18');
    expect(tv.seeks, greaterThanOrEqualTo(2));
    tv.position = '00:00:29';
    await wait(() => session.lastPosition.inSeconds == 29);
    expect(session.reportBody()['IsPaused'], false);
    tv.position = '00:00:38';
    final beforeStop = tv.commands.length;
    await tester.tap(find.text('结束投屏'));
    await wait(() => tv.commands.last == 'Stop');
    expect(
      tv.commands.skip(beforeStop),
      containsAllInOrder(['GetPositionInfo', 'Stop']),
    );
    await waitForReturn(38);

    // Exiting with the TV remote clears its clock. Keep the last confirmed
    // timestamp rather than resetting the paused phone player to zero.
    await tester.tap(button('DLNA 投屏'));
    await wait(() => visible('Fixture TV'));
    await tester.tap(find.text('Fixture TV'));
    await wait(() => visible('正在投屏到 Fixture TV'));
    tv.position = '00:00:44';
    await wait(() => session.lastPosition.inSeconds == 44);
    tv.position = '00:00:00';
    tv.stoppedOnTv = true;
    await waitForReturn(44);
    // Leave the player using system back while casting. The final TV position
    // must reach the session stop report even if the poll has not run yet.
    tv.stoppedOnTv = false;
    await tester.tap(button('DLNA 投屏'));
    await wait(() => visible('Fixture TV'));
    await tester.tap(find.text('Fixture TV'));
    await wait(() => visible('正在投屏到 Fixture TV'));
    tv.position = '00:00:49';
    await page.exit();
    expect(app.current(server, item).positionTicks, 490000000);
  });

  testWidgets('landscape TV playback has no DLNA casting controls', (
    tester,
  ) async {
    MediaKit.ensureInitialized();
    await Glass.initialize();
    tester.view.physicalSize = const Size(1920, 1080);
    addTearDown(tester.view.resetPhysicalSize);
    final app = AppState(await SharedPreferences.getInstance())
      ..servers = [server]
      ..activeId = server.id;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      app.dispose();
    });
    final item = await app.api(server).item('episode-0', RequestScope());
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: TvMode(
          enabled: true,
          child: MaterialApp(
            home: const SizedBox.shrink(),
            initialRoute: '/player',
            routes: {'/player': (_) => PlayerPage(server: server, item: item)},
          ),
        ),
      ),
    );
    final dynamic page = tester.state(find.byType(PlayerPage));
    final session = page.session as PlaybackSession;
    for (var i = 0; i < 200 && !session.ready; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(session.ready, isTrue);
    await session.video.waitUntilFirstFrameRendered.timeout(
      const Duration(seconds: 20),
    );
    await tester.pump();
    final row = find.byType(PlaybackTransportControls);
    final screenFocus = FocusManager.instance.primaryFocus;
    expect(screenFocus, isNotNull);
    expect(row, findsNothing);
    for (final key in [
      LogicalKeyboardKey.arrowDown,
      LogicalKeyboardKey.arrowUp,
    ]) {
      await tester.sendKeyEvent(key, platform: 'android');
      await tester.pump();
      await tester.pump();
      expect(row, findsOneWidget);
      expect(find.byType(PlaybackTopBar), findsOneWidget);
      expect(find.byTooltip('关闭播放'), findsOneWidget);
      expect(find.byTooltip('更多播放设置'), findsOneWidget);
      expect(find.byTooltip('DLNA 投屏'), findsNothing);
      final playFocus = tester
          .widget<PlaybackTransportControls>(row)
          .playPauseFocusNode!;
      expect(playFocus.hasPrimaryFocus, isTrue);
      await tester.sendKeyEvent(
        LogicalKeyboardKey.arrowRight,
        platform: 'android',
      );
      await tester.pump();
      expect(playFocus.hasPrimaryFocus, isFalse);
      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(row, findsNothing);
      expect(find.byType(PlayerPage), findsOneWidget);
      expect(FocusManager.instance.primaryFocus, same(screenFocus));
    }
    // With controls hidden, Back exits the player instead of hiding the row.
    await tester.binding.handlePopRoute();
    for (
      var i = 0;
      i < 200 && find.byType(PlayerPage).evaluate().isNotEmpty;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(session.closed, isTrue);
    expect(find.byType(PlayerPage), findsNothing);
  });
}
