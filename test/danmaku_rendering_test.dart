import 'dart:io';
import 'dart:math' show min;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/player/danmaku.dart';
import 'package:jellume/player/danmaku_text_cache.dart';

void main() {
  testWidgets('interpolates only while running and bounds stale samples', (
    tester,
  ) async {
    const comments = [DanmakuComment(0, 1, 0xffffff, 'test')];
    Future<Duration> sample(double time, double rate) async {
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(),
          child: DanmakuLayer(
            comments: comments,
            time: time,
            interpolationRate: rate,
            duration: 8,
            fontSize: 20,
            area: 1,
            opacity: 1,
          ),
        ),
      );
      return tester.binding.currentSystemFrameTimeStamp;
    }

    // A live pump waits for vsync after its delay. With the fake clock the
    // frame delta is exact. The layer extrapolates for at most 500 ms.
    double elapsedSince(Duration frame) {
      final elapsed = tester.binding.currentSystemFrameTimeStamp - frame;
      expect(elapsed, greaterThan(Duration.zero));
      return min(.5, elapsed.inMicroseconds / Duration.microsecondsPerSecond);
    }

    double displayed() {
      final dynamic state = tester.state(find.byType(DanmakuLayer));
      return state.displayTime.value as double;
    }

    final start = await sample(1, 1);
    await tester.pump(const Duration(milliseconds: 100));
    expect(displayed(), closeTo(1 + elapsedSince(start), .001));

    // The old rate still drives the tick before each widget update.
    final speedChange = await sample(1, 2);
    final atSpeedChange = 1 + elapsedSince(start);
    expect(displayed(), closeTo(atSpeedChange, .001));
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      displayed(),
      closeTo(atSpeedChange + 2 * elapsedSince(speedChange), .001),
    );

    // Pause or buffering can arrive before the next position event.
    await sample(1, 0);
    final paused = atSpeedChange + 2 * elapsedSince(speedChange);
    expect(displayed(), closeTo(paused, .001));
    await tester.pump(const Duration(seconds: 1));
    expect(displayed(), closeTo(paused, .001));
    expect(tester.hasRunningAnimations, isFalse);
    await sample(7, 0);
    expect(displayed(), 7);
    final resumed = await sample(7, 1);
    await tester.pump(const Duration(milliseconds: 250));
    expect(displayed(), closeTo(7 + elapsedSince(resumed), .001));
    final poll = await sample(7.22, 1);
    // Only drift below 100 ms is smoothed. A late frame can cross that boundary.
    final predicted = 7 + elapsedSince(resumed);
    final atPoll = (predicted - 7.22).abs() < .1 ? predicted : 7.22;
    expect(displayed(), closeTo(atPoll, .001));
    await tester.pump(const Duration(milliseconds: 250));
    expect(displayed(), closeTo(7.22 + elapsedSince(poll), .001));

    // Exercise a late sample even on the fake clock (150 ms behind).
    await sample(7.32, 1);
    expect(displayed(), 7.32);

    await sample(2, 1);
    expect(displayed(), 2);
    await tester.pump(const Duration(milliseconds: 250));
    expect(displayed(), 2);
    await sample(2.1, 1);
    await tester.pump(const Duration(milliseconds: 300));
    await sample(2.1, 1);
    await tester.pump(const Duration(seconds: 1));
    expect(displayed(), 2.6);
    expect(tester.hasRunningAnimations, isFalse);
    await sample(12, 1);
    await tester.pump(const Duration(milliseconds: 50));
    expect(displayed(), 12);
    final advanced = await sample(12.1, 1);
    await tester.pump(const Duration(milliseconds: 50));
    expect(displayed(), closeTo(12.1 + elapsedSince(advanced), .001));
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.hasRunningAnimations, isFalse);
  });

  test('single lane keeps the third comment across 2D and backward seeks', () {
    for (final mode in [5, 4, 1, 6]) {
      final comments = [
        for (final t in [0.0, 6.0, 12.0])
          DanmakuComment(t, mode, 0xffffff, 'row'),
      ];
      final schedule = DanmakuSchedule();
      var measures = 0;
      List<double> visible(double time, {int lanes = 1}) => schedule
          .visible(
            comments: comments,
            time: time,
            duration: 10,
            lanes: lanes,
            widthAvailable: 100,
            fontSize: 20,
            measure: (_, _) {
              measures++;
              return 200;
            },
          )
          .map((p) => p.comment.time)
          .toList();
      expect(visible(19.9), [12]);
      final before = measures;
      expect(visible(20.1), [12]);
      expect(visible(7), [0]);
      expect(visible(21.9), [12]);
      expect(visible(22.1), isEmpty);
      expect(measures, before);
      expect(visible(7, lanes: 2), [0, 6]);
      expect(visible(20.1), [12]);
    }
  });

  testWidgets(
    'visible text textures are bounded and keep the vector appearance',
    (tester) async {
      final cache = DanmakuTextCache(maxRasterBytes: 512 * 1024)
        ..configure(fontSize: 20, opacity: .85, pixelRatio: 2);
      addTearDown(cache.clear);
      final capture = GlobalKey();
      Future<List<int>> snapshot(bool raster) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Center(
              child: RepaintBoundary(
                key: capture,
                child: SizedBox(
                  width: 320,
                  height: 120,
                  child: ColoredBox(
                    color: Colors.indigo,
                    child: CustomPaint(painter: _PaintText(cache, raster)),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        return (await tester.runAsync(() async {
          final image =
              await (capture.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage(pixelRatio: 2);
          final bytes = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          await capturePixels(image, raster ? 'text-raster' : 'text-vector');
          image.dispose();
          return bytes!.buffer.asUint8List().toList();
        }))!;
      }

      final vector = await snapshot(false);
      final raster = await snapshot(true);
      var maxDifference = 0;
      for (var i = 0; i < vector.length; i++) {
        final difference = (vector[i] - raster[i]).abs();
        if (difference > maxDifference) maxDifference = difference;
      }
      // Premultiplied-alpha rounding can differ by a few values after flattening.
      expect(maxDifference, lessThanOrEqualTo(12));
      expect(cache.rasterBytes, greaterThan(0));
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      for (var i = 0; i < 40; i++) {
        final text = '不同弹幕 $i';
        cache.paint(
          canvas,
          text,
          0xffffff,
          cache.resolve(text, 0xffffff),
          Offset.zero,
        );
        expect(cache.rasterBytes, lessThanOrEqualTo(cache.maxRasterBytes));
      }
      recorder.endRecording().dispose();
      final layouts = cache.layouts;
      cache.configure(fontSize: 20, opacity: .85, pixelRatio: 3);
      expect(cache.rasterBytes, 0);
      expect(cache.layouts, layouts);
      // Overlong text keeps vector drawing without a huge offscreen allocation.
      final longRecorder = ui.PictureRecorder();
      final text = '长文本' * 200;
      cache.paint(
        Canvas(longRecorder),
        text,
        0xffffff,
        cache.resolve(text, 0xffffff),
        Offset.zero,
      );
      longRecorder.endRecording().dispose();
      expect(cache.rasterBytes, 0);
      cache.clear();
      expect(cache.length, 0);
    },
  );

  testWidgets(
    'danmaku paragraphs are reused, bounded and invalidated by style',
    (tester) async {
      final cache = DanmakuTextCache()..configure(fontSize: 24, opacity: .85);
      addTearDown(cache.clear);
      final first = cache.resolve('弹幕 layout', 0xffffff);
      final width = first.width;
      expect(cache.resolve('弹幕 layout', 0xffffff), same(first));
      expect(cache.layouts, 1);
      expect(cache.resolve('弹幕 layout', 0xff0000), isNot(same(first)));
      for (var i = 0; i < DanmakuTextCache.capacity; i++) {
        cache.resolve('comment $i', 0xffffff);
      }
      expect(cache.length, DanmakuTextCache.capacity);
      expect(cache.resolve('弹幕 layout', 0xffffff), isNot(same(first)));
      cache.configure(fontSize: 36, opacity: .85);
      expect(cache.length, 0);
      final larger = cache.resolve('弹幕 layout', 0xffffff);
      expect(larger.width, greaterThan(width));
      cache.configure(fontSize: 36, opacity: .4);
      final dimmer = cache.resolve('弹幕 layout', 0xffffff);
      expect(dimmer, isNot(same(larger)));
      expect((dimmer.text as TextSpan).style!.color!.a, closeTo(.4, .005));
      cache.clear();
      expect(cache.length, 0);
    },
  );

  testWidgets('cached danmaku preserves seeking, styles and resize pixels', (
    tester,
  ) async {
    final capture = GlobalKey();
    const comments = [
      DanmakuComment(0, 1, 0xffffff, '滚动弹幕 A'),
      DanmakuComment(.5, 5, 0xffaa55, '顶部弹幕'),
      DanmakuComment(1, 4, 0xaaffff, '底部弹幕'),
      DanmakuComment(1.5, 6, 0xffffff, '反向弹幕 B'),
      DanmakuComment(2, 1, 0xffffff, '较长的混合 text 弹幕'),
    ];
    Future<void> scene(
      double time, {
      double width = 360,
      double fontSize = 20,
      double opacity = .85,
      double? pixelRatio,
      Key? key,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(
              devicePixelRatio: pixelRatio ?? tester.view.devicePixelRatio,
            ),
            child: Center(
              child: RepaintBoundary(
                key: capture,
                child: SizedBox(
                  width: width,
                  height: 240,
                  child: ColoredBox(
                    color: Colors.indigo,
                    child: DanmakuLayer(
                      key: key,
                      comments: comments,
                      time: time,
                      duration: 8,
                      fontSize: fontSize,
                      area: .75,
                      opacity: opacity,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    Future<List<int>> pixels([
      String? name,
    ]) async => (await tester.runAsync(() async {
      final boundary =
          capture.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await boundary.toImage();
      final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (name != null) await capturePixels(image, name);
      image.dispose();
      return bytes!.buffer.asUint8List().toList();
    }))!;

    await scene(4);
    final initial = await pixels('danmaku-initial');
    final dynamic state = tester.state(find.byType(DanmakuLayer));
    final cache = state.textCache as DanmakuTextCache;
    final layouts = cache.layouts;
    await scene(5);
    expect(listEquals(await pixels(), initial), isFalse);
    expect(cache.layouts, layouts);
    await scene(1);
    await scene(4);
    final restored = await pixels('danmaku-restored');
    expectPixelsNear(restored, initial);
    await scene(4, pixelRatio: 2);
    expect(cache.rasterBytes, greaterThan(0));
    await scene(4, width: 300, fontSize: 28, opacity: .5);
    final changed = await pixels('danmaku-resized');
    await scene(
      4,
      width: 300,
      fontSize: 28,
      opacity: .5,
      key: const ValueKey('fresh-cache'),
    );
    expectPixelsNear(await pixels('danmaku-fresh'), changed);
    expect(cache.length, 0); // Disposed layers release their native paragraphs.
    expect(tester.takeException(), isNull);
  });
}

void expectPixelsNear(List<int> actual, List<int> expected) {
  expect(actual.length, expected.length);
  var maximum = 0;
  var total = 0;
  for (var i = 0; i < actual.length; i++) {
    final difference = (actual[i] - expected[i]).abs();
    total += difference;
    if (difference > maximum) maximum = difference;
  }
  // Offscreen GPU sampling can round edge channels. Bound both the peak and
  // mean error so a changed glyph, lane or style cannot pass as readback noise.
  expect(maximum, lessThanOrEqualTo(12));
  expect(total / actual.length, lessThan(.02));
}

Future<void> capturePixels(ui.Image image, String name) async {
  if (!const bool.fromEnvironment('CAPTURE_PIXELS')) return;
  final png = await image.toByteData(format: ui.ImageByteFormat.png);
  final file = File('${Directory.systemTemp.path}/$name.png');
  await file.writeAsBytes(png!.buffer.asUint8List());
  debugPrint('PIXEL capture ${file.path}');
}

class _PaintText extends CustomPainter {
  final DanmakuTextCache cache;
  final bool raster;
  _PaintText(this.cache, this.raster);
  @override
  void paint(Canvas canvas, Size size) {
    const text = '混合 text 弹幕';
    final painter = cache.resolve(text, 0xffffff);
    if (raster) {
      cache.paint(canvas, text, 0xffffff, painter, const Offset(20, 20));
    } else {
      painter.paint(canvas, const Offset(20, 20));
    }
  }

  @override
  bool shouldRepaint(_PaintText oldDelegate) => oldDelegate.raster != raster;
}
