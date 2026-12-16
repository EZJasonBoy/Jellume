import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/sync/trakt_api.dart';

import 'support/trakt_fixture.dart';
import 'support/trakt_widgets.dart';

class _DelayedStorage implements FlutterSecureStorage {
  final release = Completer<void>();
  bool written = false;

  @override
  dynamic noSuchMethod(Invocation call) {
    if (call.memberName == #write) {
      written = true;
      return release.future;
    }
    if (call.memberName == #delete) {
      written = false;
      return Future<void>.value();
    }
    return super.noSuchMethod(call);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'cancel during secure storage cannot leave an abandoned login after a second attempt',
    (tester) async {
      final server = TraktFixture()..polls = 1;
      final secure = _DelayedStorage();
      final api = TraktApi(secure, client: MockClient(server.send));
      addTearDown(api.dispose);
      Future<void> pending(RequestScope scope) => expectLater(
        api.authorize(clientId: testClientId, scope: scope, onCode: (_) {}),
        throwsA(isA<Cancelled>()),
      );
      final first = RequestScope(), second = RequestScope();
      final original = pending(first);
      await advance(tester, Duration.zero);
      await advance(tester, const Duration(seconds: 1));
      expect(secure.written, isTrue);
      first.cancel();
      final retry = pending(second);
      await advance(tester, Duration.zero);
      second.cancel();
      secure.release.complete();
      await advance(tester, Duration.zero);
      await Future.wait([original, retry]);
      expect(api.account, isNull);
      expect(secure.written, isFalse);
    },
  );

  testWidgets(
    'device code polls at the specified interval and only persists tokens after approval',
    (tester) async {
      final server = TraktFixture()..seed(linked: false);
      final api = server.api();
      addTearDown(api.dispose);
      TraktDeviceCode? display;
      final connected = api.authorize(
        clientId: testClientId,
        scope: RequestScope(),
        onCode: (code) => display = code,
      );
      await advance(tester, Duration.zero);
      expect(display!.code, 'ABCD1234');
      expect(display!.verificationUrl.toString(), 'https://trakt.tv/activate');
      expect(await server.secure.read(key: credentialsKey), isNull);
      await advance(tester, const Duration(milliseconds: 999));
      expect(server.polls, 0);
      await advance(tester, const Duration(milliseconds: 1));
      expect(server.polls, 1);
      expect(api.account, isNull);
      await advance(tester, const Duration(seconds: 1));
      await connected;
      expect(api.account!.username, 'Test account');
      for (final request in server.requests) {
        expect(request.url.scheme, 'https');
        expect(request.url.query, isEmpty);
        expect(request.headers['trakt-api-version'], '2');
        expect(request.headers['trakt-api-key'], testClientId);
        expect(
          request.headers.keys.where(
            (name) => name.toLowerCase().contains('emby'),
          ),
          isEmpty,
        );
        expect(request.followRedirects, isFalse);
        if (request.url.path.startsWith('/oauth')) {
          expect(request.url.host, 'auth.trakt.tv');
          expect(request.headers['authorization'], isNull);
          expect(jsonDecode(request.body), {
            'client_id': testClientId,
            if (request.url.path.endsWith('token'))
              'code': 'private-device-token',
          });
        } else {
          expect(request.url.host, 'api.trakt.tv');
          expect(request.headers['authorization'], 'Bearer synthetic-access');
        }
      }
      final restored = server.api();
      addTearDown(restored.dispose);
      await restored.restore();
      expect(restored.account!.uuid, api.account!.uuid);
      expect(await tester.runAsync(restored.disconnect), isTrue);
      expect(server.requests.last.url.path, '/oauth/revoke');
      expect(await server.secure.read(key: credentialsKey), isNull);
    },
  );

  testWidgets(
    'cancelling device polling is immediate and prevents future requests',
    (tester) async {
      final server = TraktFixture()..seed(linked: false);
      final api = server.api();
      addTearDown(api.dispose);
      final scope = RequestScope();
      final result = expectLater(
        api.authorize(clientId: testClientId, scope: scope, onCode: (_) {}),
        throwsA(isA<Cancelled>()),
      );
      await advance(tester, Duration.zero);
      scope.cancel();
      await advance(tester, Duration.zero);
      await result;
      await advance(tester, const Duration(minutes: 12));
      expect(server.requests, hasLength(1));
      expect(api.account, isNull);
    },
  );

  for (final entry in {
    418: TraktFailure.denied,
    410: TraktFailure.expired,
  }.entries) {
    testWidgets(
      'authorization error ${entry.key} exits without storing tokens',
      (tester) async {
        final server = TraktFixture()
          ..seed(linked: false)
          ..intercept = (r) async =>
              r.url.path.endsWith('token') ? response({}, entry.key) : null;
        final api = server.api();
        addTearDown(api.dispose);
        final result = expectLater(
          api.authorize(
            clientId: testClientId,
            scope: RequestScope(),
            onCode: (_) {},
          ),
          throwsA(entry.value),
        );
        await advance(tester, Duration.zero);
        await advance(tester, const Duration(seconds: 1));
        await result;
        expect(await server.secure.read(key: credentialsKey), isNull);
      },
    );
  }

  testWidgets('device polling respects Retry-After and backs off on 429', (
    tester,
  ) async {
    final server = TraktFixture()..seed(linked: false);
    var attempts = 0;
    server.intercept = (r) async {
      if (r.url.path.endsWith('token') && attempts++ == 0) {
        return http.Response('', 429, headers: {'Retry-After': '11'});
      }
      return null;
    };
    final api = server.api();
    addTearDown(api.dispose);
    final scope = RequestScope();
    final done = expectLater(
      api.authorize(clientId: testClientId, scope: scope, onCode: (_) {}),
      throwsA(isA<Cancelled>()),
    );
    await advance(tester, Duration.zero);
    await advance(tester, const Duration(seconds: 1));
    expect(attempts, 1);
    await advance(tester, const Duration(seconds: 10));
    expect(attempts, 1);
    await advance(tester, const Duration(seconds: 1));
    expect(attempts, 2);
    scope.cancel();
    await advance(tester, Duration.zero);
    await done;
  });

  test(
    'rejects untrusted activation links before exposing a user code',
    () async {
      final server = TraktFixture()..seed(linked: false);
      final api = server.api();
      addTearDown(api.dispose);
      for (final url in [
        'https://trakt.tv.example.org',
        'http://trakt.tv/activate',
        'https://other@trakt.tv/',
        'https://trakt.tv:8080/',
      ]) {
        server.intercept = (_) async => response({
          'device_code': 'private',
          'user_code': 'short',
          'verification_url': url,
          'expires_in': 600,
        });
        await expectLater(
          api.authorize(
            clientId: testClientId,
            scope: RequestScope(),
            onCode: (_) => fail('Untrusted activation link'),
          ),
          throwsA(TraktFailure.unavailable),
        );
      }
    },
  );

  test(
    'authenticated requests reject redirects and honor API cooldown',
    () async {
      final server = TraktFixture()..seed();
      final api = server.api();
      addTearDown(api.dispose);
      await api.restore();
      server.intercept = (r) async => http.Response(
        '',
        302,
        headers: {'location': 'https://other.invalid/'},
      );
      await expectLater(api.playback(RequestScope()), throwsFormatException);
      expect(server.requests.single.url.host, 'api.trakt.tv');
      server.intercept = (_) async =>
          http.Response('', 429, headers: {'retry-after': '12'});
      await expectLater(
        api.playback(RequestScope()),
        throwsA(isA<ApiException>()),
      );
      server.intercept = null;
      await expectLater(
        api.playback(RequestScope()),
        throwsA(isA<ApiException>()),
      );
      expect(server.requests, hasLength(2));
      server.now = server.now.add(const Duration(seconds: 12));
      expect(await api.playback(RequestScope()), isEmpty);
      expect(server.requests, hasLength(3));
    },
  );

  test('concurrent expiry rotates a refresh token only once, even if one caller cancels', () async {
    final server = TraktFixture()..seed(expired: true);
    final wait = Completer<void>();
    final started = Completer<void>();
    server.intercept = (r) async {
      if (r.url.path == '/oauth/token') {
        started.complete();
        await wait.future;
      }
      return null;
    };
    final api = server.api();
    addTearDown(api.dispose);
    await api.restore();
    final scope = RequestScope();
    final first = expectLater(api.playback(scope), throwsA(isA<Cancelled>()));
    final second = api.recentHistory(RequestScope());
    await started.future;
    scope.cancel();
    wait.complete();
    await first;
    expect(await second, isEmpty);
    expect(server.requests, hasLength(2));
    final body = jsonDecode(server.requests.first.body);
    expect(body['refresh_token'], 'synthetic-refresh');
    expect(body['grant_type'], 'refresh_token');
    expect(body.containsKey('client_secret'), isFalse);
    expect(
      server.requests.last.headers['authorization'],
      'Bearer renewed-access',
    );
    expect(
      await server.secure.read(key: credentialsKey),
      contains('renewed-refresh'),
    );
  });

  test('a late refresh cannot recreate the account after disconnect', () async {
    final server = TraktFixture()..seed(expired: true);
    final wait = Completer<void>(), started = Completer<void>();
    server.intercept = (r) async {
      if (r.url.path == '/oauth/token') {
        started.complete();
        await wait.future;
      }
      return null;
    };
    final api = server.api();
    addTearDown(api.dispose);
    await api.restore();
    final result = expectLater(
      api.playback(RequestScope()),
      throwsA(isA<Cancelled>()),
    );
    await started.future;
    await api.disconnect();
    wait.complete();
    await result;
    expect(api.account, isNull);
    expect(await server.secure.read(key: credentialsKey), isNull);
  });

  test(
    'refresh denial requires a new sign-in and cannot create a refresh loop',
    () async {
      final server = TraktFixture()
        ..seed(expired: true)
        ..intercept = (_) async => response({}, 400);
      final api = server.api();
      addTearDown(api.dispose);
      await api.restore();
      for (var i = 0; i < 2; i++) {
        await expectLater(
          api.playback(RequestScope()),
          throwsA(TraktFailure.unauthorized),
        );
      }
      expect(server.requests, hasLength(1));
      expect(api.requiresLogin, isTrue);
    },
  );
}
