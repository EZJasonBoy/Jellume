import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/ai_service.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/network_proxy.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/main.dart';
import 'package:jellume/sync/backup_coordinator.dart';
import 'package:jellume/sync/cloud_backup.dart';
import 'package:jellume/sync/remote_backup.dart';
import 'package:jellume/sync/server_sync.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

class _Preferences implements SharedPreferences {
  _Preferences(this.base);
  final SharedPreferences base;
  Future<bool> Function(String)? write;

  @override
  Future<bool> setString(String key, String value) =>
      key == 'settings' && write != null
      ? write!(value)
      : base.setString(key, value);

  @override
  Future<bool> remove(String key) => base.remove(key);

  @override
  Object? get(String key) => base.get(key);

  @override
  Future<void> reload() => base.reload();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _UnavailableStorage implements FlutterSecureStorage {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw Exception(fixtureServer.token);
}

class _Store extends BackupStore {
  _Store(this.body);
  String? body;
  @override
  Future<String?> read() async => body;
  @override
  Future<void> write(String encrypted) async {
    body = encrypted;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Preferences prefs;
  AppState create({bool television = false}) {
    final app = AppState(prefs, supportsNetworkProxy: television);
    addTearDown(app.dispose);
    return app;
  }

  setUp(() async {
    addTearDown(() => AppNetwork.configure(NetworkProxy.off));
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    prefs = _Preferences(await SharedPreferences.getInstance());
  });

  test(
    'unreadable recovery state blocks writes without exposing storage errors',
    () async {
      final app = AppState(prefs, secure: _UnavailableStorage());
      addTearDown(app.dispose);
      await app.load();
      expect(app.settingsWriteError, isA<PersistenceError>());
      expect(
        app.settingsWriteError.toString(),
        isNot(contains(fixtureServer.token)),
      );
      await expectLater(app.setSetting('language', 'en'), throwsStateError);
      expect(prefs.get('settings'), isNull);
    },
  );

  test(
    'matching by identity uses only the remaining unclaimed local sessions',
    () {
      Server alias(String id) =>
          Server.fromJson({...fixtureServer.toJson(), 'id': id});
      final local = [fixtureServer, alias('second')];
      final ambiguous = planImport(local, [alias('third')]);
      expect(ambiguous.added, 1);
      expect(ambiguous.retained, 2);
      final matched = planImport(local, [fixtureServer, alias('third')]);
      expect(matched.updated, 2);
      expect(matched.servers.last.id, 'second');
    },
  );

  for (final reset in [false, true]) {
    test(
      'edits queued during restore use the committed settings (reset=$reset)',
      () async {
        final app = create();
        final started = Completer<void>();
        final release = Completer<void>();
        prefs.write = (value) async {
          started.complete();
          await release.future;
          return prefs.base.setString('settings', value);
        };
        final restore = app.restoreBackup(
          [fixtureServer],
          nextSettings: {'language': 'en', 'themeMode': 'dark'},
        );
        await started.future;
        final edit = reset
            ? app.resetSettings()
            : app.setSetting('themeMode', 'system');
        final last = app.setSetting('rewindSeconds', 18);
        prefs.write = null;
        release.complete();
        await Future.wait([restore, edit, last]);
        expect(app.text('themeMode'), 'system');
        expect(
          app.text('language'),
          reset ? defaultAppSettings['language'] : 'en',
        );
        expect(app.value('rewindSeconds'), 18);
        final restarted = create();
        await restarted.load();
        expect(restarted.settings, app.settings);
        expect(restarted.servers.single.id, fixtureServer.id);
      },
    );
  }

  test(
    'rollback retry uses the old pair across repeated startup failure',
    () async {
      final app = create(television: true);
      await app.saveServers([fixtureServer]);
      await app.saveNetworkProxy('https://old.invalid', enabled: true);
      await app.setSetting('themeMode', 'light');
      var attempts = 0;
      prefs.write = (value) async {
        if (++attempts == 1) await prefs.base.setString('settings', value);
        throw Exception(fixtureServer.token);
      };
      await expectLater(
        app.restoreBackup(
          [],
          nextSettings: {'themeMode': 'dark'},
          nextProxy: NetworkProxy.off,
        ),
        throwsA(
          isA<PersistenceError>().having(
            (e) => e.message,
            'message',
            contains('回滚'),
          ),
        ),
      );
      expect(
        app.settingsWriteError.toString(),
        isNot(contains(fixtureServer.token)),
      );
      expect(prefs.get('settings'), isNot(contains(fixtureServer.token)));
      final blocked = create(television: true);
      await blocked.load();
      expect(blocked.text('themeMode'), 'light');
      expect(blocked.networkProxy.matches(app.networkProxy), isTrue);
      expect(blocked.servers.single.id, fixtureServer.id);
      expect(blocked.settingsWriteError, isNotNull);
      await expectLater(blocked.saveServers([]), throwsStateError);
      prefs.write = null;
      final recovered = create(television: true);
      await recovered.load();
      expect(recovered.settingsWriteError, isNull);
      expect(recovered.text('themeMode'), 'light');
      expect(recovered.networkProxy.enabled, isTrue);
      expect(recovered.networkProxy.url, 'https://old.invalid');
      expect(jsonDecode(prefs.get('settings') as String)['themeMode'], 'light');
      expect(await recovered.secure.read(key: 'backupRollback'), isNull);
    },
  );

  testWidgets('failed settings writes are visible and later edits still work', (
    tester,
  ) async {
    final app = create();
    await app.setSetting('language', 'zh-Hans');
    await tester.pumpWidget(JellumeApp(app: app));
    await tester.pumpAndSettle();
    prefs.write = (_) async => false;
    final revision = app.settingsRevision;
    await expectLater(app.setSetting('themeMode', 'dark'), throwsStateError);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('设置保存失败'), findsOneWidget);
    expect(app.settingsRevision, revision);
    expect(app.text('themeMode'), 'system');
    prefs.write = (_) async => throw Exception(fixtureServer.token);
    await expectLater(app.resetSettings(), throwsStateError);
    prefs.write = null;
    await app.setSetting('rewindSeconds', 13);
    expect(app.settingsWriteError, isNull);
    expect(app.text('language'), 'zh-Hans');
    expect(app.text('themeMode'), 'system');
    expect(app.value('rewindSeconds'), 13);
    await tester.pumpAndSettle();
  });

  test(
    'upload skips conflicting restore identities and checks stale previews',
    () async {
      const secret = 'test-only-passphrase';
      final app = create();
      await app.saveServers([fixtureServer]);
      final alias = Server.fromJson({...fixtureServer.toJson(), 'id': 'alias'});
      final remote = [alias, fixtureServer];
      expect(() => planImport(app.servers, remote), throwsFormatException);
      final store = _Store(await encryptSnapshot(remote, secret));
      final coordinator = BackupCoordinator(app, store);
      final preview = await coordinator.preview(true, secret) as UploadPreview;
      expect(preview.remoteCount, 2);
      expect(preview.servers.single.id, fixtureServer.id);
      await app.setSetting('language', 'en');
      await expectLater(
        coordinator.upload(preview, secret, () => fail('stale')),
        throwsFormatException,
      );
      store.close();
      await expectLater(
        coordinator.preview(false, secret),
        throwsA(isA<Cancelled>()),
      );
    },
  );

  const key = 'synthetic-ai-secret';
  const service = AiService('Example', 'https://example.test/v1', key, 'model');
  const secret = 'synthetic-passphrase';

  test('the TV and native page share only the WebDAV location and account', () async {
    final app = create(television: true);
    final backup = RemoteBackup(
      app,
      (_, _) async => true,
      appleTv: true,
      openStore: (_, _) => _Store(null),
    );
    addTearDown(backup.cancel);
    await prefs.saveBackupLocation(provider: BackupProvider.googleDrive);
    expect(backup.options['provider'], 'iCloud');
    await backup.start({
      'provider': 'webDav',
      'upload': true,
      'directory': ' https://dav.invalid/test ',
      'user': 'fixture',
      'password': 'synthetic-password',
      'secret': secret,
    });
    final saved = prefs.backupLocation(BackupProvider.values);
    expect(saved.provider, BackupProvider.webDav);
    expect(saved.directory, 'https://dav.invalid/test');
    expect(saved.user, 'fixture');
    expect(backup.options['directory'], saved.directory);
    expect(backup.options['user'], saved.user);
    expect(jsonDecode(prefs.base.getString('cloudBackup/location')!), {
      'provider': 'webDav',
      'directory': 'https://dav.invalid/test',
      'user': 'fixture',
    });
    final serialized = prefs.base.getKeys().map(prefs.base.get).join();
    expect(serialized, isNot(contains('synthetic-password')));
    expect(serialized, isNot(contains(secret)));
  });

  test(
    'remote restore needs separate TV approval before enabling a proxy',
    () async {
      final app = create(television: true);
      const secret = 'temporary passphrase';
      final proxy = NetworkProxy.tryParse(
        'https://proxy.invalid:8443',
        enabled: true,
      )!;
      final encrypted = await encryptSnapshot([], secret, proxy: proxy);
      var approveProxy = false;
      final prompts = <String>[];
      final backup = RemoteBackup(
        app,
        (_, arguments) async {
          final destination = arguments.single as String;
          prompts.add(destination);
          return destination == 'iCloud' || approveProxy;
        },
        appleTv: true,
        openStore: (_, _) => _Store(encrypted),
      );
      addTearDown(backup.cancel);
      const data = {'provider': 'iCloud', 'upload': false, 'secret': secret};
      final preview = await backup.start(data);
      expect(preview['proxyEnabled'], isTrue);
      expect(jsonEncode(preview), isNot(contains('proxy.invalid')));
      await expectLater(backup.apply(), throwsA(isA<Cancelled>()));
      expect(prompts, ['iCloud', proxy.url]);
      expect(app.networkProxy.matches(NetworkProxy.off), isTrue);
      expect(await app.secure.read(key: 'network.proxy.v1'), isNull);

      approveProxy = true;
      await backup.start(data);
      expect(await backup.apply(), {'failed': 0});
      expect(app.networkProxy.matches(proxy), isTrue);
    },
  );

  test(
    'phones skip TV proxy settings but preserve them in a shared backup',
    () async {
      final phone = create();
      final proxy = NetworkProxy.tryParse(
        'http://proxy.invalid:7890',
        enabled: true,
      )!;
      final store = _Store(null);
      final first = BackupCoordinator(phone, store);
      expect((await first.preview(true, secret)).proxy, isNull);
      store.body = await encryptSnapshot(
        [],
        secret,
        proxy: proxy,
        settings: {'language': 'en'},
      );
      final restore = BackupCoordinator(phone, store);
      final preview = await restore.preview(false, secret) as RestorePreview;
      expect(preview.proxy, isNull);
      await restore.restore(preview, RequestScope(), () {});
      expect(phone.text('language'), 'en');
      expect(phone.networkProxy.matches(NetworkProxy.off), isTrue);
      expect(await phone.secure.read(key: 'network.proxy.v1'), isNull);
      final update = BackupCoordinator(phone, store);
      final upload = await update.preview(true, secret) as UploadPreview;
      await update.upload(upload, secret, () {});
      final saved = await decryptSnapshot(store.body!, secret);
      expect(saved.proxy!.matches(proxy), isTrue);
      expect(phone.networkProxy.enabled, isFalse);
    },
  );

  test(
    'a damaged proxy record cannot silently replace a cloud backup',
    () async {
      final app = create(television: true);
      await app.secure.write(key: 'network.proxy.v1', value: '{');
      await app.load();
      final store = _Store('previous');
      await expectLater(
        BackupCoordinator(app, store).preview(true, secret),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            '无法读取代理设置，请重新保存',
          ),
        ),
      );
      expect(store.body, 'previous');
    },
  );

  test(
    'proxy is encrypted, previewed, revision checked and restored on restart',
    () async {
      final app = create(television: true);
      const url = 'socks5://proxy.invalid:7890';
      await app.saveNetworkProxy(url, enabled: true);
      final store = _Store(null);
      final upload = BackupCoordinator(app, store);
      final outgoing = await upload.preview(true, secret) as UploadPreview;
      expect(outgoing.proxy!.url, url);
      expect(jsonEncode(outgoing.settings), isNot(contains('proxy.invalid')));
      await upload.upload(outgoing, secret, () {});
      expect(store.body, isNot(contains('proxy.invalid')));
      await app.saveNetworkProxy('', enabled: false);
      final stale = BackupCoordinator(app, store);
      final old = await stale.preview(false, secret) as RestorePreview;
      expect(old.proxy?.url, url);
      expect(app.networkProxy.enabled, isFalse);
      await app.saveNetworkProxy('https://other.invalid', enabled: false);
      await expectLater(
        stale.restore(old, RequestScope(), () => fail('stale')),
        throwsFormatException,
      );
      final restore = BackupCoordinator(app, store);
      final incoming = await restore.preview(false, secret) as RestorePreview;
      await restore.restore(incoming, RequestScope(), () {
        expect(app.networkProxy.enabled, isFalse);
      });
      expect(app.networkProxy.matches(outgoing.proxy!), isTrue);
      expect(prefs.get('settings'), isNot(contains('proxy.invalid')));
      final restarted = create(television: true);
      await restarted.load();
      expect(restarted.networkProxy.matches(outgoing.proxy!), isTrue);
    },
  );

  test('AI backup preserves order, credentials and target, rejecting stale restores', () async {
    final app = create();
    final ai = AiSettings(app);
    await ai.save([
      service,
      const AiService('Local', 'http://localhost/v1', '', 'local'),
    ]);
    await ai.setTarget('English');
    final store = _Store(null);
    final upload = BackupCoordinator(app, store);
    final outgoing = await upload.preview(true, secret) as UploadPreview;
    await upload.upload(outgoing, secret, () {});
    expect(store.body, isNot(contains(key)));
    await ai.save([]);
    await ai.setTarget('日本語');
    final stale = BackupCoordinator(app, store);
    final old = await stale.preview(false, secret) as RestorePreview;
    await ai.setTarget('Deutsch');
    await expectLater(
      stale.restore(old, RequestScope(), () => fail('stale')),
      throwsFormatException,
    );
    final restore = BackupCoordinator(app, store);
    final incoming = await restore.preview(false, secret) as RestorePreview;
    await restore.restore(incoming, RequestScope(), () {});
    final result = await ai.load();
    expect(result.map((v) => v.name), ['Example', 'Local']);
    expect(result.first.key, key);
    expect(result.first.url, service.url);
    expect(result.first.model, service.model);
    expect(ai.target, 'English');
    expect(prefs.get('settings'), isNot(contains(key)));
  });

  test('old backups retain AI and proxy settings', () async {
    final app = create(television: true);
    await app.saveNetworkProxy('https://proxy.invalid', enabled: true);
    final ai = AiSettings(app);
    await ai.save([service]);
    await ai.setTarget('English');
    final restore = BackupCoordinator(
      app,
      _Store(await encryptSnapshot([], secret, settings: {})),
    );
    final preview = await restore.preview(false, secret) as RestorePreview;
    expect(preview.ai, isNull);
    expect(preview.proxy, isNull);
    await restore.restore(preview, RequestScope(), () {});
    expect(app.networkProxy.url, 'https://proxy.invalid');
    expect(app.networkProxy.enabled, isTrue);
    expect((await ai.load()).single.key, key);
    expect(ai.target, 'English');
  });

  test(
    'failed restore rolls AI and proxy settings back with the other writes',
    () async {
      final app = create(television: true);
      await app.saveNetworkProxy('https://before.invalid', enabled: true);
      final ai = AiSettings(app);
      await ai.save([service]);
      prefs.write = (_) async {
        prefs.write = null;
        return false;
      };
      await expectLater(
        app.restoreBackup(
          [fixtureServer],
          nextSettings: {},
          nextAi: (services: '[]', target: 'English'),
          nextProxy: NetworkProxy.off,
        ),
        throwsStateError,
      );
      expect((await ai.load()).single.key, key);
      expect(app.aiTarget, isNull);
      final restarted = create(television: true);
      await restarted.load();
      for (final state in [app, restarted]) {
        expect(state.networkProxy.url, 'https://before.invalid');
        expect(state.networkProxy.enabled, isTrue);
      }
      expect(app.servers, isEmpty);
    },
  );

  test('invalid AI backups reject unsafe endpoints and unknown languages', () {
    expect(
      () => AiBackup.fromJson({
        'services': [
          {...service.toJson(), 'url': 'http://example.test'},
        ],
        'target': 'English',
      }),
      throwsFormatException,
    );
    expect(
      () => AiBackup.fromJson({'services': [], 'target': 'unknown'}),
      throwsFormatException,
    );
  });
}
