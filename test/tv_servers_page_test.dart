import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/servers.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

void main() {
  for (final apple in [false, true]) {
    testWidgets(
      'TV remote confirms and revokes one HTTP exception (Apple $apple)',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        FlutterSecureStorage.setMockInitialValues({});
        final app = FixtureApp(
          await SharedPreferences.getInstance(),
          FixtureApi(),
        );
        addTearDown(app.dispose);
        app.servers = [
          for (final id in ['first', 'second'])
            Server.fromStorage({
              ...fixtureServer.toJson(),
              'id': id,
              'address': 'http://example.invalid:8096/private',
              'httpApproved': true,
            }),
        ];
        final opened = <Server>[];
        await tester.pumpWidget(
          AppScope(
            state: app,
            child: TvMode(
              enabled: true,
              appleTv: apple,
              child: MaterialApp(
                theme: tvTheme(ThemeData()),
                home: Scaffold(body: ServersPage(open: opened.add)),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final select = apple
            ? LogicalKeyboardKey.enter
            : LogicalKeyboardKey.select;
        Future<void> press(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key, platform: apple ? 'ios' : 'android');
          await tester.pumpAndSettle();
        }

        final initial = FocusManager.instance.primaryFocus;
        expect(find.textContaining('HTTP 待确认'), findsNWidgets(2));
        await press(select);
        expect(
          find.textContaining('http://example.invalid:8096'),
          findsOneWidget,
        );
        expect(find.textContaining('/private'), findsNothing);
        await press(select);
        expect(app.active, isNull);
        expect(opened, isEmpty);
        expect(FocusManager.instance.primaryFocus, initial);
        await press(select);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(app.active, isNull);
        expect(FocusManager.instance.primaryFocus, initial);
        await press(select);
        await press(LogicalKeyboardKey.arrowRight);
        await press(select);
        expect(opened.single, app.active);
        expect(app.active!.hasHttpException, isTrue);
        expect(app.servers.last.needsHttpConsent, isTrue);
        expect(find.textContaining('HTTP 未加密'), findsOneWidget);
        await press(select);
        expect(opened, hasLength(2));
        await press(LogicalKeyboardKey.arrowRight);
        final trigger = FocusManager.instance.primaryFocus;
        await press(select);
        expect(find.text('撤销 HTTP 授权'), findsOneWidget);
        await press(LogicalKeyboardKey.arrowDown);
        await press(select);
        expect(app.active, isNull);
        expect(app.servers.first.token, fixtureServer.token);
        expect(FocusManager.instance.primaryFocus, trigger);
        await press(LogicalKeyboardKey.arrowLeft);
        await press(select);
        expect(find.text('继续使用 HTTP'), findsOneWidget);
      },
    );
  }

  testWidgets('malformed legacy HTTP address can only be edited', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final app = FixtureApp(await SharedPreferences.getInstance(), FixtureApi());
    addTearDown(app.dispose);
    app.servers = [
      Server.fromStorage({
        ...fixtureServer.toJson(),
        'address': 'http://%31%30.0.0.1:8096/private',
      }),
    ];
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: TvMode(
          enabled: true,
          child: MaterialApp(
            theme: tvTheme(ThemeData()),
            home: Scaffold(body: ServersPage(open: (_) => fail('blocked'))),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select, platform: 'android');
    await tester.pumpAndSettle();
    expect(find.byType(ServerForm), findsOneWidget);
    expect(find.textContaining('请输入有效的 HTTP'), findsOneWidget);
    expect(find.text('继续使用 HTTP'), findsNothing);
    expect(app.active, isNull);
  });

  testWidgets('legacy HTTP respects network warning setting with the remote', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final app = FixtureApp(await SharedPreferences.getInstance(), FixtureApi());
    addTearDown(app.dispose);
    app.servers = [
      Server.fromStorage({
        ...fixtureServer.toJson(),
        'address': 'http://192.168.1.2:8096/private',
      }),
    ];
    final opened = <Server>[];
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: TvMode(
          enabled: true,
          child: MaterialApp(
            theme: tvTheme(ThemeData()),
            home: Scaffold(body: ServersPage(open: opened.add)),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key, platform: 'android');
      await tester.pumpAndSettle();
    }

    // Default off: activates allowed private HTTP server directly without confirmation.
    await press(LogicalKeyboardKey.select);
    expect(find.text('HTTP 连接未加密'), findsNothing);
    expect(opened.single, app.active);
    expect(app.active!.needsHttpConsent, isFalse);

    // Enabled: stays offline until approved with the remote.
    opened.clear();
    await app.setSetting(networkSetting, true);
    app.servers = [
      Server.fromStorage({
        ...fixtureServer.toJson(),
        'address': 'http://192.168.1.2:8096/private',
      }),
    ];
    app.activeId = null;
    await tester.pumpAndSettle();

    await press(LogicalKeyboardKey.select);
    expect(find.textContaining('http://192.168.1.2:8096'), findsOneWidget);
    expect(find.textContaining('/private'), findsNothing);
    await press(LogicalKeyboardKey.select);
    expect(app.active, isNull);
    expect(opened, isEmpty);
    await press(LogicalKeyboardKey.select);
    await press(LogicalKeyboardKey.arrowRight);
    await press(LogicalKeyboardKey.select);
    expect(opened.single, app.active);
    expect(app.active!.needsHttpConsent, isFalse);
  });

  testWidgets('Server accounts, actions and add are reachable by remote', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(960, 540);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final app = FixtureApp(await SharedPreferences.getInstance(), FixtureApi());
    final second = Server.fromJson({
      ...fixtureServer.toJson(),
      'id': 'second',
      'name': 'Living room',
      'protocol': 'emby',
    });
    app.servers = [fixtureServer, second];
    addTearDown(app.dispose);
    final opened = <String>[];
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: TvMode(
          enabled: true,
          child: MaterialApp(
            theme: tvTheme(ThemeData()),
            scrollBehavior: const TvScrollBehavior(),
            home: Scaffold(
              body: ServersPage(open: (server) => opened.add(server.id)),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key, platform: 'android');
      await tester.pumpAndSettle();
    }

    Future<void> back() async {
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    }

    final firstTile = find.widgetWithText(ListTile, fixtureServer.name);
    final secondTile = find.widgetWithText(ListTile, second.name);
    final add = find.widgetWithText(OutlinedButton, '添加服务器');
    expect(
      tester.getRect(find.text('服务器')).right,
      lessThan(tester.getRect(firstTile).left),
    );
    expect(
      tester.getRect(secondTile).bottom,
      lessThan(tester.getRect(add).top),
    );

    await press(LogicalKeyboardKey.select);
    expect(opened, [fixtureServer.id]);
    await press(LogicalKeyboardKey.arrowDown);
    await press(LogicalKeyboardKey.select);
    expect(opened.last, second.id);
    await press(LogicalKeyboardKey.arrowRight);
    await press(LogicalKeyboardKey.select);
    expect(find.text('编辑服务器'), findsOneWidget);
    await press(LogicalKeyboardKey.select);
    expect(
      tester.widget<ServerForm>(find.byType(ServerForm)).existing?.id,
      second.id,
    );
    await back();
    await press(LogicalKeyboardKey.select);
    expect(find.text('删除连接'), findsOneWidget);
    expect(find.text('STRM 播放方式'), findsOneWidget);

    await press(LogicalKeyboardKey.arrowDown); // STRM playback
    await press(LogicalKeyboardKey.arrowDown);
    await press(LogicalKeyboardKey.arrowDown);
    await press(LogicalKeyboardKey.select);
    expect(app.servers.map((server) => server.id), [
      second.id,
      fixtureServer.id,
    ]);
    await press(LogicalKeyboardKey.select);
    expect(find.text('Move down'), findsOneWidget);
    await press(LogicalKeyboardKey.arrowDown); // STRM playback
    await press(LogicalKeyboardKey.arrowDown);
    await press(LogicalKeyboardKey.select);
    expect(find.text('删除服务器连接？'), findsOneWidget);
    await back();
    expect(app.servers, hasLength(2));
    await press(LogicalKeyboardKey.arrowLeft);
    await press(LogicalKeyboardKey.arrowDown);
    await press(LogicalKeyboardKey.arrowDown);
    await press(LogicalKeyboardKey.select);
    expect(find.byType(ServerForm), findsOneWidget);
    expect(tester.widget<ServerForm>(find.byType(ServerForm)).existing, isNull);
    await back();
    await press(LogicalKeyboardKey.select);
    expect(find.byType(ServerForm), findsOneWidget);
  });
}
