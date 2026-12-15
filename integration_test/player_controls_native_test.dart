import 'dart:convert';
import 'package:jellume/player/volume.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:screen_brightness/screen_brightness.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/player/brightness.dart';
import 'package:jellume/player/gesture_surface.dart';
import 'package:jellume/player/player_page.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/player/transport_controls.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/playback_glass.dart';
import 'package:jellume/ui/theme.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'native playback switching, gesture levels, resume and pending-session cancellation',
    (tester) async {
      MediaKit.ensureInitialized();
      await Glass.initialize();
      final app = AppState(await SharedPreferences.getInstance());
      const accent = Color(0xff007aff);
      const fixturePort = int.fromEnvironment(
        'JELLUME_FIXTURE_PORT',
        defaultValue: 5277,
      );
      const fixtureOrigin = 'http://127.0.0.1:$fixturePort';
      const server = Server(
        id: 'player-fixture',
        name: '合成播放器测试',
        address: '$fixtureOrigin/proxy',
        protocol: 'jellyfin',
        userId: 'fixture-user',
        userName: 'fixture',
        token: 'synthetic-token',
        deviceId: 'player-fixture',
      );
      app.servers = [server];
      app.activeId = server.id;
      app.settings = {
        ...AppState.defaults,
        'autoHideControlsSeconds': 0,
        'rewindSeconds': 5,
        'forwardSeconds': 20,
      };
      final nativeVolume = SystemVolumeDevice();
      final testSystemVolume =
          defaultTargetPlatform == TargetPlatform.android ||
          const bool.fromEnvironment('SYSTEM_VOLUME_DEVICE');
      final originalVolume = testSystemVolume
          ? await nativeVolume.read()
          : null;
      final nativeBrightness = ApplicationBrightnessDevice();
      final originalBrightness = await nativeBrightness.read();
      final originalOverride = await nativeBrightness.hasOverride();
      final brightnessChanges = <double>[];
      final brightnessSubscription = ScreenBrightness
          .instance
          .onApplicationScreenBrightnessChanged
          .listen(brightnessChanges.add);
      await nativeBrightness.set(.4);
      final entryBrightness = await nativeBrightness.read();
      final base = Uri.parse(fixtureOrigin);
      Future<void> control(Map<String, dynamic> values) async {
        await http.post(
          base.resolve('/fixture/control'),
          body: jsonEncode(values),
        );
      }

      Future<List<dynamic>> events() async =>
          jsonDecode((await http.get(base.resolve('/fixture/events'))).body)
              as List;
      addTearDown(() async {
        if (originalVolume != null) await nativeVolume.set(originalVolume);
        await tester.pumpWidget(const SizedBox.shrink());
        await brightnessSubscription.cancel();
        await control({'delayPlaybackInfo': 0});
        if (originalOverride) {
          await nativeBrightness.set(originalBrightness);
        } else {
          await nativeBrightness.reset();
        }
        app.dispose();
      });
      await http.get(base.resolve('/fixture/reset'));
      final initial = await app.api(server).item('episode-0', RequestScope());
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: MaterialApp(
            theme: createAppTheme(accent, Brightness.light),
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: FilledButton(
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) =>
                            PlayerPage(server: server, item: initial),
                      ),
                    ),
                    child: const Text('打开合成视频'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      Future<void> wait(bool Function() predicate) async {
        for (var i = 0; i < 150 && !predicate(); i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(predicate(), true);
      }

      dynamic page() => tester.state(find.byType(PlayerPage));
      PlaybackSession session() => page().session as PlaybackSession;
      Orientation playerOrientation() =>
          MediaQuery.orientationOf(tester.element(find.byType(PlayerPage)));
      Finder button(String title) =>
          find.byWidgetPredicate((w) => w is IconButton && w.tooltip == title);
      void expectBufferedTrack() {
        final state = session().player.state;
        final slider = tester.widget<Slider>(find.byType(Slider));
        final duration = state.duration.inMilliseconds.toDouble();
        expect(
          slider.secondaryTrackValue,
          duration <= 0
              ? 0
              : state.buffer.inMilliseconds.toDouble().clamp(0, duration),
        );
        expect(slider.activeColor!.b, greaterThan(slider.activeColor!.r));
        expect(
          slider.secondaryActiveColor!.withValues(alpha: 1),
          slider.activeColor,
        );
        expect(slider.secondaryActiveColor!.a, lessThan(slider.activeColor!.a));
        expect(
          slider.secondaryActiveColor!.a,
          greaterThan(slider.inactiveColor!.a),
        );
      }

      var surfaceConverted = false;
      Future<void> capture(String name) async {
        if (defaultTargetPlatform == TargetPlatform.android &&
            !surfaceConverted) {
          await binding.convertFlutterSurfaceToImage();
          surfaceConverted = true;
        }
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 350)),
        );
        const prefix = String.fromEnvironment(
          'CAPTURE_PREFIX',
          defaultValue: 'single-row',
        );
        await binding.takeScreenshot('$prefix-$name');
      }

      void expectSingleRow() {
        final buttons = find.descendant(
          of: find.byType(PlaybackTransportControls),
          matching: find.byType(IconButton),
        );
        final centers = buttons
            .evaluate()
            .map((e) => tester.getCenter(find.byWidget(e.widget)).dy)
            .toList();
        expect(centers, isNotEmpty);
        expect(centers.every((y) => (y - centers.first).abs() < .1), true);
        expect(
          tester.getSize(find.byType(PlaybackTransportControls)).height,
          48,
        );
      }

      await tester.tap(find.text('打开合成视频'));
      await wait(
        () =>
            find.byType(PlayerPage).evaluate().isNotEmpty &&
            session().ready &&
            session().hasValidPosition,
      );
      await wait(
        () => tester.widget<IconButton>(button('下一个视频')).onPressed != null,
      );
      expect(tester.widget<IconButton>(button('上一个视频')).onPressed, isNull);
      expectSingleRow();
      final first = session();
      final logoUrl = app.api(server).artwork(initial, 'Logo');
      final logo = find.byWidgetPredicate((w) => w is Artwork && w.url == logoUrl);
      final decodedLogo = find.descendant(
        of: logo,
        matching: find.byWidgetPredicate(
          (w) => w is RawImage && w.image != null,
        ),
      );
      await wait(() => decodedLogo.evaluate().isNotEmpty);
      expect(find.text(initial.displayTitle), findsNothing);
      await first.seek(const Duration(seconds: 12));
      await first.player.pause();
      await first.seek(const Duration(seconds: 20));
      await wait(
        () => (first.player.state.position.inMilliseconds - 20000).abs() < 600,
      );
      await wait(() => first.player.state.buffer > first.player.state.position);
      expectBufferedTrack();

      final gestureArea = tester.getRect(find.byType(PlaybackGestureSurface));
      await first.player.setRate(1.25);
      await first.player.play();
      await wait(() => first.player.state.playing);
      for (final (fraction, rate, label) in [
        (.75, 2.0, '2.0x'),
        (.25, .5, '0.5x'),
      ]) {
        final indicator = find.text(label);
        expect(indicator, findsNothing);
        final pointer = await tester.startGesture(
          Offset(
            gestureArea.left + gestureArea.width * fraction,
            gestureArea.center.dy,
          ),
        );
        await wait(
          () =>
              first.player.state.rate == rate &&
              indicator.evaluate().isNotEmpty,
        );
        expect(
          tester.getCenter(indicator).dx,
          closeTo(gestureArea.center.dx, 1),
        );
        expect(tester.getCenter(indicator).dy, lessThan(gestureArea.center.dy));
        await capture('hold-speed-$label');
        if (fraction > .5) {
          await pointer.up();
        } else {
          await pointer.cancel();
        }
        await wait(
          () => first.player.state.rate == 1.25 && indicator.evaluate().isEmpty,
        );
        expect(first.player.state.playing, true);
      }
      await first.player.pause();
      await first.player.setRate(1);
      await first.seek(const Duration(seconds: 20));
      await wait(
        () => (first.player.state.position.inMilliseconds - 20000).abs() < 600,
      );

      void expectPlainTransportIcon(String label) {
        final control = button(label);
        expect(tester.getSize(control), const Size.square(48));
        expect(
          find.descendant(
            of: control,
            matching: find.byWidgetPredicate(
              (widget) => switch (widget) {
                DecoratedBox(
                  decoration: BoxDecoration(shape: BoxShape.circle),
                ) =>
                  true,
                _ => false,
              },
            ),
          ),
          findsNothing,
        );
      }

      expectPlainTransportIcon('播放');
      expect(
        find.descendant(
          of: find.byType(PlaybackTransportControls),
          matching: find.byType(PlaybackGlass),
        ),
        findsOneWidget,
      );
      expect(
        find.ancestor(
          of: find.byType(Slider),
          matching: find.byType(PlaybackGlass),
        ),
        findsNothing,
      );
      expect(
        SliderTheme.of(tester.element(find.byType(Slider))).thumbColor,
        isNull,
      );
      app.settings['showSkipButtons'] = true;
      page().update();
      await tester.pump();
      expect(button('横竖屏切换').hitTestable(), findsOneWidget);
      await capture('player-buffered-progress-portrait');
      final frameBefore = await first.player.screenshot(format: null);
      expect(frameBefore, isNotNull);
      expect(frameBefore, isNotEmpty);
      // mpv can report the new timestamp before the decoder presents a frame.
      Future<Uint8List> changedFrame(Uint8List previous) async {
        for (var i = 0; i < 30; i++) {
          final frame = await first.player.screenshot(format: null);
          if (frame != null &&
              frame.isNotEmpty &&
              !listEquals(previous, frame)) {
            return frame;
          }
          await tester.pump(const Duration(milliseconds: 50));
        }
        throw TestFailure('Seek did not produce a different decoded frame');
      }

      final seekArea = tester.getRect(find.byType(PlaybackGestureSurface));
      final seekPointer = await tester.startGesture(
        Offset(seekArea.left + seekArea.width * .35, seekArea.center.dy),
      );
      await seekPointer.moveBy(Offset(seekArea.width * .1, 0));
      await wait(() => first.player.state.position.inSeconds >= 31);
      expect(find.text('+12 秒'), findsOneWidget);
      final frameForward = await changedFrame(frameBefore!);
      expect(first.player.state.playing, false);
      await capture('swipe-seek-live-forward');
      await seekPointer.moveBy(Offset(-seekArea.width * .2, 0));
      await wait(() => first.player.state.position.inSeconds < 10);
      expect(find.text('-12 秒'), findsOneWidget);
      await changedFrame(frameForward);
      await capture('swipe-seek-live-backward');
      await seekPointer.up();
      await wait(() => page().gestureDragging == false);
      expect(first.player.state.playing, false);

      app.settings['swipeSeekSecondsPerScreen'] = 60;
      page().update();
      await tester.pump();
      await first.seek(const Duration(seconds: 20));
      await wait(
        () => (first.player.state.position.inMilliseconds - 20000).abs() < 600,
      );
      final sensitivePointer = await tester.startGesture(
        Offset(seekArea.left + seekArea.width * .35, seekArea.center.dy),
      );
      await sensitivePointer.moveBy(Offset(seekArea.width * .1, 0));
      await wait(
        () => (first.player.state.position.inMilliseconds - 26000).abs() < 600,
      );
      expect(find.text('+6 秒'), findsOneWidget);
      await capture('swipe-seek-sensitivity');
      await sensitivePointer.up();
      await wait(() => page().gestureDragging == false);
      app.settings['swipeSeekSecondsPerScreen'] = 120;
      page().update();
      await first.seek(const Duration(seconds: 12));
      await first.player.play();
      final area = tester.getRect(find.byType(PlaybackGestureSurface));
      await tester.dragFrom(
        Offset(area.left + area.width * .25, area.center.dy),
        Offset(0, -area.height * .2),
      );
      await tester.pump(const Duration(milliseconds: 150));
      expect(await nativeBrightness.hasOverride(), true);
      expect(brightnessChanges.last, greaterThan(entryBrightness));
      expect(find.textContaining('亮度 '), findsOneWidget);
      await capture('player-gesture-brightness');
      if (testSystemVolume) await nativeVolume.set(40);
      await tester.dragFrom(
        Offset(area.left + area.width * .75, area.center.dy),
        Offset(0, area.height * .2),
      );
      await tester.pump(const Duration(milliseconds: 150));
      expect(first.player.state.volume, 100);
      expectPlainTransportIcon('暂停');
      final adjustedVolume = testSystemVolume ? await nativeVolume.read() : 0.0;
      if (testSystemVolume) expect(adjustedVolume, lessThan(40));
      expect(find.textContaining('音量 '), findsOneWidget);
      await capture('player-gesture-volume');
      await tester.tap(button('横竖屏切换'));
      await wait(() => playerOrientation() == Orientation.landscape);
      app.settings['showSkipButtons'] = false;
      page().update();
      await tester.pump();
      final landscapeArea = tester.getRect(find.byType(PlaybackGestureSurface));
      expect(
        tester.getCenter(find.byType(PlaybackTransportControls)).dx,
        closeTo(landscapeArea.center.dx, .1),
      );
      await capture('player-switch-landscape');
      await tester.tap(button('更多播放设置'));
      final menuTitle = find.text('播放设置');
      // The title is built before the drawer has slid in and the player
      // controls have finished fading out. Pump frames until both settle.
      Future<void> waitForDrawer(Finder title) => wait(
        () =>
            title.evaluate().isNotEmpty &&
            ModalRoute.of(tester.element(title))?.animation?.isCompleted ==
                true &&
            find.byType(PlaybackTransportControls).evaluate().isEmpty,
      );
      await waitForDrawer(menuTitle);
      expect(
        find.ancestor(of: menuTitle, matching: find.byType(PlaybackGlass)),
        findsOneWidget,
      );
      expect(
        Theme.of(tester.element(menuTitle)).colorScheme.surfaceTint,
        accent,
      );
      await capture('player-settings-landscape');
      expect(find.byType(PlaybackTransportControls), findsNothing);
      final drawer = find.ancestor(
        of: menuTitle,
        matching: find.byType(PlaybackGlass),
      );
      expect(tester.getSize(drawer).width, lessThan(landscapeArea.width * .6));
      await tester.tap(find.byKey(const ValueKey('playback-speed')));
      await waitForDrawer(find.text('播放速度'));
      await capture('player-speed-landscape');
      expect(menuTitle, findsNothing);
      await tester.tap(button('关闭'));
      await wait(() => menuTitle.evaluate().isNotEmpty);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(button('关闭'));
      await wait(() => menuTitle.evaluate().isEmpty);
      expectSingleRow();
      expectBufferedTrack();
      await first.player.pause();
      await first.seek(const Duration(seconds: 20));
      await wait(
        () => (first.player.state.position.inMilliseconds - 20000).abs() < 600,
      );
      app.settings['showSkipButtons'] = true;
      page().update();
      await tester.pump();
      await tester.tap(button('快退 5 秒'));
      await wait(() => (first.player.state.position.inMilliseconds - 15000).abs() < 600);
      await tester.tap(button('快进 20 秒'));
      await wait(() => (first.player.state.position.inMilliseconds - 35000).abs() < 600);
      app.settings['showSkipButtons'] = false;
      page().update();
      await first.seek(const Duration(seconds: 20));
      await wait(() => (first.player.state.position.inMilliseconds - 20000).abs() < 600);
      final landscapePointer = await tester.startGesture(
        Offset(
          landscapeArea.left + landscapeArea.width * .35,
          landscapeArea.center.dy,
        ),
      );
      await landscapePointer.moveBy(Offset(landscapeArea.width * .1, 0));
      await wait(() => first.player.state.position.inSeconds >= 31);
      expect(find.text('+12 秒'), findsOneWidget);
      await capture('swipe-seek-landscape');
      // Replacing the media while a drag is active must cancel its queued seeks.
      final next = tester.widget<IconButton>(button('下一个视频')).onPressed!;
      next();
      next(); // Two calls in one turn must share the switch lock.
      await landscapePointer.up();
      await wait(
        () =>
            session() != first && session().ready && session().hasValidPosition,
      );
      expect(first.closed, true);
      expect(session().item.id, 'episode-1');
      expect(logo, findsNothing);
      expect(find.text(session().item.displayTitle), findsNothing);
      expectBufferedTrack();
      expect(session().player.state.position.inSeconds, lessThan(10));
      expect(session().player.state.volume, 100);
      if (testSystemVolume) {
        expect(await nativeVolume.read(), closeTo(adjustedVolume, .1));
      }
      expect(playerOrientation(), Orientation.landscape);
      expect(page().brightness, isNotNull);
      expect(tester.widget<IconButton>(button('上一个视频')).onPressed, isNotNull);
      expect(
        (await events()).where(
          (e) => e['path'] == '/Items/episode-2/PlaybackInfo',
        ),
        isEmpty,
      );
      await capture('player-switch-next');
      await tester.tap(button('上一个视频'));
      await wait(
        () =>
            session().item.id == 'episode-0' &&
            session().ready &&
            session().hasValidPosition,
      );
      expect(session().lastPosition.inSeconds, greaterThanOrEqualTo(12));
      final stopped = (await events())
          .where(
            (e) =>
                e['path'] == '/Sessions/Playing/Stopped' &&
                e['itemId'] == 'episode-0',
          )
          .toList();
      expect(stopped.length, 1);
      expect(stopped.single['position'], greaterThanOrEqualTo(120000000));

      await control({'delayPlaybackInfo': 1800});
      await tester.tap(button('下一个视频'));
      // The new session is assigned before the previous player has stopped
      // and the transport buttons have been mounted again.
      await wait(
        () =>
            session().item.id == 'episode-1' &&
            button('下一个视频').hitTestable().evaluate().isNotEmpty,
      );
      final pending = session();
      await tester.tap(button('下一个视频'));
      await wait(() => session().item.id == 'episode-2');
      expect(pending.closed, true);
      expect(pending.scope.cancelled, true);
      await wait(() => session().ready && session().hasValidPosition);
      expect(pending.ready, false);
      expect(session().error, isNull);
      expect(session().item.id, 'episode-2');
      await control({'delayPlaybackInfo': 0});
      await tester.tap(button('关闭播放'));
      await wait(() => find.byType(PlayerPage).evaluate().isEmpty);
      expect(await nativeBrightness.read(), closeTo(entryBrightness, .01));
      expect(tester.takeException(), isNull);

      // A supplied two-item queue must also disable Next at its final video.
      final tail = await app.api(server).item('episode-1', RequestScope());
      final context = tester.element(find.text('打开合成视频'));
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) =>
              PlayerPage(server: server, item: tail, queue: [initial, tail]),
        ),
      );
      await wait(
        () =>
            find.byType(PlayerPage).evaluate().isNotEmpty &&
            session().ready &&
            session().hasValidPosition,
      );
      expect(tester.widget<IconButton>(button('下一个视频')).onPressed, isNull);
      expect(tester.widget<IconButton>(button('上一个视频')).onPressed, isNotNull);
      await tester.tap(button('关闭播放'));
      await wait(() => find.byType(PlayerPage).evaluate().isEmpty);
      expect(tester.takeException(), isNull);

      // Even a transcode closed before its first valid position needs cleanup.
      final early = PlaybackSession(app: app, server: server, item: initial)
        ..transcode = true
        ..playSessionId = 'early-fixture-transcode';
      // media_kit attaches the video controller in a post-frame callback.
      await tester.pump();
      await Future.wait([early.stop(), early.stop()]);
      early.dispose();
      var cleanup = <dynamic>[];
      for (var i = 0; i < 50 && cleanup.isEmpty; i++) {
        cleanup = (await events())
            .where(
              (e) =>
                  e['path'] == '/Videos/ActiveEncodings' &&
                  e['params']['PlaySessionId'] == 'early-fixture-transcode',
            )
            .toList();
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(cleanup.length, 1);
    },
  );
}
