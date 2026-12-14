import 'dart:async';
import 'dart:ui' show DisplayFeature, DisplayFeatureState, DisplayFeatureType;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/skip_segments.dart';
import 'package:jellume/player/controls_area.dart';
import 'package:jellume/player/segment_button.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fixture_api.dart';

class _Api extends FixtureApi {
  final response = Completer<Object?>();
  @override
  Future<Object?> get(
    String path, {
    Json params = const {},
    RequestScope? scope,
  }) {
    expect(path, '/MediaSegments/a%2Fb');
    return response.future;
  }
}

void main() {
  test('disabled by default, durations isolated by season and account', () {
    expect(defaultAppSettings['skipSegmentButton'], false);
    MediaItem episode(String season) =>
        MediaItem({'Type': 'Episode', 'SeasonId': season});
    final key = seasonSkipKey(fixtureServer, episode('s1'))!;
    final other = Server.fromJson({
      ...fixtureServer.toJson(),
      'userId': 'other',
    });
    expect(seasonSkipKey(other, episode('s1')), isNot(key));
    expect(seasonSkipKey(fixtureServer, episode('s2')), isNot(key));
    expect(seasonSkipKey(fixtureServer, media('x')), isNull);
    expect(
      skipSeconds(
        {
          key: {'intro': 90},
        },
        key,
        SegmentKind.intro,
      ),
      90,
    );
    expect(
      skipSeconds(
        {
          key: {'intro': 9999},
        },
        key,
        SegmentKind.intro,
      ),
      0,
    );
  });

  test(
    'cancelled requests discard late marker responses, errors allow fallback',
    () async {
      final api = _Api();
      final scope = RequestScope();
      final pending = api.skipMarkers('a/b', scope);
      scope.cancel();
      api.response.complete({
        'Items': [
          {'Type': 'Intro'},
        ],
      });
      expect(await pending, isEmpty);
      final failed = _Api();
      final fallback = failed.skipMarkers('a/b', RequestScope());
      failed.response.completeError(const ApiException(404));
      expect(await fallback, isEmpty);
    },
  );

  test('server wins per kind and credits stop before bonus chapter', () {
    final episode = MediaItem({
      'Chapters': [
        {'Name': 'OP', 'StartPositionTicks': 0},
        {'Name': 'Main', 'StartPositionTicks': 100000000},
        {'Name': '片尾', 'StartPositionTicks': 700000000},
        {'Name': 'Bonus', 'StartPositionTicks': 900000000},
      ],
    });
    expect(
      resolveSegments(
        episode,
        [
          {'Type': 'Intro', 'StartTicks': 20000000, 'EndTicks': 80000000},
        ],
        100000,
        intro: 5,
        outro: 10,
      ),
      [
        (kind: SegmentKind.intro, start: 2000, end: 8000),
        (kind: SegmentKind.outro, start: 70000, end: 90000),
      ],
    );
  });

  test('Emby markers and manual fallback ignore ambiguous names and invalid ranges', () {
    final episode = MediaItem({
      'Chapters': [
        {'MarkerType': 'IntroStart', 'StartPositionTicks': 10000000},
        {'MarkerType': 'IntroEnd', 'StartPositionTicks': 30000000},
        {'Name': 'The ending explained', 'StartPositionTicks': 50000000},
      ],
    });
    expect(
      resolveSegments(
        episode,
        [
          {'Type': 'Outro', 'StartTicks': 100, 'EndTicks': 9999999999},
        ],
        100000,
        intro: 5,
        outro: 10,
      ),
      [
        (kind: SegmentKind.intro, start: 1000, end: 3000),
        (kind: SegmentKind.outro, start: 90000, end: 100000),
      ],
    );
    expect(resolveSegments(media('x'), [], 5000, intro: 5, outro: 10), isEmpty);
  });

  testWidgets(
    'button only appears inside interval, hides before seek completes and restores focus',
    (tester) async {
      final position = ValueNotifier(0);
      final focus = FocusNode();
      final surface = FocusNode();
      final pending = Completer<void>();
      final seeks = <Duration>[];
      addTearDown(position.dispose);
      addTearDown(focus.dispose);
      addTearDown(surface.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Focus(
              focusNode: surface,
              autofocus: true,
              child: Center(
                child: SegmentButton(
                  progress: position,
                  position: () => position.value,
                  segments: const [
                    (kind: SegmentKind.intro, start: 10, end: 20),
                  ],
                  focusNode: focus,
                  restoreFocus: surface.requestFocus,
                  seek: (target) {
                    seeks.add(target);
                    return pending.future;
                  },
                ),
              ),
            ),
          ),
        ),
      );
      final button = find.byType(TextButton);
      expect(button, findsNothing);
      position.value = 10;
      await tester.pump();
      expect(button, findsOneWidget);
      expect(seeks, isEmpty);
      focus.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pump();
      expect(button, findsNothing);
      expect(surface.hasPrimaryFocus, isTrue);
      expect(seeks, [const Duration(milliseconds: 20)]);
      position.value = 15;
      await tester.pump();
      expect(button, findsNothing);
      pending.complete();
      position.value = 20;
      await tester.pump();
      expect(button, findsNothing);
      position.value = 19;
      await tester.pump();
      expect(button, findsOneWidget);
    },
  );

  testWidgets('skip tolerates end jitter but re-arms on manual rewind', (
    tester,
  ) async {
    final position = ValueNotifier(14999);
    final focus = FocusNode();
    addTearDown(position.dispose);
    addTearDown(focus.dispose);
    final seeks = <Duration>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SegmentButton(
            progress: position,
            position: () => position.value,
            segments: const [
              (kind: SegmentKind.intro, start: 5000, end: 15000),
              (kind: SegmentKind.outro, start: 45000, end: 55000),
            ],
            focusNode: focus,
            restoreFocus: () {},
            seek: (target) async => seeks.add(target),
          ),
        ),
      ),
    );
    final intro = find.text('跳过片头');
    expect(intro, findsOneWidget);
    await tester.tap(intro);
    // Android can report exactly 15 s, then settle at 14.999979 s.
    for (final ms in [15000, 14999, 15001, 15000, 14999]) {
      position.value = ms;
      await tester.pump();
      expect(intro, findsNothing);
    }
    position.value = 14000;
    await tester.pump();
    expect(intro, findsOneWidget);
    await tester.tap(intro);
    // Some backends never report the exact target.
    position.value = 14999;
    await tester.pump();
    expect(intro, findsNothing);
    position.value = 8000;
    await tester.pump();
    expect(intro, findsOneWidget);
    expect(seeks, List.filled(2, const Duration(seconds: 15)));
    position.value = 48000;
    await tester.pump();
    expect(find.text('跳过片尾'), findsOneWidget);
  });

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets(
      '$platform skip stays above transport and aligned in fold pane',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        const key = ValueKey('skip');
        const bar = ValueKey('transport');
        for (final visible in [true, false]) {
          await tester.pumpWidget(
            MaterialApp(
              home: MediaQuery(
                data: const MediaQueryData(
                  size: Size(800, 600),
                  displayFeatures: [
                    DisplayFeature(
                      bounds: Rect.fromLTRB(380, 0, 400, 600),
                      type: DisplayFeatureType.hinge,
                      state: DisplayFeatureState.postureHalfOpened,
                    ),
                  ],
                ),
                child: PlaybackControlsArea(
                  avoidAndroidFold: true,
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    child: PlaybackBottomControls(
                      padding: const EdgeInsets.all(12),
                      visible: visible,
                      skip: const SizedBox(key: key, width: 120, height: 48),
                      child: const SizedBox(
                        key: bar,
                        width: double.infinity,
                        height: 106,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final button = tester.getRect(find.byKey(key));
          expect(button.right, 788);
          expect(button.left, greaterThan(400));
          expect(
            button.bottom,
            visible ? tester.getRect(find.byKey(bar)).top : 588,
          );
        }
      },
    );
  }
}
