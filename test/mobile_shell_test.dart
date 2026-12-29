import 'dart:async';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/main.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/detail.dart';
import 'package:jellume/ui/home.dart';
import 'package:jellume/ui/search_history.dart';
import 'package:jellume/ui/servers.dart';
import 'package:jellume/ui/settings.dart';
import 'package:jellume/ui/tab_bar_glass.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as liquid;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

class _ShellApi extends FixtureApi {
  @override
  Future<MediaItem> item(String id, RequestScope scope) async => media(id);

  @override
  Future<MediaPage> similar(
    String id,
    RequestScope scope, {
    int? limit,
  }) async => MediaPage([], 0);
}

Future<FixtureApp> _openShell(
  WidgetTester tester, {
  bool appleTv = false,
  bool connected = true,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = appleTv
      ? const Size(960, 540)
      : const Size(390, 844);
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final app = FixtureApp(await SharedPreferences.getInstance(), _ShellApi())
    ..settings['defaultModule'] = 2;
  if (!connected) {
    app.servers = [];
    app.activeId = null;
  }
  addTearDown(app.dispose);
  await tester.pumpWidget(JellumeApp(app: app, appleTv: appleTv));
  await tester.pumpAndSettle();
  return app;
}

void main() {
  testWidgets(
    'a disconnected launch waits for the server before opening home',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      final app = await _openShell(tester, connected: false);
      int index() => tester.widget<TabBarGlass>(find.byType(TabBarGlass)).index;
      expect(index(), 1);
      await app.saveServers([fixtureServer]);
      await tester.pumpAndSettle();
      expect(index(), 1);
      expect(app.fixture.calls, isEmpty);

      await tester.tap(find.text(fixtureServer.name));
      await tester.pumpAndSettle();
      expect(index(), 0);
      expect(tester.widget<HomePage>(find.byType(HomePage)).active, isTrue);
      await tester.tap(find.byTooltip('搜索'));
      await tester.pumpAndSettle();
      expect(index(), 2);
      final search = tester.widget<SearchHistoryPage>(
        find.byType(SearchHistoryPage),
      );
      expect(search.history, isFalse);
      expect(search.server, same(fixtureServer));
    },
  );

  testWidgets('reduced motion keeps the live tabs and selected page in order', (
    tester,
  ) async {
    final ready = Glass.shadersReady;
    Glass.shadersReady = true;
    addTearDown(() => Glass.shadersReady = ready);
    final app = await _openShell(tester);
    await app.setSetting('language', 'ja');
    await tester.pumpAndSettle();

    final live = find.byType(liquid.GlassTabBar);
    final tabs = tester.widget<liquid.GlassTabBar>(live);
    final labels = tabs.tabs.map((tab) => tab.label);
    expect(labels, ['ホーム', 'サーバー', '検索', '履歴', '設定']);
    expect(tabs.selectedIndex, 2);
    final search = tester.state(find.byType(SearchHistoryPage));
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpAndSettle();

    final bar = find.byType(TabBarGlass);
    expect(live, findsNothing);
    expect(tester.widget<TabBarGlass>(bar).index, tabs.selectedIndex);
    expect(tester.state(find.byType(SearchHistoryPage)), same(search));
    final texts = find.descendant(of: bar, matching: find.byType(Text));
    expect(tester.widgetList<Text>(texts).map((text) => text.data), labels);
    await tester.tap(find.descendant(of: bar, matching: find.text('履歴')));
    await tester.pumpAndSettle();
    expect(tester.widget<TabBarGlass>(bar).index, 3);
  });

  testWidgets('visited tabs survive locale, default and navigation changes', (
    tester,
  ) async {
    final app = await _openShell(tester);
    final bar = find.byType(TabBarGlass);
    final search = find.byType(SearchHistoryPage, skipOffstage: false);
    final state = tester.state(search);
    expect(tester.widget<TabBarGlass>(bar).index, 2);
    expect(tester.widget<SearchHistoryPage>(search).history, isFalse);
    for (final type in [HomePage, ServersPage, SettingsPage]) {
      expect(find.byType(type, skipOffstage: false), findsNothing);
    }
    expect(app.fixture.calls, isEmpty);
    await tester.enterText(find.byType(EditableText), 'needle');
    await app.setSetting('defaultModule', 4);
    await app.setSetting('language', 'en');
    tester.view.physicalSize = const Size(700, 844);
    await tester.pumpAndSettle();

    final rail = find.byType(NavigationRail);
    expect(tester.widget<NavigationRail>(rail).selectedIndex, 2);
    expect(tester.state(search), same(state));
    await tester.tap(find.descendant(of: rail, matching: find.text('History')));
    await tester.pumpAndSettle();
    expect(tester.widget<NavigationRail>(rail).selectedIndex, 3);
    expect(search, findsNWidgets(2));
    expect(tester.widget<SearchHistoryPage>(search.first).active, isFalse);
    expect(tester.widget<SearchHistoryPage>(search.last).history, isTrue);
    expect(app.fixture.calls.last.params['Filters'], 'IsPlayed');

    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpAndSettle();
    expect(tester.widget<TabBarGlass>(bar).index, 3);
    await tester.tap(find.descendant(of: bar, matching: find.text('Search')));
    await tester.pumpAndSettle();
    expect(tester.state(search.first), same(state));
    expect(tester.widget<SearchHistoryPage>(search.first).active, isTrue);
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).controller.text,
      'needle',
    );
  });

  testWidgets('a new session on the same server drops the pending search', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    final app = await _openShell(tester);
    final reply = Completer<MediaPage>();
    app.fixture.onQuery = (_, _) => reply.future;
    final search = find.byType(SearchHistoryPage);
    final previous = tester.state(search);
    await tester.enterText(find.byType(EditableText), 'old query');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    final request = app.fixture.calls.single.scope;
    expect(request.cancelled, isFalse);

    final replacement = Server.fromJson({
      ...fixtureServer.toJson(),
      'token': 'rotated',
    });
    await app.saveServers([replacement]);
    await tester.pump();
    expect(request.cancelled, isTrue);
    expect(previous.mounted, isFalse);
    expect(tester.widget<SearchHistoryPage>(search).server, same(replacement));
    reply.complete(MediaPage([media('late result')], 1));
    await tester.pumpAndSettle();
    expect(find.text('late result'), findsNothing);
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).controller.text,
      isEmpty,
    );
    expect(app.fixture.calls, hasLength(1));
  });

  testWidgets('Apple TV preloads home and opens only matching shelf links', (
    tester,
  ) async {
    final app = await _openShell(tester, appleTv: true);
    final home = tester.widget<HomePage>(
      find.byType(HomePage, skipOffstage: false),
    );
    expect(home.active, isFalse);
    expect(home.topShelf?.app, same(app));
    expect(app.fixture.calls.any((call) => call.kind == 'views'), isTrue);
    final search = tester.state(find.byType(SearchHistoryPage));
    await app.setSetting('language', 'en');
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextButton, 'Watch history'), findsOneWidget);

    Future<void> open(String account) async {
      final uri = Uri(
        scheme: 'jellume-tv',
        host: 'shelf',
        queryParameters: {'account': account, 'id': 'film', 'title': 'A & B'},
      );
      expect(await tester.binding.handlePushRoute(uri.toString()), isTrue);
      await tester.pumpAndSettle();
    }

    await open('other');
    expect(find.byType(DetailPage), findsNothing);
    await open(app.fixture.artworkAccount);
    final detail = tester.widget<DetailPage>(find.byType(DetailPage));
    expect(detail.server, same(fixtureServer));
    expect(detail.initial.id, 'film');
    expect(detail.initial.name, 'A & B');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(tester.state(find.byType(SearchHistoryPage)), same(search));
  });
}
