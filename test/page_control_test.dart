import 'dart:ui' show PointerDeviceKind, SemanticsAction, SemanticsActionEvent;

import 'package:flutter/gestures.dart' show kLongPressTimeout;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/home.dart';
import 'package:jellume/ui/page_control.dart';
import 'package:jellume/ui/theme.dart';
import 'package:jellume/ui/tv_mode.dart';

import 'support/fixture_api.dart';

void main() {
  testWidgets(
    'touch tap steps leading/trailing with animation and meets 44pt target',
    (tester) async {
      var page = 1;
      final events = <(int, bool)>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: StatefulBuilder(
                builder: (context, setState) => CarouselPageControl(
                  count: 5,
                  currentPage: page,
                  onPageSelected: (next, {required animated}) {
                    events.add((next, animated));
                    setState(() => page = next);
                  },
                ),
              ),
            ),
          ),
        ),
      );

      final control = find.byType(CarouselPageControl);
      final rect = tester.getRect(control);
      expect(rect.height, greaterThanOrEqualTo(44));
      expect(rect.width, greaterThanOrEqualTo(44));
      expect(find.bySemanticsLabel('Tab 2 of 5'), findsOneWidget);

      // Tap on the trailing (right) side of dot 1 -> steps forward to 2.
      await tester.tapAt(Offset(rect.right - 8, rect.center.dy));
      await tester.pumpAndSettle();
      expect(page, 2);
      expect(events.last, (2, true));
      expect(find.bySemanticsLabel('Tab 3 of 5'), findsOneWidget);

      // Tap on the leading (left) side of dot 2 -> steps backward to 1.
      await tester.tapAt(Offset(rect.left + 8, rect.center.dy));
      await tester.pumpAndSettle();
      expect(page, 1);
      expect(events.last, (1, true));
    },
  );

  testWidgets('mouse pointer click directly targets a specific indicator dot', (
    tester,
  ) async {
    var page = 0;
    final events = <(int, bool)>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: StatefulBuilder(
              builder: (context, setState) => CarouselPageControl(
                count: 5,
                currentPage: page,
                onPageSelected: (next, {required animated}) {
                  events.add((next, animated));
                  setState(() => page = next);
                },
              ),
            ),
          ),
        ),
      ),
    );

    final rect = tester.getRect(find.byType(CarouselPageControl));
    // Click near the trailing end with a mouse -> jumps directly to page 4.
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset(rect.right - 16, rect.center.dy));
    await tester.pump();
    await mouse.down(Offset(rect.right - 16, rect.center.dy));
    await tester.pump();
    await mouse.up();
    await tester.pumpAndSettle();

    expect(page, 4);
    expect(events.last, (4, true));
  });

  testWidgets(
    'scrubbing moves continuously without animation and clamps past edges',
    (tester) async {
      var page = 0;
      final events = <(int, bool)>[];
      final interactionStates = <bool>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: StatefulBuilder(
                builder: (context, setState) => CarouselPageControl(
                  count: 6,
                  currentPage: page,
                  onInteractionChanged: interactionStates.add,
                  onPageSelected: (next, {required animated}) {
                    events.add((next, animated));
                    setState(() => page = next);
                  },
                ),
              ),
            ),
          ),
        ),
      );

      final rect = tester.getRect(find.byType(CarouselPageControl));
      final gesture = await tester.startGesture(
        Offset(rect.left + 14, rect.center.dy),
      );
      await tester.pump();
      // Drag across and past the trailing edge.
      await gesture.moveTo(Offset(rect.center.dx, rect.center.dy));
      await tester.pump();
      await gesture.moveTo(Offset(rect.right + 40, rect.center.dy));
      await tester.pump();
      expect(page, 5);
      // Drag back past the leading edge.
      await gesture.moveTo(Offset(rect.left - 40, rect.center.dy));
      await tester.pump();
      expect(page, 0);
      await gesture.up();
      await tester.pumpAndSettle();

      expect(events, isNotEmpty);
      expect(events.every((e) => !e.$2), isTrue);
      expect(interactionStates.first, isTrue);
      expect(interactionStates.last, isFalse);
    },
  );

  testWidgets('RTL taps and keys step, passing edge keys to the parent', (
    tester,
  ) async {
    var page = 1;
    final forwarded = <LogicalKeyboardKey>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Focus(
            onKeyEvent: (_, event) {
              if (event is KeyDownEvent) forwarded.add(event.logicalKey);
              return KeyEventResult.handled;
            },
            child: Center(
              child: StatefulBuilder(
                builder: (context, setState) => CarouselPageControl(
                  count: 4,
                  currentPage: page,
                  onPageSelected: (next, {required animated}) {
                    setState(() => page = next);
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );

    final rect = tester.getRect(find.byType(CarouselPageControl));
    // In RTL, tapping left (trailing side) advances to page 2.
    await tester.tapAt(Offset(rect.left + 8, rect.center.dy));
    await tester.pumpAndSettle();
    expect(page, 2);

    // Focus and press arrowLeft (trailing in RTL) -> advances to page 3.
    final focusNode = Focus.of(
      tester.element(
        find.descendant(
          of: find.byType(CarouselPageControl),
          matching: find.byType(CustomPaint),
        ),
      ),
    );
    expect(find.byType(BackdropFilter), findsNothing);
    focusNode.requestFocus();
    await tester.pumpAndSettle();
    expect(find.byType(BackdropFilter), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(page, 3);
    expect(forwarded, isEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    expect(forwarded, [LogicalKeyboardKey.arrowLeft]);

    // Press Home -> returns to page 0.
    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    await tester.pumpAndSettle();
    expect(page, 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    expect(forwarded, [
      LogicalKeyboardKey.arrowLeft,
      LogicalKeyboardKey.arrowRight,
    ]);
  });

  testWidgets(
    'RTL overflow distinguishes visible dots, touch steps and full-range scrubs',
    (tester) async {
      final events = <(int, bool)>[];
      final interacting = <bool>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: Center(
              child: SizedBox(
                width: 104,
                child: CarouselPageControl(
                  count: 11,
                  currentPage: 5,
                  onInteractionChanged: interacting.add,
                  onPageSelected: (next, {required animated}) =>
                      events.add((next, animated)),
                ),
              ),
            ),
          ),
        ),
      );

      // Five visible dots, from page index 7 on the left to 3 on the right.
      final rect = tester.getRect(find.byType(CarouselPageControl));
      final leftDot = rect.centerLeft + const Offset(20, 0);
      await tester.tapAt(leftDot, kind: PointerDeviceKind.stylus);
      await tester.tapAt(leftDot);
      expect(events, [(7, true), (6, true)]);

      final drag = await tester.startGesture(rect.center);
      await drag.moveTo(leftDot);
      await tester.pump();
      expect(interacting.last, isTrue);
      await drag.moveTo(rect.centerRight - const Offset(20, 0));
      await drag.cancel();
      await tester.pumpAndSettle();
      expect(interacting.last, isFalse);
      expect(events, [(7, true), (6, true), (9, false), (1, false)]);
    },
  );

  testWidgets('long press gives one haptic even when the page stays put', (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    var clicks = 0;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'HapticFeedback.vibrate' &&
          call.arguments == 'HapticFeedbackType.selectionClick') {
        clicks++;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final events = <(int, bool)>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: CarouselPageControl(
            count: 5,
            currentPage: 2,
            onPageSelected: (next, {required animated}) =>
                events.add((next, animated)),
          ),
        ),
      ),
    );

    final rect = tester.getRect(find.byType(CarouselPageControl));
    final press = await tester.startGesture(rect.center);
    await tester.pump(kLongPressTimeout);
    expect(clicks, 1);
    expect(events, isEmpty);

    // The parent has not yet acknowledged the new page.
    await press.moveTo(rect.centerRight);
    await press.moveBy(const Offset(5, 0));
    await press.up();
    await tester.pumpAndSettle();
    expect(clicks, 2);
    expect(events, [(4, false)]);

    await tester.longPressAt(rect.centerRight - const Offset(8, 0));
    await tester.pumpAndSettle();
    expect(clicks, 3);
    expect(events, [(4, false), (4, false)]);
  });

  testWidgets(
    'overflow dots follow fractional pages unless motion is disabled',
    (tester) async {
      final controller = PageController(initialPage: 4);
      addTearDown(controller.dispose);
      Widget carousel({required bool disableAnimations}) => MaterialApp(
        home: Column(
          children: [
            SizedBox(
              height: 100,
              child: PageView(
                controller: controller,
                pageSnapping: false,
                children: List.filled(11, const SizedBox.shrink()),
              ),
            ),
            MediaQuery(
              data: MediaQueryData(disableAnimations: disableAnimations),
              child: SizedBox(
                width: 104,
                child: CarouselPageControl(
                  count: 11,
                  currentPage: 4,
                  controller: controller,
                ),
              ),
            ),
          ],
        ),
      );

      final dots = find.descendant(
        of: find.byType(CarouselPageControl),
        matching: find.byType(CustomPaint),
      );
      await tester.pumpWidget(carousel(disableAnimations: false));
      controller.jumpTo(4.75 * controller.position.viewportDimension);
      await tester.pump();
      // Page 5 is 75% active, interpolating its diameter from 6 to 7.5.
      expect(
        dots,
        paints
          ..circle(x: 12)
          ..circle(x: 28)
          ..circle(x: 44, radius: 3.5625),
      );

      await tester.pumpWidget(carousel(disableAnimations: true));
      expect(
        dots,
        paints
          ..circle(x: 8)
          ..circle(x: 24)
          ..circle(x: 40, radius: 3.75),
      );
    },
  );

  testWidgets(
    'handles narrow overflow widths cleanly and supports VoiceOver actions',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        var page = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 110,
                  child: StatefulBuilder(
                    builder: (context, setState) => CarouselPageControl(
                      count: 10,
                      currentPage: page,
                      onPageSelected: (next, {required animated}) {
                        setState(() => page = next);
                      },
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        expect(tester.takeException(), isNull);
        final controlRect = tester.getRect(find.byType(CarouselPageControl));
        expect(controlRect.width, lessThanOrEqualTo(110));

        final node = tester.getSemantics(find.bySemanticsLabel('Tab 1 of 10'));
        expect(
          node.getSemanticsData().hasAction(SemanticsAction.increase),
          isTrue,
        );
        expect(
          node.getSemanticsData().hasAction(SemanticsAction.decrease),
          isFalse,
        );

        tester.binding.performSemanticsAction(
          SemanticsActionEvent(
            type: SemanticsAction.increase,
            viewId: tester.view.viewId,
            nodeId: node.id,
          ),
        );
        await tester.pumpAndSettle();
        expect(page, 1);

        final secondNode = tester.getSemantics(
          find.bySemanticsLabel('Tab 2 of 10'),
        );
        expect(
          secondNode.getSemanticsData().hasAction(SemanticsAction.decrease),
          isTrue,
        );
        tester.binding.performSemanticsAction(
          SemanticsActionEvent(
            type: SemanticsAction.decrease,
            viewId: tester.view.viewId,
            nodeId: secondNode.id,
          ),
        );
        await tester.pumpAndSettle();
        expect(page, 0);
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'high contrast avoids BackdropFilter and respects dark theme colors',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: createAppTheme(const Color(0xff0a84ff), Brightness.dark),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(highContrast: true, disableAnimations: true),
            child: child!,
          ),
          home: Scaffold(
            body: Center(
              child: CarouselPageControl(
                count: 3,
                currentPage: 1,
                backgroundStyle: PageControlBackgroundStyle.prominent,
                onPageSelected: (_, {required animated}) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(BackdropFilter), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('minimal style keeps the 44pt tap target without scrubbing', (
    tester,
  ) async {
    final events = <(int, bool)>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: CarouselPageControl(
            count: 2,
            currentPage: 0,
            backgroundStyle: PageControlBackgroundStyle.minimal,
            onPageSelected: (next, {required animated}) =>
                events.add((next, animated)),
          ),
        ),
      ),
    );
    final control = find.byType(CarouselPageControl);
    final rect = tester.getRect(control);
    expect(rect.width, 44);
    await tester.drag(control, const Offset(40, 0));
    await tester.pumpAndSettle();
    expect(events, isEmpty);
    await tester.tapAt(rect.centerRight - const Offset(1, 0));
    await tester.pumpAndSettle();
    expect(events, [(1, true)]);
  });

  testWidgets('minimal TV mode stays non-focusable and non-interactive', (
    tester,
  ) async {
    var tapped = false;
    await tester.pumpWidget(
      TvMode(
        enabled: true,
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: CarouselPageControl(
                count: 4,
                currentPage: 0,
                backgroundStyle: PageControlBackgroundStyle.minimal,
                interactive: false,
                activeColor: Colors.white,
                onPageSelected: (_, {required animated}) => tapped = true,
              ),
            ),
          ),
        ),
      ),
    );
    final control = find.byType(CarouselPageControl);
    expect(
      find.descendant(of: control, matching: find.byType(Focus)),
      findsNothing,
    );
    final data = tester
        .getSemantics(find.bySemanticsLabel('Tab 1 of 4'))
        .getSemanticsData();
    expect(data.hasAction(SemanticsAction.increase), isFalse);
    expect(data.hasAction(SemanticsAction.decrease), isFalse);
    await tester.tap(control);
    await tester.pumpAndSettle();
    expect(tapped, isFalse);
    expect(find.byType(BackdropFilter), findsNothing);
  });

  testWidgets(
    'HeroCarousel updates active movie on page control tap and scrub',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final app = FixtureApp(
        await SharedPreferences.getInstance(),
        FixtureApi(),
      );
      addTearDown(app.dispose);
      final items = [
        media('Alpha'),
        media('Beta'),
        media('Gamma'),
        media('Delta'),
      ];
      MediaItem? selected;

      await tester.pumpWidget(
        AppScope(
          state: app,
          child: MaterialApp(
            home: Scaffold(
              body: ListView(
                children: [
                  HeroCarousel(
                    server: fixtureServer,
                    items: items,
                    active: true,
                    onChanged: (item) => selected = item,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final dots = find.byType(CarouselPageControl);
      final dotsRect = tester.getRect(dots);

      // Tap trailing side -> animates to Beta.
      await tester.tapAt(Offset(dotsRect.right - 8, dotsRect.center.dy));
      await tester.pumpAndSettle();
      expect(selected?.name, 'Beta');
      expect(find.bySemanticsLabel('Tab 2 of 4'), findsOneWidget);

      // Scrub to trailing edge -> jumps directly to Delta while holding.
      final gesture = await tester.startGesture(dotsRect.center);
      await tester.pump();
      await gesture.moveTo(Offset(dotsRect.right + 20, dotsRect.center.dy));
      await tester.pump();
      expect(selected?.name, 'Delta');
      expect(find.bySemanticsLabel('Tab 4 of 4'), findsOneWidget);

      // While user holds/scrubs, the 8s auto-advance timer must not override.
      await tester.pump(const Duration(seconds: 9));
      expect(selected?.name, 'Delta');

      await gesture.up();
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
