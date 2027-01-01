import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/apple_tv.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/player/cache_speed.dart';
import 'package:jellume/player/player_page.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/player/status_overlay.dart';
import 'package:jellume/player/transport_controls.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/playback_glass.dart';
import 'package:jellume/ui/theme.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _port = int.fromEnvironment('JELLUME_FIXTURE_PORT', defaultValue: 5277);
const _server = Server(
  id: 'tv-player-fixture',
  name: 'TV fixture',
  address: 'http://127.0.0.1:$_port/proxy',
  protocol: 'jellyfin',
  userId: 'fixture-user',
  userName: 'fixture',
  token: 'synthetic-token',
  deviceId: 'tv-player-fixture',
);

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  if (isAppleTv) {
    // tvOS may request platform semantics during the first video view.
    // Include that handle in the baseline so app leaks still fail the test.
    setUpAll(() => binding.platformDispatcher.semanticsEnabledTestValue = true);
    tearDownAll(binding.platformDispatcher.clearSemanticsEnabledTestValue);
  }
  testWidgets('TV remote controls playback and restores the drawer trigger', (
    tester,
  ) async {
    final apple = isAppleTv;
    if (apple) {
      expect(binding.semanticsEnabled, isTrue);
      await Glass.initialize();
    } else {
      expect(await TvMode.detectAndroidTv(), isTrue);
      MediaKit.ensureInitialized();
    }
    final app = AppState(await SharedPreferences.getInstance())
      ..servers = [_server]
      ..activeId = _server.id;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      app.dispose();
    });
    final api = app.api(_server);
    final episodes = [
      for (var id = 1; id <= 7; id++)
        await api.item('episode-$id', RequestScope()),
    ];
    final policy = ReadingOrderTraversalPolicy(
      requestFocusCallback: tvRequestFocus,
    );
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: TvMode(
          enabled: true,
          appleTv: apple,
          lightweightRendering: !apple,
          reduceMotion:
              tester.platformDispatcher.accessibilityFeatures.disableAnimations,
          child: MaterialApp(
            scrollBehavior: const TvScrollBehavior(),
            theme: tvTheme(
              createAppTheme(Colors.white, Brightness.light),
              lightweightRendering: !apple,
            ),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                disableAnimations:
                    !apple || MediaQuery.disableAnimationsOf(context),
              ),
              child: MediaQuery.withClampedTextScaling(
                minScaleFactor: apple ? 1.42 : 1.12,
                child: FocusTraversalGroup(policy: policy, child: child!),
              ),
            ),
            home: const Scaffold(),
            initialRoute: '/player',
            routes: {
              '/player': (_) => PlayerPage(
                server: _server,
                item: episodes[1],
                queue: episodes,
                restart: true,
              ),
            },
          ),
        ),
      ),
    );

    final page = find.byType(PlayerPage);
    final transport = find.byType(PlaybackTransportControls);
    final slider = find.byType(Slider);
    final speed = find.byKey(const ValueKey('playback-speed'));
    final select = apple ? LogicalKeyboardKey.enter : LogicalKeyboardKey.select;
    PlaybackSession session() =>
        (tester.state(page) as dynamic).session as PlaybackSession;
    bool ready(int index) =>
        page.evaluate().isNotEmpty &&
        session().item.id == episodes[index].id &&
        session().ready &&
        session().hasValidPosition;
    bool focused(Finder target) => find
        .ancestor(
          of: find.byElementPredicate(
            (e) => identical(e, FocusManager.instance.primaryFocus?.context),
          ),
          matching: target,
        )
        .evaluate()
        .isNotEmpty;
    Finder button(String label) => find.byWidgetPredicate(
      (w) => w is IconButton && w.tooltip == label,
      description: label,
    );
    bool playFocused() =>
        transport.evaluate().isNotEmpty &&
        tester
            .widget<PlaybackTransportControls>(transport)
            .playPauseFocusNode!
            .hasPrimaryFocus;

    Future<void> waitFor(String step, bool Function() done) async {
      for (var i = 0; i < 180; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        if (done()) return;
      }
      fail(
        'Timed out waiting for $step. Focus: ${FocusManager.instance.primaryFocus}',
      );
    }

    Future<void> press(LogicalKeyboardKey key) async {
      if (key == LogicalKeyboardKey.goBack) {
        await tester.binding.handlePopRoute();
      } else {
        await tester.sendKeyEvent(key, platform: apple ? 'ios' : 'android');
      }
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    var receivedMedia = false;
    await waitFor('playback and tvOS media throughput', () {
      if (apple &&
          page.evaluate().isNotEmpty &&
          session().cacheSpeed.value > 0) {
        receivedMedia = true;
      }
      return ready(1) &&
          session().player.state.playing &&
          (!apple || receivedMedia);
    });
    expect(transport, findsNothing);
    await press(select);
    await waitFor('pause on the video', () => !session().player.state.playing);
    await press(LogicalKeyboardKey.arrowDown);
    expect(playFocused(), isTrue);
    if (apple) {
      final badge = tester.widget<PlaybackStatusBadge>(
        find.byType(PlaybackStatusBadge),
      );
      expect(badge.cacheSpeed, same(session().cacheSpeed));
      final label = find.byKey(const ValueKey('player-top-cache-speed'));
      expect(
        tester.widget<Text>(label).data,
        formatCacheSpeed(badge.cacheSpeed.value),
      );
    }
    expect(button('快退 15 秒'), findsNothing);
    expect(button('快进 15 秒'), findsNothing);
    await press(LogicalKeyboardKey.goBack);
    expect(transport, findsNothing);
    final start = session().player.state.position;
    await press(LogicalKeyboardKey.arrowRight);
    await waitFor(
      'remote seek with buttons hidden',
      () =>
          session().player.state.position > start + const Duration(seconds: 5),
    );
    await press(LogicalKeyboardKey.arrowLeft);
    await waitFor(
      'remote rewind with buttons hidden',
      () =>
          session().player.state.position < start + const Duration(seconds: 5),
    );
    await app.setSetting('showSkipButtons', true);
    await press(LogicalKeyboardKey.arrowDown);
    expect(playFocused(), isTrue);
    expect(button('快退 15 秒'), findsOneWidget);
    expect(button('快进 15 秒'), findsOneWidget);
    expect(find.byType(BatteryIcon), findsNothing);
    expect(button('DLNA 投屏'), findsNothing);
    expect(button('关闭播放'), findsOneWidget);
    final bars = tester.widgetList<PlaybackGlass>(find.byType(PlaybackGlass));
    expect(bars.map((glass) => glass.bar), [
      PlaybackBar.status,
      PlaybackBar.status,
      PlaybackBar.transport,
    ]);
    final picture = tester.getRect(page);
    final bar = tester.getRect(transport);
    expect(bar.height, closeTo(picture.height * .10, 1));
    expect(bar.left, closeTo(picture.width / 24 + picture.height / 40, 1));
    expect(tester.getRect(slider).bottom, lessThanOrEqualTo(bar.top));
    await press(LogicalKeyboardKey.arrowUp);
    expect(focused(slider), isTrue);
    final before = session().player.state.position;
    await press(LogicalKeyboardKey.arrowRight);
    await waitFor('seek', () => session().player.state.position > before);
    await press(LogicalKeyboardKey.arrowUp);
    expect(focused(button('关闭播放')), isTrue);
    await press(LogicalKeyboardKey.arrowDown);
    expect(focused(slider), isTrue);
    await press(LogicalKeyboardKey.arrowDown);
    expect(playFocused(), isTrue);

    for (final label in ['快进 15 秒', '下一个视频', '弹幕', '字幕', '更多播放设置']) {
      await press(LogicalKeyboardKey.arrowRight);
      expect(focused(button(label)), isTrue, reason: label);
    }
    await press(select);
    expect(focused(find.widgetWithText(ListTile, '本次播完停止')), isTrue);
    await waitFor(
      'controls to leave the drawer',
      () => transport.evaluate().isEmpty,
    );
    expect(find.byType(PlaybackStatusBadge), findsNothing);
    final drawer = tester.getRect(find.byType(PlaybackGlass));
    expect(drawer.left, greaterThan(picture.center.dx));
    expect(drawer.center.dy, closeTo(picture.center.dy, 1));
    await press(LogicalKeyboardKey.arrowDown);
    expect(focused(speed), isTrue);
    await press(select);
    expect(find.widgetWithText(SheetHeader, '播放速度'), findsOneWidget);
    await press(LogicalKeyboardKey.goBack);
    expect(focused(speed), isTrue);
    await press(LogicalKeyboardKey.goBack);
    expect(focused(button('更多播放设置')), isTrue);
    await press(LogicalKeyboardKey.goBack);
    expect(transport, findsNothing);
    await press(LogicalKeyboardKey.arrowDown);
    expect(playFocused(), isTrue);

    await press(LogicalKeyboardKey.arrowRight);
    await press(LogicalKeyboardKey.arrowRight);
    expect(focused(button('下一个视频')), isTrue);
    await press(select);
    await waitFor('next episode', () => ready(2));
    await waitFor('focus after episode change', playFocused);
    final last = session();
    final more = button('更多播放设置');
    for (var i = 0; i < 5 && !focused(more); i++) {
      await press(LogicalKeyboardKey.arrowRight);
    }
    expect(focused(more), isTrue);
    await press(select);
    final picker = find.widgetWithText(ListTile, '剧集');
    for (var i = 0; i < 4 && !focused(picker); i++) {
      await press(LogicalKeyboardKey.arrowDown);
    }
    expect(focused(picker), isTrue);
    Finder episodeRow(int id) =>
        find.byKey(ValueKey('playback-episode-episode-$id'));
    final current = episodeRow(3);
    await press(select);
    expect(focused(current), isTrue);
    await waitFor(
      'episode cover',
      () => find
          .descendant(
            of: current,
            matching: find.byWidgetPredicate(
              (w) => w is RawImage && w.image != null,
            ),
          )
          .evaluate()
          .isNotEmpty,
    );
    for (var id = 4; id <= 7; id++) {
      await press(LogicalKeyboardKey.arrowDown);
      expect(focused(episodeRow(id)), isTrue);
      expect(episodeRow(id).hitTestable(), findsOneWidget);
    }
    await press(LogicalKeyboardKey.goBack);
    expect(focused(picker), isTrue);
    await press(select);
    expect(focused(current), isTrue);
    await press(LogicalKeyboardKey.arrowUp);
    expect(focused(episodeRow(2)), isTrue);
    await press(select);
    await waitFor('episode selection', () => ready(1) && playFocused());
    expect(last.closed, isTrue);
    expect(find.text('播放设置'), findsNothing);
    await press(LogicalKeyboardKey.arrowUp);
    await press(LogicalKeyboardKey.arrowUp);
    expect(focused(button('关闭播放')), isTrue);
    await press(select);
    await waitFor('exit', () => page.evaluate().isEmpty);
    expect(tester.takeException(), isNull);
  });
}
