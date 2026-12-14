import 'dart:ui' show DisplayFeature, DisplayFeatureState, DisplayFeatureType;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/player/controls_area.dart';
import 'package:jellume/player/transport_controls.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';

const _video = ValueKey('video');
const _controlsSlot = ValueKey('controls slot');
const _inner = Size(951, 669);
const _outer = Size(466, 678);
const _rightInset = EdgeInsets.only(right: 84, bottom: 34);
const _bookBounds = Rect.fromLTRB(475.5, 0, 475.5, 669);
const _bookFold = DisplayFeature(
  bounds: _bookBounds,
  type: DisplayFeatureType.hinge,
  state: DisplayFeatureState.postureHalfOpened,
);

Future<void> _pumpLayout(
  WidgetTester tester, {
  required Size size,
  TargetPlatform platform = TargetPlatform.iOS,
  EdgeInsets safePadding = _rightInset,
  List<DisplayFeature> features = const [],
  bool television = false,
  ValueChanged<double>? onSeek,
}) async {
  debugDefaultTargetPlatformOverride = platform;
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: TvMode(
        enabled: television,
        appleTv: television && platform == TargetPlatform.iOS,
        child: MediaQuery(
          data: MediaQueryData(
            size: size,
            padding: safePadding,
            viewPadding: safePadding,
            displayFeatures: features,
          ),
          child: Scaffold(
            body: Stack(
              fit: StackFit.expand,
              children: [
                const ColoredBox(key: _video, color: Colors.black),
                PlaybackControlsArea(
                  child: Align(
                    key: _controlsSlot,
                    alignment: Alignment.bottomCenter,
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Slider(
                            value: .5,
                            onChanged: (_) {},
                            onChangeEnd: onSeek,
                          ),
                          PlaybackTransportControls(
                            playing: false,
                            showSwitch: true,
                            rewindSeconds: 5,
                            forwardSeconds: 10,
                            onPlayPause: () {},
                            actions: List.generate(
                              6,
                              (_) => IconButton(
                                onPressed: () {},
                                icon: const Icon(Icons.more_horiz),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets(
    'controls slide from opposite edges and reverse without jumping',
    (tester) async {
      Future<void> show(bool visible) => tester.pumpWidget(
        MaterialApp(
          home: Column(
            children: [
              for (final top in [true, false])
                PlaybackControlsMotion(
                  top: top,
                  visible: visible,
                  child: Text(top ? 'top' : 'bottom'),
                ),
            ],
          ),
        ),
      );
      final top = find.text('top');
      final bottom = find.text('bottom');
      await show(true);
      final start = tester.getCenter(top);
      final end = tester.getCenter(bottom);
      await show(false);
      await tester.pump(const Duration(milliseconds: 60));
      final up = tester.getCenter(top);
      expect(up.dy, lessThan(start.dy));
      expect(tester.getCenter(bottom).dy, greaterThan(end.dy));
      expect(top.hitTestable(), findsNothing);
      await show(true);
      expect(tester.getCenter(top), up);
      await tester.pumpAndSettle();
      expect(tester.getCenter(top), start);
      await show(false);
      await tester.pumpAndSettle();
      expect(top, findsNothing);
      expect(bottom, findsNothing);
      await show(true);
      await tester.pump(const Duration(milliseconds: 80));
      expect(tester.getCenter(top).dy, lessThan(start.dy));
      expect(tester.getCenter(bottom).dy, greaterThan(end.dy));
      await tester.pumpAndSettle();
      expect(tester.getCenter(bottom), end);
    },
  );

  testWidgets('Duo outer and book postures keep video and seek usable', (
    tester,
  ) async {
    final seeks = <double>[];
    final video = find.byKey(_video);
    final slot = find.byKey(_controlsSlot);
    final slider = find.byType(Slider);

    await _pumpLayout(tester, size: _outer, onSeek: seeks.add);
    final videoElement = tester.element(video);
    final sliderElement = tester.element(slider);
    expect(tester.getRect(video), Offset.zero & _outer);
    expect(tester.getRect(slot), const Rect.fromLTRB(0, 0, 382, 644));
    await tester.tap(slider);
    expect(seeks, hasLength(1));
    final transport = find.byType(PlaybackTransportControls);
    final scroll = find.descendant(
      of: transport,
      matching: find.byType(Scrollable),
    );
    await tester.drag(transport, const Offset(-160, 0));
    expect(
      tester.state<ScrollableState>(scroll).position.pixels,
      greaterThan(0),
    );

    await _pumpLayout(
      tester,
      size: _inner,
      features: const [_bookFold],
      onSeek: seeks.add,
    );
    expect(tester.element(video), same(videoElement));
    expect(tester.element(slider), same(sliderElement));
    expect(tester.getRect(video), Offset.zero & _inner);
    expect(tester.getRect(slot), const Rect.fromLTRB(0, 0, 475.5, 635));
    final seekRect = tester.getRect(slider);
    expect(seekRect.right, lessThan(_bookFold.bounds.left));
    await tester.tapAt(Offset(_bookFold.bounds.left, seekRect.center.dy));
    expect(seeks, hasLength(1));
    await tester.dragFrom(
      seekRect.centerLeft + const Offset(30, 0),
      Offset(seekRect.width - 60, 0),
    );
    expect(seeks, hasLength(2));
    expect(seeks.last, greaterThan(.85));

    await _pumpLayout(
      tester,
      size: _inner,
      safePadding: const EdgeInsets.only(left: 84, bottom: 34),
      features: const [_bookFold],
    );
    expect(tester.getRect(slot), const Rect.fromLTRB(475.5, 0, 951, 635));
    expect(tester.getRect(slider).left, greaterThan(_bookFold.bounds.right));
  });

  testWidgets('Duo tabletop keeps the panel below the horizontal fold', (
    tester,
  ) async {
    const rotated = Size(669, 951);
    const tabletop = DisplayFeature(
      bounds: Rect.fromLTRB(0, 472, 669, 479),
      type: DisplayFeatureType.fold,
      state: DisplayFeatureState.postureHalfOpened,
    );
    await _pumpLayout(tester, size: rotated, features: const [tabletop]);
    expect(tester.getRect(find.byKey(_video)), Offset.zero & rotated);
    expect(
      tester.getRect(find.byKey(_controlsSlot)),
      const Rect.fromLTRB(0, 479, 585, 917),
    );
    final slider = tester.getRect(find.byType(Slider));
    expect(slider.top, greaterThan(tabletop.bounds.bottom));
    expect(slider.right, lessThan(rotated.width - _rightInset.right));
  });

  testWidgets('ordinary iPhone and iPad only use the existing safe area', (
    tester,
  ) async {
    const notch = DisplayFeature(
      bounds: Rect.fromLTRB(110, 0, 280, 52),
      type: DisplayFeatureType.cutout,
      state: DisplayFeatureState.unknown,
    );
    const phone = Size(390, 844);
    await _pumpLayout(
      tester,
      size: phone,
      safePadding: const EdgeInsets.only(top: 52, bottom: 34),
      features: const [notch],
    );
    expect(
      tester.getRect(find.byKey(_controlsSlot)),
      const Rect.fromLTRB(0, 52, 390, 810),
    );

    const tablet = Size(1024, 768);
    await _pumpLayout(
      tester,
      size: tablet,
      safePadding: const EdgeInsets.only(top: 24, bottom: 20),
    );
    expect(
      tester.getRect(find.byKey(_controlsSlot)),
      const Rect.fromLTRB(0, 24, 1024, 748),
    );
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('$platform centers landscape controls in both rotations', (
      tester,
    ) async {
      const landscape = Size(890, 400);
      for (final padding in [
        const EdgeInsets.only(left: 46, bottom: 12),
        const EdgeInsets.only(right: 46, bottom: 12),
      ]) {
        await _pumpLayout(
          tester,
          size: landscape,
          platform: platform,
          safePadding: padding,
        );
        expect(tester.getRect(find.byKey(_video)), Offset.zero & landscape);
        expect(
          tester.getRect(find.byKey(_controlsSlot)),
          const Rect.fromLTRB(46, 0, 844, 388),
        );
        expect(
          tester.getCenter(find.byType(PlaybackTransportControls)).dx,
          landscape.width / 2,
        );
      }
    });
  }

  testWidgets('a flat Duo fold keeps controls centered across the display', (
    tester,
  ) async {
    const flatFold = DisplayFeature(
      bounds: _bookBounds,
      type: DisplayFeatureType.fold,
      state: DisplayFeatureState.postureFlat,
    );
    await _pumpLayout(tester, size: _inner, features: const [flatFold]);
    expect(
      tester.getRect(find.byKey(_controlsSlot)),
      const Rect.fromLTRB(84, 0, 867, 635),
    );
  });

  for (final (platform, television, name) in [
    (TargetPlatform.android, false, 'Android foldable'),
    (TargetPlatform.android, true, 'Android TV'),
    (TargetPlatform.iOS, true, 'Apple TV'),
  ]) {
    testWidgets('$name keeps the original layout with fold geometry', (
      tester,
    ) async {
      await _pumpLayout(
        tester,
        size: _inner,
        platform: platform,
        television: television,
      );
      final originalSlot = tester.getRect(find.byKey(_controlsSlot));
      final originalSlider = tester.getRect(find.byType(Slider));
      await _pumpLayout(
        tester,
        size: _inner,
        platform: platform,
        television: television,
        features: const [_bookFold],
      );
      expect(tester.getRect(find.byKey(_controlsSlot)), originalSlot);
      expect(tester.getRect(find.byType(Slider)), originalSlider);
    });
  }
}
