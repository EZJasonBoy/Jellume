import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/player/player_page.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/playback_glass.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final appleTv in [false, true]) {
    testWidgets(
      'playback menu remote navigation and return (Apple TV: $appleTv)',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(960, 540);
        addTearDown(tester.view.reset);
        final launcher = FocusNode();
        addTearDown(launcher.dispose);
        var selection = -1;

        await tester.pumpWidget(
          TvMode(
            enabled: true,
            lightweightRendering: !appleTv,
            appleTv: appleTv,
            child: MaterialApp(
              scrollBehavior: const TvScrollBehavior(),
              theme: tvTheme(ThemeData.dark(), lightweightRendering: !appleTv),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(appleTv ? 1.42 : 1.12),
                ),
                child: child!,
              ),
              home: Scaffold(
                body: Builder(
                  builder: (context) => TextButton(
                    focusNode: launcher,
                    autofocus: true,
                    onPressed: () => showPlaybackMenuSheet(
                      context,
                      title: 'Settings',
                      options: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          ListTile(title: const Text('Speed'), onTap: () {}),
                          Builder(
                            builder: (trigger) => ListTile(
                              title: const Text('Episodes'),
                              onTap: () => showPlaybackMenuSheet(
                                context,
                                title: 'Queue',
                                trigger: trigger,
                                options: ListView.builder(
                                  itemCount: 100,
                                  itemBuilder: (context, index) => ListTile(
                                    title: Text('Episode $index'),
                                    onTap: () {
                                      selection = index;
                                      Navigator.pop(context);
                                    },
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    child: const Text('Open settings'),
                  ),
                ),
              ),
            ),
          ),
        );
        Future<void> press(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key, platform: appleTv ? 'ios' : 'android');
          await tester.pumpAndSettle();
        }

        bool focused(String label) => find
            .ancestor(
              of: find.byElementPredicate(
                (e) =>
                    identical(e, FocusManager.instance.primaryFocus?.context),
              ),
              matching: find.widgetWithText(ListTile, label),
            )
            .evaluate()
            .isNotEmpty;

        await tester.pumpAndSettle();
        await press(LogicalKeyboardKey.select);
        expect(focused('Speed'), isTrue);
        final header = find.widgetWithText(SheetHeader, 'Settings');
        final glassFinder = find.byType(PlaybackGlass);
        final glass = tester.widget<PlaybackGlass>(glassFinder);
        expect(glass.dark && glass.prominent, isTrue);
        expect(
          find.descendant(
            of: glassFinder,
            matching: find.byType(BackdropFilter),
          ),
          appleTv ? findsOneWidget : findsNothing,
        );
        final rect = tester.getRect(glassFinder);
        final route = ModalRoute.of(tester.element(header))!;
        if (appleTv) {
          expect(rect.left, greaterThan(480));
          expect(rect.right, closeTo(960 - 8 * 4 / 3, 1));
          expect(rect.center.dy, closeTo(270, 1));
          expect(route, isA<RawDialogRoute>());
          expect(route.barrierColor, Colors.transparent);
        } else {
          expect(rect.bottom, closeTo(530, 1));
          expect(rect.center.dx, closeTo(480, 1));
          expect(rect.width, lessThanOrEqualTo(680));
          expect(rect.top, greaterThan(200));
          expect(route, isA<ModalBottomSheetRoute>());
        }
        expect(
          tester.getRect(header).bottom,
          lessThanOrEqualTo(
            tester.getRect(find.widgetWithText(ListTile, 'Speed')).top,
          ),
        );
        await press(LogicalKeyboardKey.arrowDown);
        expect(focused('Episodes'), isTrue);
        await press(LogicalKeyboardKey.select);
        expect(focused('Episode 0'), isTrue);
        expect(header, findsNothing);
        final subRoute = ModalRoute.of(tester.element(find.text('Queue')))!;
        expect(subRoute.barrierColor, Colors.transparent);
        if (appleTv) {
          expect(glassFinder, findsOneWidget);
          expect(tester.getRect(glassFinder).left, closeTo(rect.left, 1));
        }
        for (var i = 1; i <= 12; i++) {
          await press(LogicalKeyboardKey.arrowDown);
          expect(focused('Episode $i'), isTrue);
        }
        expect(find.text('Episode 12').hitTestable(), findsOneWidget);
        await press(LogicalKeyboardKey.select);
        expect(selection, 12);
        expect(focused('Episodes'), isTrue);
        await press(LogicalKeyboardKey.select);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(focused('Episodes'), isTrue);
        await press(LogicalKeyboardKey.arrowUp);
        expect(focused('Speed'), isTrue);
        await press(LogicalKeyboardKey.arrowUp);
        await press(LogicalKeyboardKey.select);
        expect(launcher.hasPrimaryFocus, isTrue);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
