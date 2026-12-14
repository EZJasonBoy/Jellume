import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/player/player_page_menu_sheet.dart';
import 'package:jellume/ui/playback_glass.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final size in [const Size(844, 390), const Size(360, 740)]) {
    testWidgets(
      'playback drawer leaves video visible and restores the parent at $size',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showPlaybackMenuSheet(
                    context,
                    title: 'Settings',
                    options: ListView.builder(
                      itemCount: 30,
                      itemBuilder: (trigger, i) => ListTile(
                        title: Text('Option $i'),
                        onTap: () => showPlaybackMenuSheet(
                          context,
                          trigger: trigger,
                          title: 'Speed',
                          options: const SingleChildScrollView(
                            child: ListTile(title: Text('1.5×')),
                          ),
                        ),
                      ),
                    ),
                  ),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();
        final panel = find.byType(PlaybackGlass);
        final rect = tester.getRect(panel);
        if (size.width > size.height) {
          expect(rect.left, greaterThan(size.width / 2));
        } else {
          expect(rect.height, lessThan(size.height * .7));
        }
        await tester.drag(find.byType(ListView), const Offset(0, -240));
        await tester.pumpAndSettle();
        final row = find.byType(ListTile).hitTestable().at(1);
        final original = tester.getCenter(row);
        final text = tester
            .widget<Text>(find.descendant(of: row, matching: find.byType(Text)))
            .data!;
        await tester.tap(row);
        await tester.pumpAndSettle();
        expect(find.text('Settings'), findsNothing);
        expect(find.text('Speed'), findsOneWidget);
        expect(panel, findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(tester.getCenter(find.widgetWithText(ListTile, text)), original);
        await tester.tapAt(const Offset(20, 20));
        await tester.pumpAndSettle();
        expect(panel, findsNothing);
      },
    );
  }
}
