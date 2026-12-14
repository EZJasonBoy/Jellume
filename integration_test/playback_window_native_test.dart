import 'dart:convert';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/player/player_page.dart';
import 'package:jellume/player/playback_window.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/ui/components.dart';

// Drive with tool/run_playback_window_test.py, which performs system UI actions
// against the verified isolated test APK, never the user's saved connections.
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  testWidgets('notification shade and manual Android picture-in-picture', (
    tester,
  ) async {
    MediaKit.ensureInitialized();
    final app = AppState(await SharedPreferences.getInstance());
    const server = Server(
      id: 'window-fixture',
      name: '合成小窗测试',
      address: 'http://127.0.0.1:5277/proxy',
      protocol: 'jellyfin',
      userId: 'fixture-user',
      userName: 'fixture',
      token: 'synthetic-token',
      deviceId: 'window-fixture',
    );
    app.servers = [server];
    app.activeId = server.id;
    app.settings = {...AppState.defaults, 'autoHideControlsSeconds': 0};
    final item = await app.api(server).item('episode-0', RequestScope());
    Future<Map<String, dynamic>> action(String name) async {
      const token = String.fromEnvironment('WINDOW_TEST_TOKEN');
      final response = await http.get(
        Uri.parse('http://127.0.0.1:5278/$token/$name'),
      );
      expect(response.statusCode, 200, reason: response.body);
      return jsonDecode(response.body) as Map<String, dynamic>;
    }

    Future<void> delay(int milliseconds) async {
      await tester.runAsync(
        () => Future<void>.delayed(Duration(milliseconds: milliseconds)),
      );
    }

    Future<void> wait(bool Function() predicate) async {
      for (var i = 0; i < 150 && !predicate(); i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(predicate(), true);
    }

    addTearDown(() async {
      await action('collapse');
      await action('foreground');
      await tester.pumpWidget(const SizedBox.shrink());
      app.dispose();
    });
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => PlayerPage(server: server, item: item),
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
    await tester.tap(find.text('打开合成视频'));
    dynamic page() => tester.state(find.byType(PlayerPage));
    PlaybackSession session() => page().session as PlaybackSession;
    PlaybackWindow window() => page().playbackWindow as PlaybackWindow;
    await wait(
      () =>
          find.byType(PlayerPage).evaluate().isNotEmpty &&
          session().ready &&
          session().hasValidPosition &&
          window().supported,
    );
    final first = session();
    Future<void> expectAdvancing() async {
      final before = first.player.state.position;
      await delay(1600);
      expect(first.player.state.playing, true);
      expect(
        first.player.state.position,
        greaterThan(before + const Duration(milliseconds: 500)),
      );
    }

    await action('shade');
    await expectAdvancing();
    expect(window().inPictureInPicture, false);
    await action('collapse');
    await tester.pump();

    // Home must pause rather than automatically opening a small window.
    await action('home');
    for (var i = 0; i < 30 && first.player.state.playing; i++) {
      await delay(100);
    }
    expect(first.player.state.playing, false);
    expect(window().shouldPause, true);
    expect((await action('pinned'))['pinned'], false);
    await action('foreground');
    await tester.pump();
    expect(first.player.state.playing, false); // no unsolicited resume
    await first.player.play();
    await wait(() => first.player.state.playing);

    Future<void> enter({bool fromMenu = false}) async {
      if (fromMenu) {
        await app.setSetting('pipInMenu', true);
        await tester.pump();
        expect(find.byTooltip('小窗播放'), findsNothing);
        await tester.ensureVisible(find.byTooltip('更多播放设置'));
        await tester.tap(find.byTooltip('更多播放设置'));
        await wait(() => find.text('小窗播放').hitTestable().evaluate().isNotEmpty);
        await tester.tap(find.text('小窗播放'));
      } else {
        await tester.ensureVisible(find.byTooltip('小窗播放'));
        await tester.tap(find.byTooltip('小窗播放'));
      }
      await wait(() => window().inPictureInPicture);
      expect(find.byTooltip('关闭播放'), findsNothing);
      expect(find.byTooltip('更多播放设置'), findsNothing);
      expect((await action('pinned'))['pinned'], true);
    }

    await enter(fromMenu: true);
    await expectAdvancing();
    Future<void> systemPlaying(bool desired) async {
      for (var i = 0; i < 4 && first.player.state.playing != desired; i++) {
        await action('toggle');
        await tester.pump(const Duration(milliseconds: 300));
        await delay(200);
      }
      final nativeState = await PlaybackWindow.channel.invokeMethod<Object?>(
        'state',
      );
      expect(
        first.player.state.playing,
        desired,
        reason: 'commands=${window().toggleRequests}, native=$nativeState',
      );
      expect(window().shouldPause, false);
      expect(first.error, isNull);
    }

    await systemPlaying(false);
    await systemPlaying(true);
    await action('foreground');
    await wait(() => !window().compact);
    expect(session(), same(first));
    await expectAdvancing();
    expect(find.byTooltip('关闭播放'), findsOneWidget);

    // Verify the same entry/restore path after a fullscreen orientation change.
    await tester.ensureVisible(find.byTooltip('横竖屏切换'));
    await tester.tap(find.byTooltip('横竖屏切换'));
    bool landscape() =>
        MediaQuery.orientationOf(tester.element(find.byType(PlayerPage))) ==
        Orientation.landscape;
    await wait(landscape);
    await app.setSetting('pipInMenu', false);
    await tester.pump();
    await enter();
    await expectAdvancing();
    await action('close');
    for (var i = 0; i < 30 && first.player.state.playing; i++) {
      await delay(100);
    }
    expect(first.player.state.playing, false);
    expect(window().shouldPause, true);
    await action('foreground');
    await wait(() => !window().compact);
    expect(first.player.state.playing, false);
    await wait(landscape);
    await tester.tap(find.byTooltip('关闭播放'));
    await wait(() => find.byType(PlayerPage).evaluate().isEmpty);
    expect(first.closed, true);
    expect(tester.takeException(), isNull);
    binding.reportData = {
      'notificationShadeContinues': true,
      'homeDoesNotEnterPip': true,
      'manualPipPortraitAndLandscape': true,
      'pipToggleAndClose': true,
    };
  });
}
