import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import '../core/http_transport.dart';
import '../core/models.dart';
import '../core/network_proxy.dart';
import 'trakt_progress.dart';

/// Public OAuth application identifier. Override with the development ID for local testing.
const traktClientId = String.fromEnvironment(
  'TRAKT_CLIENT_ID',
  defaultValue: 'ly76AIVk20y1K145HgKz7pooCwbW8Ld-JohsaBrm8CY',
);
const _redirect = String.fromEnvironment(
  'TRAKT_REDIRECT_URI',
  defaultValue: 'https://jellume.altriayu.uk/',
);

enum TraktFailure { denied, expired, unauthorized, unavailable, storage }

class TraktDeviceCode {
  final String code;
  final Uri verificationUrl;
  final DateTime expiresAt;
  const TraktDeviceCode(this.code, this.verificationUrl, this.expiresAt);
}

class _Token {
  final String access, refresh;
  final DateTime expires;
  const _Token(this.access, this.refresh, this.expires);

  factory _Token.parse(Json data, DateTime now) {
    final access = string(data['access_token']);
    final refresh = string(data['refresh_token']);
    final seconds = number(data['expires_in']).toInt();
    final issued = number(data['created_at']).toInt();
    if (access.isEmpty || refresh.isEmpty || seconds <= 0) {
      throw TraktFailure.unavailable;
    }
    final created = issued <= 0
        ? now
        : DateTime.fromMillisecondsSinceEpoch(issued * 1000, isUtc: true);
    return _Token(access, refresh, created.add(Duration(seconds: seconds)));
  }
}

class TraktAccount {
  final String uuid, username, clientId;
  final _Token _token;
  const TraktAccount._(this.uuid, this.username, this.clientId, this._token);

  String _encode() => jsonEncode({
    'client': clientId,
    'uuid': uuid,
    'username': username,
    'access': _token.access,
    'refresh': _token.refresh,
    'expires': _token.expires.millisecondsSinceEpoch,
  });

  factory TraktAccount._restore(String raw) {
    final data = object(jsonDecode(raw));
    final uuid = string(data['uuid']);
    final client = string(data['client']);
    final access = string(data['access']);
    final refresh = string(data['refresh']);
    if ([uuid, client, access, refresh].any((part) => part.isEmpty)) {
      throw TraktFailure.storage;
    }
    return TraktAccount._(
      uuid,
      string(data['username']),
      client,
      _Token(
        access,
        refresh,
        DateTime.fromMillisecondsSinceEpoch(
          data['expires'] as int,
          isUtc: true,
        ),
      ),
    );
  }
}

/// The media server, OAuth and playback requests never share headers or URLs.
class TraktApi {
  TraktApi(this._secure, {http.Client? client, this.now = DateTime.now})
    : _client = client ?? AppNetwork.client();

  static const _key = 'trakt.account.v1';
  final FlutterSecureStorage _secure;
  final http.Client _client;
  final DateTime Function() now;
  TraktAccount? _account;
  TraktAccount? get account => _account;
  final _lifetime = RequestScope();
  Future<void>? _refresh;
  bool requiresLogin = false;
  DateTime? _retryAt;
  DateTime? _nextWrite;
  int _generation = 0;
  Future<void> _writes = Future.value();

  Future<void> restore() async {
    final raw = await _secure.read(key: _key);
    if (raw != null) _account = TraktAccount._restore(raw);
  }

  Future<void> _persist(TraktAccount? value, {bool Function()? acceptLogin}) {
    final result = _writes
        .then((_) async {
          if (value == null) {
            await _secure.delete(key: _key);
          } else {
            if (acceptLogin != null && !acceptLogin()) return;
            await _secure.write(key: _key, value: value._encode());
            // Roll back inside the write queue, before another sign-in can
            // persist its token. A route can be popped during a Keychain write.
            if (acceptLogin != null && !acceptLogin()) {
              await _secure.delete(key: _key);
            }
          }
        })
        .catchError((Object _) => throw TraktFailure.storage);
    _writes = result.catchError((Object _) {});
    return result;
  }

  Future<Object?> _request(
    String path,
    String clientId,
    RequestScope scope, {
    Json? body,
    String? bearer,
    Map<String, String>? query,
  }) async {
    scope.check();
    _lifetime.check();
    final oauth = path.startsWith('/oauth/');
    final uri = Uri.https(
      oauth ? 'auth.trakt.tv' : 'api.trakt.tv',
      path,
      query,
    );
    if (!oauth && _retryAt?.isAfter(now()) == true) {
      throw const ApiException(429);
    }
    final data = await readHttpBytes(
      _client,
      uri,
      method: body == null ? 'GET' : 'POST',
      headers: {
        'Content-Type': 'application/json',
        'User-Agent': 'Jellume',
        'trakt-api-key': clientId,
        'trakt-api-version': '2',
        if (bearer != null && !oauth) 'Authorization': 'Bearer $bearer',
      },
      body: body == null ? null : jsonEncode(body),
      scope: scope,
      redirects: false,
      timeout: const Duration(seconds: 8),
      limit: oauth ? 64 * 1024 : 16 * 1024 * 1024,
      sizeError: 'Trakt response too large',
      addressError: 'Unexpected Trakt redirect',
      onResponse: (status, headers) {
        if (status != 429) return;
        final value = headers.entries
            .where((header) => header.key.toLowerCase() == 'retry-after')
            .firstOrNull
            ?.value;
        final retry = int.tryParse(value ?? '') ?? 10;
        _retryAt = now().add(Duration(seconds: retry.clamp(1, 86400)));
      },
    );
    scope.check();
    _lifetime.check();
    return data.isEmpty ? null : jsonDecode(utf8.decode(data));
  }

  Future<void> authorize({
    required String clientId,
    required RequestScope scope,
    required void Function(TraktDeviceCode) onCode,
  }) async {
    if (_account != null ||
        !RegExp(r'^[A-Za-z0-9_-]{10,128}$').hasMatch(clientId)) {
      throw TraktFailure.unavailable;
    }
    final generation = ++_generation;
    void check() {
      scope.check();
      _lifetime.check();
      if (generation != _generation) throw const Cancelled();
    }

    final issued = now();
    final data = object(
      await _request(
        '/oauth/device/code',
        clientId,
        scope,
        body: {'client_id': clientId},
      ),
    );
    check();
    final device = string(data['device_code']);
    final user = string(data['user_code']);
    final url = Uri.tryParse(string(data['verification_url']));
    final expires = issued.add(
      Duration(seconds: number(data['expires_in']).toInt()),
    );
    var interval = Duration(
      seconds: number(data['interval'], 5).ceil().clamp(1, 3600),
    );
    if (device.isEmpty ||
        user.isEmpty ||
        user.length > 32 ||
        url == null ||
        url.toString().length > 512 ||
        url.scheme != 'https' ||
        url.userInfo.isNotEmpty ||
        url.port != 443 ||
        !const {
          'auth.trakt.tv',
          'trakt.tv',
          'app.trakt.tv',
        }.contains(url.host) ||
        !expires.isAfter(now())) {
      throw TraktFailure.unavailable;
    }
    onCode(TraktDeviceCode(user, url, expires));
    while (expires.isAfter(now())) {
      final remaining = expires.difference(now());
      await scope.delay(interval < remaining ? interval : remaining);
      check();
      if (!expires.isAfter(now())) break;
      Json result;
      try {
        result = object(
          await _request(
            '/oauth/device/token',
            clientId,
            scope,
            body: {'client_id': clientId, 'code': device},
          ),
        );
      } on ApiException catch (error) {
        switch (error.status) {
          case 400:
            continue;
          case 429:
            interval += const Duration(seconds: 5);
            final backoff = _retryAt?.difference(now());
            if (backoff != null && backoff > interval) interval = backoff;
            continue;
          case 418:
            throw TraktFailure.denied;
          case 404 || 409 || 410:
            throw TraktFailure.expired;
          default:
            rethrow;
        }
      }
      check();
      final token = _Token.parse(result, now());
      final profile = object(
        await _request(
          '/users/settings',
          clientId,
          scope,
          bearer: token.access,
        ),
      );
      check();
      final info = object(profile['user']);
      final uuid = string(object(info['ids'])['uuid']);
      if (uuid.isEmpty) throw TraktFailure.unavailable;
      final next = TraktAccount._(
        uuid,
        string(info['username']),
        clientId,
        token,
      );
      await _persist(
        next,
        acceptLogin: () =>
            !scope.cancelled &&
            generation == _generation &&
            !_lifetime.cancelled,
      );
      check();
      requiresLogin = false;
      _account = next;
      return;
    }
    throw TraktFailure.expired;
  }

  // Refresh tokens rotate once. The refresh must outlive a single page's
  // cancellation, but it must never restore credentials after disconnect.
  Future<void> _rotate(TraktAccount expected) async {
    if (!identical(expected, _account)) return;
    final generation = _generation;
    try {
      final result = object(
        await _request(
          '/oauth/token',
          expected.clientId,
          _lifetime,
          body: {
            'client_id': expected.clientId,
            'refresh_token': expected._token.refresh,
            'grant_type': 'refresh_token',
            'redirect_uri': _redirect,
          },
        ),
      );
      if (generation != _generation) throw const Cancelled();
      final next = TraktAccount._(
        expected.uuid,
        expected.username,
        expected.clientId,
        _Token.parse(result, now()),
      );
      await _persist(next);
      if (generation != _generation) throw const Cancelled();
      _account = next;
    } on ApiException catch (e) {
      if (generation == _generation && (e.status == 400 || e.status == 401)) {
        requiresLogin = true;
        throw TraktFailure.unauthorized;
      }
      rethrow;
    }
  }

  Future<void> _renew(TraktAccount account) {
    final generation = _generation;
    return _refresh ??= _rotate(account).whenComplete(() {
      if (generation == _generation) _refresh = null;
    });
  }

  Future<Object?> _authorized(
    String path,
    RequestScope scope, {
    Map<String, String>? query,
    Json? body,
  }) async {
    final generation = _generation;
    TraktAccount current() {
      scope.check();
      _lifetime.check();
      if (generation != _generation || _account == null) {
        throw const Cancelled();
      }
      if (requiresLogin) throw TraktFailure.unauthorized;
      return _account!;
    }

    final account = current();
    if (!account._token.expires.isAfter(
      now().add(const Duration(minutes: 2)),
    )) {
      await _renew(account);
    }
    for (var attempt = 0; ; attempt++) {
      final user = current();
      if (body != null) {
        final wait = _nextWrite?.difference(now());
        if (wait != null && wait > Duration.zero) await scope.delay(wait);
        current();
        _nextWrite = now().add(const Duration(seconds: 1));
      }
      try {
        final result = await _request(
          path,
          user.clientId,
          scope,
          bearer: user._token.access,
          query: query,
          body: body,
        );
        current();
        return result;
      } on ApiException catch (error) {
        current();
        if (error.status != 401) rethrow;
        if (attempt > 0) {
          requiresLogin = true;
          throw TraktFailure.unauthorized;
        }
        await _renew(user);
      }
    }
  }

  Future<List<Json>> playback(RequestScope scope) async {
    final result = await _authorized(
      '/sync/playback',
      scope,
      query: {'extended': 'full'},
    );
    if (result is! List) throw TraktFailure.unavailable;
    return objects(result);
  }

  Future<List<Json>> recentHistory(
    RequestScope scope, {
    DateTime? through,
  }) async {
    const limit = 100;
    final history = <Json>[];
    DateTime? last;
    // The first page suffices for browsing. Before replaying offline events,
    // check later watches even if more than one page has accumulated.
    for (var page = 1; ; page++) {
      final result = await _authorized(
        '/users/me/history/',
        scope,
        query: {
          'extended': 'full',
          'limit': '$limit',
          if (page > 1) 'page': '$page',
        },
      );
      if (result is! List) throw TraktFailure.unavailable;
      final rows = objects(result);
      history.addAll(rows);
      if (through == null || result.length < limit) return history;
      final oldest = traktDate(rows.lastOrNull?['watched_at']);
      if (oldest == null || (last != null && !oldest.isBefore(last))) {
        throw TraktFailure.unavailable;
      }
      if (oldest.isBefore(through)) return history;
      last = oldest;
    }
  }

  /// A deferred stop would give an old watch the time of the next connection.
  /// Use one dated history entry after verifying it was not already accepted.
  Future<void> addWatch(
    TraktMedia media,
    DateTime watchedAt,
    RequestScope scope,
  ) async {
    final kind = '${media.type}s';
    final result = object(
      await _authorized(
        '/sync/history',
        scope,
        body: {
          kind: [
            {
              'ids': media.ids,
              'watched_at': watchedAt.toUtc().toIso8601String(),
            },
          ],
        },
      ),
    );
    final added = number(object(result['added'])[kind]);
    final updated = number(object(result['updated'])[kind]);
    if (added + updated != 1) throw TraktFailure.unavailable;
  }

  Future<Json> scrobble(String action, Json body, RequestScope scope) async =>
      object(await _authorized('/scrobble/$action', scope, body: body));

  Future<bool> disconnect() async {
    final old = _account;
    _generation++;
    _account = null;
    _refresh = null;
    try {
      await _persist(null);
    } catch (_) {
      _account = old;
      rethrow;
    }
    requiresLogin = false;
    if (old != null) {
      try {
        await _request(
          '/oauth/revoke',
          old.clientId,
          _lifetime,
          body: {'client_id': old.clientId, 'token': old._token.access},
        );
      } catch (_) {
        return false;
      }
    }
    return true;
  }

  void dispose() {
    _lifetime.cancel();
    _client.close();
  }
}
