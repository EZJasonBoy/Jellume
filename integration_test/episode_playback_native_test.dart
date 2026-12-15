import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/skip_segments.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/player/controls_area.dart';
import 'package:jellume/player/player_page.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/player/transport_controls.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/detail.dart';
import 'package:jellume/ui/theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _port = int.fromEnvironment('JELLUME_FIXTURE_PORT', defaultValue: 5277);
const _server = Server(
  id: 'episode-controls-fixture',
  name: '合成剧集测试',
  address: 'http://127.0.0.1:$_port/proxy',
  protocol: 'jellyfin',
  userId: 'fixture-user',
  userName: 'fixture',
  token: 'synthetic-token',
  deviceId: 'episode-controls-fixture',
);

class _Episodes {
  _Episodes(this.tester);
  final WidgetTester tester;
  final navigator = GlobalKey<NavigatorState>();
  late final AppState app;
  late final List<MediaItem> queue;
  final page = find.byType(PlayerPage);
  PlaybackSession get session =>
      (tester.state(page) as dynamic).session as PlaybackSession;

  Future<void> start() async {
    MediaKit.ensureInitialized();
    await Glass.initialize();
    app = AppState(await SharedPreferences.getInstance())
      ..servers = [_server]
      ..activeId = _server.id;
    app.settings['autoHideControlsSeconds'] = 0;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      app.dispose();
    });
    final api = app.api(_server);
    queue = [
      for (var i = 0; i < 3; i++) await api.item('episode-$i', RequestScope()),
    ];
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: MaterialApp(
          navigatorKey: navigator,
          theme: createAppTheme(const Color(0xff007aff), Brightness.light),
          home: const Scaffold(),
        ),
      ),
    );
  }

  Future<void> wait(String reason, bool Function() condition) async {
    for (var i = 0; i < 150; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      if (condition()) return;
    }
    fail('Timed out waiting for $reason');
  }

  Future<void> open(int index, {bool waitForPlayback = true}) async {
    navigator.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) =>
            PlayerPage(server: _server, item: queue[index], queue: queue),
      ),
    );
    if (waitForPlayback) await ready(index);
  }

  Future<void> openPicker() async {
    await tap(button('更多播放设置'));
    final picker = find.text('剧集');
    await wait('settings', () => picker.evaluate().isNotEmpty);
    await tester.ensureVisible(picker);
    await tap(picker);
  }

  Future<void> ready(int index) => wait(
    'episode $index playback',
    () =>
        page.evaluate().isNotEmpty &&
        session.item.id == 'episode-$index' &&
        session.ready &&
        session.hasValidPosition &&
        session.player.state.playing &&
        session.player.state.duration.inSeconds >= 59,
  );

  Future<void> tap(Finder target) async {
    await wait(
      target.toString(),
      () => target.hitTestable().evaluate().isNotEmpty,
    );
    await tester.tap(target);
  }

  Finder button(String label) => find.byWidgetPredicate(
    (widget) => widget is IconButton && widget.tooltip == label,
    description: label,
  );

  Future<void> close() async {
    await tap(button('关闭播放'));
    await wait('player exit', () => page.evaluate().isEmpty);
    expect(tester.takeException(), isNull);
  }

  Future<Finder> openResumableSeries() async {
    // The fixture also has an older five-second resume point on episode one.
    app.updateUserData(_server, queue[1], {
      'LastPlayedDate': '2026-01-02T00:00:00Z',
      'PlaybackPositionTicks': 200000000,
    });
    final series = await app.api(_server).item('series-1', RequestScope());
    navigator.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => DetailPage(server: _server, initial: series),
      ),
    );
    final resume = find.text('S01E02 · 00:20');
    await wait('episode two resume action', () => resume.evaluate().isNotEmpty);
    return resume;
  }

  Future<void> finishEpisode(String nextCode) async {
    await session.seek(
      session.player.state.duration - const Duration(seconds: 2),
    );
    await wait(
      'ten second countdown',
      () => find.text('10 秒后自动播放').evaluate().isNotEmpty,
    );
    expect(session.player.state.completed, isTrue);
    expect(find.byType(PlaybackTransportControls), findsNothing);
    expect(find.text('跳过片尾'), findsNothing);
    expect(find.text('下一集 · $nextCode'), findsOneWidget);
  }

  bool near(int seconds) =>
      (session.player.state.position.inMilliseconds - seconds * 1000).abs() <
      600;

  Future<void> pauseAt(int seconds) async {
    await session.player.pause();
    await session.seek(Duration(seconds: seconds));
    await wait(
      'paused at $seconds',
      () => !session.player.state.playing && near(seconds),
    );
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('episode picker shows season covers and switches playback', (
    tester,
  ) async {
    final player = _Episodes(tester);
    await player.start();
    player.app.settings['showSwitchMediaButton'] = false;
    player.queue[0] = MediaItem({
      ...player.queue[0].data,
      'ParentIndexNumber': 0,
    });
    // The continuation index has no image tags or sources.
    player.queue[2] = MediaItem({
      'Id': 'episode-2',
      'Type': 'Episode',
      'Name': player.queue[2].name,
      'SeriesId': 'series-1',
      'ParentIndexNumber': 1,
      'IndexNumber': 3,
    });
    await player.open(1);
    final first = player.session;
    await player.openPicker();
    final target = find.byKey(const ValueKey('playback-episode-episode-2'));
    await player.wait(
      'episode cover',
      () => find
          .descendant(
            of: target,
            matching: find.byWidgetPredicate(
              (w) => w is RawImage && w.image != null,
            ),
          )
          .evaluate()
          .isNotEmpty,
    );
    expect(find.text('剧集 · 第1季'), findsOneWidget);
    expect(find.textContaining('正在播放'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('playback-episode-episode-0')),
      findsNothing,
    );
    await tester.ensureVisible(target);
    await player.tap(target);
    await player.ready(2);
    expect(first.closed, isTrue);
    expect(find.text('播放设置'), findsNothing);
    expect(target, findsNothing);
    await player.close();
  });

  testWidgets('choosing an episode cancels pending playback negotiation', (
    tester,
  ) async {
    final player = _Episodes(tester);
    await player.start();
    Future<void> delayPlayback(int ms) async {
      await http.post(
        Uri.parse(_server.address).resolve('/fixture/control'),
        body: jsonEncode({'delayPlaybackInfo': ms}),
      );
    }

    addTearDown(() => delayPlayback(0));
    await delayPlayback(10000);
    await player.open(1, waitForPlayback: false);
    await player.openPicker();
    final pending = player.session;
    expect(pending.ready, isFalse);
    await delayPlayback(0);
    await player.tap(find.byKey(const ValueKey('playback-episode-episode-2')));
    await player.ready(2);
    expect(pending.closed, isTrue);
    expect(pending.scope.cancelled, isTrue);
    expect(pending.ready, isFalse);
    expect(player.session.error, isNull);
    await player.close();
  });

  testWidgets('restart begins the same resumable episode at zero', (
    tester,
  ) async {
    final player = _Episodes(tester);
    await player.start();
    final resume = await player.openResumableSeries();
    final restart = find.widgetWithText(FilledButton, '从头观看');
    await Scrollable.ensureVisible(tester.element(restart), alignment: .6);
    await tester.pump(const Duration(milliseconds: 500));
    final first = tester.getRect(
      find.ancestor(of: resume, matching: find.byType(FilledButton)),
    );
    final second = tester.getRect(restart);
    final more = tester.getRect(player.button('更多操作'));
    final back = tester.getRect(find.byType(GlassBackButton));
    expect(more.center.dy, closeTo(back.center.dy, .5));
    expect(first.center.dy, closeTo(second.center.dy, .5));
    expect(second.left - first.right, closeTo(10, .5));
    expect(first.top, greaterThan(more.bottom));
    final detail = tester.getRect(find.byType(DetailPage));
    if (detail.width <= 430) {
      expect(first.left, closeTo(back.left + 6, .5));
      expect(second.right, closeTo(more.right - 6, .5));
    }
    debugPrintSynchronously('RESTART_LAYOUT_READY');
    await tester.pump(const Duration(seconds: 2));
    await player.tap(restart);
    await player.ready(1);
    expect(player.session.restart, isTrue);
    await player.wait(
      'playback advancing from the beginning',
      () => player.session.player.state.position.inMilliseconds >= 300,
    );
    expect(
      player.session.player.state.position,
      lessThan(const Duration(seconds: 3)),
    );
    await player.close();
  });

  testWidgets(
    'series detail resumes the latest episode and cancellation survives the deadline',
    (tester) async {
      final player = _Episodes(tester);
      await player.start();
      expect(player.app.settings['smartContinuation'], isTrue);
      final resume = await player.openResumableSeries();
      await tester.ensureVisible(resume);
      await player.tap(resume);
      await player.ready(1);
      await player.wait(
        'resume at 20 seconds',
        () => player.session.player.state.position.inSeconds >= 19,
      );
      expect(player.session.player.state.position.inSeconds, lessThan(25));
      final current = player.session;
      await player.finishEpisode('S01E03');
      await player.wait(
        'countdown tick',
        () => find.text('9 秒后自动播放').evaluate().isNotEmpty,
      );
      await player.tap(find.text('取消'));
      await player.wait(
        'countdown dismissed',
        () => find.text('立即播放').evaluate().isEmpty,
      );
      expect(find.byType(PlaybackTransportControls), findsOneWidget);
      expect(player.button('播放').hitTestable(), findsOneWidget);
      await tester.pump(const Duration(seconds: 10));
      expect(player.session, same(current));
      expect(current.closed, isFalse);
      expect(find.textContaining('秒后自动播放'), findsNothing);
      await player.close();
      final watched = player.app.current(_server, player.queue[1]);
      expect(watched.played, isTrue);
      expect(watched.positionTicks, 0);
    },
  );

  testWidgets(
    'play now advances immediately and the next countdown advances once',
    (tester) async {
      final player = _Episodes(tester);
      await player.start();
      player.app.settings['skipSegmentButton'] = true;
      player.app.settings[seasonSkipKey(_server, player.queue.first)!] = {
        'outro': 10,
      };
      await player.open(0);
      final first = player.session;
      await player.pauseAt(55);
      await player.wait(
        'outro before the countdown',
        () => find.text('跳过片尾').evaluate().isNotEmpty,
      );
      expect(find.text('立即播放'), findsNothing);
      await first.player.play();
      await player.finishEpisode('S01E02');
      final elapsed = Stopwatch()..start();
      await player.tap(find.text('立即播放'));
      await player.wait(
        'immediate switch',
        () => player.session.item.id == 'episode-1',
      );
      expect(elapsed.elapsed, lessThan(const Duration(seconds: 5)));
      await player.ready(1);
      expect(first.closed, isTrue);
      expect(find.text('立即播放'), findsNothing);
      final second = player.session;
      await player.finishEpisode('S01E03');
      elapsed.reset();
      await player.wait(
        'final countdown second',
        () => find.text('1 秒后自动播放').evaluate().isNotEmpty,
      );
      expect(player.session, same(second));
      expect(elapsed.elapsed, greaterThan(const Duration(seconds: 8)));
      await player.ready(2);
      expect(second.closed, isTrue);
      expect(find.text('立即播放'), findsNothing);
      await player.close();
    },
  );

  testWidgets('intro and outro require an explicit tap above the controls', (
    tester,
  ) async {
    final player = _Episodes(tester);
    await player.start();
    // Keep both segment ends short of EOF to distinguish a seek from completion.
    player.queue[1] = MediaItem({
      ...player.queue[1].data,
      'MediaSegments': [
        {'Type': 'Intro', 'StartTicks': 50000000, 'EndTicks': 150000000},
        {'Type': 'Outro', 'StartTicks': 450000000, 'EndTicks': 550000000},
      ],
    });
    expect(player.app.settings['skipSegmentButton'], isFalse);
    await player.open(1);
    for (final (second, label) in [(8, '跳过片头'), (48, '跳过片尾')]) {
      await player.pauseAt(second);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text(label), findsNothing);
      expect(player.near(second), isTrue);
    }
    await player.close();
    player.app.settings['skipSegmentButton'] = true;
    await player.open(1);
    for (final (second, end, label) in [(8, 15, '跳过片头'), (48, 55, '跳过片尾')]) {
      await player.pauseAt(25);
      expect(find.text('跳过片头'), findsNothing);
      expect(find.text('跳过片尾'), findsNothing);
      await player.pauseAt(second);
      final skip = find.widgetWithText(TextButton, label);
      await player.wait(label, () => skip.hitTestable().evaluate().isNotEmpty);
      await player.session.player.play();
      await player.wait(
        'normal playback inside $label',
        () =>
            player.session.player.state.position.inMilliseconds >=
            second * 1000 + 500,
      );
      await player.session.player.pause();
      expect(player.session.player.state.position.inSeconds, lessThan(end));
      expect(skip, findsOneWidget);
      final screen = tester.getRect(player.page);
      final button = tester.getRect(skip);
      final controls = tester.getRect(find.byType(PlaybackControlSurface));
      expect(button.center.dx, greaterThan(screen.center.dx));
      expect(button.center.dy, greaterThan(screen.center.dy));
      expect(button.bottom, lessThanOrEqualTo(controls.top));
      await tester.tap(skip);
      await player.wait(
        'seek to $end and dismiss $label',
        () => player.near(end) && skip.evaluate().isEmpty,
      );
      expect(player.session.player.state.playing, isFalse);
    }
    await player.close();
  });

  testWidgets(
    'a fresh player restores the series speed selected on another episode',
    (tester) async {
      final player = _Episodes(tester);
      await player.start();
      await player.open(1);
      // A repeat run must still change the stored preference.
      final rate = player.session.player.state.rate == 1.5 ? 1.25 : 1.5;
      await player.tap(player.button('更多播放设置'));
      await player.tap(find.byKey(const ValueKey('playback-speed')));
      final choice = find.text('$rate×');
      await player.wait('speed choices', () => choice.evaluate().isNotEmpty);
      await tester.ensureVisible(choice);
      await player.tap(choice);
      await player.wait(
        'selected rate',
        () => player.session.player.state.rate == rate,
      );
      await player.tap(
        find.descendant(
          of: find.widgetWithText(SheetHeader, '播放设置'),
          matching: player.button('关闭'),
        ),
      );
      await player.close();
      await player.app.preferences.reload();
      await player.open(2);
      await player.wait(
        'restored rate',
        () => player.session.player.state.rate == rate,
      );
      await player.close();
    },
  );
}
