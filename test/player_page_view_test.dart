import 'dart:async';
import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/error_reports.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/player/gesture_surface.dart';
import 'package:jellume/player/next_episode_card.dart';
import 'package:jellume/player/playback_window.dart';
import 'package:jellume/player/player_page.dart';
import 'package:jellume/player/segment_button.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/player/status_overlay.dart';
import 'package:jellume/player/subtitle_timing.dart';
import 'package:jellume/player/translated_subtitles.dart';
import 'package:jellume/player/transport_controls.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

class _ViewApi extends FixtureApi {
  Object? itemFailure;

  @override
  Future<MediaItem> item(String id, RequestScope scope) async {
    if (itemFailure case final error?) throw error;
    return MediaItem({'Id': id, 'Type': 'Episode', 'SeriesId': 'show'});
  }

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
final _speed = find.byKey(const ValueKey('playback-speed'));
final _menus = find.byType(SheetHeader, skipOffstage: false);
final _video = find.byWidgetPredicate(
  (w) => w is ExcludeFocus && w.key is ObjectKey,
);

PlaybackSession _activeSession(WidgetTester tester) {
  // The page owns the session. The native view follows its current renderer,
  // which can be replaced within the same session when switching iOS audio.
  final page = tester.state(find.byType(PlayerPage)) as dynamic;
  final session = page.session as PlaybackSession;
  expect(
    tester.widget<ExcludeFocus>(_video).key,
    ObjectKey(session.applePlayer),
  );
  return session;
}

Future<PlaybackSession> _mount(
  WidgetTester tester, {
  bool tv = false,
  int episodeIndex = 0,
  _ViewApi? api,
  ErrorReports? reports,
  Size size = const Size(960, 540),
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final app = FixtureApp(
    await SharedPreferences.getInstance(),
    api ?? _ViewApi(),
    reports: reports,
  );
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
  if (reports != null) {
    await tester.pumpAndSettle();
    if (find.text('不发送').evaluate().isNotEmpty) {
      await tester.tap(find.text('不发送'));
      await tester.pumpAndSettle();
    }
  }
  final session = _activeSession(tester);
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

Future<void> _replaceServer(
  WidgetTester tester,
  PlaybackSession session,
  Json patch,
) async {
  final page = tester.element(find.byType(PlayerPage, skipOffstage: false));
  final server = Server.fromJson({...session.server.toJson(), ...patch});
  session.app.servers = [server];
  await session.app.select(server);
  await tester.pump(); // The account change schedules exit after layout.
  // media_kit cancels its stream subscriptions on the platform event loop.
  for (var i = 0; i < 12 && session.closed && page.mounted; i++) {
    await tester.runAsync(drain);
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'failed episode lookup has its own opt-in preview and cancellation stays silent',
    (tester) async {
      final dir = Directory.systemTemp.createTempSync('episode-test-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final api = _ViewApi();
      final reports = ErrorReports(
        dsn: 'https://public@errors.invalid/1',
        cache: dir,
        device: 'tvOS',
      );
      final old = await _mount(tester, api: api, reports: reports);
      api.itemFailure = const ApiException(404);
      tester.widget<PlaybackTransportControls>(_transport).onNext!();
      await tester.pumpAndSettle();
      expect(old.closed, isFalse);
      await tester.tap(find.text('查看报告'));
      await tester.pumpAndSettle();
      final preview = tester
          .widget<Text>(find.textContaining('"event_id"'))
          .data!;
      expect(preview, contains('"phase": "episodeLookup"'));
      expect(preview, contains('"http": "404"'));
      expect(preview, isNot(contains('episode-')));
      expect(preview, isNot(contains('player_state')));
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('不发送'));
      await tester.pumpAndSettle();
      api.itemFailure = const Cancelled();
      tester.widget<PlaybackTransportControls>(_transport).onNext!();
      await tester.pumpAndSettle();
      expect(find.text('发送报告'), findsNothing);
      expect(old.closed, isFalse);
      expect(dir.listSync(recursive: true).whereType<File>(), isEmpty);
    },
  );

  testWidgets(
    'renaming a server keeps the player, rotating the login closes it',
    (tester) async {
      final session = await _mount(tester, tv: true);
      await _replaceServer(tester, session, {'name': 'Renamed'});
      expect(session.closed, isFalse);
      expect(find.byType(PlayerPage), findsOneWidget);
      await _replaceServer(tester, session, {'token': 'replacement'});
      expect(session.closed, isTrue);
      expect(find.byType(PlayerPage), findsNothing);
    },
  );

  testWidgets('a renamed login can still switch episodes', (tester) async {
    final session = await _mount(tester);
    await _replaceServer(tester, session, {'name': 'Renamed'});
    tester.widget<PlaybackTransportControls>(_transport).onNext!();
    await tester.pump();
    await tester.runAsync(drain);
    await tester.pumpAndSettle();
    expect(session.closed, isTrue);
    final current = _activeSession(tester);
    expect(current.item.id, 'episode-2');
    expect(current.server, same(session.app.active));
  });

  for (final (size, covered) in [
    (const Size(960, 540), false),
    (const Size(390, 844), true),
  ]) {
    testWidgets(
      'login change closes nested menus at $size (covered: $covered)',
      (tester) async {
        final session = await _mount(tester, size: size);
        await tester.tap(find.byTooltip('更多播放设置'));
        await tester.pumpAndSettle();
        await tester.tap(_speed);
        await tester.pumpAndSettle();
        expect(find.text('1.5×'), findsOneWidget);
        expect(_menus, findsNWidgets(2));
        if (covered) {
          unawaited(
            showDialog<void>(
              context: tester.element(find.text('1.5×')),
              builder: (_) => const AlertDialog(title: Text('Unrelated')),
            ),
          );
          await tester.pumpAndSettle();
        }

        await _replaceServer(tester, session, {'token': 'replacement'});
        expect(session.closed, isTrue);
        expect(_menus, findsNothing);
        expect(find.byType(PlayerPage, skipOffstage: false), findsNothing);
        if (covered) {
          expect(find.text('Unrelated').hitTestable(), findsOneWidget);
          await _back(tester);
        }
        expect(
          tester.state<NavigatorState>(find.byType(Navigator)).canPop(),
          isFalse,
        );
      },
    );
  }

  testWidgets('external removal also closes a menu before its first frame', (
    tester,
  ) async {
    final session = await _mount(tester);
    final player = ModalRoute.of(tester.element(find.byType(PlayerPage)))!;
    await tester.tap(find.byTooltip('更多播放设置'));
    await tester.pumpAndSettle();
    await tester.tap(_speed);
    player.navigator!.removeRoute(player);
    await tester.pumpAndSettle();
    await tester.runAsync(drain);
    await tester.pumpAndSettle();
    expect(session.closed, isTrue);
    expect(_menus, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a rename keeps the open season settings usable', (tester) async {
    final session = await _mount(tester);
    await session.app.setSetting('skipSegmentButton', true);
    await tester.tap(find.byTooltip('更多播放设置'));
    await tester.pumpAndSettle();
    final season = find.text('本季片头片尾时长');
    expect(season, findsOneWidget);
    await _replaceServer(tester, session, {'name': 'Renamed'});
    expect(season, findsOneWidget);
    await tester.ensureVisible(season);
    await tester.tap(season);
    await tester.pumpAndSettle();
    tester.widget<Slider>(find.byType(Slider).first).onChanged!(42);
    await tester.pump();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(session.app.settings[session.seasonKey]['intro'], 42);
    expect(find.text('播放设置'), findsOneWidget);
    expect(session.closed, isFalse);
  });

  testWidgets('login change dismisses subtitle timing and pending sync', (
    tester,
  ) async {
    final session = await _mount(tester);
    final release = Completer<void>();
    late RequestScope request;
    session.captionChoices = [(source: 0, target: null)];
    session.captions = CaptionTranslation([
      CaptionTrack([const CaptionLine(0, 1000, 'Subtitle')], null),
    ], () => 0);
    session.subtitleMatcher = (s, t, i, work, {required allowAudio}) async {
      request = work;
      await release.future;
      return null;
    };
    await tester.tap(find.byTooltip('字幕'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('字幕时间轴校准'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('subtitle-sync-start')));
    await tester.pump();
    expect(find.text('正在匹配字幕时间轴'), findsOneWidget);
    expect(request.cancelled, isFalse);

    await _replaceServer(tester, session, {'userId': 'another-user'});
    expect(request.cancelled, isTrue);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(SubtitleTimingPanel, skipOffstage: false), findsNothing);
    expect(_menus, findsNothing);
    expect(find.byType(PlayerPage), findsNothing);
    release.complete();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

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
    await tester.tap(_speed);
    await tester.pumpAndSettle();
    await tester.tap(find.text('1.5×'));
    await tester.pumpAndSettle();
    expect(session.player.state.rate, 1.5);
    expect(find.text('播放设置'), findsOneWidget);
    expect(tester.widget<PlaybackGestureSurface>(_gestures).seekEnabled, false);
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
    await _replaceServer(tester, session, {'name': 'Renamed'});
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

      await _replaceServer(tester, session, {'name': 'Renamed'});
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
