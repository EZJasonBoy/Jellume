import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/ai_service.dart';
import 'package:jellume/core/network_proxy.dart';
import 'package:jellume/core/remote/configuration.dart';
import 'package:jellume/core/remote/host.dart';
import 'package:jellume/core/state.dart';

import 'package:shared_preferences/shared_preferences.dart';

import 'support/trakt_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'mobile browser edits a TV through its real encrypted HTTP endpoint',
    () async {
      // Only loopback fixtures are used here, including the synthetic WebDAV server.
      final overrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => AppNetwork.configure(NetworkProxy.off));
      addTearDown(() => HttpOverrides.global = overrides);
      final fixture = TraktFixture()..seed(linked: false);
      final app = AppState(
        await SharedPreferences.getInstance(),
        traktApi: fixture.api(),
        supportsDirectMediaCodec: true,
        supportsNetworkProxy: true,
      );
      addTearDown(app.dispose);
      await app.load();
      final requests = <String>[];
      final embyDevices = <String>[];
      final checks = <({String? ua, String? auth, bool proxied})>[];
      final media = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => media.close(force: true));
      String? saved;
      final davRequests = <(String, bool)>[];
      media.listen((request) async {
        final path = request.uri.path;
        requests.add(path);
        final body = await utf8.decoder.bind(request).join();
        Object? value;
        if (path.endsWith('/Users/AuthenticateByName')) {
          final user = jsonDecode(body)['Username'];
          if (path.contains('/emby/')) {
            final auth = request.headers.value('x-emby-authorization')!;
            embyDevices.add(
              RegExp(r'DeviceId="([^"]+)"').firstMatch(auth)!.group(1)!,
            );
            if (embyDevices.length == 1) {
              request.response.statusCode = 403;
              request.response.write('private-response-text');
              await request.response.close();
              return;
            }
          }
          value = {
            'User': {'Id': 'user-id', 'Name': user},
            'AccessToken': 'synthetic-media-token',
          };
        } else if (path.endsWith('/System/Info/Public')) {
          value = {'ServerName': 'Local media', 'Version': '10.0'};
        } else if (path.endsWith('/Views')) {
          checks.add((
            ua: request.headers.value('user-agent'),
            auth: request.headers.value('x-emby-authorization'),
            proxied: request.uri.isAbsolute,
          ));
          value = {'Items': []};
        } else if (path == '/v1/models') {
          value = {
            'data': [
              {'id': 'demo-1'},
            ],
          };
        } else if (path == '/v1/chat/completions') {
          value = {
            'choices': [
              {
                'message': {
                  'content': jsonEncode({'0': '示例'}),
                },
              },
            ],
          };
        } else if (path.endsWith('/myjellyfinclient-servers-v1.json')) {
          davRequests.add((request.method, request.uri.isAbsolute));
          if (request.method == 'GET') {
            if (saved == null) {
              request.response.statusCode = 404;
            } else {
              request.response.headers.set('ETag', '"demo"');
              request.response.write(saved);
            }
          } else {
            expect(request.headers.value('If-None-Match'), '*');
            saved = body;
          }
        } else {
          request.response.statusCode = 404;
        }
        if (value != null) request.response.add(utf8.encode(jsonEncode(value)));
        await request.response.close();
      });
      final approvals = <String>[];
      final config = RemoteConfiguration(
        app,
        appleTv: false,
        device: const {'device': '客厅电视', 'version': '1.0.0', 'build': '1'},
        confirm: (message, _) async {
          approvals.add(message);
          return true;
        },
        cache: (kind) async => {
          'images': kind == 'images' ? 0 : 2345000,
          'translations': 123456,
        },
      );
      final host = await RemoteHost.bind(
        InternetAddress.loopbackIPv4,
        handle: config.handle,
        approve: (_) async => true,
        onConnected: () {},
        onClosed: config.close,
      );
      addTearDown(host.close);
      final browser = await Process.start('node', [
        'test/support/remote_browser.mjs',
      ]);
      addTearDown(() => browser.kill());
      browser.stdin.writeln(
        jsonEncode({
          'target': host.link.toString(),
          'media': 'http://127.0.0.1:${media.port}',
        }),
      );
      await browser.stdin.close();
      final errors = browser.stderr.transform(utf8.decoder).join();
      expect(await browser.exitCode, 0, reason: await errors);
      expect(requests, contains('/proxy/Users/AuthenticateByName'));
      expect(requests, contains('/proxy/emby/Users/AuthenticateByName'));
      expect(embyDevices, hasLength(2));
      expect(embyDevices.toSet(), hasLength(1));
      expect(app.servers.single.name, '家庭媒体库');
      expect(app.active?.userName, 'tester');
      expect(app.value('forwardSeconds'), 35);
      expect(app.api(app.active!).userAgent, 'TV/1.0 (Browser)');
      final auth = app.api(app.active!).authFields;
      expect(auth['Client'], 'Web Test');
      expect(auth['Device'], '客厅');
      expect(auth['Version'], '4.5.6');
      expect(checks.last.ua, 'TV/1.0 (Browser)');
      expect(
        checks.last.auth,
        app.api(app.active!).headers['X-Emby-Authorization'],
      );
      expect((await AiSettings(app).load()).single.model, 'demo-1');
      expect(saved, isNotNull);
      // The current route is used to fetch the backup. Its confirmed
      // incoming proxy is already in use for the restored server check.
      expect(davRequests, [('GET', true), ('PUT', true), ('GET', false)]);
      expect(checks.last.proxied, isTrue);
      expect(app.networkProxy.url, 'http://127.0.0.1:${media.port}');
      expect(app.networkProxy.enabled, isTrue);
      expect(saved, isNot(contains(app.networkProxy.url)));
      expect(saved, isNot(contains('synthetic-media-token')));
      expect(approvals, contains('允许从电视移除 {0} 个服务器连接？'));
      expect(approvals, contains('断开 Trakt 连接'));
      expect(fixture.polls, greaterThanOrEqualTo(2));
      expect(
        fixture.requests.map((r) => r.url.path),
        contains('/oauth/revoke'),
      );
      expect(app.trakt.account, isNull);
      expect(
        requests.where((path) => path == '/proxy/Users/AuthenticateByName'),
        hasLength(1),
      );
      expect(host.closed, isTrue);
      expect(
        app.preferences.get('settings'),
        isNot(contains('synthetic-media-token')),
      );
      expect(
        app.preferences.getKeys().map(app.preferences.get).join(),
        isNot(contains('test-secret')),
      );
    },
    skip: Platform.environment['JELLUME_PLAYWRIGHT'] == null
        ? 'Set JELLUME_PLAYWRIGHT for the local browser test'
        : false,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
