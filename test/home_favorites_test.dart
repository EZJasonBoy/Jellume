import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/home_controller.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/home.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

class _Api extends FixtureApi {
  bool watched = false;

  @override
  Future<void> played(String id, bool value, RequestScope scope) async {
    watched = value;
  }
}

void main() {
  test('favourites are user-wide and stay out of the hero carousel', () async {
    final api = FixtureApi();
    api.onQuery = (params, _) async => params['Filters'] == 'IsFavorite'
        ? MediaPage([media('saved', favorite: true)], 1)
        : MediaPage([media('latest')], 1);
    final home = HomeController(api);
    addTearDown(home.dispose);
    await home.refresh();
    expect(home.sections.map((e) => e.key), [
      'resume',
      'next',
      'favorites',
      'movies',
    ]);
    expect(home.heroes.single.id, 'latest');
    expect(home.rows['favorites']!.items.single.id, 'saved');
    final query = api.calls.singleWhere(
      (c) => c.params['Filters'] == 'IsFavorite',
    );
    expect(query.params.containsKey('ParentId'), isFalse);
    expect(query.params['IncludeItemTypes'], 'Movie,Series,Episode');
  });

  for (final tv in [false, true]) {
    testWidgets('Favourite poster actions and empty shelf (TV = $tv)', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(tv ? 1280 : 390, 844);
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final api = _Api();
      api.onQuery = (params, _) async => params['Filters'] == 'IsFavorite'
          ? MediaPage([media('Saved', favorite: true)], 1)
          : MediaPage([], 0);
      final app = FixtureApp(await SharedPreferences.getInstance(), api);
      addTearDown(app.dispose);
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: TvMode(
            enabled: tv,
            child: MaterialApp(
              home: Scaffold(
                body: HomePage(server: fixtureServer, search: () {}),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Favourite'), findsOneWidget);
      final card = find.byType(MediaCard);
      expect(tester.widget<MediaCard>(card).landscape, isFalse);
      Future<void> menu() async {
        if (tv) {
          Focus.of(tester.element(find.byType(TvFocusArtwork).last))
              .requestFocus();
          await tester.pumpAndSettle();
          await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
          await tester.pump(const Duration(milliseconds: 600));
          await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
        } else {
          await tester.longPress(card);
        }
        await tester.pumpAndSettle();
        expect(find.text('移出收藏'), findsOneWidget);
      }

      await menu();
      if (tv) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
      } else {
        await tester.tap(find.text('标记为已观看'));
      }
      await tester.pumpAndSettle();
      expect(api.watched, isTrue);
      await menu();
      expect(find.text('标记为未观看'), findsOneWidget);
      if (tv) {
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
      } else {
        await tester.tap(find.text('移出收藏'));
      }
      await tester.pumpAndSettle();
      expect(
        api.calls.lastWhere((c) => c.kind == 'favorite').params['value'],
        isFalse,
      );
      expect(find.text('Favourite'), findsNothing);
    });
  }
}
