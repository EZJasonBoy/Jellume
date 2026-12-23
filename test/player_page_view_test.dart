import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/player/gesture_surface.dart';
import 'package:jellume/player/next_episode_card.dart';
import 'package:jellume/player/playback_window.dart';
import 'package:jellume/player/player_page.dart';
import 'package:jellume/player/segment_button.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/player/status_overlay.dart';
import 'package:jellume/player/transport_controls.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

class _ViewApi extends FixtureApi {
  @override
  Future<String> request(
    String method,
    String path, {
    Json params = const {},
    Object? body,
    RequestScope? scope,
    bool redirects = true,
    int maxBytes = 32 * 1024 * 1024,
  }) async => '{}';
}

final _transport = find.byType(PlaybackTransportControls);
final _gestures = find.byType(PlaybackGestureSurface);
final _video = find.byWidgetPredicate(
  (w) => w is ExcludeFocus && w.key is ObjectKey,
);

Future<PlaybackSession> _mount(
  WidgetTester tester, {
  bool tv = false,
  int episodeIndex = 0,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(960, 540);
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final app = FixtureApp(await SharedPreferences.getInstance(), _ViewApi());
  addTearDown(app.dispose);
  app.settings.addAll({
    'autoHideControlsSeconds': 0,
    'rewindSeconds': 5,
    'forwardSeconds': 20,
  });
  const capabilities = MethodChannel('app.altriayu.jellume/tvos_playback');
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    capabilities,
    (call) async => <String, Object>{},
  );
  final episodes = [
    for (final index in [1, 2])
      MediaItem({
        'Id': 'episode-$index',
        'Type': 'Episode',
        'SeriesId': 'show',
        'ParentIndexNumber': 1,
        'IndexNumber': index,
        'MediaSegments': [
          {'Type': 'Intro', 'StartTicks': 0, 'EndTicks': 300000000},
        ],
      }),
  ];
  // The tvOS adapter needs no native decoder until negotiation succeeds.
  // Select phone or remote controls independently of the video backend.
  await tester.pumpWidget(
    AppScope(
      state: app,
      child: TvMode(
        enabled: tv,
        appleTv: true,
        reduceMotion: true,
        child: MaterialApp(
          initialRoute: '/player',
          home: const SizedBox.shrink(),
          routes: {
            '/player': (_) => PlayerPage(
              server: fixtureServer,
              item: episodes[episodeIndex],
              queue: episodes,
            ),
          },
        ),
      ),
    ),
  );
  await tester.pump();
  final video = tester.widget<ExcludeFocus>(_video);
  final session = (video.key! as ObjectKey).value! as PlaybackSession;
  expect(session.error, isFormatException);
  session
    ..error = null
    ..loading = false
    ..ready = true;
  session.appleTvPlayer!.state = session.player.state.copyWith(
    playing: true,
    position: const Duration(seconds: 10),
    duration: const Duration(minutes: 2),
  );
  tester.element(find.byType(PlayerPage)).markNeedsBuild();
  await tester.pumpAndSettle();
  return session;
}

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

Future<void> _back(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'renaming a server keeps the player, rotating the login closes it',
    (tester) async {
      final session = await _mount(tester, tv: true);
      final app = session.app;
      Future<void> replace(Json patch) async {
        final server = Server.fromJson({...fixtureServer.toJson(), ...patch});
        app.servers = [server];
        await app.select(server);
        await tester.pump(); // The account change schedules exit after layout.
        await tester.pumpAndSettle();
      }

      await replace({'name': 'Renamed'});
      expect(session.closed, isFalse);
      expect(find.byType(PlayerPage), findsOneWidget);
      await replace({'token': 'replacement'});
      // media_kit cancels its stream subscriptions on the platform event loop.
      await tester.runAsync(drain);
      await tester.pumpAndSettle();
      expect(session.closed, isTrue);
      expect(find.byType(PlayerPage), findsNothing);
    },
  );

  testWidgets('a buffering decoder does not obscure the retry action', (
    tester,
  ) async {
    final session = await _mount(tester);
    session.appleTvPlayer!.state = session.player.state.copyWith(
      buffering: true,
    );
    session.error = const Cancelled();
    tester.element(find.byType(PlayerPage)).markNeedsBuild();
    await tester.pump();
    expect(find.byType(PlaybackLoadingIndicator), findsNothing);
    expect(find.byType(FeedbackPane), findsOneWidget);
    expect(find.text('重试').hitTestable(), findsOneWidget);
  });

  testWidgets('phone shortcuts follow available bar width and live settings', (
    tester,
  ) async {
    final session = await _mount(tester);
    expect(find.byTooltip('DLNA 投屏'), findsOneWidget);
    expect(find.byTooltip('横竖屏切换'), findsOneWidget);
    for (final width in [500.0, 501.0, 600.0, 601.0]) {
      tester.view.physicalSize = Size(width + 24, 760);
      await tester.pumpAndSettle();
      expect(tester.getSize(_transport).width, width);
      expect(find.byTooltip('字幕'), width > 500 ? findsOneWidget : findsNothing);
      final row = tester.widget<PlaybackTransportControls>(_transport);
      expect(row.onRewind != null, width > 600);
      expect(row.onForward != null, width > 600);
      expect(row.onPrevious, isNull);
      expect(row.onNext, isNotNull);
      expect(row.playPauseFocusNode, isNull);
    }
    await session.app.setSetting('subtitlesInMenu', true);
    await session.app.setSetting('danmakuInMenu', true);
    await tester.pumpAndSettle();
    expect(find.byTooltip('字幕'), findsNothing);
    expect(find.byTooltip('弹幕'), findsNothing);
    expect(find.byTooltip('更多播放设置'), findsOneWidget);
  });

  for (final index in [0, 1]) {
    testWidgets('transport and menu agree at queue index $index', (
      tester,
    ) async {
      final session = await _mount(tester, episodeIndex: index);
      PlaybackTransportControls controls() => tester.widget(_transport);
      final previous = find.widgetWithText(ListTile, '上一个视频');
      final next = find.widgetWithText(ListTile, '下一个视频');
      expect(controls().showSwitch, isTrue);
      expect(controls().onPrevious != null, index > 0);
      expect(controls().onNext != null, index == 0);
      await tester.tap(find.byTooltip('更多播放设置'));
      await tester.pumpAndSettle();
      expect(tester.widget<ListTile>(previous).enabled, index > 0);
      expect(tester.widget<ListTile>(next).enabled, index == 0);

      await session.app.setSetting('showSwitchMediaButton', false);
      await tester.pumpAndSettle();
      expect(previous, findsNothing);
      expect(next, findsNothing);
      await _back(tester);
      expect(controls().showSwitch, isFalse);
    });
  }

  testWidgets('progress ticks update the timeline without replacing controls', (
    tester,
  ) async {
    final session = await _mount(tester);
    final row = tester.widget<PlaybackTransportControls>(_transport);
    Slider slider() => tester.widget<Slider>(find.byType(Slider));
    expect(slider().value, 10000);
    session.appleTvPlayer!.state = session.player.state.copyWith(
      position: const Duration(seconds: 40),
      buffer: const Duration(minutes: 3),
    );
    session.progress.value++;
    await tester.pump();
    expect(slider().value, 40000);
    expect(slider().secondaryTrackValue, 120000);
    expect(tester.widget(_transport), same(row));
    row.onRewind!();
    await tester.pump();
    expect(session.lastPosition, const Duration(seconds: 35));
    row.onForward!();
    await tester.pump();
    expect(session.lastPosition, const Duration(seconds: 60));
    slider().onChanged!(72500);
    await tester.pump();
    expect(find.text('01:12'), findsOneWidget);
    slider().onChangeEnd!(72500);
    await tester.pump();
    expect(session.lastPosition, const Duration(milliseconds: 72500));
    expect(slider().value, 40000);
    session.appleTvPlayer!.state = session.player.state.copyWith(
      duration: Duration.zero,
    );
    session.progress.value++;
    await tester.pump();
    expect(slider().onChanged, isNull);
    expect(slider().value, 0);
    expect(slider().secondaryTrackValue, 0);
  });

  testWidgets('phone holds restore speed and a menu blocks pending seeks', (
    tester,
  ) async {
    final session = await _mount(tester);
    for (final (x, rate) in [(200.0, .5), (700.0, 2.0)]) {
      final pointer = await tester.startGesture(Offset(x, 200));
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('${rate}x'), findsOneWidget);
      expect(session.player.state.rate, rate);
      await pointer.up();
      await tester.pumpAndSettle();
      expect(session.player.state.rate, 1);
      expect(find.text('${rate}x'), findsNothing);
    }
    final gestures = tester.widget<PlaybackGestureSurface>(_gestures);
    await gestures.seek!(const Duration(seconds: 15));
    await tester.tap(find.byTooltip('更多播放设置'));
    await tester.pumpAndSettle();
    expect(tester.widget<PlaybackGestureSurface>(_gestures).seekEnabled, false);
    await gestures.seek!(const Duration(seconds: 45));
    expect(session.lastPosition, const Duration(seconds: 15));
    await _back(tester);
    expect(tester.widget<PlaybackGestureSurface>(_gestures).seekEnabled, true);
  });

  testWidgets('PiP transition hides overlays without remounting video', (
    tester,
  ) async {
    final entering = Completer<bool>();
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      PlaybackWindow.channel,
      (call) async => switch (call.method) {
        'state' => {'sequence': 0, 'supported': true},
        'enter' => entering.future,
        _ => null,
      },
    );
    final session = await _mount(tester);
    final video = tester.element(_video);
    await tester.tap(find.byTooltip('小窗播放'));
    await tester.pumpAndSettle();
    expect(tester.element(_video), same(video));
    expect(_gestures, findsNothing);
    expect(_transport, findsNothing);
    expect(find.byType(PlaybackTopBar), findsNothing);
    entering.complete(true);
    await tester.pumpAndSettle();
    expect(tester.element(_video), same(video));
    expect(_gestures, findsOneWidget);
    expect(_transport, findsOneWidget);
    await session.app.setSetting('pipInMenu', true);
    await tester.pumpAndSettle();
    expect(find.byTooltip('小窗播放'), findsNothing);
  });

  testWidgets('TV menu keeps its remote trigger attached and restores focus', (
    tester,
  ) async {
    await _mount(tester, tv: true);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    final settings = find.byIcon(CupertinoIcons.ellipsis);
    final trigger = Focus.of(tester.element(settings));
    for (var i = 0; i < 5 && !trigger.hasFocus; i++) {
      await _press(tester, LogicalKeyboardKey.arrowRight);
    }
    expect(trigger.hasFocus, isTrue);
    await _press(tester, LogicalKeyboardKey.select);
    expect(find.text('播放设置'), findsOneWidget);
    expect(_transport, findsNothing);
    expect(trigger.parent, isNotNull);
    await _back(tester);
    expect(settings.hitTestable(), findsOneWidget);
    expect(trigger.hasFocus, isTrue);
  });

  testWidgets('TV skip releases focus on back and honors a changed setting', (
    tester,
  ) async {
    final session = await _mount(tester, tv: true);
    await session.app.setSetting('skipSegmentButton', true);
    await session.app.setSetting('showSkipButtons', true);
    await tester.pumpAndSettle();
    final skip = tester.widget<SegmentButton>(find.byType(SegmentButton));
    await _press(tester, LogicalKeyboardKey.arrowUp);
    expect(skip.focusNode.hasFocus, isTrue);
    await _back(tester);
    expect(skip.focusNode.hasFocus, isFalse);
    expect(_transport, findsNothing);
    await _press(tester, LogicalKeyboardKey.arrowUp);
    await _press(tester, LogicalKeyboardKey.select);
    expect(session.lastPosition, const Duration(seconds: 30));
    expect(skip.focusNode.hasFocus, isFalse);
    await session.app.setSetting('skipSegmentButton', false);
    await tester.pumpAndSettle();
    expect(find.byType(SegmentButton), findsNothing);
    await skip.seek(const Duration(seconds: 60));
    expect(session.lastPosition, const Duration(seconds: 30));
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(find.byTooltip('快退 5 秒'), findsOneWidget);
    expect(find.byTooltip('快进 20 秒'), findsOneWidget);
  });

  testWidgets(
    'TV back dismisses up next, restores play focus then hides bars',
    (tester) async {
      final session = await _mount(tester, tv: true);
      expect(_gestures, findsNothing);
      expect(_transport, findsNothing);
      await _press(tester, LogicalKeyboardKey.arrowDown);
      final row = tester.widget<PlaybackTransportControls>(_transport);
      final play = row.playPauseFocusNode!;
      expect(play.hasFocus, isTrue);
      expect(row.onRewind, isNull);
      expect(row.onForward, isNull);
      expect(row.fullscreenButton, isNull);
      expect(
        tester.widget<PlaybackTopBar>(find.byType(PlaybackTopBar)).castButton,
        isNull,
      );
      expect(find.byTooltip('字幕'), findsOneWidget);
      await _press(tester, LogicalKeyboardKey.arrowUp);
      expect(play.hasFocus, isFalse);
      await _press(tester, LogicalKeyboardKey.arrowDown);
      expect(play.hasFocus, isTrue);

      session.appleTvPlayer!.state = session.player.state.copyWith(
        completed: true,
      );
      tester.element(find.byType(PlayerPage)).markNeedsBuild();
      await tester.pumpAndSettle();
      expect(find.byType(NextEpisodeCard), findsOneWidget);
      expect(_transport, findsNothing);
      await _back(tester);
      expect(find.byType(NextEpisodeCard), findsNothing);
      expect(play.hasFocus, isTrue);
      await _back(tester);
      expect(_transport, findsNothing);
      expect(session.closed, isFalse);
    },
  );
}
