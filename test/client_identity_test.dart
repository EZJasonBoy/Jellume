import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/client_identity.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/sync/server_sync.dart';

typedef WireCall = ({
  String method,
  String path,
  Map<String, String> headers,
  Json body,
});

void checkIdentity(
  WireCall call,
  String protocol,
  String deviceId, {
  bool authenticated = true,
  bool authorizationOnly = false,
  String userAgent = ClientIdentity.defaultUserAgent,
  String client = 'Jellume',
  String device = 'Jellume',
  String version = ClientIdentity.buildVersion,
}) {
  final auth =
      'MediaBrowser ${authenticated ? 'UserId="fixture-user", ' : ''}'
      'Client="${Uri.encodeComponent(client)}", Device="${Uri.encodeComponent(device)}", '
      'DeviceId="$deviceId", Version="${Uri.encodeComponent(version)}"'
      '${authenticated ? ', Token="fixture-token"' : ''}';
  expect(
    call.headers['authorization'],
    protocol == 'jellyfin' || authorizationOnly ? auth : isNull,
  );
  expect(
    call.headers['x-emby-authorization'],
    authorizationOnly ? isNull : auth,
  );
  expect(
    call.headers['x-emby-token'],
    authenticated && !authorizationOnly ? 'fixture-token' : isNull,
  );
  expect(call.headers['user-agent'], userAgent);
  expect(call.headers['accept'], '*/*');
  expect(call.headers['content-type'], 'application/json');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // These contract tests use a real loopback HTTP server, not widget HTTP stubs.
  HttpOverrides.global = null;
  late HttpServer fixture;
  late AppState app;
  late String origin;
  late List<WireCall> calls;
  late Object authResult;
  late int loginStatus, publicStatus;
  late bool redirectLogin;
  String? failureText;
  Completer<void>? publicEntered, publicRelease;
  const password = 'fixture password "中文"';

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'settings': jsonEncode({
        'deviceName': 'Legacy phone',
        'deviceNames': {'jellyfin': 'Custom Jellyfin', 'emby': 'Custom Emby'},
      }),
    });
    FlutterSecureStorage.setMockInitialValues({});
    app = AppState(await SharedPreferences.getInstance());
    await app.load();
    calls = [];
    authResult = {
      'User': {'Id': 'fixture-user', 'Name': 'tester'},
      'AccessToken': 'fixture-token',
      'ServerId': 'fixture-server',
    };
    loginStatus = publicStatus = 200;
    redirectLogin = false;
    failureText = null;
    publicEntered = publicRelease = null;
    fixture = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    origin = 'http://127.0.0.1:${fixture.port}';
    fixture.listen((req) async {
      final raw = await utf8.decoder.bind(req).join();
      final headers = <String, String>{};
      req.headers.forEach((key, values) => headers[key] = values.join(', '));
      calls.add((
        method: req.method,
        path: req.uri.path,
        headers: headers,
        body: raw.isEmpty ? {} : object(jsonDecode(raw)),
      ));
      req.response.headers.contentType = ContentType.json;
      if (req.uri.path.endsWith('/Users/AuthenticateByName')) {
        req.response.statusCode = redirectLogin ? 307 : loginStatus;
        if (redirectLogin) {
          req.response.headers.set('location', '/redirect-target');
        }
        req.response.write(failureText ?? jsonEncode(authResult));
      } else if (req.uri.path.endsWith('/System/Info/Public')) {
        publicEntered?.complete();
        await publicRelease?.future;
        req.response.statusCode = publicStatus;
        req.response.write(
          jsonEncode({
            'Id': 'fixture-server',
            'Version': '4.9.0',
            'ServerName': 'Fixture',
          }),
        );
      } else {
        req.response.write('{"Items":[],"TotalRecordCount":0}');
      }
      await req.response.close();
    });
  });
  tearDown(() async {
    if (publicRelease != null && !publicRelease!.isCompleted) {
      publicRelease!.complete();
    }
    await fixture.close(force: true);
    app.dispose();
  });

  test('restores only local session ownership from secure storage', () async {
    final saved = await app.connect(
      name: 'Phone',
      address: origin,
      protocol: 'jellyfin',
      username: 'tester',
      password: password,
      scope: RequestScope(),
    );
    final cloud = Server.fromJson({
      ...saved.toJson(),
      'id': 'remote',
      'deviceId': 'source',
      'token': 'old',
    });
    Server merge(Server local, Server incoming) =>
        planImport([local], [incoming]).servers.single;
    final imported = planImport([], [cloud]).servers.single;
    expect(imported.importedSession, isTrue);
    expect(imported.toJson(), isNot(contains('importedSession')));
    await app.saveServers([imported]);
    await app.load();
    expect(app.servers.single.importedSession, isTrue);
    final updated = merge(app.servers.single, saved);
    expect(updated.token, saved.token);
    expect(updated.importedSession, isTrue);
    final local = merge(saved, cloud);
    expect(local.token, saved.token);
    expect(local.deviceId, saved.deviceId);
    expect(local.id, saved.id);
    expect(local.importedSession, isFalse);
    for (final differentIdentity in [
      {'address': '$origin/other'},
      {'userId': 'another-user'},
      {'protocol': 'emby'},
      {'remoteServerId': 'another-server'},
    ]) {
      final other = Server.fromJson({
        ...cloud.toJson(),
        'id': saved.id,
        ...differentIdentity,
      });
      final result = merge(saved, other);
      expect(result.importedSession, isTrue);
      expect(result.token, cloud.token);
      expect(result.deviceId, cloud.deviceId);
    }
    final staleRevision = app.revision;
    await app.saveServers([local]);
    await expectLater(
      app.saveServers([imported], expectedRevision: staleRevision),
      throwsFormatException,
    );
    expect(app.servers.single, same(local));
  });

  test(
    'a cancelled media library check never returns a restore result',
    () async {
      final requestReceived = Completer<void>();
      final release = Completer<void>();
      final slow = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => slow.close(force: true));
      slow.listen((request) async {
        requestReceived.complete();
        await release.future;
        await request.response.close();
      });
      final scope = RequestScope();
      final server = Server.fromJson({
        'address': 'http://127.0.0.1:${slow.port}',
        'userId': 'tester',
        'token': 'test',
        'deviceId': 'imported',
      });
      final cancelled = expectLater(
        checkRestoredSessions([server], scope),
        throwsA(isA<Cancelled>()),
      );
      await requestReceived.future;
      scope.cancel();
      release.complete();
      await cancelled;
    },
  );

  Future<Server> connect(
    String protocol, {
    String path = '/proxy',
    Server? existing,
    bool registerDevice = false,
    RequestScope? scope,
  }) => app.connect(
    name: '',
    address: '$origin$path',
    protocol: protocol,
    username: 'tester',
    password: password,
    scope: scope ?? RequestScope(),
    existing: existing,
    registerDevice: registerDevice,
  );

  for (final protocol in ['jellyfin', 'emby']) {
    test(
      '$protocol login and subsequent API calls use the Jellume identity',
      () async {
        final saved = await connect(protocol);
        final prefix = protocol == 'emby' ? '/proxy/emby' : '/proxy';
        expect(calls.map((call) => (call.method, call.path)), [
          ('POST', '$prefix/Users/AuthenticateByName'),
          ('GET', '$prefix/System/Info/Public'),
        ]);
        expect(calls.first.body, {
          'Username': 'tester',
          'Pw': password,
          'Password': password,
        });
        checkIdentity(
          calls.first,
          protocol,
          saved.deviceId,
          authenticated: false,
        );
        checkIdentity(calls.last, protocol, saved.deviceId);
        final api = app.api(saved);
        await api.views(RequestScope());
        checkIdentity(calls.last, protocol, saved.deviceId);
        expect(calls.last.path, '$prefix/Users/fixture-user/Views');
        expect(saved.remoteServerId, 'fixture-server');
        expect(
          app.preferences.getString('settings'),
          isNot(contains(password)),
        );
        expect(
          await app.secure.read(key: 'servers'),
          isNot(contains(password)),
        );

        // Rebuilding an API or importing legacy metadata must not change identity.
        final legacy = Server.fromJson({
          ...saved.toJson(),
          'clientName': 'Custom client',
        });
        await MediaApi(legacy).get('/Users/fixture-user/Views');
        checkIdentity(calls.last, protocol, saved.deviceId);
        final renewed = await connect(protocol, path: prefix, existing: saved);
        expect(renewed.deviceId, saved.deviceId);
        expect(renewed.address, saved.address);
        expect(identical(app.api(renewed), api), false);
        final registered = await connect(
          protocol,
          path: prefix,
          existing: renewed,
          registerDevice: true,
        );
        expect(registered.deviceId, isNot(saved.deviceId));
        checkIdentity(calls.last, protocol, registered.deviceId);
      },
    );
    test(
      '$protocol UA override affects only HTTP, including cached and restored clients',
      () async {
        const custom = 'MyClient/7.0 (TV; x64) Example/1';
        await app.setSetting(customUserAgentSetting, '  $custom  ');
        final saved = await connect(protocol);
        checkIdentity(
          calls.first,
          protocol,
          saved.deviceId,
          authenticated: false,
          userAgent: custom,
        );
        checkIdentity(calls.last, protocol, saved.deviceId, userAgent: custom);
        final api = app.api(saved);
        await api.views(RequestScope());
        checkIdentity(calls.last, protocol, saved.deviceId, userAgent: custom);
        expect(api.resourceHeaders(api.url('/poster'))['User-Agent'], custom);
        expect(
          api.resourceHeaders(Uri.parse('https://other.invalid/poster')),
          isEmpty,
        );
        await app.setSetting(customUserAgentSetting, 'Standalone');
        expect(app.api(saved), same(api));
        await api.views(RequestScope());
        checkIdentity(
          calls.last,
          protocol,
          saved.deviceId,
          userAgent: 'Standalone',
        );
        expect(
          await app.secure.read(key: 'servers'),
          isNot(contains('Standalone')),
        );

        app.dispose();
        app = AppState(await SharedPreferences.getInstance());
        await app.load();
        final restored = app.api(app.active!);
        await restored.views(RequestScope());
        checkIdentity(
          calls.last,
          protocol,
          saved.deviceId,
          userAgent: 'Standalone',
        );
        await app.setSetting(customUserAgentSetting, '   ');
        await restored.views(RequestScope());
        checkIdentity(calls.last, protocol, saved.deviceId);
        await app.setSetting(customUserAgentSetting, custom);
        await app.resetSettings();
        expect(restored.userAgent, ClientIdentity.defaultUserAgent);
      },
    );
    test(
      '$protocol identity fields stay independent of UA and credentials',
      () async {
        const client = 'Home Client';
        const device = '客厅 TV", Token="fake';
        const version = '3.1-beta';
        await app.setSetting(customClientSetting, ' $client ');
        await app.setSetting(customDeviceSetting, device);
        await app.setSetting(customVersionSetting, version);
        final saved = await connect(protocol);
        checkIdentity(
          calls.first,
          protocol,
          saved.deviceId,
          authenticated: false,
          client: client,
          device: device,
          version: version,
        );
        checkIdentity(
          calls.last,
          protocol,
          saved.deviceId,
          client: client,
          device: device,
          version: version,
        );
        expect(
          calls.last.headers['x-emby-authorization'],
          contains('%22%2C%20Token%3D%22fake'),
        );
        expect(saved.version, '4.9.0');
        expect(saved.clientName, isEmpty);
        final api = app.api(saved);
        await app.setSetting(customUserAgentSetting, 'Box/1.0');
        await app.setSetting(customDeviceSetting, '');
        await api.views(RequestScope());
        checkIdentity(
          calls.last,
          protocol,
          saved.deviceId,
          client: client,
          userAgent: 'Box/1.0',
          version: version,
        );
        await app.setSetting(customVersionSetting, '');
        await app.setSetting(customClientSetting, '');
        await api.views(RequestScope());
        checkIdentity(
          calls.last,
          protocol,
          saved.deviceId,
          userAgent: 'Box/1.0',
        );
        await app.resetSettings();
        await api.views(RequestScope());
        checkIdentity(calls.last, protocol, saved.deviceId);
      },
    );
  }

  test('the default user agent follows the application build name', () {
    final version = RegExp(
      r'^version: ([^+\s]+)',
      multiLine: true,
    ).firstMatch(File('pubspec.yaml').readAsStringSync())![1];
    expect(ClientIdentity.buildVersion, version);
    expect(ClientIdentity.defaultUserAgent, 'Jellume/$version');
  });

  test(
    'UA validation also applies to backups and damaged preferences',
    () async {
      final max = 'a' * IdentityField.userAgent.maxLength;
      expect(
        exportSettings({customUserAgentSetting: max})[customUserAgentSetting],
        max,
      );
      expect(
        planSettingsImport({
          customUserAgentSetting: max,
        }, {}).settings[customUserAgentSetting],
        max,
      );
      expect(
        planSettingsImport({}, {
          customUserAgentSetting: ' foo ',
        }).settings[customUserAgentSetting],
        'foo',
      );
      for (final invalid in [
        'a\r\nX-Test: b',
        '\nUA',
        'a\t',
        'a\x7f',
        'a\x00',
        '中文',
        '${max}a',
        123,
      ]) {
        final bad = {customUserAgentSetting: invalid};
        await expectLater(
          app.setSetting(customUserAgentSetting, invalid),
          throwsFormatException,
        );
        expect(() => validateSettings(bad), throwsFormatException);
        expect(exportSettings(bad)[customUserAgentSetting], '');
      }
      await app.preferences.setString(
        'settings',
        jsonEncode({customUserAgentSetting: 'a\r\nb'}),
      );
      await app.load();
      expect(app.text(customUserAgentSetting), '');
      await connect('emby');
      expect(
        calls.first.headers['user-agent'],
        ClientIdentity.defaultUserAgent,
      );
    },
  );

  test('legacy verified roots and Authorization-only mode survive reauthentication', () async {
    final legacy = Server(
      id: 'legacy',
      name: 'Legacy',
      address: '$origin/legacy',
      protocol: 'emby',
      userId: 'old-user',
      userName: 'old-name',
      token: 'old-token',
      deviceId: 'stable-device',
      authorizationOnly: true,
      clientName: 'Old client',
    );
    await app.saveServers([legacy]);
    final saved = await connect('emby', path: '/legacy', existing: legacy);
    expect(saved.address, '$origin/legacy');
    expect(saved.authorizationOnly, true);
    expect(saved.clientName, legacy.clientName);
    checkIdentity(
      calls.first,
      'emby',
      'stable-device',
      authenticated: false,
      authorizationOnly: true,
    );
    checkIdentity(calls.last, 'emby', 'stable-device', authorizationOnly: true);
    final moved = await connect('emby', path: '/new-proxy', existing: saved);
    expect(moved.authorizationOnly, false);
    expect(moved.address, '$origin/new-proxy/emby');
    checkIdentity(calls.last, 'emby', 'stable-device');
  });

  test('a blocked public endpoint retains successful authentication', () async {
    publicStatus = 403;
    final saved = await connect('emby');
    expect(saved.token, 'fixture-token');
    expect(saved.remoteServerId, 'fixture-server');
    expect(saved.version, isEmpty);
    expect(app.servers.single, same(saved));
    checkIdentity(calls.last, 'emby', saved.deviceId);
  });

  test(
    'an existing verified path containing web is not rewritten on login',
    () async {
      final legacy = Server(
        id: 'legacy-web',
        name: 'Legacy',
        address: '$origin/proxy/web/api',
        protocol: 'emby',
        userId: 'old-user',
        userName: 'old-name',
        token: 'old-token',
        deviceId: 'stable-device',
      );
      await app.saveServers([legacy]);
      final saved = await connect(
        'emby',
        path: '/proxy/web/api',
        existing: legacy,
      );
      expect(saved.address, legacy.address);
      expect(calls.first.path, '/proxy/web/api/Users/AuthenticateByName');
    },
  );

  test('failed and redirected logins are not replayed or saved', () async {
    loginStatus = 401;
    await expectLater(connect('emby'), throwsA(isA<ApiException>()));
    expect(calls.length, 1);
    loginStatus = 200;
    redirectLogin = true;
    await expectLater(connect('jellyfin'), throwsA(isA<ApiException>()));
    expect(calls.length, 2);
    expect(app.servers, isEmpty);
    expect(await app.secure.read(key: 'servers'), isNull);
  });

  String loginDevice(WireCall call) => RegExp(r'DeviceId="([^"]+)"')
      .firstMatch(call.headers['x-emby-authorization']!)!
      .group(1)!;

  Future<ApiException> rejected(Future<Server> login) async {
    try {
      await login;
      fail('Expected a rejected login');
    } on ApiException catch (error) {
      return error;
    }
  }

  test('an Emby approval still matches after a retry and app restart', () async {
    loginStatus = 403;
    failureText = 'User is not allowed access from this device.';
    final error = await rejected(connect('emby'));
    expect(calls, hasLength(1));
    final denied = loginDevice(calls.single);
    expect(app.servers, isEmpty);
    expect(await app.secure.read(key: 'servers'), isNull);
    final saved = await app.secure.readAll();
    expect(saved.toString(), isNot(contains(password)));
    expect(saved.toString(), isNot(contains(origin)));
    expect(saved.toString(), isNot(contains('tester')));
    app.dispose();
    app = AppState(await SharedPreferences.getInstance());
    await app.load();
    loginStatus = 200;
    failureText = null;
    final server = await connect('emby', path: '/proxy/emby/');
    expect(loginDevice(calls[1]), denied);
    expect(server.deviceId, denied);
    expect(calls.where((c) => c.method == 'POST'), hasLength(2));
    expect(readableError(error), contains('设备'));
    expect(readableError(error), isNot(contains('请重新登录')));
  });

  test('new Emby devices are scoped to a server path and a local account', () async {
    loginStatus = 403;
    await rejected(connect('emby'));
    await rejected(connect('emby', path: '/other'));
    await rejected(app.connect(
      name: '',
      address: '$origin/proxy',
      protocol: 'emby',
      username: 'another-user',
      password: password,
      scope: RequestScope(),
    ));
    await rejected(connect('emby', path: '/proxy/web/index.html'));
    expect(calls, hasLength(4));
    expect(calls.take(3).map(loginDevice).toSet(), hasLength(3));
    expect(loginDevice(calls.last), loginDevice(calls.first));
  });

  test('a denied registration preserves the active local device and session', () async {
    final original = await connect('emby');
    final snapshot = await app.secure.read(key: 'servers');
    loginStatus = 403;
    await rejected(connect('emby', existing: original, registerDevice: true));
    final pending = loginDevice(calls.last);
    expect(pending, isNot(original.deviceId));
    await rejected(connect('emby', existing: original, registerDevice: true));
    expect(loginDevice(calls.last), pending);
    await rejected(connect('emby', existing: original));
    expect(loginDevice(calls.last), original.deviceId);
    expect(app.active, same(original));
    expect(await app.secure.read(key: 'servers'), snapshot);
  });

  test('login errors never echo the server body or encourage repeated logins', () async {
    for (final status in [401, 403, 429]) {
      loginStatus = status;
      failureText = 'Proxy restriction: synthetic-secret, $origin';
      final before = calls.length;
      final error = await rejected(connect('emby'));
      expect(calls.length, before + 1);
      expect(error.status, status);
      for (final message in [readableError(error), error.toString()]) {
        expect(message, contains('HTTP $status'));
        expect(message, isNot(contains('请重新登录')));
        expect(message, isNot(contains('synthetic-secret')));
        expect(message, isNot(contains(origin)));
      }
    }
  });

  test(
    'invalid user IDs and tokens never replace an existing connection',
    () async {
      final saved = await connect('emby');
      await app.select(saved);
      final stored = await app.secure.read(key: 'servers');
      for (final invalid in [null, 17, true, {}, '', ' \n ']) {
        for (final invalidUser in [true, false]) {
          authResult = {
            'User': {'Id': invalidUser ? invalid : 'fixture-user'},
            'AccessToken': invalidUser ? 'fixture-token' : invalid,
          };
          final before = calls.length;
          await expectLater(
            connect('emby', path: '/proxy/emby', existing: saved),
            throwsFormatException,
          );
          expect(calls.length, before + 1);
          expect(app.servers.single, same(saved));
          expect(app.activeId, saved.id);
          expect(await app.secure.read(key: 'servers'), stored);
        }
      }
    },
  );

  test(
    'cancellation during post-login metadata cannot save a late session',
    () async {
      publicEntered = Completer<void>();
      publicRelease = Completer<void>();
      final scope = RequestScope();
      final job = connect('jellyfin', scope: scope);
      final assertion = expectLater(job, throwsA(isA<Cancelled>()));
      await publicEntered!.future;
      scope.cancel();
      publicRelease!.complete();
      await assertion;
      expect(app.servers, isEmpty);
      expect(app.activeId, isNull);
      expect(await app.secure.read(key: 'servers'), isNull);
    },
  );

  test('copied web routes and API aliases preserve reverse proxy prefixes', () {
    for (final suffix in ['/emby', '/mediabrowser', '/EMBY']) {
      expect(
        normalizeAddress(
          '$origin/proxy$suffix/web/index.html',
          newProtocol: 'emby',
          stripWebPath: true,
        ).path,
        '/proxy$suffix',
      );
    }
    expect(
      normalizeAddress(
        '$origin/proxy/web/',
        newProtocol: 'jellyfin',
        stripWebPath: true,
      ).path,
      '/proxy',
    );
    expect(
      normalizeAddress('$origin/dav/web/backups/').path,
      '/dav/web/backups',
    );
    expect(
      syncAddress('$origin/dav/web/backups').path,
      '/dav/web/backups/myjellyfinclient-servers-v1.json',
    );
  });
}
