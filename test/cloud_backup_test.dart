import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/sync/cloud_backup.dart';
import 'package:jellume/sync/server_sync.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/sync_page.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FailingSettingsPreferences implements SharedPreferences {
  final SharedPreferences _inner;
  bool failSettingsWrite = false;
  _FailingSettingsPreferences(this._inner);

  @override
  Future<bool> setString(String key, String value) {
    if (failSettingsWrite && key == 'settings') {
      return Future.value(false);
    }
    return _inner.setString(key, value);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      Function.apply(_dispatch(invocation), invocation.positionalArguments, invocation.namedArguments);

  Function _dispatch(Invocation invocation) {
    if (invocation.memberName == #get) return _inner.get;
    if (invocation.memberName == #getString) return _inner.getString;
    if (invocation.memberName == #setString) return _inner.setString;
    throw UnsupportedError('Unexpected call: ${invocation.memberName}');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('mobile defaults and legacy restore options are platform-specific', () {
    expect(backupProviders(TargetPlatform.iOS, web: false), [
      BackupProvider.iCloud,
      BackupProvider.googleDrive,
      BackupProvider.webDav,
    ]);
    expect(backupProviders(TargetPlatform.android, web: false), [
      BackupProvider.googleDrive,
      BackupProvider.webDav,
    ]);
    expect(backupProviders(TargetPlatform.iOS, web: true), [
      BackupProvider.webDav,
    ]);
  });

  test(
    'CloudKit carries account and revision even for first-write conflicts',
    () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      String? revision;
      messenger.setMockMethodCallHandler(ICloudBackup.channel, (call) async {
        calls.add(call);
        if (call.method == 'read') {
          return {
            'account': 'user-a',
            'tag': ?revision,
            if (revision != null) 'body': 'encrypted',
          };
        }
        if (call.arguments['tag'] != revision) {
          throw PlatformException(code: 'conflict');
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(ICloudBackup.channel, null),
      );
      final store = ICloudBackup();
      expect(await store.read(), isNull);
      revision = 'other-device';
      await expectLater(store.write('first'), throwsFormatException);
      expect(await store.read(), 'encrypted');
      await store.write('second');
      expect(calls.last.arguments, {
        'account': 'user-a',
        'tag': 'other-device',
        'body': 'second',
      });
      store.close();
      await expectLater(store.read(), throwsA(isA<Cancelled>()));
    },
  );

  test('iCloud distinguishes access denied from a missing container', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(ICloudBackup.channel, (call) async {
      expect(call.method, 'read');
      throw PlatformException(code: 'permission');
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(ICloudBackup.channel, null),
    );
    await expectLater(
      ICloudBackup().read(),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          'iCloud 拒绝访问备份，请检查应用的 iCloud 授权',
        ),
      ),
    );
  });

  test(
    'Drive keeps simultaneous backups and can restore an older snapshot',
    () async {
      final stored = <String, String>{};
      var next = 0;
      final pause = Completer<void>();
      var writers = 0;
      http.Response jsonResponse(Object value) =>
          http.Response(jsonEncode(value), 200);
      Future<http.Response> drive(http.Request req) async {
        expect(req.url.host, 'www.googleapis.com');
        expect(req.headers['Authorization'], 'Bearer fixture');
        expect(req.followRedirects, false);
        if (req.url.path.endsWith('/about')) {
          return jsonResponse({
            'user': {'emailAddress': 'tester@example.invalid'},
          });
        }
        if (req.method == 'POST') {
          expect(req.body, contains('"parents":["appDataFolder"]'));
          expect(req.url.queryParameters['uploadType'], 'multipart');
          if (++writers == 2) pause.complete();
          await pause.future;
          final id = 'id-${++next}';
          stored[id] = req.body
              .split('Content-Type: application/json\r\n\r\n')
              .last
              .split('\r\n')
              .first;
          return jsonResponse({'id': id});
        }
        if (req.url.path == '/drive/v3/files') {
          expect(req.url.queryParameters['spaces'], 'appDataFolder');
          final entries = stored.keys.toList().reversed;
          return jsonResponse({
            'files': [
              for (final id in entries.take(
                req.url.queryParameters['pageSize'] == '1' ? 1 : 100,
              ))
                {'id': id, 'createdTime': '2026-01-01T00:00:00Z'},
            ],
          });
        }
        return http.Response(stored[req.url.pathSegments.last]!, 200);
      }

      GoogleDriveBackup open({ChooseBackup? choose}) => GoogleDriveBackup(
        authorize: () async => 'fixture',
        client: MockClient(drive),
        chooseVersion: choose,
      );
      final first = open(), second = open();
      expect(await first.read(), isNull);
      expect(await second.read(), isNull);
      await Future.wait([
        first.write('encrypted-a'),
        second.write('encrypted-b'),
      ]);
      expect(stored.values, unorderedEquals(['encrypted-a', 'encrypted-b']));
      final oldID = stored.keys.first;
      final restored = open(
        choose: (versions) async {
          expect(versions.length, 2);
          return oldID;
        },
      );
      expect(await restored.read(), stored[oldID]);
      expect(restored.account, 'tester@example.invalid');
      final stale = open();
      await stale.read();
      stored['new'] = 'changed';
      await expectLater(stale.write('discarded'), throwsFormatException);
      expect(writers, 2);
      for (final store in [first, second, restored, stale]) {
        store.close();
      }
    },
  );

  test(
    'Drive cancellation during authorization prevents network access',
    () async {
      final auth = Completer<String>();
      final store = GoogleDriveBackup(
        authorize: () => auth.future,
        client: MockClient((_) => fail('request after cancellation')),
      );
      final job = store.read();
      store.close();
      auth.complete('token');
      await expectLater(job, throwsA(isA<Cancelled>()));
    },
  );

  test(
    'settings sync validates all keys, ignores unknown future keys and plans changes',
    () {
      final exported = exportSettings({
        ...defaultAppSettings,
        'themeMode': 'dark',
        'language': 'ja',
        'accentColor': 0xff34c759,
        'defaultModule': 2,
        'libraryCoverSource': 'collage',
        'showResolution': true,
        'previewTimePercent': 35.0,
        'rewindSeconds': 30,
        'forwardSeconds': 45,
        'playerCacheSizeMB': 512,
        'autoHideControlsSeconds': 6,
        'autoFullscreenOnPlay': true,
        'swipeSeekSecondsPerScreen': 180,
        'longPressLeftRate': 0.25,
        'longPressRightRate': 3.0,
        'preferHwDecode': false,
        'screenshotFormat': 'png',
        'preferredAudioLanguage': 'jpn',
        'preferredSubtitleLanguage': 'zh-Hant',
        'externalSubtitleRule': 'sameFolder',
        'danmakuEnabled': true,
        'danmakuSource': 'api',
        'danmakuApiUrl': 'https://danmaku.example.invalid',
        networkSetting: true,
        'danmakuOpacity': 0.65,
        'danmakuFontSize': 30,
        'danmakuArea': 0.75,
        'danmakuDuration': 12.0,
        'danmakuOffset': -5.5,
        'audioBoost': true,
        'deviceName': 'Legacy',
      });
      expect(exported.keys, unorderedEquals(defaultAppSettings.keys));
      expect(exported.containsKey('audioBoost'), isFalse);
      expect(exported.containsKey('deviceName'), isFalse);

      // Unknown future keys are ignored safely.
      final futureValidated = validateSettings({
        ...exported,
        'futureSettingFromNextVersion': true,
      });
      expect(futureValidated, exported);

      // Invalid structures, types, ranges and keys are rejected.
      for (final bad in <Object?>[
        'not-a-map',
        ['list'],
        {'__proto__': true},
        {'constructor': 'bad'},
        {'prototype': 'bad'},
        {'themeMode': 123},
        {'danmakuEnabled': 'yes'},
        {networkSetting: 'yes'},
        {'playerCacheSizeMB': 0},
        {'playerCacheSizeMB': 12.5},
        {'defaultModule': 9},
        {'accentColor': -1},
        {'danmakuOpacity': double.nan},
        {'danmakuApiUrl': 'https://bad.invalid/\nheader'},
        {for (var i = 0; i < 260; i++) 'k$i': i},
      ]) {
        expect(() => validateSettings(bad), throwsFormatException, reason: '$bad');
      }

      // Damaged local settings fall back to default on export.
      final recovered = exportSettings({
        'themeMode': 42,
        'playerCacheSizeMB': -5,
        'danmakuEnabled': true,
      });
      expect(recovered['themeMode'], defaultAppSettings['themeMode']);
      expect(
        recovered['playerCacheSizeMB'],
        defaultAppSettings['playerCacheSizeMB'],
      );
      expect(recovered['danmakuEnabled'], isTrue);

      // Planning compares incoming against local and handles legacy server-only snapshots.
      final legacyPlan = planSettingsImport(exported, null);
      expect(legacyPlan.included, isFalse);
      expect(legacyPlan.changed, 0);
      expect(legacyPlan.settings['themeMode'], 'dark');

      final diffPlan = planSettingsImport(defaultAppSettings, exported);
      expect(diffPlan.included, isTrue);
      expect(diffPlan.total, defaultAppSettings.length);
      expect(diffPlan.changed, greaterThan(20));
      expect(diffPlan.settings, exported);

      // Partial older backup preserves local values for newer keys.
      final partialPlan = planSettingsImport(exported, {'themeMode': 'light'});
      expect(partialPlan.included, isTrue);
      expect(partialPlan.total, 1);
      expect(partialPlan.changed, 1);
      expect(partialPlan.settings['themeMode'], 'light');
      expect(partialPlan.settings['language'], 'ja');
    },
  );

  test(
    'AppState.restoreBackup applies servers and settings atomically and rolls back on failure',
    () async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final basePrefs = await SharedPreferences.getInstance();
      final prefs = _FailingSettingsPreferences(basePrefs);
      final app = AppState(prefs);
      addTearDown(app.dispose);
      const original = Server(
        id: 'orig',
        name: 'Orig',
        address: 'https://orig.example.invalid',
        protocol: 'jellyfin',
        userId: 'u1',
        userName: 'u1',
        token: 'tok1',
        deviceId: 'dev1',
      );
      const nextServer = Server(
        id: 'next',
        name: 'Next',
        address: 'https://next.example.invalid',
        protocol: 'emby',
        userId: 'u2',
        userName: 'u2',
        token: 'tok2',
        deviceId: 'dev2',
      );
      await app.saveServers([original]);
      await app.setSetting('themeMode', 'light');
      final revBeforeFail = app.revision;
      final settingsRevBeforeFail = app.settingsRevision;

      // Simulate SharedPreferences failure after secure storage write.
      prefs.failSettingsWrite = true;
      await expectLater(
        app.restoreBackup(
          [nextServer],
          nextSettings: {...defaultAppSettings, 'themeMode': 'dark'},
          expectedRevision: revBeforeFail,
          expectedSettingsRevision: settingsRevBeforeFail,
        ),
        throwsStateError,
      );
      expect(app.servers.single.id, 'orig');
      expect(app.text('themeMode'), 'light');
      expect(app.revision, revBeforeFail);
      expect(app.settingsRevision, settingsRevBeforeFail);
      final storedAfterRollback = jsonDecode(
        (await app.secure.read(key: 'servers'))!,
      ) as List;
      expect((storedAfterRollback.single as Map)['id'], 'orig');

      // Stale settings revision is rejected cleanly.
      prefs.failSettingsWrite = false;
      await expectLater(
        app.restoreBackup(
          [nextServer],
          nextSettings: {...defaultAppSettings, 'themeMode': 'dark'},
          expectedRevision: revBeforeFail,
          expectedSettingsRevision: settingsRevBeforeFail - 1,
        ),
        throwsFormatException,
      );

      // Successful atomic restore updates both storage and in-memory state.
      final cardsBefore = app.cardSettingsRevision;
      await app.restoreBackup(
        [nextServer],
        nextSettings: {
          ...defaultAppSettings,
          'themeMode': 'dark',
          'showResolution': true,
        },
        expectedRevision: revBeforeFail,
        expectedSettingsRevision: settingsRevBeforeFail,
      );
      expect(app.servers.single.id, 'next');
      expect(app.text('themeMode'), 'dark');
      expect(app.flag('showResolution'), isTrue);
      expect(app.cardSettingsRevision, greaterThan(cardsBefore));
      expect(
        jsonDecode(basePrefs.getString('settings')!)['themeMode'],
        'dark',
      );
    },
  );

  testWidgets('Apple TV previews iCloud and can cancel without writing', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(960, 540);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final app = AppState(await SharedPreferences.getInstance());
    addTearDown(app.dispose);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(ICloudBackup.channel, (call) async {
      calls.add(call.method);
      if (call.method != 'read') fail('Unexpected call: ${call.method}');
      return {'account': 'synthetic-icloud-account'};
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(ICloudBackup.channel, null),
    );

    await tester.pumpWidget(
      AppScope(
        state: app,
        child: const TvMode(
          enabled: true,
          appleTv: true,
          lightweightRendering: false,
          child: MaterialApp(home: SyncPage()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final iCloud = find.widgetWithText(GlassActionButton, 'iCloud');
    expect(
      find.ancestor(
        of: iCloud,
        matching: find.byWidgetPredicate(
          (widget) => widget is Semantics && widget.properties.selected == true,
        ),
      ),
      findsOneWidget,
    );
    expect(find.widgetWithText(GlassActionButton, 'WebDAV'), findsOneWidget);
    expect(
      find.widgetWithText(GlassActionButton, 'Google Drive'),
      findsNothing,
    );
    expect(calls, isEmpty);

    await tester.tap(find.byType(TvKeyboardTarget));
    await tester.pumpAndSettle();
    final dialog = find.byType(AlertDialog);
    await tester.enterText(
      find.descendant(of: dialog, matching: find.byType(TextField)),
      'synthetic-passphrase',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    final preview = find.widgetWithText(GlassActionButton, '预览并上传');
    await tester.ensureVisible(preview);
    final previewFocus = tester.widget<GlassActionButton>(preview).focusNode!;
    previewFocus.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.text('确认上传？'), findsOneWidget);
    final cancel = find.descendant(
      of: find.byType(GlassConfirmation),
      matching: find.widgetWithText(GlassActionButton, '取消'),
    );
    expect(cancel, findsOneWidget);
    expect(
      find.ancestor(
        of: find.byElementPredicate(
          (element) =>
              identical(element, FocusManager.instance.primaryFocus?.context),
        ),
        matching: cancel,
      ),
      findsOneWidget,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.byType(GlassConfirmation), findsNothing);
    expect(previewFocus.hasPrimaryFocus, isTrue);
    expect(calls, ['read']);
  });

  testWidgets(
    'SyncPage shows WebDAV with upload and syncs all settings round-trip',
    (tester) async {
      final previousOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = previousOverrides);

      Future<void> waitFor(Finder target) async {
        for (var i = 0; i < 200 && target.evaluate().isEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          await tester.pump();
        }
        expect(target, findsOneWidget);
      }

      final fixture = await tester.runAsync(
        () => HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      );
      addTearDown(() => fixture!.close(force: true));
      final address = 'http://127.0.0.1:${fixture!.port}';
      String? stored;
      var requests = 0;
      var etagVersion = 0;
      fixture.listen((req) async {
        requests++;
        final path = req.uri.path;
        if (path.endsWith('/myjellyfinclient-servers-v1.json')) {
          if (req.method == 'PUT') {
            final body = await utf8.decoder.bind(req).join();
            final ok = stored == null
                ? req.headers.value('if-none-match') == '*'
                : req.headers.value('if-match') == '"$etagVersion"';
            if (ok) {
              stored = body;
              etagVersion++;
              req.response.statusCode = 204;
            } else {
              req.response.statusCode = 412;
            }
          } else if (stored == null) {
            req.response.statusCode = 404;
          } else {
            req.response.headers.set('etag', '"$etagVersion"');
            req.response.write(stored);
          }
        } else if (path == '/Users/u1/Views') {
          req.response.headers.contentType = ContentType.json;
          req.response.write('{"Items":[]}');
        } else {
          req.response.statusCode = 404;
        }
        await req.response.close();
      });

      SharedPreferences.setMockInitialValues({'webdav/directory': address});
      FlutterSecureStorage.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final app = AppState(prefs);
      addTearDown(app.dispose);
      final localServer = Server(
        id: 'srv-1',
        name: 'Home',
        address: address,
        protocol: 'jellyfin',
        userId: 'u1',
        userName: 'tester',
        token: 'valid-token',
        deviceId: 'dev-1',
      );
      await app.saveServers([localServer]);
      await app.setSetting('themeMode', 'dark');
      await app.setSetting('language', 'en');
      await app.setSetting('playerCacheSizeMB', 512);
      await app.setSetting('danmakuEnabled', true);
      await app.setSetting('danmakuApiUrl', 'https://danmaku.example.invalid');
      await app.setSetting(networkSetting, true);

      await tester.pumpWidget(
        AppScope(
          state: app,
          child: const MaterialApp(home: SyncPage()),
        ),
      );
      await tester.pumpAndSettle();

      // WebDAV chip is named 'WebDAV' (not legacy restore-only), persists selection, and shows upload.
      expect(find.text('从旧 WebDAV 恢复'), findsNothing);
      expect(find.text('WebDAV'), findsOneWidget);
      await tester.tap(find.text('WebDAV'));
      await tester.pumpAndSettle();
      expect(
        prefs.backupLocation(BackupProvider.values).provider,
        BackupProvider.webDav,
      );
      expect(find.text('预览并上传'), findsOneWidget);
      expect(find.text('预览并恢复'), findsOneWidget);

      const passphrase = 'synthetic-passphrase';
      await tester.enterText(find.byType(TextField).at(1), 'dav-user');
      await tester.enterText(find.byType(TextField).at(2), 'dav-pass');
      await tester.enterText(find.byType(TextField).at(3), passphrase);
      await tester.pumpAndSettle();

      // Upload servers + all settings to WebDAV.
      await tester.ensureVisible(find.text('预览并上传'));
      await tester.pumpAndSettle();
      Future<void> acceptHttp() async {
        await waitFor(find.text('继续使用 HTTP'));
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tap(find.text('继续使用 HTTP'));
        await tester.pump();
      }

      await tester.tap(find.text('预览并上传'));
      await waitFor(find.text('继续使用 HTTP'));
      await tester.pump(const Duration(milliseconds: 400));
      expect(requests, 0);
      await tester.tap(find.widgetWithText(GlassActionButton, '取消').last);
      await tester.pumpAndSettle();
      expect(requests, 0);
      await tester.tap(find.text('预览并上传'));
      await acceptHttp();
      await waitFor(find.text('确认上传？'));
      await tester.pumpAndSettle();
      expect(
        find.text('同时备份全部 ${defaultAppSettings.length} 项应用设置。'),
        findsOneWidget,
      );
      await tester.tap(find.text('确认'));
      await waitFor(find.text('加密配置已上传'));
      await tester.pumpAndSettle();
      expect(stored, isNotNull);

      // Reset local servers & settings (network resets to false), then restore without HTTP popups.
      await app.saveServers([]);
      await app.resetSettings();
      expect(app.servers, isEmpty);
      expect(app.text('themeMode'), 'system');
      expect(app.flag('danmakuEnabled'), isFalse);
      expect(app.flag(networkSetting), isFalse);

      await tester.ensureVisible(find.text('预览并恢复'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('预览并恢复'));
      await waitFor(find.text('确认恢复？'));
      expect(find.text('继续使用 HTTP'), findsNothing);
      await tester.pumpAndSettle();
      expect(
        find.text('将恢复全部 ${defaultAppSettings.length} 项应用设置（其中 6 项与本机不同）。'),
        findsOneWidget,
      );
      await tester.tap(find.text('确认'));
      await waitFor(find.text('服务器连接和设置已恢复'));
      expect(find.text('继续使用 HTTP'), findsNothing);
      await tester.pumpAndSettle();
      expect(app.servers.single.id, 'srv-1');
      expect(app.text('themeMode'), 'dark');
      expect(app.text('language'), 'en');
      expect(app.value('playerCacheSizeMB'), 512);
      expect(app.flag('danmakuEnabled'), isTrue);
      expect(app.text('danmakuApiUrl'), 'https://danmaku.example.invalid');
      expect(app.flag(networkSetting), isTrue);

      // Legacy server-only backup restores servers and preserves local settings.
      stored = await tester.runAsync(
        () => encryptSnapshot([localServer], passphrase),
      );
      etagVersion++;
      await app.setSetting('themeMode', 'light');
      await tester.tap(find.text('预览并恢复'));
      await acceptHttp();
      await waitFor(find.text('确认恢复？'));
      await tester.pumpAndSettle();
      expect(find.text('此备份不含应用设置，将保留本机设置。'), findsOneWidget);
      await tester.tap(find.text('确认'));
      await acceptHttp();
      await waitFor(find.text('服务器连接已恢复'));
      await tester.pumpAndSettle();
      expect(app.text('themeMode'), 'light');
      expect(app.text('language'), 'en');
      await tester.pumpWidget(const SizedBox.shrink());
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
