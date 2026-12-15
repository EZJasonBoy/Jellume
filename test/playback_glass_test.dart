import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart' show timeDilation;
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/player/battery.dart';
import 'package:jellume/player/controls_area.dart';
import 'package:jellume/player/status_overlay.dart';
import 'package:jellume/player/transport_controls.dart';
import 'package:jellume/ui/theme.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  _testBars('mobile');
  _testBars('Android TV', tv: true);
  _testBars('Apple TV', tv: true, appleTv: true);
}

void _testBars(String platform, {bool tv = false, bool appleTv = false}) {
  final name = '$platform bars frost the live frame throughout entry';
  testWidgets(name, (tester) async {
    final battery = PlaybackBattery();
    final speed = ValueNotifier(0);
    addTearDown(battery.dispose);
    addTearDown(speed.dispose);
    final scene = GlobalKey();
    final close = find.ancestor(
      of: find.byTooltip('关闭播放'),
      matching: find.byType(IconButton),
    );
    final status = find.byType(PlaybackStatusBadge);
    final transport = find.byType(PlaybackTransportControls);

    Future<List<Color>> render(
      Widget video, {
      bool highContrast = false,
      bool entering = false,
      Color accent = Colors.white,
    }) async {
      Future<void> show(bool visible) => tester.pumpWidget(
        MaterialApp(
          theme: createAppTheme(accent, Brightness.light),
          builder: (_, child) => TvMode(
            enabled: tv,
            appleTv: appleTv,
            lightweightRendering: tv && !appleTv,
            reduceMotion: false,
            child: child!,
          ),
          home: MediaQuery(
            data: MediaQueryData(
              size: const Size(960, 540),
              disableAnimations: tv && !appleTv,
              highContrast: highContrast,
            ),
            child: Center(
              child: RepaintBoundary(
                key: scene,
                child: SizedBox(
                  width: 360,
                  height: 220,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      video,
                      PlaybackTopBar(
                        visible: visible,
                        onClose: () {},
                        titleLogo: const SizedBox.shrink(),
                        cacheSpeed: speed,
                        battery: battery,
                        castButton: tv
                            ? null
                            : IconButton(
                                onPressed: () {},
                                icon: const Icon(Icons.cast),
                              ),
                      ),
                      Align(
                        alignment: Alignment.bottomCenter,
                        child: PlaybackControlsMotion(
                          visible: visible,
                          child: const PlaybackTransportControls(
                            playing: true,
                            showSwitch: false,
                            rewindSeconds: 15,
                            forwardSeconds: 15,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      if (entering) {
        await show(false);
        await tester.pumpAndSettle();
        expect(transport, findsNothing);
        // Leave enough time to capture a moving frame on a native test device.
        timeDilation = 5;
        try {
          await show(true);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 360));
        } finally {
          timeDilation = 1;
        }
        final bottom = tester.getBottomLeft(find.byKey(scene)).dy;
        final offset = tester.getBottomLeft(transport).dy - bottom;
        expect(offset, inExclusiveRange(0, 20));
      } else {
        await show(true);
        await tester.pumpAndSettle();
      }
      final filters = tester.widgetList<BackdropFilter>(
        find.byType(BackdropFilter),
      );
      expect(filters.where((f) => f.enabled), hasLength(highContrast ? 0 : 3));
      if (tv && !highContrast) {
        // The UIKit embedder only applies plain blur to a native video layer.
        final blur = ui.ImageFilter.blur(sigmaX: 1, sigmaY: 1);
        for (final filter in filters) {
          expect(filter.filter.runtimeType, blur.runtimeType);
        }
      }
      final diameter = tv ? 54.0 : 48.0;
      expect(tester.getSize(close), Size.square(diameter));
      expect(tester.getSize(transport), Size(360, diameter));
      final bounds = tester.getRect(find.byKey(scene));
      final samples = [
        // Sample the glass clear of icons and text.
        tester.getRect(close).centerLeft + const Offset(8, 0),
        tester.getRect(status).centerLeft + const Offset(8, 0),
        tester.getCenter(transport),
        tester.getRect(transport).topLeft + const Offset(1, 1),
      ];
      final boundary =
          scene.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      return (await tester.runAsync(() async {
        final image = await boundary.toImage();
        try {
          final data = (await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!;
          return samples.map((position) {
            final pixel = position - bounds.topLeft;
            final offset =
                (pixel.dy.floor() * image.width + pixel.dx.floor()) * 4;
            return Color.fromRGBO(
              data.getUint8(offset),
              data.getUint8(offset + 1),
              data.getUint8(offset + 2),
              1,
            );
          }).toList();
        } finally {
          image.dispose();
        }
      }))!;
    }

    const black = ColoredBox(color: Colors.black);
    const white = ColoredBox(color: Colors.white);
    final dark = await render(black);
    final bright = await render(white);
    expect(dark.last, Colors.black);
    expect(bright.last, Colors.white);
    for (var i = 0; i < 3; i++) {
      expect(dark[i].r, inInclusiveRange(.12, .23));
      expect(dark[i].b, closeTo(dark[i].r, .01));
      expect(bright[i].r, greaterThan(dark[i].r + .1));
      final contrast = 1.05 / (bright[i].computeLuminance() + .05);
      expect(contrast, greaterThanOrEqualTo(i == 2 ? 3 : 4.5));
    }
    // The top controls must sample the top of the video, even when the
    // renderer flips the texture coordinates between shader and blur passes.
    final bands = await render(
      const Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: white),
          Expanded(child: black),
        ],
      ),
    );
    expect(bands[0].r, closeTo(bright[0].r, .025));
    expect(bands[1].r, closeTo(bright[1].r, .025));
    expect(bands[2].r, closeTo(dark[2].r, .025));
    // A flat tint would leave this black-to-white cut sharp.
    const splitFrame = Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: black),
        Expanded(child: white),
      ],
    );
    final split = await render(splitFrame);
    expect(split[2].r, inInclusiveRange(dark[2].r + .06, bright[2].r - .06));
    // While sliding in, both top pills and the bottom bar must already
    // sample the video. A transparent save layer leaves the cut pure white.
    final sliding = await render(splitFrame, entering: true);
    expect(sliding[0].r, greaterThan(.04));
    expect(sliding[1].r, lessThan(.9));
    expect(sliding[2].r, inExclusiveRange(split[2].r, .9));
    // A coloured close/cast icon needs a darker surface. The white
    // transport icons and their backing are independent of the accent.
    const accent = Color(0xffff453a);
    final tinted = await render(white, accent: accent);
    final ink = glassControlForeground(
      createAppTheme(accent, Brightness.light).colorScheme,
      brightness: Brightness.dark,
    );
    for (final surface in tinted.take(2)) {
      final contrast =
          (ink.computeLuminance() + .05) / (surface.computeLuminance() + .05);
      expect(contrast, greaterThanOrEqualTo(4.5));
    }
    expect(tinted[2], bright[2]);
    final scroll = find.descendant(
      of: transport,
      matching: find.byType(Scrollable),
    );
    final before = tester.state<ScrollableState>(scroll);
    final solid = await render(black, highContrast: true);
    final changed = await render(white, highContrast: true);
    expect(solid.take(3), orderedEquals(changed.take(3)));
    expect(tester.state<ScrollableState>(scroll), same(before));
  });
}
