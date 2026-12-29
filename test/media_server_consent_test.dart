import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:jellume/core/api.dart';
import 'package:jellume/core/artwork_cache.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/network_proxy.dart';
import 'package:jellume/core/playback_quality.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/player/media_relay.dart';
import 'package:jellume/sync/backup_coordinator.dart';
import 'package:jellume/sync/cloud_backup.dart';
import 'package:jellume/sync/server_sync.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

class _Store extends BackupStore {
  @override
  Future<String?> read() async => null;

  @override
  Future<void> write(String encrypted) => throw UnimplementedError();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  const origin = 'http://media.invalid:8096';
  const address = '$origin/library';
  const elsewhere = 'http://media.invalid:9000/other';
  late AppState app;
  late List<({String host, String path, String? token})> calls;
  late int status;
  late String location;
  Future<void> Function()? duringLogin;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    app = AppState(
      await SharedPreferences.getInstance(),
      supportsNetworkProxy: true,
    );
    addTearDown(app.dispose);
    await app.load();
    calls = [];
    status = 200;
    duringLogin = null;
    location = elsewhere;
    // A loopback proxy captures the exact destinations without DNS lookups.
    final proxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() async {
      AppNetwork.configure(NetworkProxy.off);
      await proxy.close(force: true);
    });
    await app.saveNetworkProxy('http://127.0.0.1:${proxy.port}', enabled: true);
    proxy.listen((req) async {
      await req.drain<void>();
      final path = req.uri.path;
      final out = req.response;
      calls.add((
        host: req.headers.value(HttpHeaders.hostHeader)!,
        path: path,
        token: req.headers.value('x-emby-token'),
      ));
      if (path.endsWith('/Users/AuthenticateByName')) {
        await duringLogin?.call();
        out.statusCode = status;
        out.write(
          jsonEncode({
            'User': {'Id': 'u', 'Name': 'Fixture'},
            'AccessToken': 'synthetic',
          }),
        );
      } else if (path.endsWith('/redirect')) {
        out.statusCode = HttpStatus.found;
        out.headers.set(HttpHeaders.locationHeader, location);
      } else if (path.endsWith('/master.m3u8')) {
        out.write('#EXTM3U\n#EXTINF:3,\npart.ts\n');
      } else if (path.endsWith('/part.ts') || path.endsWith('/stream')) {
        out.write('media');
      } else if (path.endsWith('/Views')) {
        out.write('{"Items":[]}');
      } else {
        out.write('{}');
      }
      await out.close();
    });
  });

  Future<Server> login({
    String url = address,
    String protocol = 'jellyfin',
    Server? existing,
    RequestScope? scope,
    Future<bool> Function(String)? confirm,
  }) => app.connect(
    name: 'Fixture',
    address: url,
    protocol: protocol,
    username: 'Fixture',
    password: 'never-saved',
    scope: scope ?? RequestScope(),
    existing: existing,
    confirmHttp: confirm,
  );

  test('no request before consent, on denial, or after a stale or cancelled prompt', () async {
    await expectLater(login(), throwsFormatException);
    await expectLater(
      login(confirm: (_) async => false),
      throwsA(isA<Cancelled>()),
    );
    final scope = RequestScope();
    await expectLater(
      login(
        scope: scope,
        confirm: (_) async {
          scope.cancel();
          return true;
        },
      ),
      throwsA(isA<Cancelled>()),
    );
    final answer = Completer<bool>();
    final pending = login(confirm: (_) => answer.future);
    await app.saveServers([fixtureServer]);
    answer.complete(true);
    await expectLater(pending, throwsA(isA<Cancelled>()));
    expect(calls, isEmpty);
    expect(app.servers.single, fixtureServer);
    expect(
      await app.secure.read(key: 'servers'),
      isNot(contains('httpApprovedFor')),
    );
  });

  test(
    'switching accounts during sign-in discards the late HTTP grant',
    () async {
      final second = Server.fromJson({
        ...fixtureServer.toJson(),
        'id': 'second',
      });
      await app.saveServers([fixtureServer, second]);
      duringLogin = () => app.select(second);
      await expectLater(
        login(confirm: (_) async => true),
        throwsFormatException,
      );
      expect(app.active, second);
      expect(app.servers, [fixtureServer, second]);
      expect(
        await app.secure.read(key: 'servers'),
        isNot(contains('httpApprovedFor')),
      );
    },
  );

  for (final protocol in ['jellyfin', 'emby']) {
    test(
      '$protocol login, reload and media stay on the approved connection',
      () async {
        final prompts = <String>[];
        final server = await login(
          protocol: protocol,
          url: '$address/web/index.html',
          confirm: (host) async {
            expect(calls, isEmpty);
            prompts.add(host);
            return true;
          },
        );
        final prefix = protocol == 'emby' ? '/library/emby' : '/library';
        expect(prompts, [origin]);
        expect(server.address, '$origin$prefix');
        expect(calls.map((c) => c.path), [
          '$prefix/Users/AuthenticateByName',
          '$prefix/System/Info/Public',
        ]);
        expect(
          await app.secure.read(key: 'servers'),
          isNot(contains('never-saved')),
        );
        expect(
          app.preferences.get('settings').toString(),
          isNot(contains('httpApproved')),
        );
        final restored = AppState(app.preferences, supportsNetworkProxy: true);
        addTearDown(restored.dispose);
        await restored.load();
        expect(restored.active?.hasHttpException, isTrue);
        final api = restored.api(restored.active!);
        await api.views(RequestScope());
        final item = MediaItem({
          'Id': 'item',
          'ImageTags': {'Primary': 'tag'},
        });
        expect(await api.posterBytes(item, RequestScope()), utf8.encode('{}'));
        final temp = await Directory.systemTemp.createTemp('approved-art');
        final cache = ArtworkCache(directory: () async => temp);
        addTearDown(() async {
          await cache.clear();
          await temp.delete(recursive: true);
        });
        final url = api.artwork(item)!;
        expect(
          await cache.load(
            url,
            await cache.keyFor(url, api.artworkAccount),
            headers: api.resourceHeaders(Uri.parse(url)),
            approvedServer: api.approvedHttpServer,
          ),
          utf8.encode('{}'),
        );
        final subtitle = api.resolveMedia('/subtitles', authenticate: false);
        expect(
          await api.subtitleBytes(subtitle, RequestScope()),
          utf8.encode('{}'),
        );
        final original = originalPlaybackUri(api, 'item', {
          'Id': 'source',
        }, 'session');
        final relay = MediaRelay.local(api, original, {'Container': 'mp4'});
        addTearDown(relay.close);
        expect(await http.read(await relay.open()), 'media');
        final hls = MediaRelay.local(
          api,
          api.resolveMedia('/master.m3u8'),
          {},
          hls: true,
        );
        addTearDown(hls.close);
        final local = await hls.open();
        final playlist = await http.read(local);
        final part = local.resolve(playlist.trim().split('\n').last);
        expect(await http.read(part), 'media');
        expect(calls.every((c) => c.path.startsWith('$prefix/')), isTrue);
        expect(calls.every((c) => c.host == 'media.invalid:8096'), isTrue);
        expect(calls.skip(1).every((c) => c.token == 'synthetic'), isTrue);
        final before = calls.length;
        for (final other in [elsewhere, 'http://other.invalid:8096/file']) {
          expect(() => api.resolveMedia(other), throwsFormatException);
          expect(api.resourceHeaders(Uri.parse(other)), isEmpty);
          await expectLater(
            api.subtitleBytes(Uri.parse(other), RequestScope()),
            throwsFormatException,
          );
        }
        final unapproved = MediaApi(Server.fromJson(server.toJson()));
        addTearDown(unapproved.close);
        await expectLater(
          unapproved.views(RequestScope()),
          throwsFormatException,
        );
        expect(calls.length, before);
      },
    );
  }

  test('revocation also stops an existing API, cached permission and playback relay', () async {
    const target = 'http://203.0.113.20:8096';
    final server = await login(
      url: '$target/proxy',
      confirm: (shown) async => shown == target,
    );
    expect(server.hasHttpException, isTrue);
    final api = app.api(server);
    final oldApproval = api.approvedHttpServer;
    final resource = api.url('/stream');
    final relay = MediaRelay.local(api, resource, {'Container': 'mp4'});
    addTearDown(relay.close);
    final local = await relay.open();
    expect(await http.read(local), 'media');
    expect(calls.last.host, '203.0.113.20:8096');
    final before = calls.length;
    await app.saveServers([server.revokeHttp()]);
    expect(app.active, isNull);
    expect(oldApproval?.allows(resource), isFalse);
    await expectLater(api.views(RequestScope()), throwsFormatException);
    await expectLater(
      app.api(server).views(RequestScope()),
      throwsFormatException,
    );
    expect((await http.get(local)).statusCode, HttpStatus.badGateway);
    expect(calls.length, before);
    expect(
      await app.secure.read(key: 'servers'),
      isNot(contains('httpApprovedFor')),
    );
  });

  test(
    'a failed login or declined edit never stores a new exception',
    () async {
      status = 401;
      await expectLater(
        login(confirm: (_) async => true),
        throwsA(isA<LoginException>()),
      );
      expect(app.active, isNull);
      expect(await app.secure.read(key: 'servers'), isNull);
      status = 200;
      final original = await login(confirm: (_) async => true);
      final before = calls.length;
      for (final url in [
        elsewhere,
        '$origin/second',
        'http://203.0.113.10/proxy',
      ]) {
        await expectLater(
          login(url: url, existing: original, confirm: (_) async => false),
          throwsA(isA<Cancelled>()),
        );
        expect(app.active, original);
      }
      expect(calls.length, before);
    },
  );

  test(
    'rechecks API, subtitle and playback redirects including a changed port',
    () async {
      final server = await login(confirm: (_) async => true);
      final api = app.api(server);
      location = '/library/same-origin';
      await api.get('/redirect');
      expect(calls.last.path, location);
      expect(calls.last.token, 'synthetic');
      for (final other in [elsewhere, 'http://other.invalid:8096/file']) {
        location = other;
        await expectLater(api.get('/redirect'), throwsA(isA<ApiException>()));
        await expectLater(
          api.subtitleBytes(api.url('/redirect'), RequestScope()),
          throwsFormatException,
        );
        for (final playlist in [false, true]) {
          final relay = MediaRelay.local(
            api,
            api.url('/redirect'),
            {},
            hls: playlist,
          );
          addTearDown(relay.close);
          expect(
            (await http.get(await relay.open())).statusCode,
            HttpStatus.badGateway,
          );
        }
      }
      expect(calls.every((c) => c.host == 'media.invalid:8096'), isTrue);
    },
  );

  test(
    'restore never probes or silently reactivates even a matching local grant',
    () async {
      final server = await login(confirm: (_) async => true);
      calls.clear();
      final unrelated = RestorePreview(
        planImport([server], [fixtureServer]),
        planSettingsImport({}, null),
        null,
      );
      expect(unrelated.hasBlockedHttp, isFalse);
      expect(unrelated.servers.last, same(server));
      expect(server.hasHttpException, isTrue);
      final preview = RestorePreview(
        planImport([server], [server]),
        planSettingsImport({}, null),
        null,
      );
      expect(preview.hasBlockedHttp, isTrue);
      expect(preview.httpDestinations, isEmpty);
      final coordinator = BackupCoordinator(app, _Store());
      expect(
        await coordinator.restore(preview, RequestScope(), () {}),
        isEmpty,
      );
      expect(app.active, isNull);
      expect(app.servers.single.needsHttpConsent, isTrue);
      expect(
        await app.secure.read(key: 'servers'),
        isNot(contains('httpApprovedFor')),
      );
      expect(calls, isEmpty);
    },
  );
}
