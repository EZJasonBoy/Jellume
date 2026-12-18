import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:jellume/core/ai_service.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/artwork_cache.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/network_proxy.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/player/danmaku.dart';
import 'package:jellume/player/dlna.dart';
import 'package:jellume/player/dlna_progress.dart';
import 'package:jellume/player/media_relay.dart';
import 'package:jellume/sync/server_sync.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

class _WriteFailure implements FlutterSecureStorage {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw Exception('private platform failure');
}

Future<HttpServer> listen(void Function(HttpRequest) onRequest) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen(onRequest);
  addTearDown(() => server.close(force: true));
  return server;
}

String address(HttpServer server) => 'http://127.0.0.1:${server.port}';

MediaApi apiFor(String address) {
  final api = MediaApi(
    Server.fromJson({...fixtureServer.toJson(), 'address': address}),
  );
  addTearDown(api.close);
  return api;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  late AppState app;
  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    app = AppState(
      await SharedPreferences.getInstance(),
      supportsNetworkProxy: true,
    );
    await app.load();
  });
  tearDown(() {
    app.dispose();
    AppNetwork.configure(NetworkProxy.off);
  });

  test('URL parsing keeps protocol and port consistent and rejects credentials and PAC injection', () {
    for (final (input, type, expected) in [
      ('  HTTP://127.0.0.1:7890/ ', ProxyType.http, 'http://127.0.0.1:7890'),
      ('https://Proxy.Example', ProxyType.https, 'https://proxy.example'),
      ('socks5://[::1]:1080', ProxyType.socks5, 'socks5://[::1]:1080'),
      ('sock5://proxy.test:0123', ProxyType.socks5, 'socks5://proxy.test:123'),
      ('localhost:7890', ProxyType.socks5, 'socks5://localhost:7890'),
    ]) {
      final result = NetworkProxy.tryParse(
        input,
        type: ProxyType.socks5,
        enabled: true,
      )!;
      expect(result.url, expected);
      expect(result.type, type);
      expect(result.enabled, isTrue);
      expect(NetworkProxy.fromJson(result.toJson()).matches(result), isTrue);
    }
    for (final invalid in [
      '',
      '   ',
      'https://',
      'ftp://proxy.test:80',
      'http://proxy:65536',
      'socks5://127.0.0.1:0',
      'bad',
      'http://bad host:3128',
      'http://@host:80',
      'http://user:pass@host:3128',
      'http://proxy/path',
      'http://proxy?x',
      'http://proxy#frag',
      'http://[::1',
      'http://::1:80',
      'http://proxy:',
      'http://999.999.0.1',
      'http://.bad',
      'http://proxy:80; DIRECT',
      'http://a:b',
      'https://a%40b:80',
      'http://bad\\host:90',
    ]) {
      expect(
        NetworkProxy.tryParse(invalid, enabled: true),
        isNull,
        reason: invalid,
      );
    }
    expect(
      () => NetworkProxy.fromJson({
        'type': 'http',
        'url': 'https://proxy:5678',
        'enabled': true,
      }),
      throwsFormatException,
    );
    expect(
      () =>
          NetworkProxy.fromJson({'type': 'socks5', 'url': '', 'enabled': true}),
      throwsFormatException,
    );
  });

  test('phones never load, enable or restore a TV route', () async {
    final direct = await listen((request) {
      request.response.write('direct');
      request.response.close();
    });
    final proxy = await listen((request) {
      request.response.write('proxied');
      request.response.close();
    });
    await app.saveNetworkProxy(address(proxy), enabled: true);
    final phone = AppState(app.preferences);
    addTearDown(phone.dispose);
    await phone.load();
    expect(phone.networkProxy.matches(NetworkProxy.off), isTrue);
    await expectLater(
      phone.saveNetworkProxy(address(proxy), enabled: true),
      throwsUnsupportedError,
    );
    await phone.restoreBackup([], nextProxy: app.networkProxy);
    final api = apiFor(address(direct));
    expect(await api.request('GET', '/probe'), 'direct');
    expect(phone.networkProxy.enabled, isFalse);
  });

  test('type without URL persists, empty cannot enable, reset clears the secure record', () async {
    expect(app.networkProxy.enabled, isFalse);
    await app.saveNetworkProxy('', type: ProxyType.https, enabled: false);
    await app.load();
    expect(app.networkProxy.type, ProxyType.https);
    await expectLater(
      app.saveNetworkProxy(' ', enabled: true),
      throwsFormatException,
    );
    expect(app.networkProxy.enabled, isFalse);
    await app.saveNetworkProxy('socks5://proxy.invalid:1090', enabled: true);
    expect(
      app.preferences.getKeys().map(app.preferences.get).join(),
      isNot(contains('proxy.invalid')),
    );
    final other = AppState(app.preferences, supportsNetworkProxy: true);
    addTearDown(other.dispose);
    await other.load();
    expect(other.networkProxy.matches(app.networkProxy), isTrue);
    await other.resetSettings();
    await app.load();
    expect(app.networkProxy.matches(NetworkProxy.off), isTrue);
    expect(await app.secure.read(key: 'network.proxy.v1'), isNull);
  });

  test('queued edits keep the latest switch state and type, and clearing disables it', () async {
    const url = 'socks5://proxy.invalid:7890';
    await Future.wait([
      app.saveNetworkProxy(url, enabled: true),
      app.saveNetworkProxy('proxy.invalid:7890'),
    ]);
    expect(app.networkProxy.url, url);
    expect(app.networkProxy.enabled, isTrue);
    await Future.wait([
      app.saveNetworkProxy(url, enabled: false),
      app.saveNetworkProxy('new.invalid:7890'),
    ]);
    expect(app.networkProxy.enabled, isFalse);
    expect(app.networkProxy.url, 'socks5://new.invalid:7890');
    await app.saveNetworkProxy(url, enabled: true);
    await app.saveNetworkProxy('   ');
    expect(app.networkProxy.url, isEmpty);
    expect(app.networkProxy.enabled, isFalse);
    expect(app.networkProxy.type, ProxyType.socks5);
  });

  test('a rejected secure write cannot apply the new route or leak platform details', () async {
    final failed = AppState(
      app.preferences,
      secure: _WriteFailure(),
      supportsNetworkProxy: true,
    );
    addTearDown(failed.dispose);
    await expectLater(
      failed.saveNetworkProxy('https://private.invalid', enabled: true),
      throwsA(isA<PersistenceError>()),
    );
    expect(failed.networkProxy.matches(NetworkProxy.off), isTrue);
    expect(failed.settingsWriteError!.message, isNot(contains('private')));
    expect(failed.settingsRevision, 0);
  });

  test('old pools rotate on enable, address change, disable and failed connect without direct fallback', () async {
    final calls = <String>[];
    Future<HttpServer> endpoint(String name) => listen((request) {
      calls.add(name);
      request.response.write(name);
      request.response.close();
    });
    final direct = await endpoint('direct');
    final first = await endpoint('first');
    final second = await endpoint('second');
    final api = apiFor(address(direct));
    Future<String> read() => api.request('GET', '/probe');
    expect(await read(), 'direct');
    await app.saveNetworkProxy(address(first), enabled: true);
    expect(await read(), 'first');
    await app.saveNetworkProxy(address(second), enabled: true);
    expect(await read(), 'second');
    await second.close(force: true);
    await expectLater(read(), throwsA(isA<http.ClientException>()));
    await app.saveNetworkProxy(address(first), enabled: false);
    expect(await read(), 'direct');
    expect(calls, ['direct', 'first', 'second', 'direct']);
  });

  test('restore verification can use the new proxy without changing other requests', () async {
    final calls = <String>[];
    Future<HttpServer> endpoint(String name) => listen((request) {
      calls.add('$name ${request.uri.path}');
      request.response.write('{"Items":[]}');
      request.response.close();
    });
    final current = await endpoint('current');
    final incoming = await endpoint('incoming');
    final api = apiFor('http://127.0.0.1:1/library');
    await app.saveNetworkProxy(address(current), enabled: true);
    final pending = NetworkProxy.tryParse(address(incoming), enabled: true)!;
    for (final next in [pending, NetworkProxy.off]) {
      final failures = await checkRestoredSessions(
        [api.server],
        RequestScope(),
        restoringProxy: next,
      );
      expect(failures, isEmpty);
      await api.request('GET', '/current');
    }
    expect(calls, [
      'incoming /library/Users/u/Views',
      'current /library/current',
      'current /library/Users/u/Views',
      'current /library/current',
    ]);
    expect(app.networkProxy.url, address(current));
  });

  test(
    'corrupt enabled record blocks requests until explicitly replaced',
    () async {
      var reached = false;
      final direct = await listen((request) {
        reached = true;
        request.response.close();
      });
      final api = apiFor(address(direct));
      await app.secure.write(
        key: 'network.proxy.v1',
        value: '{"type":"http","url":"","enabled":true}',
      );
      await app.load();
      expect(app.networkProxy.blocked, isTrue);
      await expectLater(
        api.request('GET', '/probe'),
        throwsA(isA<SocketException>()),
      );
      expect(reached, isFalse);
      await app.saveNetworkProxy('', enabled: false);
      await api.request('GET', '/probe');
      expect(reached, isTrue);
    },
  );

  test(
    'an active direct request is cut off before the next request uses a proxy',
    () async {
      final entered = Completer<void>();
      final origin = await listen((request) => entered.complete());
      final proxy = await listen((request) {
        request.response.write('switched');
        request.response.close();
      });
      final api = apiFor(address(origin));
      final old = expectLater(
        api.request('GET', '/slow'),
        throwsA(isA<http.ClientException>()),
      );
      await entered.future;
      await app.saveNetworkProxy(address(proxy), enabled: true);
      await old.timeout(const Duration(seconds: 2));
      expect(await api.request('GET', '/new'), 'switched');
    },
  );

  test('media API, translation, artwork, subtitle, danmaku, DLNA and WebDAV all reach the selected proxy', () async {
    final paths = <String>[];
    final api = apiFor('http://192.168.1.3:8096/prefix');
    const base = 'http://127.0.0.1:7891';
    final proxy = await listen((req) async {
      final target = req.uri;
      expect(target.isAbsolute, isTrue);
      paths.add(target.path);
      final body = await utf8.decoder.bind(req).join();
      expect(
        req.headers.value('x-emby-token'),
        target.host == '192.168.1.3' ? fixtureServer.token : null,
      );
      switch (target.path) {
        case '/prefix/Users/u/Views':
          req.response.write('{"Items":[]}');
        case '/v1/chat/completions':
          expect(req.method, 'POST');
          expect(body, contains('Hello'));
          req.response.write(
            jsonEncode({
              'choices': [
                {
                  'message': {'content': '{"0":"Hello"}'},
                },
              ],
            }),
          );
        case '/poster':
          req.response.write('image');
        case '/sample.srt':
          req.response.write('subtitle');
        case '/api/v2/search/episodes':
          req.response.write('{"animes":[]}');
        case '/control':
          expect(req.headers.value('soapaction'), contains('#Stop'));
          req.response.write(
            '<Envelope><Body><StopResponse/></Body></Envelope>',
          );
        case '/dav/myjellyfinclient-servers-v1.json':
          expect(req.headers.value('authorization'), startsWith('Basic '));
          req.response.write('encrypted');
        default:
          req.response.statusCode = 404;
      }
      await req.response.close();
    });
    final danmaku = DanmakuService();
    final webDav = WebDav();
    final cacheDir = await Directory.systemTemp.createTemp('proxy-artwork-');
    final cache = ArtworkCache(directory: () async => cacheDir);
    addTearDown(() async {
      danmaku.close();
      webDav.close();
      await cache.clear();
      if (await cacheDir.exists()) await cacheDir.delete(recursive: true);
    });
    await app.saveNetworkProxy(address(proxy), enabled: true);
    await api.views(RequestScope());
    const ai = AiService('Test', '$base/v1', '', 'demo');
    await ai.testConnection(RequestScope(), (_, _) async => true);
    final key = await cache.keyFor('$base/poster', 'fixture');
    expect(utf8.decode(await cache.load('$base/poster', key)), 'image');
    expect(
      utf8.decode(
        await api.subtitleBytes(Uri.parse('$base/sample.srt'), RequestScope()),
      ),
      'subtitle',
    );
    await danmaku.search(base, 'sample');
    final renderer = DlnaRenderer(
      'Fixture',
      'fixture',
      'urn:schemas-upnp-org:service:AVTransport:2',
      Uri.parse('$base/control'),
      InternetAddress.loopbackIPv4,
    );
    await DlnaTimeline(renderer, Uri.parse('$base/movie')).stopIfOwned();
    expect(
      (await webDav.read(syncAddress('$base/dav'), 'user', 'pass')).body,
      'encrypted',
    );
    expect(paths, [
      '/prefix/Users/u/Views',
      '/v1/chat/completions',
      '/poster',
      '/sample.srt',
      '/api/v2/search/episodes',
      '/control',
      '/dav/myjellyfinclient-servers-v1.json',
    ]);
  });

  test(
    'the local decoder relay sends HLS and redirected media through the proxy',
    () async {
      final paths = <String>[];
      const base = 'http://10.0.0.2:8096';
      final api = apiFor(base);
      final proxy = await listen((req) {
        paths.add(req.uri.path);
        expect(
          req.headers.value('x-emby-token'),
          req.uri.host == '10.0.0.2' ? fixtureServer.token : null,
        );
        if (req.uri.path == '/master.m3u8') {
          req.response.write('#EXTM3U\n#EXTINF:1,\npart.ts\n#EXT-X-ENDLIST\n');
        } else if (req.uri.path == '/part.ts' && req.uri.host == '10.0.0.2') {
          req.response.statusCode = 302;
          req.response.headers.set(
            'location',
            'http://10.0.0.3/part.ts?api_key=${fixtureServer.token}',
          );
        } else if (req.uri.host == '10.0.0.3') {
          expect(req.uri.query, isNot(contains(fixtureServer.token)));
          req.response.write('segment');
        }
        req.response.close();
      });
      await app.saveNetworkProxy(address(proxy), enabled: true);
      final relay = MediaRelay.local(
        api,
        Uri.parse('$base/master.m3u8'),
        {},
        hls: true,
      );
      addTearDown(relay.close);
      final loopback = await relay.open();
      final playlist = (await http.get(loopback)).body;
      final part = const LineSplitter()
          .convert(playlist)
          .firstWhere((s) => s.startsWith('/'));
      expect((await http.get(loopback.resolve(part))).body, 'segment');
      expect(paths, ['/master.m3u8', '/part.ts', '/part.ts']);
    },
  );
}
