import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as liquid;
import 'package:integration_test/integration_test.dart';
import 'package:jellume/ui/components.dart';

import '../test/glass_rendering_test.dart' as regression;
import '../test/playback_glass_test.dart' as playback;

int backdropPasses(Layer layer) {
  var count = layer is BackdropFilterLayer ? 1 : 0;
  if (layer is ContainerLayer) {
    for (
      Layer? child = layer.firstChild;
      child != null;
      child = child.nextSibling
    ) {
      count += backdropPasses(child);
    }
  }
  return count;
}

Future<void> main() async {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  await Glass.initialize();
  if (!Glass.shadersReady) {
    throw StateError('Native glass shaders failed to initialize');
  }
  // Run the same pixel and lifecycle checks on the native rendering backend,
  // including refraction (unavailable in the host widget-test backend).
  regression.main();
  playback.main();

  testWidgets('changing capture, tint and shape restores the live material', (
    tester,
  ) async {
    final boundaryKey = GlobalKey();
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawColor(Colors.cyan, BlendMode.src);
    final picture = recorder.endRecording();
    final capture = picture.toImageSync(160, 80);
    picture.dispose();
    addTearDown(capture.dispose);

    Future<List<int>> draw({
      required bool captured,
      required bool dark,
      required double radius,
      Key? layerKey,
    }) async {
      final settings = Glass.navigationSettings(dark: dark);
      await tester.pumpWidget(
        MaterialApp(
          home: Align(
            alignment: Alignment.topLeft,
            child: RepaintBoundary(
              key: boundaryKey,
              child: ColoredBox(
                color: Colors.amber,
                child: liquid.LiquidGlassLayer(
                  key: layerKey,
                  settings: settings,
                  captureImage: captured ? capture : null,
                  child: liquid.AdaptiveGlass(
                    quality: liquid.GlassQuality.premium,
                    useOwnLayer: false,
                    settings: settings,
                    shape: liquid.LiquidRoundedSuperellipse(
                      borderRadius: radius,
                    ),
                    child: const SizedBox(width: 160, height: 80),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final boundary =
          boundaryKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      return (await tester.runAsync(() async {
        final image = await boundary.toImage(
          pixelRatio: tester.view.devicePixelRatio,
        );
        try {
          final bytes = (await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!;
          return bytes.buffer.asUint8List(
            bytes.offsetInBytes,
            bytes.lengthInBytes,
          );
        } finally {
          image.dispose();
        }
      }))!;
    }

    final live = await draw(captured: false, dark: false, radius: 26);
    final frozen = await draw(captured: true, dark: false, radius: 26);
    expect(frozen, isNot(orderedEquals(live)));
    final changed = await draw(captured: true, dark: true, radius: 10);
    expect(changed, isNot(orderedEquals(frozen)));
    expect(
      await draw(captured: false, dark: false, radius: 26),
      orderedEquals(live),
    );
    expect(
      await draw(captured: true, dark: true, radius: 10, layerKey: UniqueKey()),
      orderedEquals(changed),
    );
  }, skip: !ui.ImageFilter.isShaderFilterSupported);

  testWidgets(
    'small frost switches passes as its shared and live inputs change',
    (tester) async {
      final primary = LayerLink();
      final boundary = GlobalKey();
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawColor(Colors.lime, BlendMode.src);
      final picture = recorder.endRecording();
      final captured = picture.toImageSync(200, 64);
      picture.dispose();
      addTearDown(captured.dispose);

      Future<List<int>> draw({
        bool sibling = false,
        bool capture = false,
        bool passthrough = false,
        Color background = Colors.red,
      }) async {
        // Keep the physical ghost radius in range across device pixel ratios.
        final settings = Glass.navigationSettings(dark: false).copyWith(
          blur: 3.6 / tester.view.devicePixelRatio,
          platformViewMode: passthrough
              ? liquid.PlatformViewGlassMode.passthrough
              : liquid.PlatformViewGlassMode.fallbackColor,
        );
        Widget lens({ui.Image? image}) => liquid.LiquidGlassLayer(
          settings: settings,
          captureImage: image,
          child: liquid.AdaptiveGlass(
            quality: liquid.GlassQuality.premium,
            useOwnLayer: false,
            settings: settings,
            shape: const liquid.LiquidRoundedSuperellipse(borderRadius: 20),
            child: const SizedBox(width: 92, height: 60),
          ),
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Align(
              alignment: Alignment.topLeft,
              child: RepaintBoundary(
                key: boundary,
                child: ColoredBox(
                  color: background,
                  child: liquid.GlassBackdropGroup(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CompositedTransformTarget(
                          link: primary,
                          child: lens(image: capture ? captured : null),
                        ),
                        if (sibling) ...[const SizedBox(width: 12), lens()],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        // Group membership changes request a repaint of the existing lens from
        // a post-frame callback; settle that frame before counting its passes.
        await tester.pump();
        await tester.pumpAndSettle();
        final root =
            boundary.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        return (await tester.runAsync(() async {
          final image = await root.toImage();
          try {
            final data = (await image.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            ))!;
            final offset = data.offsetInBytes + (30 * image.width + 46) * 4;
            return data.buffer.asUint8List(offset, 4).toList();
          } finally {
            image.dispose();
          }
        }))!;
      }

      final live = await draw();
      expect(backdropPasses(primary.leader!), 1);
      expect(await draw(background: Colors.blue), isNot(orderedEquals(live)));
      await draw(sibling: true);
      expect(backdropPasses(primary.leader!), greaterThan(1));
      expect(await draw(), orderedEquals(live));
      expect(backdropPasses(primary.leader!), 1);

      await draw(passthrough: true);
      expect(backdropPasses(primary.leader!), greaterThan(1));
      final frozen = await draw(capture: true);
      expect(frozen, isNot(orderedEquals(live)));
      expect(
        await draw(capture: true, background: Colors.blue),
        orderedEquals(frozen),
      );
      expect(await draw(), orderedEquals(live));
      expect(backdropPasses(primary.leader!), 1);
    },
    skip: !ui.ImageFilter.isShaderFilterSupported,
  );

  testWidgets('a translated sheet samples live frost and retains its form', (
    tester,
  ) async {
    final lens = LayerLink();
    final boundary = GlobalKey();
    final field = Material(
      type: MaterialType.transparency,
      child: TextFormField(initialValue: 'Fixture', readOnly: true),
    );

    Future<List<int>> draw({
      bool reference = false,
      bool swapColors = false,
      bool dark = true,
      double dy = 24,
    }) async {
      final settings = Glass.navigationSettings(dark: dark).copyWith(
        glassColor: dark ? const Color(0x76233248) : const Color(0x91f3f8ff),
        blur: 8,
        thickness: 28,
        // An explicit PlatformView fallback keeps the full frost passes.
        // A transparent fallback contributes nothing on this opaque backdrop.
        platformViewFallbackColor: reference ? Colors.transparent : null,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: RepaintBoundary(
            key: boundary,
            child: Stack(
              fit: StackFit.expand,
              children: [
                ColoredBox(color: swapColors ? Colors.amber : Colors.indigo),
                for (var i = 0; i < 5; i++)
                  Positioned(
                    left: 0,
                    right: 0,
                    top: 58.0 * i,
                    height: 26,
                    child: ColoredBox(
                      color: swapColors ? Colors.indigo : Colors.amber,
                    ),
                  ),
                Positioned(
                  left: 12,
                  top: 0,
                  child: Transform.translate(
                    offset: Offset(0, dy),
                    child: CompositedTransformTarget(
                      link: lens,
                      child: liquid.GlassContainer(
                        settings: settings,
                        quality: liquid.GlassQuality.premium,
                        useOwnLayer: true,
                        shape: const liquid.LiquidRoundedSuperellipse(
                          borderRadius: 26,
                        ),
                        child: SizedBox(
                          width: 240,
                          height: 244,
                          child: Align(
                            alignment: Alignment.bottomCenter,
                            child: field,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final root =
          boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final dpr = tester.view.devicePixelRatio;
      return (await tester.runAsync(() async {
        final image = await root.toImage(pixelRatio: dpr);
        try {
          final data = (await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!;
          final bytes = data.buffer.asUint8List(
            data.offsetInBytes,
            data.lengthInBytes,
          );
          // Sample the panel in its local coordinates, away from the form.
          // Moving the panel relative to the stripes must change these pixels.
          final samples = <int>[];
          for (var y = 8; y < 178; y += 2) {
            final row = ((y + dy) * dpr).floor() * image.width;
            for (var x = 28; x < 212; x += 4) {
              final pixel = (row + ((x + 12) * dpr).floor()) * 4;
              samples.addAll(bytes.getRange(pixel, pixel + 3));
            }
          }
          return samples;
        } finally {
          image.dispose();
        }
      }))!;
    }

    double meanError(List<int> a, List<int> b) {
      var sum = 0;
      for (var i = 0; i < a.length; i++) {
        sum += (a[i] - b[i]).abs();
      }
      return sum / a.length;
    }

    for (final dark in [true, false]) {
      final opening = await draw(dark: dark);
      expect(backdropPasses(lens.leader!), 2);
      final form = tester.state<FormFieldState<String>>(
        find.byType(TextFormField),
      );
      form.didChange('Edited fixture');
      final moved = await draw(dy: 47, dark: dark);
      expect(backdropPasses(lens.leader!), 2);
      expect(meanError(opening, moved), greaterThan(2));
      final changed = await draw(dy: 47, dark: dark, swapColors: true);
      expect(meanError(moved, changed), greaterThan(2));
      final original = await draw(
        dy: 47,
        dark: dark,
        swapColors: true,
        reference: true,
      );
      expect(backdropPasses(lens.leader!), greaterThan(2));
      final error = meanError(changed, original);
      debugPrint('Sheet frost RGB mean error (dark=$dark): $error / 255');
      expect(error, lessThan(4));
      expect(await draw(dark: dark), orderedEquals(opening));
      expect(backdropPasses(lens.leader!), 2);
      expect(tester.state(find.byType(TextFormField)), same(form));
      expect(form.value, 'Edited fixture');
    }
  }, skip: !ui.ImageFilter.isShaderFilterSupported);
}
