import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/ai_service.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/network_policy.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/player/danmaku.dart';
import 'package:jellume/sync/backup_coordinator.dart';
import 'package:jellume/sync/server_sync.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('HTTP accepts only strict private and loopback IP literals', () {
    for (final host in [
      '127.0.0.2',
      '10.255.0.1',
      '172.16.0.1',
      '172.31.255.255',
      '192.168.1.1',
      '::1',
      '0:0:0:0:0:0:0:1',
      'fc00::1',
      'FDFF::A',
    ]) {
      expect(isAllowedHttpHost(host), isTrue, reason: host);
      final endpoint = Uri(scheme: 'http', host: host, path: '/proxy');
      checkHttpPolicy(endpoint);
      expect(
        normalizeAddress(endpoint.toString()),
        Uri.parse(endpoint.toString()),
      );
    }
    for (final host in [
      '',
      'localhost',
      'localhost.',
      'router.local',
      '10.0.0.1.example',
      '127.1',
      '2130706433',
      '0177.0.0.1',
      '127.0.0.01',
      '0x7f.0.0.1',
      '0x7f000001',
      '192.168.+1.1',
      '10.0.0.256',
      '192.168.0.1.',
      '100.64.0.1',
      '169.254.0.1',
      '192.0.2.1',
      '203.0.113.2',
      '::',
      '::ffff:127.0.0.1',
      '::ffff:7f00:1',
      'fc00::1%25en0',
      'fe80::1',
      'ff02::1',
      '2001:db8::1',
      'fd00:::1',
      'fc00::0::1',
    ]) {
      expect(isAllowedHttpHost(host), isFalse, reason: host);
    }
    checkHttpPolicy(Uri.parse('https://example.invalid'));
    expect(
      () => checkHttpPolicy(Uri.parse('http://localhost')),
      throwsFormatException,
    );
  });

  test('every address entry rejects disguised hosts before normalization', () {
    final service = DanmakuService();
    addTearDown(service.close);
    for (final value in [
      'http://%31%30.0.0.1',
      'http://127%2e0.0.1',
      'http://@127.0.0.1',
      r'http://127.0.0.1\@public.invalid',
      'HTTP://public.invalid/proxy',
      'http://localhost:8096',
    ]) {
      expect(
        () => normalizeAddress(value),
        throwsFormatException,
        reason: value,
      );
      expect(() => service.api(value, 'search'), throwsFormatException);
      expect(() => syncAddress(value), throwsFormatException);
      expect(
        () => validateServers([
          {...fixtureServer.toJson(), 'address': value},
        ]),
        throwsFormatException,
      );
    }
  });

  test(
    'only valid explicit media addresses can request a per-server exception',
    () {
      expect(mediaServerAddress('server.invalid:8096/proxy').scheme, 'https');
      for (final address in [
        'http://media.example.net:8096/prefix',
        'HTTP://localhost',
        'http://192.0.2.42',
        'http://[2001:db8::123]:8096',
        'http://nas.local',
      ]) {
        expect(mediaServerAddress(address).scheme, 'http');
        expect(() => normalizeAddress(address), throwsFormatException);
        expect(() => syncAddress(address), throwsFormatException);
        expect(
          () => AiService('test', address, '', 'model').endpoint('models'),
          throwsFormatException,
        );
      }
      for (final address in [
        'http://%31%30.0.0.1',
        'http://127%2e0.0.1',
        'http://@127.0.0.1',
        r'http://example.net\@attacker.invalid',
        'http://user:password@public.invalid',
        'http://not valid/path',
        'http://example.net:0',
        'http://example.net:65536',
        'http://example.net/path?api_key=token',
        'http://example.net/path#fragment',
        'http://0x7f000001',
        'http://127.1',
        'http://127.0.0.01',
        'http://256.0.0.1',
        'http://[fe80::1%25en0]',
      ]) {
        expect(
          () => mediaServerAddress(address),
          throwsFormatException,
          reason: address,
        );
        final saved = Server.fromStorage({
          ...fixtureServer.toJson(),
          'address': address,
        });
        expect(saved.approveHttp, throwsFormatException, reason: address);
      }
    },
  );

  test(
    'AI uses literal loopback without a key and migrates old localhost offline',
    () {
      for (final host in ['127.0.0.2', '[::1]']) {
        final url = 'http://$host/v1';
        expect(
          AiService('local', url, '', 'm').endpoint('models').path,
          '/v1/models',
        );
        expect(
          () => AiService('local', url, 'key', 'm').endpoint('models'),
          throwsFormatException,
        );
      }
      for (final host in ['localhost', '10.0.0.1', '127.1', '[fd00::1]']) {
        expect(
          () => AiService('local', 'http://$host', '', 'm').endpoint('models'),
          throwsFormatException,
        );
      }
      final list = AiBackup.parseServices([
        const AiService(
          'legacy',
          'HTTP://Localhost:8888/proxy/v1',
          '',
          'm',
        ).toJson(),
        const AiService(
          'second',
          'https://example.invalid',
          'key',
          'm',
        ).toJson(),
      ]);
      expect(list.first.url, 'http://127.0.0.1:8888/proxy/v1');
      expect(list.last.key, 'key');
    },
  );

  test(
    'only local per-account consent survives reload, never backup or import',
    () async {
      final old = {
        ...fixtureServer.toJson(),
        'id': 'blocked',
        'address': 'http://public.invalid/proxy',
        'httpApproved': true,
      };
      FlutterSecureStorage.setMockInitialValues({
        'servers': jsonEncode([old, fixtureServer.toJson()]),
      });
      SharedPreferences.setMockInitialValues({'activeServer': 'blocked'});
      final app = AppState(await SharedPreferences.getInstance());
      addTearDown(app.dispose);
      await app.load();
      expect(app.active, isNull);
      await expectLater(
        app.setSetting('danmakuApiUrl', 'http://localhost'),
        throwsFormatException,
      );
      expect(app.text('danmakuApiUrl'), isEmpty);
      final legacy = app.servers.first;
      expect(legacy.needsHttpConsent, isTrue);
      final approved = legacy.approveHttp();
      final local = approved.toStorageJson();
      expect(approved.toJson(), isNot(contains('httpApprovedFor')));
      expect(Server.fromJson(local).needsHttpConsent, isTrue);
      expect(Server.fromStorage(local).hasHttpException, isTrue);
      expect(
        Server.fromStorage(approved.revokeHttp().toStorageJson())
            .needsHttpConsent,
        isTrue,
      );
      for (final edit in [
        {'address': 'http://second.invalid/proxy'},
        {'address': 'http://public.invalid:8096/proxy'},
        {'address': 'http://public.invalid/other'},
        {'protocol': 'emby'},
        {'userId': 'different-user'},
        {'id': 'copied'},
      ]) {
        expect(
          Server.fromStorage({...local, ...edit}).needsHttpConsent,
          isTrue,
        );
      }
      await app.saveServers([approved, app.servers.last]);
      await app.load();
      expect(app.active?.hasHttpException, isTrue);
      expect(legacy.toStorageJson(), isNot(contains('httpApproved')));
      expect(legacy.token, fixtureServer.token);
      await app.select(app.servers.last);
      expect(app.active?.id, fixtureServer.id);
      const secret = 'synthetic-passphrase';
      final snapshot = await decryptSnapshot(
        await encryptSnapshot(app.servers, secret),
        secret,
      );
      final plan = planImport(app.servers, snapshot.servers);
      final preview = RestorePreview(plan, planSettingsImport({}, null), null);
      expect(plan.updated, 2);
      expect(preview.hasBlockedHttp, isTrue);
      expect(preview.httpDestinations, isEmpty);
      expect(plan.servers.first.needsHttpConsent, isTrue);
      expect(plan.servers.first.address, legacy.address);
      final failures = await checkRestoredSessions([
        plan.servers.first,
      ], RequestScope());
      expect(
        failures.values.single,
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          mediaHttpConsentMessage,
        ),
      );
      expect(planImport(app.servers, [fixtureServer]).retained, 1);
    },
  );
}
