import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/player/controls_area.dart';
import 'package:jellume/player/transport_controls.dart';
import 'package:jellume/ui/playback_glass.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('Apple TV controls keep their proportions at HD and 4K', (
    tester,
  ) async {
    addTearDown(tester.view.reset);
    final play = FocusNode();
    addTearDown(play.dispose);
    final transport = find.byType(PlaybackTransportControls);
    Future<void> show({bool visible = true, bool menu = false}) =>
        tester.pumpWidget(
          TvMode(
            enabled: true,
            appleTv: true,
            lightweightRendering: false,
            reduceMotion: true,
            child: MaterialApp(
              home: Scaffold(
                body: PlaybackControlsMotion(
                  visible: visible,
                  behindMenu: menu,
                  child: PlaybackTransportControls(
                    playing: true,
                    showSwitch: true,
                    rewindSeconds: 15,
                    forwardSeconds: 15,
                    playPauseFocusNode: play,
                    onPlayPause: () {},
                    onRewind: () {},
                    onForward: () {},
                  ),
                ),
              ),
            ),
          ),
        );
    for (final dpr in [1.0, 2.0]) {
      tester.view.devicePixelRatio = dpr;
      tester.view.physicalSize = const Size(1920, 1080) * dpr;
      await show();
      final glass = tester.widget<PlaybackGlass>(find.byType(PlaybackGlass));
      expect(glass.bar, PlaybackBar.transport);
      expect(glass.radius, 54);
      expect(tester.getSize(transport).height, 108);
      final pause = find.widgetWithIcon(IconButton, CupertinoIcons.pause_fill);
      expect(tester.getSize(pause), const Size.square(108));
      expect(tester.widget<IconButton>(pause).style, isNull);
      final trigger = play.context;
      expect(trigger, isNotNull);
      await show(visible: false, menu: true);
      expect(transport, findsNothing);
      await show();
      expect(play.context, same(trigger));
      await show(visible: false);
      expect(transport, findsNothing);
      expect(play.parent, isNull);
    }
  });

  for (final appleTv in [false, true]) {
    testWidgets('TV transport uses the shared icon row (appleTv=$appleTv)', (
      tester,
    ) async {
      final play = FocusNode();
      final timeline = FocusNode();
      addTearDown(play.dispose);
      addTearDown(timeline.dispose);
      final calls = <String>[];
      await tester.pumpWidget(
        TvMode(
          enabled: true,
          appleTv: appleTv,
          lightweightRendering: !appleTv,
          child: MaterialApp(
            theme: tvTheme(ThemeData.dark(), lightweightRendering: !appleTv),
            home: Scaffold(
              body: Builder(
                builder: (context) => Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    playbackSliderNavigation(
                      context,
                      play,
                      Slider(
                        focusNode: timeline,
                        value: .5,
                        onChanged: (_) => calls.add('seek'),
                      ),
                    ),
                    PlaybackTransportControls(
                      playing: true,
                      showSwitch: true,
                      rewindSeconds: 5,
                      forwardSeconds: 10,
                      playPauseFocusNode: play,
                      onPlayPause: () => calls.add('pause'),
                      onPrevious: () => calls.add('previous'),
                      onRewind: () => calls.add('rewind'),
                      onForward: () => calls.add('forward'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      final row = find.byType(PlaybackTransportControls);
      expect(
        find.descendant(of: row, matching: find.byType(IconButton)),
        findsNWidgets(5),
      );
      expect(find.text('5'), findsOneWidget);
      expect(find.text('10'), findsOneWidget);
      expect(tester.getSize(row).height, 64);
      final labels = ['上一个视频', '快退 5 秒', '暂停', '快进 10 秒', '下一个视频'];
      final centers = labels
          .map((label) => tester.getCenter(find.byTooltip(label)))
          .toList();
      for (var i = 1; i < centers.length; i++) {
        expect(centers[i].dx, greaterThan(centers[i - 1].dx));
        expect(centers[i].dy, centers.first.dy);
      }

      Future<void> press(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
      }

      play.requestFocus();
      await tester.pumpAndSettle();
      expect(
        IconTheme.of(tester.element(find.byIcon(CupertinoIcons.pause_fill)))
            .color,
        const Color(0xff182336),
      );
      await press(LogicalKeyboardKey.select);
      await press(LogicalKeyboardKey.arrowLeft);
      await press(LogicalKeyboardKey.select);
      await press(LogicalKeyboardKey.arrowLeft);
      await press(LogicalKeyboardKey.select);
      expect(calls, ['pause', 'rewind', 'previous']);
      await press(LogicalKeyboardKey.arrowRight);
      await press(LogicalKeyboardKey.arrowRight);
      expect(play.hasFocus, isTrue);
      await press(LogicalKeyboardKey.arrowUp);
      expect(timeline.hasFocus, isTrue);
      final outline = tester.widget<DecoratedBox>(
        find
            .ancestor(
              of: find.byType(Slider),
              matching: find.byType(DecoratedBox),
            )
            .first,
      );
      expect(
        (outline.decoration as BoxDecoration).border,
        Border.all(color: Colors.white, width: 2),
      );
      await press(LogicalKeyboardKey.arrowRight);
      expect(calls.last, 'seek');
      await press(LogicalKeyboardKey.arrowDown);
      expect(play.hasFocus, isTrue);
      await press(LogicalKeyboardKey.arrowRight);
      await press(LogicalKeyboardKey.select);
      expect(calls.last, 'forward');
    });
  }
}
