import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/player/gesture_surface.dart';
import 'package:jellume/player/player_page.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/player/volume.dart';
import 'package:jellume/ui/components.dart';

// Use tool/run_system_volume_test.py, which installs only the isolated test APK
// and supplies real volume keys / notification and control-center swipes.
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'system media volume, hardware keys, slider and top-edge dead zone',
    (tester) async {
      expect(Platform.isAndroid, true);
      MediaKit.ensureInitialized();
      final native = SystemVolumeDevice();
      final original = await native.read();
      final host = await HttpServer.bind(InternetAddress.loopbackIPv4, 5280);
      String? stage;
      Completer<void>? finished;
      host.listen((request) async {
        if (request.method == 'POST' && request.uri.path == '/done') {
          if (finished?.isCompleted == false) finished!.complete();
        }
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({'stage': stage}));
        await request.response.close();
      });
      final app = AppState(await SharedPreferences.getInstance());
      const server = Server(
        id: 'system-volume',
        name: 'Synthetic player',
        address: 'http://127.0.0.1:5277/proxy',
        protocol: 'jellyfin',
        userId: 'fixture-user',
        userName: 'fixture',
        token: 'synthetic-token',
        deviceId: 'system-volume',
      );
      app.servers = [server];
      app.activeId = server.id;
      app.settings = {...AppState.defaults, 'autoHideControlsSeconds': 0};
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await native.set(original);
        await host.close(force: true);
        app.dispose();
      });
      await native.set(30);
      final first = await app.api(server).item('episode-0', RequestScope());
      final second = await app.api(server).item('episode-1', RequestScope());
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => PlayerPage(
                        server: server,
                        item: first,
                        queue: [first, second],
                      ),
                    ),
                  ),
                  child: const Text('Open synthetic player'),
                ),
              ),
            ),
          ),
        ),
      );
      Future<void> wait(bool Function() condition) async {
        for (var i = 0; i < 200 && !condition(); i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(condition(), true);
      }

      dynamic page() => tester.state(find.byType(PlayerPage));
      PlaybackSession session() => page().session as PlaybackSession;
      PlaybackVolume volume() => page().volume as PlaybackVolume;
      final slider = find.byKey(const ValueKey('system-volume-slider'));
      Future<void> openVolume() async {
        final more = find
            .byWidgetPredicate((w) => w is IconButton && w.tooltip == '更多播放设置')
            .hitTestable();
        if (more.evaluate().isEmpty) {
          await tester.tap(find.byType(PlaybackGestureSurface));
          await wait(() => more.evaluate().isNotEmpty);
        }
        await tester.tap(more);
        await tester.pumpAndSettle();
        await tester.ensureVisible(slider);
        await tester.pumpAndSettle();
        expect(slider.hitTestable(), findsOneWidget);
      }

      Future<void> external(String name) async {
        finished = Completer<void>();
        stage = name;
        await wait(() => finished!.isCompleted);
        stage = null;
      }

      await tester.tap(find.text('Open synthetic player'));
      await wait(
        () =>
            find.byType(PlayerPage).evaluate().isNotEmpty &&
            session().ready &&
            volume().value != null,
      );
      await session().player.pause();
      expect(session().player.state.volume, 100);
      await openVolume();
      expect(tester.widget<Slider>(slider).max, 100);
      final beforeSlider = await native.read();
      await tester.drag(slider, const Offset(55, 0));
      await tester.pump(const Duration(milliseconds: 500));
      expect(await native.read(), greaterThan(beforeSlider));
      expect(
        tester.widget<Slider>(slider).value,
        closeTo(await native.read(), .1),
      );
      final beforeKeys = await native.read();
      await external('hardware-volume-down');
      debugPrint(
        'SYSTEM_VOLUME_KEY before=$beforeKeys cached=${volume().value} actual=${await native.read()} error=${volume().error} lifecycle=${binding.lifecycleState}',
      );
      await wait(() => volume().value! < beforeKeys);
      expect(
        tester.widget<Slider>(slider).value,
        closeTo(await native.read(), .1),
      );
      Navigator.of(tester.element(find.byType(PlayerPage))).pop();
      await tester.pumpAndSettle();
      for (final landscape in [false, true]) {
        if (landscape) {
          await page().fullscreen();
          await wait(
            () =>
                tester.getSize(find.byType(PlaybackGestureSurface)).width >
                tester.getSize(find.byType(PlaybackGestureSurface)).height,
          );
        }
        page().controls = false;
        page().update();
        await tester.pumpAndSettle();
        final surface = find.byType(PlaybackGestureSurface);
        final rect = tester.getRect(surface);
        final inset = math.max(
          64.0,
          MediaQuery.viewPaddingOf(tester.element(surface)).top + 32.0,
        );
        final beforeDeadZone = await native.read();
        await tester.dragFrom(
          Offset(rect.width * .75, inset - 4),
          Offset(0, rect.height * .4),
        );
        await tester.pump(const Duration(milliseconds: 300));
        expect(await native.read(), closeTo(beforeDeadZone, .1));
        expect(find.textContaining('音量 '), findsNothing);
        await tester.dragFrom(
          Offset(rect.width * .75, rect.height * .6),
          Offset(0, -rect.height * .1),
        );
        await tester.pump(const Duration(milliseconds: 500));
        expect(await native.read(), greaterThan(beforeDeadZone));
        expect(session().player.state.volume, 100);
      }
      await page().fullscreen();
      await wait(
        () =>
            tester.getSize(find.byType(PlaybackGestureSurface)).height >
            tester.getSize(find.byType(PlaybackGestureSurface)).width,
      );
      await tester.pump(const Duration(seconds: 1));
      for (final name in ['notification-drawer', 'control-drawer']) {
        final before = await native.read();
        await external(name);
        expect(await native.read(), closeTo(before, .1));
        expect(find.textContaining('音量 '), findsNothing);
      }
      await native.set(30);
      final old = session();
      final beforeEpisode = await native.read();
      final switching = page().adjacent(1) as Future<void>;
      await wait(() => session() != old && session().ready);
      await switching;
      expect(await native.read(), closeTo(beforeEpisode, .1));
      expect(session().player.state.volume, 100);
      await session().player.pause();
      if (Platform.isAndroid) await binding.convertFlutterSurfaceToImage();
      await openVolume();
      await binding.takeScreenshot('system-volume-native-slider');
      Navigator.of(tester.element(find.byType(PlayerPage))).pop();
      await tester.pumpAndSettle();
      final closing = page().exit() as Future<void>;
      await wait(() => find.byType(PlayerPage).evaluate().isEmpty);
      await closing;
      await tester.pumpAndSettle();
      expect(await native.read(), closeTo(beforeEpisode, .1));
      expect(tester.takeException(), isNull);
    },
  );
}
