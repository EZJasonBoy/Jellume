import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/ai_service.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/network_proxy.dart';
import 'package:jellume/core/remote/configuration.dart';
import 'package:jellume/core/remote/preferences.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/sync/cloud_backup.dart';
import 'package:jellume/sync/remote_backup.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';
import 'support/trakt_fixture.dart';

class _DelayedLogin extends AppState {
  _DelayedLogin(super.preferences);
  final response = Completer<Server>();
  late RequestScope request;

  @override
  Future<Server> authenticateServer({
    required String name,
    required String address,
    required String protocol,
    required String username,
    required String password,
    required RequestScope scope,
    Future<bool> Function(String origin)? confirmHttp,
    Server? existing,
    bool registerDevice = false,
  }) {
    request = scope;
    return response.future;
  }
}

class _SelectionFailure implements SharedPreferences {
  _SelectionFailure(this.base);
  final SharedPreferences base;
  void Function()? onSelection;

  @override
  Future<bool> setString(String key, String value) async {
    final ok = await base.setString(key, value);
    if (key == 'activeServer') onSelection?.call();
    return ok;
  }

  @override
  Object? get(String key) => base.get(key);
  @override
  bool containsKey(String key) => base.containsKey(key);
  @override
  Future<void> reload() => base.reload();
  @override
  Future<bool> remove(String key) => base.remove(key);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Versions extends BackupStore {
  _Versions(this.choose);
  final ChooseBackup choose;
  String? selected;
  @override
  Future<String?> read() async {
    selected = await choose([
      (id: 'private-drive-id', created: DateTime.utc(2026, 5, 10)),
      (id: 'older', created: DateTime.utc(2026, 5, 8)),
    ]);
    check();
    return null;
  }

  @override
  Future<void> write(String value) async => fail('Unexpected upload');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const ai = AiService(
    'Translation',
    'https://models.invalid/v1',
    'secret-key',
    'model',
  );
  final other = Server.fromJson({
    ...fixtureServer.toStorageJson(),
    'id': 'second',
    'name': 'Second',
    'userId': 'protected-user-id',
    'deviceId': 'protected-device-id',
    'importedSession': true,
  });
  late AppState app;
  late RemoteConfiguration remote;
  late bool allow;
  late List<String> prompts;

  RemoteConfiguration service(AppState state, {bool appleTv = false}) {
    final config = RemoteConfiguration(
      state,
      appleTv: appleTv,
      device: const {
        'device': 'TV',
        'version': '1.0',
        'build': '1',
        'extra': 'private-device-identity',
      },
      confirm: (message, _) async {
        prompts.add(message);
        return allow;
      },
      cache: (kind) async => {'images': 0, 'translations': 0},
    );
    addTearDown(config.close);
    return config;
  }

  setUp(() async {
    addTearDown(() => AppNetwork.configure(NetworkProxy.off));
    final fixture = TraktFixture()..seed();
    app = await fixture.app(supportsNetworkProxy: true);
    addTearDown(app.dispose);
    prompts = [];
    allow = false;
    remote = service(app);
  });

  Future<Json> read() => remote.handle('read', {});
  Json unchanged(Json state) => {
    'revision': state['revision'],
    'settings': <String, dynamic>{},
    'active': state['active'],
    'servers': [for (final server in objects(state['servers'])) server['ref']],
  };

  test('proxy edits need TV approval and a fresh pairing snapshot', () async {
    final state = await read();
    expect(state['proxy']['enabled'], isFalse);
    final proxy = {
      'type': 'socks5',
      'url': 'socks5://proxy.invalid:7890',
      'enabled': true,
    };
    Future<Json> save(Json next) =>
        remote.handle('save', {...unchanged(state), 'proxy': next});
    for (final url in ['', 'http://example.invalid', 'socks5://a:b@host']) {
      await expectLater(save({...proxy, 'url': url}), throwsFormatException);
    }
    expect(prompts, isEmpty);
    await expectLater(save(proxy), throwsA(isA<Cancelled>()));
    expect(prompts.single, contains('HTTP'));
    expect(app.networkProxy.enabled, isFalse);
    allow = true;
    final updated = await save(proxy);
    expect(updated['proxy'], {...proxy, 'blocked': false});
    expect(app.networkProxy.enabled, isTrue);
    expect(app.networkProxy.type, ProxyType.socks5);
    expect(app.settings, isNot(contains('proxy')));
    await expectLater(save(proxy), throwsFormatException);
    final again = await remote.handle('save', unchanged(updated));
    expect(again['proxy'], updated['proxy']);
    await app.saveNetworkProxy('https://other.invalid', enabled: false);
    await expectLater(
      remote.handle('save', {...unchanged(again), 'proxy': proxy}),
      throwsFormatException,
    );
    expect(app.networkProxy.type, ProxyType.https);
    final reset = await remote.handle('reset', unchanged(await read()));
    expect(reset['proxy'], state['proxy']);
    expect(app.networkProxy.matches(NetworkProxy.off), isTrue);
  });

  test('paired browser cannot approve AI requests on behalf of the TV', () async {
    await AiSettings(app).save([ai]);
    final state = await read();
    for (final action in ['aiModels', 'aiTest']) {
      await expectLater(
        remote.handle(action, {
          'revision': state['revision'],
          'service': objects(state['services']).single,
        }),
        throwsA(isA<Cancelled>()),
      );
    }
    expect(prompts, hasLength(2));
    expect(prompts.first, contains('模型列表'));
    expect(prompts.last, contains('Hello'));
    expect(app.aiConsent, isNull);
  });

  test(
    'snapshot contains only masked service and server projections',
    () async {
      app.servers.add(other);
      app.settings['privateSort'] = 'not-for-browser';
      app.settings['danmakuApiUrl'] =
          'https://example.invalid/?key=not-for-browser';
      await app.preferences.setString(
        'webdav/directory',
        'https://user:not-for-browser@example.invalid',
      );
      await AiSettings(app).save([ai]);
      final first = await read();
      final saved = objects(first['services']).single;
      expect(saved['configured'], isTrue);
      expect(saved.containsKey('key'), isFalse);
      expect(objects(first['servers']).last['imported'], isTrue);
      expect(first['languages'], hasLength(12));
      final json = jsonEncode(first);
      for (final secret in [
        'protected-user-id',
        'protected-device-id',
        'not-for-browser',
        'private-device-identity',
        'secret-key',
        'synthetic',
        'token',
        'userId',
        'deviceId',
        'privateSort',
      ]) {
        expect(json.contains(secret), isFalse, reason: secret);
      }
      final second = await read();
      expect(first['revision'], isNot(second['revision']));
      expect(first['active'], isNot(second['active']));
      await expectLater(
        remote.handle('save', unchanged(first)),
        throwsFormatException,
      );
    },
  );

  for (final apple in [true, false]) {
    test(
      'TV capabilities, validation and unsupported keys (Apple TV $apple)',
      () async {
        final fields = TvPreferences(appleTv: apple, directMediaCodec: true);
        final settings = fields.read(AppState.defaults);
        final described = fields.describe();
        expect(settings, hasLength(apple ? 46 : 51));
        expect(settings[networkSetting], isFalse);
        expect(
          [
            for (final group in described.entries)
              for (final field in objects(group.value))
                if (field['key'] == networkSetting) (group.key, field['title']),
          ],
          [('网络设置', 'HTTP 连接提醒')],
        );
        expect(settings[customUserAgentSetting], isEmpty);
        expect(
          fields.apply(AppState.defaults, {
            customUserAgentSetting: ' MyTV/1.2 ',
          })[customUserAgentSetting],
          'MyTV/1.2',
        );
        expect(settings.containsKey('showScreenshotButton'), !apple);
        expect(settings.containsKey('preferDirectMediaCodec'), !apple);
        expect(settings.containsKey(tvForwardCacheSetting), apple);
        expect(settings.containsKey(forwardCacheSetting), !apple);
        expect(settings.containsKey('tvSkia'), !apple);
        expect(fields.apply(AppState.defaults, settings), AppState.defaults);
        expect(
          fields.apply(AppState.defaults, {
            'danmakuOffset': -600,
            'danmakuFontSize': 48,
            'danmakuApiUrl': 'https://example.invalid/api/v2',
            networkSetting: true,
            'accentColor': accentPresets.last,
            'showSkipButtons': true,
          })['showSkipButtons'],
          isTrue,
        );
        for (final edit in <Json>[
          {'forwardSeconds': 121},
          {'rewindSeconds': 4},
          {'danmakuOpacity': double.nan},
          {'showSkipButtons': 1},
          {customUserAgentSetting: true},
          {customUserAgentSetting: 'bad\r\nX-Test: value'},
          {customUserAgentSetting: '中文'},
          {customClientSetting: 'client\r\nInjected: 1'},
          {customDeviceSetting: 'bad\u2028name'},
          {customVersionSetting: 'a' * 129},
          {'deviceId': 'other-device'},
          {'danmakuApiUrl': 'https://user:pw@host/'},
          {networkSetting: 'yes'},
          {'danmakuArea': .2},
          {'preferredSubtitleLanguage': 'custom'},
          {'defaultModule': -1},
          {'sort': {}},
          {defaultWifiBitrateSetting: 1024},
          {'accentColor': 0x12345678},
          {apple ? forwardCacheSetting : tvForwardCacheSetting: 20},
          {apple ? tvBackCacheSetting : backCacheSetting: 8193},
          {'preferHwDecode': false, 'preferDirectMediaCodec': true},
        ]) {
          expect(
            () => fields.apply(AppState.defaults, edit),
            throwsFormatException,
            reason: edit.keys.first,
          );
        }
        final snapshot = await service(app, appleTv: apple).handle('read', {});
        expect(snapshot['backup']['providers'], [
          apple ? 'iCloud' : 'googleDrive',
          'webDav',
        ]);
        expect(
          snapshot['settings'].containsKey('preferDirectMediaCodec'),
          isFalse,
        );
      },
    );
  }

  test('renaming and selecting imported servers preserves secure session, order and unrelated settings', () async {
    app.servers.add(other);
    app.settings['notEditable'] = 'retained';
    final state = await read();
    final edited = await remote.handle('prepare', {
      ...objects(state['servers']).last,
      'revision': state['revision'],
      'name': 'New name',
      'token': 'not-accepted',
      'deviceId': 'not-accepted',
    });
    expect(app.servers.last.name, 'Second');
    final result = await remote.handle('save', {
      ...unchanged(state),
      'active': edited['ref'],
      'servers': [edited['ref'], state['active']],
      'settings': {'themeMode': 'light', 'showSkipButtons': true},
    });
    expect(result['active'], objects(result['servers']).first['ref']);
    expect(prompts, isEmpty);
    final restored = AppState(app.preferences);
    addTearDown(restored.dispose);
    await restored.load();
    expect(restored.servers.map((s) => s.name), ['New name', 'Fixture']);
    expect(restored.active?.toStorageJson(), {
      ...other.toStorageJson(),
      'name': 'New name',
    });
    expect(restored.flag('showSkipButtons'), isTrue);
    expect(restored.text('notEditable'), 'retained');
    expect(restored.text('themeMode'), 'light');
    expect(restored.preferences.get('settings'), isNot(contains(other.token)));
  });

  test('reordering keeps an implicit selection and settings-only edits do not reload servers', () async {
    app.servers.add(other);
    app.activeId = null;
    final original = await read();
    final order = objects(original['servers']).reversed
        .map((s) => s['ref'])
        .toList();
    final sorted = await remote.handle('save', {
      ...unchanged(original),
      'servers': order,
    });
    expect(app.servers.first, other);
    expect(app.active, fixtureServer);
    expect(app.preferences.get('activeServer'), fixtureServer.id);
    final revision = app.revision;
    await remote.handle('save', {
      ...unchanged(sorted),
      'settings': {'forwardSeconds': 31},
    });
    expect(app.revision, revision);
    expect(app.value('forwardSeconds'), 31);
  });

  test('only TV confirmation can approve public HTTP for media', () async {
    final state = await read();
    final server = objects(state['servers']).first;
    await expectLater(
      remote.handle('prepare', {
        ...server,
        'address': 'http://localhost',
        'revision': state['revision'],
        'password': 'synthetic',
        'httpApproved': true,
        'httpStatus': 'plain',
      }),
      throwsA(isA<Cancelled>()),
    );
    expect(prompts, [httpWarning]);
    prompts.clear();
    await expectLater(
      remote.handle('prepare', {
        ...server,
        'address': 'http://%31%32%37.0.0.1',
        'revision': state['revision'],
        'password': 'synthetic',
      }),
      throwsFormatException,
    );
    await expectLater(
      remote.handle('save', {
        ...unchanged(state),
        'settings': {'danmakuApiUrl': 'http://public.invalid'},
      }),
      throwsFormatException,
    );
    expect(prompts, isEmpty);
  });

  test('the paired browser cannot authorize a restored server or reuse its approval', () async {
    final other = Server.fromStorage({
      ...fixtureServer.toJson(),
      'id': 'imported',
      'address': 'http://media.invalid:8096/proxy',
    });
    app.servers.add(other);
    final state = await read();
    final last = objects(state['servers']).last;
    expect(last['httpStatus'], 'pending');
    final data = {...unchanged(state), 'active': last['ref']};
    await expectLater(
      remote.handle('prepare', {
        ...last,
        'revision': state['revision'],
        'test': true,
        'httpApproved': true,
      }),
      throwsA(isA<Cancelled>()),
    );
    await expectLater(remote.handle('save', data), throwsA(isA<Cancelled>()));
    expect(app.active, fixtureServer);
    expect(prompts, [httpWarning, httpWarning]);
    allow = true;
    final saved = await remote.handle('save', data);
    expect(app.active?.hasHttpException, isTrue);
    expect(objects(saved['servers']).last['httpStatus'], 'plain');
    expect(jsonEncode(saved), isNot(contains('httpApprovedFor')));
    allow = false;
    final edited = await remote.handle('prepare', {
      ...objects(saved['servers']).last,
      'revision': saved['revision'],
      'name': 'Renamed',
    });
    expect(edited['httpStatus'], 'plain');
    await expectLater(
      remote.handle('prepare', {
        ...edited,
        'revision': saved['revision'],
        'address': 'http://media.invalid:8097/proxy',
        'password': 'synthetic',
      }),
      throwsA(isA<Cancelled>()),
    );
    expect(app.active?.address, other.address);
    final previous = app.active!;
    final grant = previous.httpApproval!;
    await remote.handle('save', {
      ...unchanged(saved),
      'active': edited['ref'],
      'servers': [
        for (final item in objects(saved['servers']))
          item['ref'] == saved['active'] ? edited['ref'] : item['ref'],
      ],
    });
    expect(app.active?.name, 'Renamed');
    expect(previous.sameLogin(app.active), isTrue);
    expect(grant.allows(Uri.parse(other.address)), isTrue);
    await app.saveServers([fixtureServer, app.active!.revokeHttp()]);
    expect(grant.active, isFalse);
    expect(previous.sameLogin(app.servers.last.approveHttp()), isFalse);
  });

  test('failed selection rolls back the local HTTP grant', () async {
    final prefs = _SelectionFailure(app.preferences);
    final state = AppState(prefs, supportsNetworkProxy: true);
    addTearDown(state.dispose);
    final restored = Server.fromStorage({
      ...fixtureServer.toJson(),
      'id': 'restored',
      'address': 'http://media.invalid:8096/proxy',
    });
    await state.saveServers([fixtureServer, restored]);
    await state.select(fixtureServer);
    final config = service(state);
    final snapshot = await config.handle('read', {});
    allow = true;
    prefs.onSelection = () {
      prefs.onSelection = null;
      throw Exception('selection failed');
    };
    await expectLater(
      config.handle('save', {
        ...unchanged(snapshot),
        'active': objects(snapshot['servers']).last['ref'],
      }),
      throwsA(isA<PersistenceError>()),
    );
    expect(prompts, [httpWarning]);
    final restarted = AppState(prefs.base, supportsNetworkProxy: true);
    addTearDown(restarted.dispose);
    await restarted.load();
    for (final check in [state, restarted]) {
      expect(check.active?.id, fixtureServer.id);
      expect(check.servers.last.needsHttpConsent, isTrue);
    }
    expect(await state.secure.read(key: 'backupRollback'), isNull);
  });

  test('HTTP sign-in and saved token probes respect the network warning setting', () async {
    Server makeLegacy() => Server.fromStorage({
      ...fixtureServer.toJson(),
      'address': 'http://127.0.0.1:8096/proxy',
    });

    // Default off: approving a valid private HTTP server needs no HTTP warning prompt.
    app.servers = [makeLegacy()];
    expect(app.active, isNull);
    final initialState = await read();
    await remote.handle('save', unchanged(initialState));
    expect(prompts, isEmpty);
    expect(app.active?.address, 'http://127.0.0.1:8096/proxy');
    expect(
      Server.fromStorage(app.active!.toStorageJson()).needsHttpConsent,
      isFalse,
    );

    // Enabled: HTTP sign-in, token probe, and legacy activation require TV approval.
    await app.setSetting(networkSetting, true);
    final legacy = makeLegacy();
    app.servers = [legacy];
    expect(app.active, isNull);
    final state = await read();
    for (final operation in [
      {'password': 'synthetic'},
      {'test': true},
    ]) {
      await expectLater(
        remote.handle('prepare', {
          ...objects(state['servers']).single,
          'revision': state['revision'],
          ...operation,
        }),
        throwsA(isA<Cancelled>()),
      );
    }
    expect(prompts, [httpWarning, httpWarning]);
    await expectLater(
      remote.handle('save', unchanged(state)),
      throwsA(isA<Cancelled>()),
    );
    expect(app.active, isNull);
    allow = true;
    await remote.handle('save', unchanged(state));
    expect(app.active?.address, legacy.address);
    expect(app.active!.toJson(), isNot(contains('httpApproved')));
    expect(
      Server.fromStorage(app.active!.toStorageJson()).needsHttpConsent,
      isFalse,
    );
  });

  test('remote HTTP WebDAV warning blocks preview before reading when enabled', () async {
    await app.setSetting(networkSetting, true);
    final state = await read();
    await expectLater(
      remote.handle('backupPreview', {
        'revision': state['revision'],
        'provider': 'webDav',
        'directory': 'http://127.0.0.1:8080/dav',
        'user': 'fixture',
        'password': 'synthetic',
        'secret': 'synthetic backup',
        'upload': false,
      }),
      throwsA(isA<Cancelled>()),
    );
    expect(prompts, [davHttpWarning]);
    expect(
      app.preferences.getKeys().where(
        (key) => key.startsWith('webdav/') || key.startsWith('cloudBackup/'),
      ),
      isEmpty,
    );
  });

  test('a changed endpoint or account cannot replay a TV login', () async {
    final state = await read();
    for (final params in <Json>[
      {'address': 'https://elsewhere.invalid/'},
      {'username': 'other'},
      {'register': true},
      {'protocol': 'emby'},
      {'ref': 'made-up'},
    ]) {
      await expectLater(
        remote.handle('prepare', {
          ...objects(state['servers']).first,
          'revision': state['revision'],
          ...params,
        }),
        throwsFormatException,
      );
    }
    await expectLater(
      remote.handle('save', {
        ...unchanged(state),
        'servers': [state['active'], state['active']],
      }),
      throwsFormatException,
    );
    expect(prompts, isEmpty);
  });

  test('saved keys are retained only for the exact service URL', () async {
    await AiSettings(app).save([ai]);
    final state = await read();
    final first = objects(state['services']).first;
    await expectLater(
      remote.handle('save', {
        ...unchanged(state),
        'services': [first, first],
        'target': 'English',
      }),
      throwsFormatException,
    );
    final kept = await remote.handle('save', {
      ...unchanged(state),
      'services': [
        {...first, 'name': 'Renamed'},
      ],
      'target': 'English',
    });
    expect((await AiSettings(app).load()).single.key, ai.key);
    expect(kept['target'], 'English');
    final cleared = await remote.handle('save', {
      ...unchanged(kept),
      'services': [
        {...first, 'url': 'https://models.invalid/different'},
      ],
      'target': '日本語',
    });
    expect(objects(cleared['services']).first['configured'], isFalse);
    expect((await AiSettings(app).load()).single.key, isEmpty);
    expect(AiSettings(app).target, '日本語');
  });

  test('rejected delete and reset, stale settings and account switches never overwrite edits', () async {
    app.servers.add(other);
    final state = await read();
    final removed = {...unchanged(state), 'servers': [], 'active': null};
    await expectLater(
      remote.handle('save', removed),
      throwsA(isA<Cancelled>()),
    );
    await expectLater(
      remote.handle('reset', unchanged(state)),
      throwsA(isA<Cancelled>()),
    );
    expect(prompts, hasLength(2));
    expect(app.servers, hasLength(2));
    allow = true;
    await app.select(other);
    await expectLater(remote.handle('save', removed), throwsFormatException);
    expect(prompts, hasLength(2));
    final newer = await read();
    await app.setSetting('themeMode', 'light');
    await expectLater(
      remote.handle('save', unchanged(newer)),
      throwsFormatException,
    );
    expect(app.text('themeMode'), 'light');
    final now = await read();
    final reset = await remote.handle('reset', unchanged(now));
    expect(reset['settings']['themeMode'], 'system');
    await remote.handle('save', {
      ...unchanged(reset),
      'servers': [],
      'active': null,
    });
    expect(app.servers, isEmpty);
    expect(app.preferences.get('activeServer'), isNull);
  });

  for (final exit in [true, false]) {
    test(
      'late login after ${exit ? "leaving TV page" : "phone cancellation"} is discarded',
      () async {
        final slow = _DelayedLogin(app.preferences);
        addTearDown(slow.dispose);
        final config = service(slow);
        final state = await config.handle('read', {});
        final login = config.handle('prepare', {
          'revision': state['revision'],
          'name': 'Slow',
          'address': 'https://fixture.invalid/',
          'protocol': 'emby',
          'username': 'demo',
          'password': 'transient',
        });
        await expectLater(config.handle('read', {}), throwsFormatException);
        if (exit) {
          config.close();
        } else {
          await config.handle('cancel', {});
        }
        expect(slow.request.cancelled, isTrue);
        slow.response.complete(fixtureServer);
        await expectLater(login, throwsA(isA<Cancelled>()));
        if (exit) {
          await expectLater(
            config.handle('read', {}),
            throwsA(isA<Cancelled>()),
          );
        } else {
          expect((await config.handle('read', {}))['servers'], isEmpty);
        }
        expect(slow.servers, isEmpty);
        expect(await slow.secure.read(key: 'servers'), isNull);
      },
    );
  }

  for (final exit in [true, false]) {
    test(
      'server, AI, proxy, settings and selection roll back together (cancel=$exit)',
      () async {
        final prefs = _SelectionFailure(app.preferences);
        final state = AppState(prefs, supportsNetworkProxy: true);
        addTearDown(state.dispose);
        await state.saveServers([fixtureServer, other]);
        await state.select(fixtureServer);
        await AiSettings(state).save([ai]);
        await state.setSetting('themeMode', 'light');
        await state.saveNetworkProxy('https://before.invalid', enabled: true);
        allow = true;
        final config = service(state);
        final snapshot = await config.handle('read', {});
        final last = objects(snapshot['servers']).last['ref'];
        prefs.onSelection = () {
          prefs.onSelection = null;
          if (exit) {
            config.close();
          } else {
            throw Exception('sensitive platform message');
          }
        };
        await expectLater(
          config.handle('save', {
            ...unchanged(snapshot),
            'active': last,
            'servers': [last, snapshot['active']],
            'settings': {'themeMode': 'dark'},
            'proxy': NetworkProxy.off.toJson(),
            'target': 'English',
            'services': [],
          }),
          throwsA(exit ? isA<Cancelled>() : isA<PersistenceError>()),
        );
        final restarted = AppState(prefs.base, supportsNetworkProxy: true);
        addTearDown(restarted.dispose);
        await restarted.load();
        for (final check in [state, restarted]) {
          expect(check.servers.first.id, fixtureServer.id);
          expect(check.activeId, fixtureServer.id);
          expect(check.text('themeMode'), 'light');
          expect(check.networkProxy.url, 'https://before.invalid');
          expect(check.networkProxy.enabled, isTrue);
          expect((await AiSettings(check).load()).single.key, ai.key);
          expect(AiSettings(check).target, translationLanguages.first);
        }
        expect(await state.secure.read(key: 'backupRollback'), isNull);
      },
    );
  }

  test('Drive preview exposes dates, accepts only offered indexes and releases pending choices', () async {
    late _Versions store;
    final backup = RemoteBackup(
      app,
      (_, _) async => false,
      appleTv: false,
      openStore: (provider, choose) => store = _Versions(choose!),
    );
    addTearDown(backup.cancel);
    final data = {
      'provider': 'googleDrive',
      'upload': false,
      'secret': 'one-use-only',
    };
    final choices = await backup.start(data);
    expect(choices['versions'], hasLength(2));
    expect(jsonEncode(choices), isNot(contains('private-drive-id')));
    await expectLater(
      backup.chooseVersion({'index': 2}),
      throwsA(isA<Cancelled>()),
    );
    await expectLater(
      backup.chooseVersion({'index': 1}),
      throwsFormatException,
    );
    expect(store.selected, 'older');
    expect(store.closed, isTrue);
    await backup.start(data);
    backup.cancel();
    expect(store.closed, isTrue);
    await expectLater(backup.apply(), throwsA(isA<Cancelled>()));
    expect(
      app.preferences.getKeys().map(app.preferences.get).join(),
      isNot(contains('one-use-only')),
    );
  });

  test('transport errors return only known safe messages', () {
    for (final error in [
      StateError('secret-key'),
      const FormatException('secret-key'),
      PersistenceError('secret-key'),
      Exception('secret-key'),
    ]) {
      expect(remoteError(error), isNot(contains('secret-key')));
    }
  });
}
