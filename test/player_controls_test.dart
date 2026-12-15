import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/player/brightness.dart';
import 'package:jellume/player/gesture_surface.dart';
import 'package:jellume/player/queue.dart';
import 'package:jellume/player/transport_controls.dart';
import 'support/fixture_api.dart';

MediaItem episode(int index) => MediaItem({
  'Id': 'episode-$index',
  'Name': 'Episode $index',
  'Type': 'Episode',
  'SeriesId': 'series',
  'IndexNumber': index,
});

class QueueApi extends FixtureApi {
  int requests = 0;
  RequestScope? scope;
  Future<MediaPage> Function()? fetch;
  @override
  Future<MediaPage> queueEpisodes(String id, int offset, RequestScope work) {
    expect(id, 'series');
    expect(offset, 0);
    requests++;
    scope = work;
    return fetch?.call() ??
        Future.value(MediaPage([episode(1), episode(2), episode(3)], 3));
  }
}

class FakeBrightness implements BrightnessDevice {
  double value = .5;
  bool overridden = false;
  int resets = 0;
  final writes = <double>[];
  Future<double> Function()? onRead;
  Future<void> Function(double)? onWrite;
  @override
  Future<double> read() async => onRead == null ? value : await onRead!();
  @override
  Future<bool> hasOverride() async => overridden;
  @override
  Future<void> set(double next) async {
    writes.add(next);
    await onWrite?.call(next);
    value = next;
  }

  @override
  Future<void> reset() async {
    resets++;
  }
}

void main() {
  test(
    'supplied playback order and first/last boundaries remain stable',
    () async {
      final api = QueueApi();
      final queue = PlaybackQueue(api, episode(2), [
        episode(3),
        episode(2),
        episode(1),
      ]);
      addTearDown(queue.dispose);
      await queue.load();
      expect(api.requests, 0);
      expect(queue.adjacent(-1)?.id, 'episode-3');
      expect(queue.adjacent(1)?.id, 'episode-1');
      queue.select(episode(3));
      expect(queue.adjacent(-1), isNull);
      queue.select(episode(1));
      expect(queue.adjacent(1), isNull);
    },
  );

  test(
    'single episode entry loads its series, retries failures and deduplicates',
    () async {
      final api = QueueApi()
        ..fetch = () async => throw const FormatException('offline');
      final queue = PlaybackQueue(api, episode(2), []);
      addTearDown(queue.dispose);
      await queue.load();
      expect(queue.error, isFormatException);
      expect(queue.adjacent(1), isNull);
      api.fetch = () async =>
          MediaPage([episode(1), episode(2), episode(2), episode(3)], 4);
      await queue.load();
      expect(queue.error, isNull);
      expect(queue.items.length, 3);
      expect(queue.adjacent(1)?.id, 'episode-3');
    },
  );

  test(
    'disposing a pending queue cancels work and ignores its late response',
    () async {
      final pending = Completer<MediaPage>();
      final api = QueueApi()..fetch = () => pending.future;
      final queue = PlaybackQueue(api, episode(1), []);
      final load = queue.load();
      await queue.load();
      expect(api.requests, 1);
      expect(queue.adjacent(1), isNull);
      queue.dispose();
      expect(api.scope!.cancelled, true);
      pending.complete(MediaPage([episode(1), episode(2)], 2));
      await load;
      expect(queue.items, isEmpty);
    },
  );

  test(
    'a list without the current episode cannot choose an unrelated video',
    () async {
      final api = QueueApi()..fetch = () async => MediaPage([episode(7)], 1);
      final queue = PlaybackQueue(api, episode(1), []);
      addTearDown(queue.dispose);
      await queue.load();
      expect(queue.error, isFormatException);
      expect(queue.adjacent(1), isNull);
      final standalone = PlaybackQueue(api, media('movie'), []);
      addTearDown(standalone.dispose);
      await standalone.load();
      expect(standalone.hasContext, false);
      expect(api.requests, 1);
    },
  );

  test(
    'brightness exit waits for native writes then restores the previous override',
    () async {
      final gate = Completer<void>(), writing = Completer<void>();
      final device = FakeBrightness()..overridden = true;
      device.onWrite = (_) async {
        if (!writing.isCompleted) writing.complete();
        await gate.future;
      };
      final brightness = PlaybackBrightness(device: device);
      final first = brightness.set(.8);
      await writing.future;
      final second = brightness.set(.9);
      final close = brightness.close();
      gate.complete();
      await Future.wait([first, second, close]);
      expect(device.writes, [.8, .5]);
      expect(device.resets, 0);
      await brightness.set(1);
      expect(device.writes, [.8, .5]);
    },
  );

  test(
    'brightness follows the system again when no entry override existed',
    () async {
      final device = FakeBrightness();
      final brightness = PlaybackBrightness(device: device);
      await brightness.set(-1);
      expect(device.value, .05);
      await brightness.set(2);
      expect(device.value, 1);
      await brightness.close();
      await brightness.close();
      expect(device.resets, 1);
    },
  );

  test(
    'failed brightness reads can retry and an unused session does not reset the screen',
    () async {
      final device = FakeBrightness()
        ..onRead = () async => throw StateError('unavailable');
      final brightness = PlaybackBrightness(device: device);
      await expectLater(brightness.read(), throwsStateError);
      device.onRead = null;
      expect(await brightness.read(), .5);
      await brightness.close();
      expect(device.resets, 0);
    },
  );

  for (final width in [220.0, 240.0, 320.0, 345.0, 800.0]) {
    testWidgets(
      'all playback buttons stay in one usable row at $width with large text',
      (tester) async {
        var next = 0, fullscreen = 0, pip = 0, settings = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: width,
                  child: MediaQuery(
                    data: MediaQueryData(
                      size: Size(width, 900),
                      textScaler: const TextScaler.linear(2),
                    ),
                    child: PlaybackTransportControls(
                      playing: true,
                      showSwitch: true,
                      rewindSeconds: 5,
                      forwardSeconds: 120,
                      onNext: () => next++,
                      onPlayPause: () {},
                      onRewind: () {},
                      onForward: () {},
                      actions: [
                        IconButton(
                          tooltip: '小窗播放',
                          onPressed: () => pip++,
                          icon: const Icon(Icons.picture_in_picture_alt),
                        ),
                        IconButton(
                          tooltip: '弹幕',
                          onPressed: () {},
                          icon: const Icon(Icons.chat_bubble_outline),
                        ),
                      ],
                      settingsButton: IconButton(
                        tooltip: '更多播放设置',
                        onPressed: () => settings++,
                        icon: const Icon(Icons.more_horiz),
                      ),
                      fullscreenButton: IconButton(
                        tooltip: '横竖屏切换',
                        onPressed: () => fullscreen++,
                        icon: const Icon(Icons.fullscreen),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        expect(
          tester
              .widget<IconButton>(
                find.byWidgetPredicate(
                  (w) => w is IconButton && w.tooltip == '上一个视频',
                ),
              )
              .onPressed,
          isNull,
        );
        expect(find.byTooltip('快退 5 秒'), findsOneWidget);
        expect(find.text('5 秒'), findsNothing);
        expect(find.byTooltip('快进 120 秒'), findsOneWidget);
        expect(find.text('120 秒'), findsNothing);
        final toggle = find.byTooltip('横竖屏切换');
        final initial = tester.getRect(toggle);
        final more = find.byTooltip('更多播放设置');
        final initialMore = tester.getRect(more);
        if (width >= 240) {
          await tester.tap(more);
          expect(settings, 1);
          expect(more.hitTestable(), findsOneWidget);
        }
        expect(
          initial.right,
          closeTo(
            tester.getRect(find.byType(PlaybackTransportControls)).right,
            .01,
          ),
        );
        await tester.tap(toggle);
        expect(fullscreen, 1);
        await tester.ensureVisible(find.byTooltip('下一个视频'));
        await tester.tap(find.byTooltip('下一个视频'));
        expect(next, 1);
        await tester.ensureVisible(find.byTooltip('小窗播放'));
        await tester.tap(find.byTooltip('小窗播放'));
        expect(pip, 1);
        if (width < 240) {
          await tester.ensureVisible(more);
          await tester.tap(more);
          expect(settings, 1);
        }
        final buttons = find.descendant(
          of: find.byType(PlaybackTransportControls),
          matching: find.byType(IconButton),
        );
        final centers = buttons
            .evaluate()
            .map((e) => tester.getCenter(find.byWidget(e.widget)).dy)
            .toList();
        expect(centers.every((y) => (y - centers.first).abs() < .1), true);
        expect(
          tester.getSize(find.byType(PlaybackTransportControls)).height,
          48,
        );
        for (final button in buttons.evaluate()) {
          expect(
            tester.getSize(find.byWidget(button.widget)).width,
            greaterThanOrEqualTo(48),
          );
        }
        final scroll = find.byType(SingleChildScrollView);
        await tester.drag(scroll, const Offset(-600, 0));
        await tester.pumpAndSettle();
        expect(tester.getRect(toggle), initial);
        if (width >= 240) expect(tester.getRect(more), initialMore);
        await tester.tap(toggle);
        expect(fullscreen, 2);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'left vertical drag adjusts brightness, right drag adjusts media volume up to 100 percent',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final device = FakeBrightness();
      final brightness = PlaybackBrightness(device: device);
      addTearDown(brightness.close);
      var volume = 40.0, taps = 0, doubles = 0;
      await tester.pumpWidget(
        gestureScene(
          brightness,
          () => volume,
          (v) async => volume = v,
          tap: () => taps++,
          doubleTap: () => doubles++,
        ),
      );
      await tester.dragFrom(const Offset(80, 320), const Offset(0, -160));
      await tester.pump();
      expect(device.value, greaterThan(.5));
      expect(volume, 40);
      expect(find.textContaining('亮度'), findsOneWidget);
      expect(taps, 0);
      await tester.dragFrom(const Offset(240, 320), const Offset(0, -160));
      await tester.pump();
      expect(volume, greaterThan(40));
      expect(find.textContaining('音量'), findsOneWidget);
      await tester.dragFrom(const Offset(240, 320), const Offset(0, -1500));
      await tester.pump();
      expect(volume, 100);
      await tester.dragFrom(const Offset(240, 200), const Offset(0, 1500));
      await tester.pump();
      expect(volume, 0);
      await tester.tapAt(const Offset(160, 200));
      await tester.pump(const Duration(milliseconds: 350));
      expect(taps, 1);
      await tester.tapAt(const Offset(160, 200));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(const Offset(160, 200));
      await tester.pump(const Duration(milliseconds: 350));
      expect(doubles, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'top-edge vertical drags stay in the dead zone after crossing into video',
    (tester) async {
      for (final size in [const Size(320, 640), const Size(900, 500)]) {
        await tester.binding.setSurfaceSize(size);
        final device = FakeBrightness();
        final brightness = PlaybackBrightness(device: device);
        var reads = 0;
        final writes = <double>[];
        await tester.pumpWidget(
          gestureScene(
            brightness,
            () {
              reads++;
              return 50;
            },
            (value) async {
              writes.add(value);
            },
            viewPadding: const EdgeInsets.only(top: 60),
          ),
        );
        for (final x in [size.width * .25, size.width * .75]) {
          for (final y in [10.0, 63.0, 85.0]) {
            await tester.dragFrom(Offset(x, y), const Offset(0, 220));
            await tester.pump();
          }
        }
        expect(reads, 0);
        expect(writes, isEmpty);
        expect(device.writes, isEmpty);
        expect(find.textContaining('音量 '), findsNothing);
        await tester.dragFrom(
          Offset(size.width * .75, 180),
          const Offset(0, -60),
        );
        await tester.pump();
        expect(writes, isNotEmpty);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 1));
        await brightness.close();
      }
      await tester.binding.setSurfaceSize(null);
    },
  );

  testWidgets(
    'losing focus cancels a pending volume gesture before its read returns',
    (tester) async {
      final read = Completer<double>();
      final brightness = PlaybackBrightness(device: FakeBrightness());
      final writes = <double>[];
      await tester.pumpWidget(
        gestureScene(
          brightness,
          () => read.future,
          (value) async => writes.add(value),
        ),
      );
      final area = tester.getRect(find.byType(PlaybackGestureSurface));
      final pointer = await tester.startGesture(
        Offset(area.width * .75, area.height * .5),
      );
      await pointer.moveBy(const Offset(0, -80));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      read.complete(50);
      await tester.pump();
      await pointer.up();
      expect(writes, isEmpty);
      expect(find.textContaining('音量 '), findsNothing);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
      await brightness.close();
    },
  );

  testWidgets('a late brightness read after leaving cannot change brightness', (
    tester,
  ) async {
    final read = Completer<double>();
    final device = FakeBrightness()..onRead = () => read.future;
    final brightness = PlaybackBrightness(device: device);
    await tester.pumpWidget(gestureScene(brightness, () => 50, (_) async {}));
    await tester.dragFrom(const Offset(80, 200), const Offset(0, -100));
    await tester.pumpWidget(const SizedBox.shrink());
    await brightness.close();
    read.complete(.5);
    await tester.pump(const Duration(milliseconds: 100));
    expect(device.writes, isEmpty);
    expect(tester.takeException(), isNull);
  });
}

Widget gestureScene(
  PlaybackBrightness brightness,
  FutureOr<double> Function() read,
  Future<void> Function(double) write, {
  VoidCallback? tap,
  VoidCallback? doubleTap,
  EdgeInsets viewPadding = EdgeInsets.zero,
}) => MaterialApp(
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(viewPadding: viewPadding),
    child: child!,
  ),
  home: Scaffold(
    body: PlaybackGestureSurface(
      brightness: brightness,
      readVolume: read,
      setVolume: write,

      onTap: tap ?? () {},
      onDoubleTap: doubleTap ?? () {},
      onStart: () {},
      onEnd: () {},
      onLongPressStart: (_) {},
      onLongPressEnd: (_) {},
      onLongPressCancel: () {},
      onError: (e) => throw e,
    ),
  ),
);
