import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/main.dart';
import 'package:jellume/ui/browse.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/home.dart';
import 'package:jellume/ui/settings.dart';

// Run only through tool/run_android_test.py on a personal Android device.
// The markers delimit active gestures for Android FrameTimeline analysis;
// Flutter UI/raster durations alone are not screen presentation FPS.
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  testWidgets('home, library and settings frame budget', (tester) async {
    const nativeInput = bool.fromEnvironment('NATIVE_BROWSE_INPUT');
    final previousInput = binding.shouldPropagateDevicePointerEvents;
    binding.shouldPropagateDevicePointerEvents = nativeInput;
    addTearDown(
      () => binding.shouldPropagateDevicePointerEvents = previousInput,
    );
    await Glass.initialize();
    const base = String.fromEnvironment(
      'TEST_SERVER_URL',
      defaultValue: 'http://127.0.0.1:5277',
    );
    final app = AppState(await SharedPreferences.getInstance());
    const server = Server(
      id: 'browsing-benchmark',
      name: '合成性能测试',
      address: '$base/proxy',
      protocol: 'jellyfin',
      userId: 'fixture-user',
      userName: 'fixture',
      token: 'synthetic-token',
      deviceId: 'browsing-benchmark',
    );
    app.servers = [server];
    app.activeId = server.id;
    app.settings = {...AppState.defaults, 'language': 'zh-Hans'};
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      app.dispose();
    });
    await tester.pumpWidget(JellumeApp(app: app));
    Future<void> waitFor(Finder finder) async {
      for (var i = 0; i < 200 && finder.evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(finder, findsWidgets);
    }

    await waitFor(find.byType(HeroCarousel));
    await tester.pumpAndSettle(const Duration(milliseconds: 16));
    binding.reportData ??= {};
    binding.reportData!['environment'] = {
      'refresh_rate_hz': tester.view.display.refreshRate,
      'device_pixel_ratio': tester.view.devicePixelRatio,
      'physical_width': tester.view.physicalSize.width,
      'physical_height': tester.view.physicalSize.height,
      'target_fps': 90,
    };

    void marker(String edge, String name) =>
        debugPrintSynchronously('BROWSE_BENCH_$edge $name');

    Future<void> nativeGesture(Offset from, Offset to, int duration) async {
      final ratio = tester.view.devicePixelRatio;
      final client = HttpClient();
      try {
        final request = await client.postUrl(
          Uri.parse('http://127.0.0.1:5278/swipe'),
        );
        request.headers.contentType = ContentType.json;
        final payload = utf8.encode(
          jsonEncode({
            'x1': (from.dx * ratio).round(),
            'y1': (from.dy * ratio).round(),
            'x2': (to.dx * ratio).round(),
            'y2': (to.dy * ratio).round(),
            'duration': duration,
          }),
        );
        request.contentLength = payload.length;
        request.add(payload);
        final response = await request.close();
        await response.drain<void>();
        expect(response.statusCode, 200);
      } finally {
        client.close(force: true);
      }
    }

    Future<void> tap(Finder finder) async {
      if (nativeInput) {
        final point = tester.getCenter(finder);
        await nativeGesture(point, point, 50);
      } else {
        await tester.tap(finder);
      }
    }

    Future<void> scroll(String name, Finder scrollView) async {
      final scrollable = find
          .descendant(of: scrollView, matching: find.byType(Scrollable))
          .first;
      final position = tester.state<ScrollableState>(scrollable).position;
      if (position.maxScrollExtent <= 0) {
        binding.reportData!['${name}_skipped'] = 'content fits viewport';
        return;
      }
      // Keep moving inside the extent, including the short settings overview.
      final distance = (position.maxScrollExtent * .75).clamp(20.0, 420.0);
      var gesture = 0;
      Future<void> pair({required bool measure}) async {
        for (final direction in [-1.0, 1.0]) {
          final label = '$name/${gesture++}';
          if (measure) marker('BEGIN', label);
          if (nativeInput) {
            final center = tester.getCenter(scrollView);
            final delta = distance * direction / 2;
            await nativeGesture(
              center.translate(0, -delta),
              center.translate(0, delta),
              1500,
            );
          } else {
            await tester.timedDrag(
              scrollView,
              Offset(0, distance * direction),
              const Duration(milliseconds: 1500),
              frequency: 120,
            );
          }
          if (measure) marker('END', label);
          await tester.pumpAndSettle(const Duration(milliseconds: 16));
        }
      }

      await pair(measure: false);
      await binding.watchPerformance(() async {
        for (var i = 0; i < 3; i++) {
          await pair(measure: true);
        }
      }, reportKey: name);
    }

    final home = find.descendant(
      of: find.byType(HomePage),
      matching: find.byType(CustomScrollView),
    );
    await scroll('home_scroll', home);
    await tester.ensureVisible(find.byType(LibraryTile, skipOffstage: false).first);
    await tester.pumpAndSettle(const Duration(milliseconds: 16));
    await tap(find.byType(LibraryTile).first);
    await waitFor(find.byType(BrowsePage));
    await waitFor(find.byType(MediaCard));
    await tester.pumpAndSettle(const Duration(milliseconds: 16));
    await scroll(
      'library_scroll',
      find.descendant(
        of: find.byType(BrowsePage),
        matching: find.byType(CustomScrollView),
      ),
    );
    await tap(find.byType(BackButton).last);
    await tester.pumpAndSettle(const Duration(milliseconds: 16));
    await tap(find.text('设置').last);
    await tester.pumpAndSettle(const Duration(milliseconds: 16));
    await scroll(
      'settings_scroll',
      find.descendant(
        of: find.byType(SettingsPage),
        matching: find.byType(ListView),
      ),
    );
    await tester.ensureVisible(find.text('列表').last);
    await tester.pumpAndSettle(const Duration(milliseconds: 16));
    await tap(find.text('列表').last);
    await tester.pumpAndSettle(const Duration(milliseconds: 16));
    await scroll(
      'settings_detail_scroll',
      find.descendant(
        of: find.byType(SettingsDetail),
        matching: find.byType(CustomScrollView),
      ),
    );
    await tap(find.byType(BackButton).last);
    await tester.pumpAndSettle(const Duration(milliseconds: 16));
    await binding.watchPerformance(() async {
      for (var i = 0; i < 6; i++) {
        marker('BEGIN', 'settings_enter/$i');
        await tap(find.text('列表').last);
        await tester.pumpAndSettle(const Duration(milliseconds: 16));
        marker('END', 'settings_enter/$i');
        marker('BEGIN', 'settings_exit/$i');
        await tap(find.byType(BackButton).last);
        await tester.pumpAndSettle(const Duration(milliseconds: 16));
        marker('END', 'settings_exit/$i');
      }
    }, reportKey: 'settings_navigation');
    expect(tester.takeException(), isNull);
  });
}
