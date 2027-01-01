import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/l10n/strings.dart';
import 'package:jellume/player/battery.dart';
import 'package:jellume/player/cache_speed.dart';
import 'package:jellume/player/status_overlay.dart';
import 'package:jellume/ui/playback_glass.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';

class FakeBatteryDevice implements BatteryDevice {
  final StreamController<BatterySnapshot?> controller =
      StreamController<BatterySnapshot?>.broadcast();
  bool throwMissingPlugin = false;

  @override
  Stream<BatterySnapshot?> watch() {
    if (throwMissingPlugin) {
      throw MissingPluginException('battery unavailable');
    }
    return controller.stream;
  }

  Future<void> close() => controller.close();
}

void main() {
  group('cache speed formatting and parsing', () {
    test('formats zero, bytes, KB/s, MB/s and GB/s cleanly', () {
      expect(formatCacheSpeed(-100), '0 KB/s');
      expect(formatCacheSpeed(0), '0 KB/s');
      expect(formatCacheSpeed(512), '512 B/s');
      expect(formatCacheSpeed(1024), '1 KB/s');
      expect(formatCacheSpeed(100 * 1024), '100 KB/s');
      expect(formatCacheSpeed(1023 * 1024), '1023 KB/s');
      // 1023.5 KB/s rounds to 1024 KB/s, so promote cleanly to 1.0 MB/s.
      expect(formatCacheSpeed(1023 * 1024 + 512), '1.0 MB/s');
      expect(formatCacheSpeed((2.6 * 1024 * 1024).round()), '2.6 MB/s');
      expect(formatCacheSpeed(1024 * 1024 * 1024), '1.0 GB/s');
    });

    test('parses integer, decimal, empty and invalid mpv cache-speed values', () {
      expect(parseCacheSpeed(''), 0);
      expect(parseCacheSpeed('   '), 0);
      expect(parseCacheSpeed('-50'), 0);
      expect(parseCacheSpeed('NaN'), 0);
      expect(parseCacheSpeed('Infinity'), 0);
      expect(parseCacheSpeed('invalid'), 0);
      expect(parseCacheSpeed('102400'), 102400);
      expect(parseCacheSpeed('2726297.6'), 2726298);
    });
  });

  testWidgets('a retired relay cannot overwrite speed for another source', (
    tester,
  ) async {
    var a = 0, b = 0;
    final monitor = CacheSpeedMonitor(
      readProperty: (_) async => throw StateError('unused'),
    );
    addTearDown(monitor.dispose);
    monitor.startRelay(() => (bytes: a, atMs: a == 0 ? 0 : 250));
    a = 4096;
    await tester.pump(const Duration(milliseconds: 500));
    expect(monitor.bytesPerSecond.value, 16384);
    await tester.pump(const Duration(milliseconds: 500));
    expect(monitor.bytesPerSecond.value, 0);
    monitor.reset();
    monitor.startRelay(() => (bytes: b, atMs: b == 0 ? 1800 : 2800));
    a += 4096;
    await tester.pump(const Duration(milliseconds: 500));
    expect(monitor.bytesPerSecond.value, 0);
    b = 4096;
    await tester.pump(const Duration(milliseconds: 500));
    expect(monitor.bytesPerSecond.value, 4096);
    await monitor.stop();
    expect(monitor.bytesPerSecond.value, 0);
  });

  group('CacheSpeedMonitor', () {
    test('a three-second window smooths bursts and expires idle reads', () {
      final sample = RelaySpeedSample(0, 0, window: const Duration(seconds: 3));
      expect(sample.update(6000, 500), 12000);
      expect(sample.update(6000, 1500), 4000);
      expect(sample.update(6000, 2000), 3000);
      expect(sample.update(12000, 2500), 4800);
      expect(sample.update(12000, 3500), 2000);
      expect(sample.update(12000, 5500), 0);
      // A delayed tick uses the actual elapsed time, and a restarted
      // counter must not include any bytes from the previous transfer.
      expect(sample.update(24000, 9500), 3000);
      expect(sample.update(0, 10000), 0);
      expect(sample.update(1000, 10500), 2000);
      expect(sample.update(1000, 16500), 0);
    });

    test('polls periodically without overlapping slow reads and resets safely', () async {
      final firstRead = Completer<String>();
      var calls = 0;
      final monitor = CacheSpeedMonitor(
        interval: const Duration(milliseconds: 20),
        readProperty: (property) {
          expect(property, 'cache-speed');
          calls++;
          if (calls == 1) return firstRead.future;
          return Future.value('${2726298}');
        },
      );
      addTearDown(monitor.dispose);

      monitor.start();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      // Still waiting on the first read, so subsequent ticks must not overlap.
      expect(calls, 1);

      firstRead.complete('${100 * 1024}');
      await Future<void>.delayed(const Duration(milliseconds: 45));
      expect(calls, greaterThanOrEqualTo(2));
      expect(monitor.bytesPerSecond.value, 2726298);

      monitor.reset();
      expect(monitor.bytesPerSecond.value, 0);
    });

    test('stop waits for in-flight read and ignores its late result', () async {
      final pending = Completer<String>();
      final monitor = CacheSpeedMonitor(
        interval: const Duration(seconds: 10),
        readProperty: (_) => pending.future,
      );
      addTearDown(monitor.dispose);

      monitor.start();
      var stopDone = false;
      final stopping = monitor.stop().then((_) => stopDone = true);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(stopDone, isFalse);

      pending.complete('524288');
      await stopping;
      expect(stopDone, isTrue);
      expect(monitor.bytesPerSecond.value, 0);
    });

    test('falls back to zero when native property read throws', () async {
      var fail = false;
      final monitor = CacheSpeedMonitor(
        interval: const Duration(milliseconds: 20),
        readProperty: (_) async {
          if (fail) throw StateError('unavailable');
          return '204800';
        },
      );
      addTearDown(monitor.dispose);

      monitor.start();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(monitor.bytesPerSecond.value, 204800);

      fail = true;
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(monitor.bytesPerSecond.value, 0);
    });
  });

  group('BatterySnapshot and PlaybackBattery', () {
    test('parses platform maps and rejects invalid readings', () {
      expect(BatterySnapshot.fromPlatform(null), isNull);
      expect(BatterySnapshot.fromPlatform({'level': -1, 'charging': false}), isNull);
      expect(BatterySnapshot.fromPlatform({'level': 101, 'charging': false}), isNull);
      expect(BatterySnapshot.fromPlatform({'level': double.nan}), isNull);
      expect(
        BatterySnapshot.fromPlatform({'level': 87, 'charging': true}),
        const BatterySnapshot(level: 87, charging: true),
      );
      expect(
        BatterySnapshot.fromPlatform({'level': 20, 'charging': false}),
        const BatterySnapshot(level: 20, charging: false),
      );
    });

    test('tracks live stream updates and ignores late events after dispose', () async {
      final device = FakeBatteryDevice();
      addTearDown(device.close);
      final battery = PlaybackBattery(device: device);
      var notifications = 0;
      battery.addListener(() => notifications++);
      battery.start();

      device.controller.add(const BatterySnapshot(level: 87, charging: false));
      await Future<void>.delayed(Duration.zero);
      expect(battery.snapshot, const BatterySnapshot(level: 87, charging: false));
      expect(notifications, 1);

      // Duplicate snapshot does not trigger extra notifications.
      device.controller.add(const BatterySnapshot(level: 87, charging: false));
      await Future<void>.delayed(Duration.zero);
      expect(notifications, 1);

      device.controller.add(const BatterySnapshot(level: 88, charging: true));
      await Future<void>.delayed(Duration.zero);
      expect(battery.snapshot, const BatterySnapshot(level: 88, charging: true));
      expect(notifications, 2);

      battery.dispose();
      device.controller.add(const BatterySnapshot(level: 10, charging: false));
      await Future<void>.delayed(Duration.zero);
      expect(notifications, 2);
    });

    test('handles missing plugin gracefully without throwing', () {
      final device = FakeBatteryDevice()..throwMissingPlugin = true;
      addTearDown(device.close);
      final battery = PlaybackBattery(device: device);
      addTearDown(battery.dispose);

      expect(battery.start, returnsNormally);
      expect(battery.snapshot, isNull);
    });
  });

  group('BatteryIcon color rules', () {
    test('charging is green, unplugged > 20% is white, unplugged <= 20% is red', () {
      expect(
        BatteryIcon.colorFor(const BatterySnapshot(level: 87, charging: true)),
        BatteryIcon.chargingColor,
      );
      expect(
        BatteryIcon.colorFor(const BatterySnapshot(level: 15, charging: true)),
        BatteryIcon.chargingColor,
      );
      expect(
        BatteryIcon.colorFor(const BatterySnapshot(level: 87, charging: false)),
        BatteryIcon.normalColor,
      );
      expect(
        BatteryIcon.colorFor(const BatterySnapshot(level: 21, charging: false)),
        BatteryIcon.normalColor,
      );
      expect(
        BatteryIcon.colorFor(const BatterySnapshot(level: 20, charging: false)),
        BatteryIcon.lowColor,
      );
      expect(
        BatteryIcon.colorFor(const BatterySnapshot(level: 5, charging: false)),
        BatteryIcon.lowColor,
      );
      expect(
        BatteryIcon.colorFor(const BatterySnapshot(level: 0, charging: false)),
        BatteryIcon.lowColor,
      );
    });
  });

  group('PlaybackStatusBadge and PlaybackLoadingIndicator widgets', () {
    testWidgets('places white cache speed to the left of battery icon and updates live', (
      tester,
    ) async {
      final device = FakeBatteryDevice();
      addTearDown(device.close);
      final battery = PlaybackBattery(device: device)..start();
      addTearDown(battery.dispose);
      final speed = ValueNotifier<int>(100 * 1024);
      addTearDown(speed.dispose);

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: const [AppStrings.delegate],
          home: Scaffold(
            backgroundColor: Colors.black,
            body: Align(
              alignment: Alignment.topRight,
              child: PlaybackStatusBadge(
                cacheSpeed: speed,
                battery: battery,
              ),
            ),
          ),
        ),
      );

      // Before battery reports, cache speed is visible and battery is omitted.
      final speedFinder = find.byKey(const ValueKey('player-top-cache-speed'));
      expect(speedFinder, findsOneWidget);
      expect(find.text('100 KB/s'), findsOneWidget);
      expect(tester.widget<Text>(speedFinder).style?.color, Colors.white);
      expect(find.byKey(const ValueKey('player-battery-icon')), findsNothing);

      // Emit unplugged 87% battery.
      device.controller.add(const BatterySnapshot(level: 87, charging: false));
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const ValueKey('player-battery-icon')), findsOneWidget);
      expect(find.text('87%'), findsOneWidget);
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('player-battery-percent')))
            .style
            ?.color,
        Colors.white,
      );

      // Verify horizontal order: cache speed < battery icon < percentage text.
      final speedX = tester.getCenter(speedFinder).dx;
      final iconX = tester
          .getCenter(find.byKey(const ValueKey('player-battery-icon')))
          .dx;
      final percentX = tester
          .getCenter(find.byKey(const ValueKey('player-battery-percent')))
          .dx;
      expect(speedX, lessThan(iconX));
      expect(iconX, lessThan(percentX));

      // Live update cache speed and switch battery to charging and low states.
      speed.value = (2.6 * 1024 * 1024).round();
      device.controller.add(const BatterySnapshot(level: 20, charging: true));
      await tester.pump();
      await tester.pump();
      expect(find.text('2.6 MB/s'), findsOneWidget);
      expect(find.text('20%'), findsOneWidget);
      expect(
        tester.widget<BatteryIcon>(find.byType(BatteryIcon)).snapshot,
        const BatterySnapshot(level: 20, charging: true),
      );

      device.controller.add(const BatterySnapshot(level: 20, charging: false));
      await tester.pump();
      await tester.pump();
      expect(
        tester.widget<BatteryIcon>(find.byType(BatteryIcon)).snapshot,
        const BatterySnapshot(level: 20, charging: false),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('loading spinner displays synchronized white cache speed below it', (
      tester,
    ) async {
      final speed = ValueNotifier<int>(100 * 1024);
      addTearDown(speed.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            backgroundColor: Colors.black,
            body: Center(
              child: PlaybackLoadingIndicator(cacheSpeed: speed),
            ),
          ),
        ),
      );

      final spinnerFinder = find.byType(CircularProgressIndicator);
      final speedFinder = find.byKey(
        const ValueKey('player-loading-cache-speed'),
      );
      expect(spinnerFinder, findsOneWidget);
      expect(speedFinder, findsOneWidget);
      expect(find.text('100 KB/s'), findsOneWidget);
      expect(tester.widget<Text>(speedFinder).style?.color, Colors.white);
      expect(
        tester.getCenter(spinnerFinder).dy,
        lessThan(tester.getCenter(speedFinder).dy),
      );

      speed.value = (2.6 * 1024 * 1024).round();
      await tester.pump();
      expect(find.text('2.6 MB/s'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('PlaybackTopBar stays pinned at the top edge in portrait and landscape without colliding with center loading', (
      tester,
    ) async {
      for (final (size, padding) in [
        (const Size(390, 844), const EdgeInsets.only(top: 44, bottom: 34)),
        (const Size(844, 390), const EdgeInsets.symmetric(horizontal: 44)),
      ]) {
        final device = FakeBatteryDevice();
        addTearDown(device.close);
        final battery = PlaybackBattery(device: device)..start();
        addTearDown(battery.dispose);
        final speed = ValueNotifier<int>((2.6 * 1024 * 1024).round());
        addTearDown(speed.dispose);

        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: const [AppStrings.delegate],
            home: MediaQuery(
              data: MediaQueryData(size: size, padding: padding),
              child: Scaffold(
                backgroundColor: Colors.black,
                body: Stack(
                  fit: StackFit.expand,
                  children: [
                    Center(child: PlaybackLoadingIndicator(cacheSpeed: speed)),
                    PlaybackTopBar(
                      onClose: () {},
                      titleLogo: ConstrainedBox(
                        constraints: const BoxConstraints(
                          maxWidth: 168,
                          maxHeight: 40,
                        ),
                        child: const SizedBox(
                          key: ValueKey('test-title-logo'),
                          width: 120,
                          height: 40,
                        ),
                      ),
                      cacheSpeed: speed,
                      battery: battery,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        device.controller.add(const BatterySnapshot(level: 37, charging: false));
        await tester.pump();
        await tester.pump();

        final closeRect = tester.getRect(find.byType(IconButton));
        final logoRect = tester.getRect(find.byKey(const ValueKey('test-title-logo')));
        final statusRect = tester.getRect(find.byType(PlaybackStatusBadge));
        final spinnerRect = tester.getRect(find.byType(CircularProgressIndicator));

        // Close button, logo, and status badge must all sit at the very top
        // (right under SafeArea + 12px padding), never vertically centered.
        expect(closeRect.top, closeTo(padding.top + 12, 1.0));
        expect((logoRect.center.dy - closeRect.center.dy).abs(), lessThan(2.0));
        expect((statusRect.center.dy - closeRect.center.dy).abs(), lessThan(2.0));
        expect(closeRect.bottom, lessThan(spinnerRect.top));
        expect(logoRect.bottom, lessThan(spinnerRect.top));
        expect(statusRect.bottom, lessThan(spinnerRect.top));
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('both TV headers have a focusable close button and a frosted status badge', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1920, 1080);
      addTearDown(tester.view.reset);
      final device = FakeBatteryDevice();
      addTearDown(device.close);
      final battery = PlaybackBattery(device: device)..start();
      addTearDown(battery.dispose);
      final speed = ValueNotifier<int>(0);
      addTearDown(speed.dispose);

      for (final appleTv in [false, true]) {
        var closed = false;
        await tester.pumpWidget(
          TvMode(
            enabled: true,
            appleTv: appleTv,
            lightweightRendering: !appleTv,
            child: MaterialApp(
              home: Scaffold(
                body: PlaybackTopBar(
                  onClose: () => closed = true,
                  titleLogo: const Text('Fixture Title'),
                  cacheSpeed: speed,
                  battery: battery,
                ),
              ),
            ),
          ),
        );
        expect(find.text('Fixture Title'), findsOneWidget);
        final status = find.byType(PlaybackStatusBadge);
        expect(status, findsOneWidget);
        expect(find.byType(BatteryIcon), findsNothing);
        expect(find.byIcon(Icons.cast), findsNothing);
        expect(find.byType(BackdropFilter), findsNWidgets(2));
        final platform = appleTv ? 'ios' : 'android';
        final close = find.byType(IconButton);
        expect(tester.getSize(close), const Size.square(108));
        expect(tester.getSize(status).height, 108);
        expect(tester.getCenter(close).dy, tester.getCenter(status).dy);
        final glass = tester.widgetList<PlaybackGlass>(find.byType(PlaybackGlass));
        expect(glass.map((g) => g.bar), [PlaybackBar.status, PlaybackBar.status]);
        expect(tester.getTopLeft(close), const Offset(107, 87));
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp, platform: platform);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.select, platform: platform);
        await tester.pumpAndSettle();
        expect(closed, isTrue);
      }
    });

    testWidgets('top bar with status badge does not overflow on narrow screens with large text and high contrast', (
      tester,
    ) async {
      final device = FakeBatteryDevice();
      addTearDown(device.close);
      final battery = PlaybackBattery(device: device)..start();
      addTearDown(battery.dispose);
      final speed = ValueNotifier<int>((12.4 * 1024 * 1024).round());
      addTearDown(speed.dispose);

      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: const [AppStrings.delegate],
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 640),
              textScaler: TextScaler.linear(2),
              highContrast: true,
            ),
            child: Scaffold(
              backgroundColor: Colors.black,
              body: Stack(
                fit: StackFit.expand,
                children: [
                  PlaybackTopBar(
                    castButton: IconButton(
                      onPressed: () {},
                      icon: const Icon(Icons.cast),
                    ),
                    onClose: () {},
                    titleLogo: const SizedBox(height: 40),
                    cacheSpeed: speed,
                    battery: battery,
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      device.controller.add(const BatterySnapshot(level: 100, charging: true));
      await tester.pump();
      await tester.pump();
      expect(find.text('12.4 MB/s'), findsOneWidget);
      expect(find.text('100%'), findsOneWidget);
      final cast = find.widgetWithIcon(IconButton, Icons.cast);
      expect(cast.hitTestable(), findsOneWidget);
      expect(
        tester.getRect(cast).left,
        greaterThanOrEqualTo(tester.getRect(find.text('100%')).right - 0.01),
      );
      expect(tester.getSize(cast).width, greaterThanOrEqualTo(44));
      expect(tester.takeException(), isNull);
    });
  });
}
