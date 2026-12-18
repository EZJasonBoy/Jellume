import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/sync/trakt_api.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fixture_api.dart';

const testClientId = 'synthetic-app-id';
const credentialsKey = 'trakt.account.v1';
const sampleRuntime = Duration(hours: 1);

MediaItem movie({
  String id = 'movie',
  int tmdb = 101,
  int seconds = 0,
  DateTime? at,
  bool watched = false,
  int minutes = 60,
}) => MediaItem({
  'Id': id,
  'Type': 'Movie',
  'Name': 'Sample',
  'ProviderIds': {'Tmdb': tmdb.toString()},
  'RunTimeTicks': minutes * 600000000,
  'UserData': {
    'PlaybackPositionTicks': seconds * 10000000,
    'LastPlayedDate': ?at?.toIso8601String(),
    'Played': watched,
  },
});

Json paused(DateTime at, double progress, {int tmdb = 101, int minutes = 60}) =>
    {
      'type': 'movie',
      'movie': {
        'title': 'Sample',
        'ids': {'tmdb': tmdb},
        'runtime': minutes,
      },
      'progress': progress,
      'paused_at': at.toIso8601String(),
    };

Json watchedAt(DateTime at) => {
  'type': 'movie',
  'movie': {
    'ids': {'tmdb': 101},
  },
  'watched_at': at.toIso8601String(),
};

http.Response response(Object value, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(value)),
  status,
  headers: {'content-type': 'application/json'},
);

class _TraktTestApp extends AppState {
  final FixtureApi library;
  _TraktTestApp(
    super.preferences, {
    required this.library,
    required super.secure,
    required super.traktApi,
    super.supportsNetworkProxy,
  });

  @override
  MediaApi api(Server server) =>
      identical(server, fixtureServer) ? library : super.api(server);

  @override
  void dispose() {
    library.close();
    super.dispose();
  }
}

class TraktFixture {
  DateTime now = DateTime.utc(2026, 10, 2, 16);
  final requests = <http.Request>[];
  final playback = <Json>[], history = <Json>[];
  Future<http.Response?> Function(http.Request request)? intercept;
  final secure = const FlutterSecureStorage();
  int polls = 0;
  String clientId = testClientId;
  bool online = true;
  Iterable<http.Request> get scrobbles =>
      requests.where((r) => r.url.path.startsWith('/scrobble/'));

  String credentials({bool expired = false}) => jsonEncode({
    'client': clientId,
    'uuid': 'synthetic-uuid',
    'username': 'Test account',
    'access': 'synthetic-access',
    'refresh': 'synthetic-refresh',
    'expires': now.add(Duration(days: expired ? -1 : 2)).millisecondsSinceEpoch,
  });

  void seed({bool linked = true, bool expired = false}) {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({
      if (linked) credentialsKey: credentials(expired: expired),
    });
  }

  TraktApi api() => TraktApi(secure, client: MockClient(send), now: () => now);

  Future<AppState> app({
    bool enabled = true,
    FixtureApi? library,
    bool supportsNetworkProxy = false,
  }) async {
    final app =
        _TraktTestApp(
            await SharedPreferences.getInstance(),
            library: library ?? FixtureApi(),
            supportsNetworkProxy: supportsNetworkProxy,
            secure: secure,
            traktApi: api(),
          )
          ..servers = [fixtureServer]
          ..activeId = fixtureServer.id;
    await app.trakt.load();
    if (enabled && app.trakt.account != null) {
      await app.trakt.configure(enabled: true);
    }
    return app;
  }

  Future<http.Response> send(http.Request request) async {
    requests.add(request);
    if (!online) throw http.ClientException('offline');
    final custom = await intercept?.call(request);
    if (custom != null) return custom;
    switch (request.url.path) {
      case '/oauth/device/code':
        return response({
          'device_code': 'private-device-token',
          'user_code': 'ABCD1234',
          'verification_url': 'https://trakt.tv/activate',
          'expires_in': 600,
          'interval': 1,
        });
      case '/oauth/device/token':
        if (polls++ == 0) return response({}, 400);
        return response({
          'access_token': 'synthetic-access',
          'refresh_token': 'synthetic-refresh',
          'expires_in': 86400,
        });
      case '/oauth/token':
        return response({
          'access_token': 'renewed-access',
          'refresh_token': 'renewed-refresh',
          'expires_in': 86400,
        });
      case '/users/settings':
        return response({
          'user': {
            'username': 'Test account',
            'ids': {'uuid': 'synthetic-uuid'},
          },
        });
      case '/sync/playback':
        return response(playback);
      case '/users/me/history/':
        final page = int.parse(request.url.queryParameters['page'] ?? '1');
        return response(history.skip((page - 1) * 100).take(100).toList());
      case '/sync/history':
        final entry = jsonDecode(request.body)['movies'].single;
        history.insert(0, watchedAt(DateTime.parse(entry['watched_at'])));
        return response({
          'added': {'movies': 1},
        });
      case '/oauth/revoke':
        return http.Response('', 200);
      case '/scrobble/start':
      case '/scrobble/pause':
      case '/scrobble/stop':
        final percent = jsonDecode(request.body)['progress'] as num;
        final action = request.url.pathSegments.last;
        if (action == 'stop' && percent < 1) return response({}, 422);
        final watched = action == 'stop' && percent >= 80;
        playback.clear();
        if (watched) {
          history.add(watchedAt(now));
        } else if (action != 'start') {
          playback.add(paused(now, percent.toDouble()));
        }
        return response({
          'action': watched
              ? 'scrobble'
              : action == 'stop'
              ? 'pause'
              : action,
          'progress': percent,
        }, 201);
      default:
        throw StateError('Unexpected path ${request.url.path}');
    }
  }
}
