import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jellume/core/client_identity.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/player/danmaku.dart';
import 'package:jellume/player/player_page.dart';
import 'package:jellume/sync/server_sync.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/http_confirmation.dart';
import 'package:jellume/ui/servers.dart';
import 'package:jellume/ui/settings.dart';
import 'package:jellume/ui/tv_mode.dart';

import 'support/fixture_api.dart';

void main() {
  testWidgets('STRM playback menu is scoped to the selected Emby connection', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final app = FixtureApp(await SharedPreferences.getInstance(), FixtureApi());
    addTearDown(app.dispose);
    final server = Server.fromJson({
      ...fixtureServer.toJson(),
      'id': 'emby',
      'protocol': 'emby',
    });
    app.servers = [fixtureServer, server];
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: MaterialApp(
          home: Scaffold(body: ServersPage(open: (_) {})),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final menu = find.byTooltip('服务器操作');
    await tester.tap(menu.first);
    await tester.pumpAndSettle();
    expect(find.text('STRM 播放方式'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(menu.last);
    await tester.pumpAndSettle();
    expect(find.text('自动'), findsOneWidget);
    await tester.tap(find.text('STRM 播放方式'));
    await tester.pumpAndSettle();
    expect(find.textContaining('IP 地址'), findsNWidgets(2));
    await tester.tap(find.text('仅服务器中转'));
    await tester.pumpAndSettle();
    expect(app.strmPlaybackMode(server), StrmPlaybackMode.serverOnly);
    expect(app.active, fixtureServer);
    expect(find.text('仅服务器中转'), findsOneWidget);
  });

  testWidgets('HTTP prompt remains usable with large text and a long host', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    addTearDown(tester.view.reset);
    final host = List.filled(3, 'media' * 10).join('.');
    bool? accepted;
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery.withClampedTextScaling(
          minScaleFactor: 1.6,
          child: child!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                accepted = await confirmHttp(context, 'http://$host:8096');
              },
              child: const Text('Connect'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();
    expect(find.textContaining(host), findsOneWidget);
    expect(find.text('继续使用 HTTP').hitTestable(), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(accepted, isFalse);
  });

  testWidgets('mobile Network settings offer HTTP warnings only', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final app = FixtureApp(await SharedPreferences.getInstance(), FixtureApi());
    addTearDown(app.dispose);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final size in const [Size(320, 568), Size(1024, 768)]) {
      tester.view.physicalSize = size;
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: const MaterialApp(home: Scaffold(body: SettingsPage())),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('通用'), findsOneWidget);
      expect(find.text('列表'), findsOneWidget);
      final network = find.text('网络设置');
      expect(network, findsOneWidget);
      await tester.tap(network);
      await tester.pumpAndSettle();
      expect(find.text('HTTP 连接提醒'), findsOneWidget);
      expect(find.text('代理类型'), findsNothing);
      expect(find.text('开启代理'), findsNothing);
      expect(find.byType(TextFormField), findsNothing);
      await tester.tap(find.byType(GlassBackButton));
      await tester.pumpAndSettle();
      expect(network, findsOneWidget);
      expect(find.byType(SettingsDetail), findsNothing);
    }
  });

  testWidgets('settings title fades and returns while back stays pinned', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(375, 540);
    tester.view.padding = const FakeViewPadding(top: 24);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final app = FixtureApp(await SharedPreferences.getInstance(), FixtureApi());
    addTearDown(app.dispose);
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: const MaterialApp(home: Scaffold(body: SettingsPage())),
      ),
    );
    await tester.tap(find.text('播放'));
    await tester.pumpAndSettle();
    final back = find.byType(GlassBackButton);
    final position = tester.getTopLeft(back);
    final heading = find.byType(GlassHeaderTitle);
    final top = tester.getTopLeft(heading);
    final scroll = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    scroll.jumpTo(24);
    await tester.pump();
    expect(tester.getTopLeft(heading), top);
    expect(
      find.ancestor(of: heading, matching: find.byType(ShaderMask)),
      findsOneWidget,
    );
    scroll.jumpTo(140);
    await tester.pump();
    expect(heading.hitTestable(), findsNothing);
    expect(tester.getTopLeft(back), position);
    scroll.jumpTo(0);
    await tester.pumpAndSettle();
    expect(heading.hitTestable(), findsOneWidget);
    expect(tester.getTopLeft(back), position);
    await tester.tap(back);
    await tester.pumpAndSettle();
    expect(find.byType(SettingsDetail), findsNothing);
  });

  test('legacy cache budgets migrate once locally and on restore', () async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({
      'settings': jsonEncode({'playerCacheSizeMB': 4096}),
    });
    final app = FixtureApp(await SharedPreferences.getInstance(), FixtureApi());
    addTearDown(app.dispose);
    await app.load();
    expect(app.value(forwardCacheSetting), 3584);
    expect(app.value(backCacheSetting), 512);
    await app.setSetting(backCacheSetting, 700);
    await app.load();
    expect(app.value(backCacheSetting), 700);
    final legacy = planSettingsImport(app.settings, {'playerCacheSizeMB': 500});
    expect(legacy.settings[forwardCacheSetting], 375);
    expect(legacy.settings[backCacheSetting], 125);
    final restored = planSettingsImport({}, exportSettings(app.settings));
    expect(restored.settings[backCacheSetting], 700);
    for (final key in [forwardCacheSetting, backCacheSetting]) {
      for (final invalid in [0, 8193, 1.5]) {
        expect(() => validateSettings({key: invalid}), throwsFormatException);
      }
    }
  });

  testWidgets('restored custom gesture rates stay selected', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({
      'settings': jsonEncode({
        'longPressLeftRate': 1.25,
        'longPressRightRate': 4,
      }),
    });
    final app = FixtureApp(await SharedPreferences.getInstance(), FixtureApi());
    addTearDown(app.dispose);
    await app.load();
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: const MaterialApp(home: SettingsDetail(group: 'gesture')),
      ),
    );
    await tester.pumpAndSettle();
    for (final (key, label) in [
      ('longPressLeftRate', '1.25×'),
      ('longPressRightRate', '4×'),
    ]) {
      final picker = tester.widget<GlassPicker<Object>>(
        find.byKey(ValueKey('setting/$key')),
      );
      expect(picker.value, app.value(key));
      expect(picker.options[picker.value], label);
      expect(picker.options[1.5], '1.5×');
    }
  });

  testWidgets(
    'damaged preferences recover independently of the connection list',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({'servers': '{broken'});
      SharedPreferences.setMockInitialValues({
        'settings': '{broken',
        'library/${fixtureServer.id}/${fixtureServer.userId}/view': '[broken',
      });
      final app = FixtureApp(
        await SharedPreferences.getInstance(),
        FixtureApi(),
      );
      addTearDown(app.dispose);
      await app.load();
      expect(app.text('themeMode'), 'system');
      expect(app.libraryPreference(fixtureServer, 'view'), isEmpty);
      await app.setSetting('preferredSubtitleLanguage', 'unrecognized');
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: const MaterialApp(home: SettingsDetail(group: 'subtitle')),
        ),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('legacy audio boost is removed from persistence and settings', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({
      'settings': jsonEncode({'audioBoost': true, 'language': 'en'}),
    });
    final app = FixtureApp(await SharedPreferences.getInstance(), FixtureApi());
    await app.load();
    expect(app.settings.containsKey('audioBoost'), false);
    expect(
      jsonDecode(app.preferences.getString('settings')!)
          .containsKey('audioBoost'),
      false,
    );
    expect(app.text('language'), 'en');
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: const MaterialApp(home: SettingsDetail(group: 'audio')),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('允许音量增益'), findsNothing);
    expect(find.textContaining('150%'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    app.dispose();
  });
  testWidgets(
    'advanced identity settings offer four independent text fields without presets',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final app = FixtureApp(
        await SharedPreferences.getInstance(),
        FixtureApi(),
      );
      app.settings.addAll({
        'deviceName': 'Legacy phone',
        'deviceNames': {'jellyfin': 'Old Jellyfin', 'emby': 'Old Emby'},
      });
      for (final size in const [
        Size(320, 568),
        Size(390, 844),
        Size(820, 844),
      ]) {
        await tester.binding.setSurfaceSize(size);
        await tester.pumpWidget(
          AppScope(
            state: app,
            child: MaterialApp(
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(size.width < 400 ? 1.5 : 1),
                ),
                child: child!,
              ),
              home: const SettingsDetail(group: 'general'),
            ),
          ),
        );
        final entry = find.text('客户端标识');
        await tester.scrollUntilVisible(
          entry,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(find.text('高级设置'), findsOneWidget);
        expect(find.text('HTTP 连接提醒'), findsNothing);
        await tester.tap(entry);
        await tester.pumpAndSettle();
        final fields = find.byType(TextFormField);
        final field = fields.first;
        expect(fields, findsNWidgets(4));
        expect(find.byType(GlassPicker<Object>), findsNothing);
        expect(find.byType(DropdownButton<String>), findsNothing);
        for (final (index, setting) in IdentityField.values.indexed) {
          final input = tester.widget<TextField>(
            find.byType(TextField).at(index),
          );
          expect(input.enableSuggestions, isTrue);
          expect(input.decoration!.labelText, setting.label);
          expect(input.decoration!.hintText, setting.fallback);
          expect(input.controller!.text, isEmpty);
        }
        expect(find.text('自定义 UA'), findsOneWidget);
        expect(
          find.textContaining(ClientIdentity.defaultUserAgent),
          findsOneWidget,
        );
        expect(find.textContaining('Legacy phone'), findsNothing);
        expect(find.text('Jellyfin 设备名称'), findsNothing);
        expect(find.text('Emby 设备名称'), findsNothing);
        await tester.enterText(field, '  Example/1.0 (TV)  ');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        expect(app.text(customUserAgentSetting), 'Example/1.0 (TV)');
        expect(
          jsonDecode(
            app.preferences.getString('settings')!,
          )[customUserAgentSetting],
          'Example/1.0 (TV)',
        );
        await tester.enterText(field, '错误');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        expect(find.textContaining('ASCII'), findsOneWidget);
        expect(app.text(customUserAgentSetting), 'Example/1.0 (TV)');
        await tester.enterText(field, '   ');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        expect(app.text(customUserAgentSetting), isEmpty);
        expect(find.textContaining('ASCII'), findsNothing);
        for (final (index, setting) in IdentityField.values.indexed.skip(1)) {
          await tester.ensureVisible(fields.at(index));
          await tester.enterText(fields.at(index), '  value-$index  ');
          await tester.testTextInput.receiveAction(TextInputAction.done);
          await tester.pumpAndSettle();
          expect(app.text(setting.key), 'value-$index');
          expect(app.clientIdentity.userAgent, ClientIdentity.defaultUserAgent);
        }
        await app.resetSettings();
        await tester.pumpAndSettle();
        for (final input in tester.widgetList<TextFormField>(fields)) {
          expect(input.controller!.text, isEmpty);
        }
        await tester.tap(find.byType(GlassBackButton));
        await tester.pumpAndSettle();
        expect(entry, findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      }
      await tester.binding.setSurfaceSize(null);
      app.dispose();
    },
  );
  testWidgets(
    'cache input clamps on blur and saves a final edit when navigating away',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final app = FixtureApp(
        await SharedPreferences.getInstance(),
        FixtureApi(),
      );
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: const MaterialApp(home: SettingsDetail(group: 'playback')),
        ),
      );
      final field = find.byType(TextFormField).first;
      await tester.scrollUntilVisible(
        find.text('缓存'),
        250,
        scrollable: find
            .descendant(
              of: find.byType(CustomScrollView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.ensureVisible(field);
      await tester.enterText(field, '9000');
      FocusManager.instance.primaryFocus!.unfocus();
      await tester.pumpAndSettle();
      expect(app.value(forwardCacheSetting), 8192);
      expect(tester.widget<TextFormField>(field).controller!.text, '8192');
      final back = find.byType(TextFormField).at(1);
      await tester.ensureVisible(back);
      await tester.enterText(back, '93');
      await tester.enterText(field, '256');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      final saved = jsonDecode(app.preferences.getString('settings')!);
      expect(saved[forwardCacheSetting], 256);
      expect(saved[backCacheSetting], 93);
      expect(tester.takeException(), isNull);
      app.dispose();
    },
  );
  testWidgets(
    'HTTP warning in Network settings defaults to off, persists, and controls HTTP prompts',
    (tester) async {
      final previousOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = previousOverrides);

      var matchHits = 0;
      var commentHits = 0;
      var authHits = 0;
      final httpServer = await tester.runAsync(
        () => HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      );
      addTearDown(() => httpServer!.close(force: true));
      httpServer!.listen((req) async {
        final path = req.uri.path;
        if (path == '/api/v2/match') {
          matchHits++;
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode({
                'isMatched': true,
                'matches': [
                  {
                    'episodeId': 1001,
                    'animeTitle': 'Synthetic',
                    'episodeTitle': 'Ep 1',
                  },
                ],
              }),
            );
        } else if (path == '/api/v2/comment/1001') {
          commentHits++;
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType('application', 'xml')
            ..write('<i><d p="1,1,24,16777215">Network Flag Test</d></i>');
        } else if (path == '/Users/AuthenticateByName') {
          authHits++;
          await req.drain<void>();
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode({
                'User': {'Id': 'u1', 'Name': 'tester'},
                'AccessToken': 'synthetic-token',
              }),
            );
        } else if (path == '/System/Info/Public') {
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'Id': 'srv-remote', 'Version': '10.10.0'}));
        } else if (path.endsWith('/PlaybackInfo')) {
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode({
                'PlaySessionId': 'session-1',
                'MediaSources': [
                  {
                    'Id': 'source-1',
                    'Name': 'Synthetic',
                    'Container': 'mp4',
                    'RunTimeTicks': 600000000,
                    'SupportsDirectPlay': true,
                    'SupportsDirectStream': true,
                    'MediaStreams': [],
                  },
                ],
              }),
            );
        } else if (path.contains('/MediaSegments')) {
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'Items': []}));
        } else if (path.startsWith('/Sessions/')) {
          req.response.statusCode = HttpStatus.noContent;
        } else {
          req.response.statusCode = HttpStatus.notFound;
        }
        await req.response.close();
      });

      final origin = 'http://127.0.0.1:${httpServer.port}';
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final app = AppState(prefs);
      addTearDown(app.dispose);
      await app.load();
      expect(app.flag(networkSetting), isFalse);

      // Verify the switch is absent from Danmaku settings.
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: const MaterialApp(home: SettingsDetail(group: 'danmaku')),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('HTTP 连接提醒'), findsNothing);

      await tester.pumpWidget(
        AppScope(
          state: app,
          child: const MaterialApp(home: SettingsDetail(group: 'network')),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('网络设置'), findsOneWidget);
      await tester.tap(find.text('HTTP 连接提醒'));
      await tester.pumpAndSettle();
      expect(app.flag(networkSetting), isTrue);
      expect(jsonDecode(prefs.getString('settings')!)[networkSetting], isTrue);

      final reloaded = AppState(prefs);
      addTearDown(reloaded.dispose);
      await reloaded.load();
      expect(reloaded.flag(networkSetting), isTrue);

      await app.resetSettings();
      await tester.pumpAndSettle();
      expect(app.flag(networkSetting), isFalse);

      Future<void> tick() async {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }

      // Hostnames require confirmation even when the optional LAN warning is off.
      Future<void> openForm() async {
        await tester.pumpWidget(
          AppScope(
            state: app,
            child: MaterialApp(
              home: Scaffold(
                body: Builder(
                  builder: (context) => TextButton(
                    onPressed: () => ServerForm.show(context),
                    child: const Text('open-form'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('open-form'));
        await tester.pumpAndSettle();
      }

      await openForm();
      await tester.enterText(find.byType(TextFormField).at(0), 'Fixture');
      await tester.enterText(
        find.byType(TextFormField).at(1),
        'http://localhost:${httpServer.port}',
      );
      await tester.enterText(find.byType(TextFormField).at(2), 'tester');
      await tester.enterText(find.byType(TextFormField).at(3), 'synthetic');
      await tester.ensureVisible(find.text('连接服务器'));
      await tester.tap(find.text('连接服务器'));
      await tester.pumpAndSettle();
      expect(find.text('HTTP 连接未加密'), findsOneWidget);
      expect(
        find.textContaining('连接到 http://localhost:${httpServer.port}'),
        findsOneWidget,
      );
      expect(authHits, 0);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(app.servers, isEmpty);
      expect(authHits, 0);

      await tester.enterText(find.byType(TextFormField).at(1), origin);
      await tester.ensureVisible(find.text('连接服务器'));
      await tester.tap(find.text('连接服务器'));
      for (var i = 0; i < 80 && app.servers.isEmpty; i++) {
        await tick();
        expect(find.text('HTTP 连接未加密'), findsNothing);
      }
      expect(authHits, 1);
      expect(app.servers, hasLength(1));

      await app.setSetting(networkSetting, true);
      authHits = 0;
      await openForm();
      await tester.enterText(find.byType(TextFormField).at(0), 'Fixture 2');
      await tester.enterText(find.byType(TextFormField).at(1), origin);
      await tester.enterText(find.byType(TextFormField).at(2), 'tester');
      await tester.enterText(find.byType(TextFormField).at(3), 'synthetic');
      await tester.ensureVisible(find.text('连接服务器'));
      await tester.tap(find.text('连接服务器'));
      await tester.pumpAndSettle();
      expect(find.text('HTTP 连接未加密'), findsOneWidget);
      expect(authHits, 0);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(authHits, 0);
      await tester.ensureVisible(find.text('连接服务器'));
      await tester.tap(find.text('连接服务器'));
      await tester.pumpAndSettle();
      expect(find.text('HTTP 连接未加密'), findsOneWidget);
      await tester.tap(find.text('继续使用 HTTP'));
      for (var i = 0; i < 80 && app.servers.length < 2; i++) {
        await tick();
      }
      expect(authHits, 1);
      expect(app.servers, hasLength(2));

      // Verify PlayerPage danmaku HTTP behavior: off -> no popup; on -> popup (cancel & continue).
      await app.setSetting(networkSetting, false);
      final server = Server(
        id: 'srv-http',
        name: 'Fixture',
        address: origin,
        protocol: 'jellyfin',
        userId: 'u1',
        userName: 'tester',
        token: 'synthetic',
        deviceId: 'dev-1',
      );
      app.servers = [server];
      app.activeId = server.id;
      await app.setSetting('danmakuEnabled', true);
      await app.setSetting('danmakuSource', 'api');
      await app.setSetting('danmakuApiUrl', origin);

      final item = MediaItem({
        'Id': 'movie-1',
        'Name': 'Synthetic Movie',
        'Type': 'Movie',
        'ProductionYear': 2026,
        'RunTimeTicks': 600000000,
      });

      Future<void> mountPlayer() async {
        await tester.pumpWidget(
          AppScope(
            state: app,
            child: TvMode(
              enabled: true,
              appleTv: true,
              child: MaterialApp(home: PlayerPage(server: server, item: item)),
            ),
          ),
        );
      }

      // 1. Default off: loads HTTP danmaku directly without confirmation dialog.
      await mountPlayer();
      for (var i = 0; i < 80 && commentHits == 0; i++) {
        await tick();
        expect(find.text('HTTP 连接未加密'), findsNothing);
      }
      expect(matchHits, 1);
      expect(commentHits, 1);
      for (var i = 0;
          i < 40 && find.byType(DanmakuLayer).evaluate().isEmpty;
          i++) {
        await tick();
      }
      expect(find.byType(DanmakuLayer), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 100));

      // 2. Enabled: pops up HTTP warning; cancel blocks request; continue loads.
      matchHits = 0;
      commentHits = 0;
      await app.setSetting(networkSetting, true);
      await mountPlayer();
      for (var i = 0;
          i < 80 && find.text('继续使用 HTTP').evaluate().isEmpty;
          i++) {
        await tick();
      }
      expect(find.text('HTTP 连接未加密'), findsOneWidget);
      expect(matchHits, 0);
      await tester.tap(find.text('取消'));
      for (var i = 0; i < 15; i++) {
        await tick();
      }
      expect(matchHits, 0);
      expect(commentHits, 0);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 100));

      await mountPlayer();
      for (var i = 0;
          i < 80 && find.text('继续使用 HTTP').evaluate().isEmpty;
          i++) {
        await tick();
      }
      expect(find.text('HTTP 连接未加密'), findsOneWidget);
      await tester.tap(find.text('继续使用 HTTP'));
      for (var i = 0; i < 80 && commentHits == 0; i++) {
        await tick();
      }
      expect(matchHits, 1);
      expect(commentHits, 1);
      expect(find.text('HTTP 连接未加密'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 100));
    },
  );
}
