import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/l10n/strings.dart';
import 'package:jellume/sync/cloud_backup.dart';
import 'package:jellume/sync/server_sync.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/sync_page.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _passphrase = 'synthetic-passphrase';

class _DelayedPreferences extends Fake implements SharedPreferences {
  _DelayedPreferences([Map<String, String>? previous]) {
    if (previous != null) stored.addAll(previous);
    cache.addAll(stored);
  }

  final stored = {
    'cloudBackup/provider': 'webDav',
    'webdav/directory': 'https://dav.invalid/old',
    'webdav/user': 'previous',
  };
  final cache = <String, String>{};
  final writes = <Completer<bool>>[];
  int reloads = 0;

  _DelayedPreferences restart() => _DelayedPreferences(stored);
  BackupProvider get provider => backupLocation(BackupProvider.values).provider;
  ({String directory, String user}) get location {
    final value = backupLocation(BackupProvider.values);
    return (directory: value.directory, user: value.user);
  }

  @override
  String? get(String key) => cache[key];

  @override
  Future<void> reload() async {
    reloads++;
    cache
      ..clear()
      ..addAll(stored);
  }

  @override
  Future<bool> setString(String key, String value) async {
    // SharedPreferences updates the cache before the platform write completes.
    cache[key] = value;
    final write = Completer<bool>();
    writes.add(write);
    if (!await write.future) return false;
    stored[key] = value;
    return true;
  }
}

Future<AppState> _open(
  WidgetTester tester,
  Future<Object?> Function(MethodCall) cloud, {
  bool tv = false,
  bool english = false,
  BackupProvider provider = BackupProvider.iCloud,
  SharedPreferences? preferences,
}) async {
  debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = tv ? const Size(1280, 720) : const Size(430, 930);
  addTearDown(tester.view.reset);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(ICloudBackup.channel, cloud);
  addTearDown(
    () => messenger.setMockMethodCallHandler(ICloudBackup.channel, null),
  );
  SharedPreferences.setMockInitialValues({
    'cloudBackup/provider': provider.name,
  });
  FlutterSecureStorage.setMockInitialValues({});
  final app = AppState(
    preferences ?? await SharedPreferences.getInstance(),
    supportsNetworkProxy: tv,
  );
  addTearDown(app.dispose);
  await tester.pumpWidget(
    AppScope(
      state: app,
      child: TvMode(
        enabled: tv,
        appleTv: tv,
        child: MaterialApp(
          localizationsDelegates: [if (english) AppStrings.delegate],
          theme: tv ? tvTheme(ThemeData.dark()) : null,
          home: const SyncPage(),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  tester.widget<TextField>(find.byType(TextField).last).controller!.text =
      _passphrase;
  await tester.pump();
  return app;
}

GlassActionButton _action(WidgetTester tester, String label) => tester
    .widget<GlassActionButton>(find.widgetWithText(GlassActionButton, label));

// The coordinator runs snapshot encryption and decryption in an isolate.
Future<void> _waitUntil(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 240 && !done(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(done(), isTrue);
}

Future<AppState> _previewRestore(WidgetTester tester, String address) async {
  final remote = Server(
    id: 'test',
    name: 'Fixture',
    address: address,
    protocol: 'jellyfin',
    userId: 'u1',
    userName: 'test',
    token: 'synthetic-token',
    deviceId: 'test-device',
  );
  final body = await tester.runAsync(
    () =>
        encryptSnapshot([remote], _passphrase, settings: {'themeMode': 'dark'}),
  );
  final app = await _open(
    tester,
    (call) async => {'account': 'synthetic', 'body': body},
    tv: true,
  );
  await app.setSetting(networkSetting, true);
  await tester.tap(find.text('预览并恢复'));
  await _waitUntil(tester, () => find.text('确认恢复？').evaluate().isNotEmpty);
  await tester.pumpAndSettle();
  expect(find.text('新增 1 个，更新 0 个，保留本机 0 个连接。'), findsOneWidget);
  expect(find.text('将恢复全部 1 项应用设置（其中 1 项与本机不同）。'), findsOneWidget);
  expect(find.text('此备份不含代理设置，将保留本机配置。'), findsOneWidget);
  expect(find.textContaining(remote.token), findsNothing);
  expect(app.servers, isEmpty);
  expect(app.text('themeMode'), 'system');
  return app;
}

void main() {
  testWidgets(
    'TV cancellation restores focus and isolates a retry from a late read',
    (tester) async {
      final first = Completer<Object?>();
      final second = Completer<Object?>();
      var reads = 0;
      await _open(tester, (call) {
        expect(call.method, 'read');
        return ++reads == 1 ? first.future : second.future;
      }, tv: true);
      final restore = _action(tester, '预览并恢复').focusNode!;
      restore.requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump();
      final cancel = _action(tester, '取消').onPressed!;
      expect(_action(tester, '预览并上传').onPressed, isNull);
      expect(_action(tester, 'WebDAV').onPressed, isNull);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('已取消同步'), findsOneWidget);
      expect(restore.hasPrimaryFocus, isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      final upload = _action(tester, '预览并上传').focusNode!;
      expect(upload.hasPrimaryFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(reads, 2);
      first.completeError(PlatformException(code: 'account'));
      cancel();
      await tester.pump();
      expect(find.text('正在读取云端配置…'), findsOneWidget);
      second.complete({'account': 'second'});
      await tester.pumpAndSettle();
      expect(find.text('确认上传？'), findsOneWidget);
      expect(find.textContaining('second'), findsNothing);
      expect(find.text('将加密备份代理类型、地址和开关状态。'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(upload.hasPrimaryFocus, isTrue);
      expect(find.text('已取消同步'), findsOneWidget);
    },
  );

  testWidgets(
    'unavailable iOS Drive falls back before preview and a hidden page cannot open a dialog',
    (tester) async {
      final configured = Completer<bool>();
      final read = Completer<Object?>();
      await _open(
        tester,
        (call) =>
            call.method == 'googleConfigured' ? configured.future : read.future,
        provider: BackupProvider.googleDrive,
      );
      expect(_action(tester, '预览并上传').onPressed, isNull);
      expect(_action(tester, '预览并恢复').onPressed, isNull);
      configured.complete(false);
      await tester.pumpAndSettle();
      expect(_action(tester, 'Google Drive').onPressed, isNull);
      expect(_action(tester, 'iCloud').icon, isNotNull);
      await tester.tap(find.text('预览并上传'));
      await tester.pump();
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      navigator.push(
        MaterialPageRoute<void>(builder: (_) => const SizedBox.shrink()),
      );
      await tester.pumpAndSettle();
      read.complete({'account': 'hidden'});
      await tester.pumpAndSettle();
      expect(find.byType(GlassConfirmation), findsNothing);
      navigator.pop();
      await tester.pumpAndSettle();
      expect(find.text('已取消同步'), findsOneWidget);
      expect(_action(tester, '预览并上传').onPressed, isNotNull);
    },
  );

  testWidgets(
    'WebDAV consent precedes preferences and leaving clears the password',
    (tester) async {
      final app = await _open(
        tester,
        (_) async => true,
        provider: BackupProvider.webDav,
      );
      await app.setSetting(networkSetting, true);
      final before = app.preferences.getKeys();
      final fields = find.byType(TextField);
      await tester.enterText(fields.at(0), 'http://127.0.0.1:5277/dav');
      await tester.enterText(fields.at(1), 'synthetic-user');
      await tester.enterText(fields.at(2), 'synthetic-password');
      await tester.tap(find.text('预览并恢复'));
      await tester.pumpAndSettle();
      expect(find.textContaining('WebDAV 账号和密码可能被截获'), findsOneWidget);
      await tester.tap(
        find.descendant(
          of: find.byType(GlassConfirmation),
          matching: find.text('取消'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('WebDAV'));
      await tester.pumpAndSettle();
      expect(find.text('已取消同步'), findsOneWidget);
      expect(
        tester.widget<TextField>(fields.at(2)).controller!.text,
        'synthetic-password',
      );
      expect(app.preferences.getKeys(), before);
      expect(app.preferences.getString('cloudBackup/provider'), 'webDav');
      await tester.tap(find.text('iCloud'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('WebDAV'));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(fields.at(2)).controller!.text, isEmpty);
      expect(find.text('已取消同步'), findsNothing);
    },
  );

  for (final tv in [false, true]) {
    testWidgets('WebDAV credentials follow the destination (TV: $tv)', (
      tester,
    ) async {
      await _open(
        tester,
        (_) async => true,
        provider: BackupProvider.webDav,
        tv: tv,
      );
      TextEditingController field(int index) => tester
          .widget<TextField>(find.byType(TextField).at(index))
          .controller!;
      final directory = field(0)..text = 'https://dav.invalid/old';
      final user = field(1)..text = 'first';
      final password = field(2)..text = 'synthetic-password';
      directory.selection = const TextSelection.collapsed(offset: 1);
      user.selection = const TextSelection.collapsed(offset: 1);
      expect(password.text, 'synthetic-password');
      directory.text = 'https://dav.invalid/new';
      expect(password.text, isEmpty);
      password.text = 'synthetic-password';
      user.text = 'second';
      expect(password.text, isEmpty);
      await tester.pumpAndSettle();
    });
  }

  testWidgets('a stale provider error cannot replace a newer selection', (
    tester,
  ) async {
    final prefs = _DelayedPreferences();
    await _open(tester, (_) async => true, preferences: prefs);
    for (final label in ['iCloud', 'WebDAV', 'iCloud']) {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }
    expect(prefs.writes, hasLength(1));
    prefs.writes.first.complete(false);
    await tester.pumpAndSettle();
    prefs.writes[1].complete(true);
    await tester.pumpAndSettle();
    prefs.writes[2].complete(true);
    await tester.pumpAndSettle();
    expect(find.text('设置保存失败'), findsNothing);
    expect(prefs.restart().provider, BackupProvider.iCloud);
  });

  const old = (directory: 'https://dav.invalid/old', user: 'previous');
  test('reselecting WebDAV survives a failed settings save', () async {
    final prefs = _DelayedPreferences();
    final app = AppState(prefs);
    addTearDown(app.dispose);
    final cloud = prefs.saveBackupLocation(provider: BackupProvider.iCloud);
    await pumpEventQueue();
    expect(prefs.get('cloudBackup/location'), isNotNull);

    final failed = expectLater(
      app.setSetting('themeMode', 'dark'),
      throwsA(isA<PersistenceError>()),
    );
    await pumpEventQueue();
    prefs.writes[1].complete(false);
    await failed;
    expect(prefs.get('cloudBackup/location'), isNull);
    prefs.writes.first.complete(true);
    await cloud;
    expect(prefs.provider, BackupProvider.iCloud);
    expect(prefs.restart().provider, BackupProvider.iCloud);

    final dav = prefs.saveBackupLocation(provider: BackupProvider.webDav);
    await pumpEventQueue();
    expect(prefs.writes, hasLength(3));
    prefs.writes.last.complete(true);
    await dav;
    final restarted = prefs.restart();
    expect(restarted.provider, BackupProvider.webDav);
    expect(restarted.location, old);
    expect(restarted.get('settings'), isNull);
    expect(prefs.reloads, 1, reason: 'Only the failed setting should reload');
  });

  test('a stale reload cannot undo a WebDAV edit on provider change', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final save = prefs.saveBackupLocation(
      provider: BackupProvider.webDav,
      webDav: old,
    );
    // The in-memory store takes a snapshot before the queued write starts,
    // but SharedPreferences applies it after updating its cache for the write.
    await prefs.reload();
    await save;
    await prefs.saveBackupLocation(provider: BackupProvider.iCloud);

    SharedPreferences.resetStatic();
    final restarted = await SharedPreferences.getInstance();
    final saved = restarted.backupLocation(BackupProvider.values);
    expect(saved.provider, BackupProvider.iCloud);
    expect((directory: saved.directory, user: saved.user), old);
  });

  testWidgets(
    'reselecting WebDAV on a reopened page follows the pending iCloud write',
    (tester) async {
      final prefs = _DelayedPreferences();
      await _open(tester, (_) async => true, preferences: prefs);
      await tester.tap(find.text('iCloud'));
      await tester.pumpAndSettle();
      expect(prefs.writes, hasLength(1));

      await tester.pumpWidget(const SizedBox.shrink());
      await _open(tester, (_) async => true, preferences: prefs);
      expect(_action(tester, 'WebDAV').icon, isNotNull);
      await tester.tap(find.text('WebDAV'));
      await tester.pumpAndSettle();
      expect(prefs.writes, hasLength(1));

      prefs.writes.single.complete(true);
      await tester.pumpAndSettle();
      expect(prefs.restart().provider, BackupProvider.iCloud);
      expect(prefs.writes, hasLength(2));
      prefs.writes.last.complete(true);
      await tester.pumpAndSettle();
      expect(prefs.restart().provider, BackupProvider.webDav);
      expect(prefs.restart().location, old);

      await tester.tap(find.text('WebDAV'));
      await tester.pumpAndSettle();
      expect(prefs.writes, hasLength(2));
    },
  );

  test('an incomplete WebDAV record cannot fall back to a legacy account', () {
    for (final raw in ['{', '{"directory":"https://dav.invalid/new"}']) {
      final prefs = _DelayedPreferences({'cloudBackup/location': raw});
      expect(prefs.location, (directory: '', user: ''));
    }
  });

  test(
    'provider and WebDAV destination are acknowledged in a single write',
    () async {
      final prefs = _DelayedPreferences({'cloudBackup/provider': 'iCloud'});
      const next = (directory: 'https://dav.invalid/new', user: 'new');
      Future<void> save() => prefs.saveBackupLocation(
        provider: BackupProvider.webDav,
        webDav: next,
      );
      final first = expectLater(save(), throwsA(isA<PersistenceError>()));
      await pumpEventQueue();
      expect(prefs.writes, hasLength(1));
      prefs.writes.single.complete(false);
      await first;
      for (final cache in [prefs, prefs.restart()]) {
        expect(cache.provider, BackupProvider.iCloud);
        expect(cache.location, old);
      }
      final retry = save();
      await pumpEventQueue();
      expect(prefs.writes, hasLength(2));
      prefs.writes.last.complete(true);
      await retry;
      expect(prefs.restart().provider, BackupProvider.webDav);
      expect(prefs.restart().location, next);
    },
  );

  testWidgets('a selected provider can be saved again after a failed write', (
    tester,
  ) async {
    final prefs = _DelayedPreferences();
    await _open(tester, (_) async => true, preferences: prefs);
    await tester.tap(find.text('iCloud'));
    await tester.pumpAndSettle();
    prefs.writes.single.complete(false);
    await tester.pumpAndSettle();
    expect(find.text('设置保存失败'), findsOneWidget);
    expect(prefs.provider, BackupProvider.webDav);
    await tester.tap(find.text('iCloud'));
    await tester.pumpAndSettle();
    expect(prefs.writes, hasLength(2));
    prefs.writes.last.complete(true);
    await tester.pumpAndSettle();
    expect(find.text('设置保存失败'), findsNothing);
    expect(prefs.restart().provider, BackupProvider.iCloud);
  });

  testWidgets('an immediate preview waits for the provider retry', (
    tester,
  ) async {
    final prefs = _DelayedPreferences();
    var reads = 0;
    await _open(tester, (call) async {
      if (call.method == 'googleConfigured') return true;
      reads++;
      return {'account': 'synthetic'};
    }, preferences: prefs);
    await tester.tap(find.text('iCloud'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('预览并上传'));
    await tester.pump();
    prefs.writes.single.complete(false);
    await tester.pump();
    expect(prefs.writes, hasLength(2));
    expect(reads, 0);
    prefs.writes.last.complete(true);
    await tester.pumpAndSettle();
    expect(reads, 1);
    expect(prefs.restart().provider, BackupProvider.iCloud);
    expect(find.text('确认上传？'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  });

  for (final throws in [true, false]) {
    test(
      'failed WebDAV writes preserve the last pair across restarts (throw: $throws)',
      () async {
        final prefs = _DelayedPreferences();
        expect(prefs.location, old);
        final first = prefs.saveBackupLocation(
          provider: BackupProvider.webDav,
          webDav: (directory: 'https://dav.invalid/first', user: 'first'),
        );
        final error = expectLater(
          first,
          throwsA(
            isA<PersistenceError>().having(
              (e) => e.message,
              'message',
              '设置保存失败',
            ),
          ),
        );
        final retry = prefs.saveBackupLocation(provider: BackupProvider.iCloud);
        await pumpEventQueue();
        expect(prefs.writes, hasLength(1));
        if (throws) {
          prefs.writes.first.completeError(
            StateError('https://dav.invalid/first'),
          );
        } else {
          prefs.writes.first.complete(false);
        }
        await error;
        await pumpEventQueue();
        expect(prefs.writes, hasLength(2));
        prefs.writes[1].complete(true);
        await retry;
        expect(prefs.restart().provider, BackupProvider.iCloud);
        expect(prefs.location, old);
        expect(prefs.restart().location, old);
      },
    );
  }

  for (final reopen in [false, true]) {
    testWidgets(
      'WebDAV saves complete pairs in order across ${reopen ? 'page disposal' : 'cancellation'} and immediate retry',
      (tester) async {
        final prefs = _DelayedPreferences();
        Future<void> open() async {
          await _open(tester, (_) async => true, preferences: prefs);
        }

        Future<void> start(String name) async {
          final fields = find.byType(TextField);
          await tester.enterText(
            fields.at(0),
            ' https://dav.example.invalid/$name ',
          );
          await tester.enterText(fields.at(1), name);
          await tester.enterText(fields.at(2), 'synthetic-password');
          await tester.tap(find.text('预览并恢复'));
          await tester.pumpAndSettle();
        }

        Future<void> cancel() async {
          await tester.tap(find.text('取消'));
          await tester.pumpAndSettle();
          expect(find.text('已取消同步'), findsOneWidget);
        }

        const first = (
          directory: 'https://dav.example.invalid/first',
          user: 'first',
        );
        const retry = (
          directory: 'https://dav.example.invalid/retry',
          user: 'retry',
        );
        await open();
        await start('first');
        expect(prefs.location, old);
        expect(prefs.writes, hasLength(1));
        if (reopen) {
          await tester.pumpWidget(const SizedBox.shrink());
          await open();
        } else {
          await cancel();
          // A retry cancelled while still queued must skip the write.
          await start('superseded');
          await cancel();
        }
        await start('retry');
        prefs.writes[0].complete(true);
        await tester.pump();
        expect(prefs.writes, hasLength(2));
        expect(prefs.location, first);
        expect(prefs.restart().location, first);
        await cancel();
        prefs.writes[1].complete(true);
        await tester.pumpAndSettle();
        expect(prefs.location, retry);
        expect(prefs.restart().location, retry);
        expect(
          prefs.stored.values.join(),
          isNot(contains('synthetic-password')),
        );
        expect(prefs.stored.values.join(), isNot(contains(_passphrase)));
        expect(find.text('已取消同步'), findsOneWidget);
      },
    );
  }

  testWidgets(
    'a local edit invalidates confirmation and a localized retry gets a fresh preview',
    (tester) async {
      final calls = <String>[];
      final app = await _open(tester, (call) async {
        if (call.method == 'googleConfigured') return true;
        calls.add(call.method);
        return {'account': 'synthetic'};
      }, english: true);
      await tester.tap(find.text('Preview and upload'));
      await tester.pumpAndSettle();
      expect(find.text('Confirm upload?'), findsOneWidget);
      expect(
        find.text('Replace 0 cloud connections with 0 local connections.'),
        findsOneWidget,
      );
      await app.setSetting('themeMode', 'dark');
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      final error = find.text('Local settings changed. Please preview again');
      expect(error, findsOneWidget);
      expect(calls, ['read']);

      await tester.tap(find.text('iCloud'));
      await tester.pumpAndSettle();
      expect(error, findsOneWidget);
      await tester.tap(find.text('Preview and upload'));
      await tester.pumpAndSettle();
      expect(error, findsNothing);
      expect(find.text('Confirm upload?'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Sync canceled'), findsOneWidget);
      expect(calls, ['read', 'read']);
    },
  );

  testWidgets(
    'only the confirmed revision is written and a stale cancel cannot interrupt saving',
    (tester) async {
      final read = Completer<Object?>();
      final saving = Completer<void>();
      final writes = <MethodCall>[];
      final app = await _open(tester, (call) async {
        if (call.method == 'googleConfigured') return true;
        if (call.method == 'read') return read.future;
        writes.add(call);
        await saving.future;
        return null;
      });
      await tester.tap(find.text('预览并上传'));
      await tester.pump();
      final cancel = _action(tester, '取消').onPressed!;
      read.complete({'account': 'synthetic', 'tag': 'previewed'});
      await tester.pumpAndSettle();
      expect(find.text('将使用本机 0 个连接覆盖云端 0 个连接。'), findsOneWidget);
      expect(find.text('将加密备份代理类型、地址和开关状态。'), findsNothing);
      expect(writes, isEmpty);
      await tester.tap(find.text('确认'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await _waitUntil(tester, () => writes.isNotEmpty);
      final write = writes.single;
      expect(write.method, 'write');
      expect(write.arguments['account'], 'synthetic');
      expect(write.arguments['tag'], 'previewed');
      expect(write.arguments['body'], isNot(contains(_passphrase)));
      expect(find.text('取消'), findsNothing);
      cancel();
      await tester.pump();
      expect(_action(tester, '预览并恢复').onPressed, isNull);
      expect(find.text('正在加密并上传…'), findsOneWidget);
      saving.complete();
      await tester.pumpAndSettle();
      expect(find.text('加密配置已上传'), findsOneWidget);
      expect(app.preferences.getKeys(), {'cloudBackup/provider'});
    },
  );

  testWidgets(
    'declining HTTP after restore preview leaves local servers and settings unchanged',
    (tester) async {
      final app = await _previewRestore(tester, 'http://127.0.0.1:5277');
      await tester.tap(find.text('确认'));
      await tester.pumpAndSettle();
      expect(find.text('继续使用 HTTP'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('已取消同步'), findsOneWidget);
      expect(app.servers, isEmpty);
      expect(app.text('themeMode'), 'system');
      expect(_action(tester, '预览并恢复').focusNode!.hasPrimaryFocus, isTrue);
    },
  );

  testWidgets(
    'restored HTTP remains offline with an approval notice until removed',
    (tester) async {
      final app = await _previewRestore(
        tester,
        'http://offline.example.invalid',
      );
      expect(find.textContaining('HTTP 授权仅保存在本机'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('继续使用 HTTP'), findsNothing);
      expect(app.servers.single.blockedHttp, isTrue);
      expect(app.text('themeMode'), 'dark');
      expect(find.text('服务器连接和设置已恢复'), findsOneWidget);
      expect(
        tester.widget<InlineStatus>(find.byType(InlineStatus)).kind,
        StatusKind.info,
      );
      expect(app.active, isNull);
      expect(find.textContaining('未能验证媒体库'), findsNothing);
      final pending = find.textContaining('HTTP 待确认');
      expect(pending, findsOneWidget);
      expect(find.textContaining('请在服务器列表中选择此连接'), findsOneWidget);
      expect(_action(tester, '预览并恢复').focusNode!.hasPrimaryFocus, isTrue);
      await app.saveServers([]);
      await tester.pumpAndSettle();
      expect(pending, findsNothing);
    },
  );
}
