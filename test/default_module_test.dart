import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/remote/preferences.dart';
import 'package:jellume/main.dart';
import 'package:jellume/sync/server_sync.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/home.dart';
import 'package:jellume/ui/search_history.dart';
import 'package:jellume/ui/servers.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

void main() {
  testWidgets('invalid startup ID agrees with the picker until a new choice', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    final saved = jsonEncode({
      'defaultModule': 9,
      'language': 'en',
      'showPreviewImage': false,
    });
    SharedPreferences.setMockInitialValues({'settings': saved});
    final prefs = await SharedPreferences.getInstance();
    Future<void> launch() async {
      final app = FixtureApp(prefs, FixtureApi());
      addTearDown(app.dispose);
      await app.load();
      await tester.pumpWidget(JellumeApp(key: UniqueKey(), app: app));
      await tester.pumpAndSettle();
    }

    await launch();
    expect(find.byType(HomePage), findsOneWidget);
    final rail = find.byType(NavigationRail);
    expect(
      find.descendant(of: rail, matching: find.text('History')),
      findsOneWidget,
    );
    await tester.tap(
      find.descendant(of: rail, matching: find.text('Settings')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('General'));
    await tester.pumpAndSettle();
    final picker = find.byKey(const ValueKey('setting/defaultModule'));
    final choice = tester.widget<GlassPicker<Object>>(picker);
    expect(choice.value, 0);
    expect(choice.options, {
      0: 'Home',
      1: 'Servers',
      2: 'Search',
      3: 'Watch history',
      4: 'Settings',
    });
    expect(prefs.getString('settings'), saved);

    await tester.tap(picker);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Watch history').last);
    await tester.pumpAndSettle();
    final id = jsonDecode(prefs.getString('settings')!)['defaultModule'];
    expect(id, isA<int>());
    expect(id, 3);
    await launch();
    expect(
      tester.widget<SearchHistoryPage>(find.byType(SearchHistoryPage)).history,
      isTrue,
    );
  });

  for (final apple in [false, true]) {
    final platform = apple ? 'Apple TV' : 'Android TV';
    testWidgets(
      '$platform returns focus to Servers for an unapproved account',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final app =
            FixtureApp(await SharedPreferences.getInstance(), FixtureApi())
              ..servers = [
                Server.fromStorage({
                  ...fixtureServer.toJson(),
                  'address': 'http://127.0.0.1',
                }),
              ]
              ..settings['defaultModule'] = 3;
        addTearDown(app.dispose);
        await tester.pumpWidget(
          JellumeApp(app: app, television: !apple, appleTv: apple),
        );
        await tester.pumpAndSettle();

        expect(find.byType(ServersPage), findsOneWidget);
        expect(find.widgetWithText(TextButton, '观看记录'), findsOneWidget);
        final row = Focus.of(tester.element(find.text(fixtureServer.name)));
        expect(row.hasFocus, isTrue);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        final tab = find.widgetWithText(TextButton, '服务器');
        expect(
          tester.widget<TextButton>(tab).focusNode!.hasPrimaryFocus,
          isTrue,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(row.hasFocus, isTrue);
        expect(app.fixture.calls, isEmpty);
      },
    );
  }

  test('startup, remote configuration and backup agree on module IDs', () {
    final tv = TvPreferences(appleTv: false, directMediaCodec: false);
    final field = objects(tv.describe()['通用'])
        .singleWhere((field) => field['key'] == 'defaultModule');
    expect(field['options'], [0, 1, 2, 3, 4]);
    expect(field['labels'], ['首页', '服务器', '搜索', '观看记录', '设置']);
    for (final id in [0, 1, 2, 3, 4, 3.0]) {
      final input = {'defaultModule': id};
      expect(AppModule.fromSettings(input).id, id);
      for (final settings in [tv.apply({}, input), validateSettings(input)]) {
        expect(settings['defaultModule'], isA<int>());
        expect(settings['defaultModule'], id);
      }
    }
    for (final id in [-1, 2.5, 5, 9, '3', null, double.nan, double.infinity]) {
      final input = {'defaultModule': id};
      expect(AppModule.fromSettings(input), AppModule.home);
      expect(tv.read(input)['defaultModule'], 0);
      expect(exportSettings(input)['defaultModule'], 0);
      expect(() => tv.apply({}, input), throwsFormatException);
      expect(() => validateSettings(input), throwsFormatException);
    }
  });
}
