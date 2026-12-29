import 'dart:isolate';
import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;

import '../core/ai_service.dart';
import '../core/api.dart';
import '../core/client_identity.dart';
import '../core/models.dart';
import '../core/network_policy.dart';
import '../core/network_proxy.dart';
import '../core/playback_quality.dart';

const syncFormat = 'myjellyfinclient-servers';
const syncLimit = 2 * 1024 * 1024;
final _aad = utf8.encode('$syncFormat:1');
final _controlChars = RegExp(r'[\x00-\x1f\x7f]');
const _forbiddenKeys = {'__proto__', 'constructor', 'prototype'};
const _intSettings = {
  'accentColor',
  defaultModuleSetting,
  'playerCacheSizeMB',
  forwardCacheSetting,
  backCacheSetting,
  tvForwardCacheSetting,
  tvBackCacheSetting,
};
final _settingRanges = <String, (num, num)>{
  'accentColor': (0, 0xffffffff),
  defaultModuleSetting: (
    AppModule.homeId,
    AppModule.values.map((module) => module.id).reduce(max),
  ),
  'previewTimePercent': (0, 100),
  'rewindSeconds': (1, 3600),
  'forwardSeconds': (1, 3600),
  'playerCacheSizeMB': (1, 8192),
  forwardCacheSetting: (1, 8192),
  backCacheSetting: (1, 8192),
  tvForwardCacheSetting: (1, 8192),
  tvBackCacheSetting: (1, 8192),
  'autoHideControlsSeconds': (0, 3600),
  'swipeSeekSecondsPerScreen': (1, 3600),
  'longPressLeftRate': (0.1, 10.0),
  'longPressRightRate': (0.1, 10.0),
  'danmakuOpacity': (0.0, 1.0),
  'danmakuFontSize': (8, 200),
  'danmakuArea': (0.1, 1.0),
  'danmakuDuration': (1, 120),
  'danmakuOffset': (-3600, 3600),
};

class SyncSnapshot {
  final List<Server> servers;
  final Json? settings;
  final AiBackup? ai;
  final NetworkProxy? proxy;
  const SyncSnapshot({
    required this.servers,
    this.settings,
    this.ai,
    this.proxy,
  });
}

Json validateSettings(Object? value) {
  if (value is! Map || value.length > 256) {
    throw const FormatException('同步设置无效');
  }
  for (final key in value.keys) {
    if (key is! String || _forbiddenKeys.contains(key)) {
      throw const FormatException('同步设置无效');
    }
  }
  final result = <String, dynamic>{};
  for (final key in value.keys.cast<String>()) {
    if (defaultAppSettings.containsKey(key)) {
      result[key] = _validateSetting(key, value[key]);
    }
  }
  return result;
}

Object _validateSetting(String key, Object? raw) {
  final fallback = defaultAppSettings[key];
  final field = IdentityField.byKey[key];
  if (field != null) {
    return field.normalize(raw) ?? (throw const FormatException('同步设置无效'));
  }
  if (key == defaultWifiBitrateSetting ||
      key == defaultCellularBitrateSetting) {
    if (raw is! int || (raw != 0 && !fixedPlaybackBitrates.contains(raw))) {
      throw const FormatException('同步设置无效');
    }
    return raw;
  } else if (fallback is bool) {
    if (raw is! bool) throw const FormatException('同步设置无效');
    return raw;
  } else if (fallback is String) {
    final max = key == 'danmakuApiUrl' ? 8192 : 128;
    if (raw is! String || raw.length > max || _controlChars.hasMatch(raw)) {
      throw const FormatException('同步设置无效');
    }
    return raw;
  } else if (fallback is num) {
    if (raw is! num || !raw.isFinite) {
      throw const FormatException('同步设置无效');
    }
    final range = _settingRanges[key];
    if (range != null && (raw < range.$1 || raw > range.$2)) {
      throw const FormatException('同步设置无效');
    }
    if (_intSettings.contains(key)) {
      if (raw != raw.truncate()) throw const FormatException('同步设置无效');
      return raw.toInt();
    } else {
      return fallback is double ? raw.toDouble() : raw;
    }
  }
  throw const FormatException('同步设置无效');
}

Json exportSettings(Json current) {
  final exported = <String, dynamic>{...defaultAppSettings};
  for (final key in defaultAppSettings.keys) {
    if (!current.containsKey(key)) continue;
    try {
      exported[key] = _validateSetting(key, current[key]);
    } on FormatException {
      // Fall back to default for damaged local values instead of blocking backup.
    }
  }
  return exported;
}

typedef SettingsImportPlan = ({
  Json settings,
  int total,
  int changed,
  bool included,
});

SettingsImportPlan planSettingsImport(Json local, Json? incoming) {
  final base = exportSettings(local);
  if (local['tvSkia'] == true) base['tvSkia'] = true;
  if (incoming == null) {
    return (settings: base, total: 0, changed: 0, included: false);
  }
  final validated = validateSettings(incoming);
  migrateCacheSettings(validated);
  final merged = <String, dynamic>{...base, ...validated};
  var changed = 0;
  for (final key in defaultAppSettings.keys) {
    if (base[key] != merged[key]) changed++;
  }
  return (
    settings: merged,
    total: validated.length,
    changed: changed,
    included: true,
  );
}

List<Server> validateServers(Object? value) =>
    _validateServers(value, preserveBlocked: false);

List<Server> _validateServers(Object? value, {required bool preserveBlocked}) {
  if (value is! List || value.length > 1000) {
    throw const FormatException('同步服务器列表无效或过大');
  }
  final ids = <String>{};
  String text(Json row, String key, int max) {
    final v = row[key];
    if (v is! String ||
        v.trim().isEmpty ||
        v.length > max ||
        RegExp(r'[\x00-\x1f\x7f]').hasMatch(v)) {
      throw const FormatException('同步文件包含无效字段');
    }
    return v;
  }

  return value.map((entry) {
    final row = object(entry);
    final protocol = text(row, 'protocol', 30);
    if (!['emby', 'jellyfin'].contains(protocol)) {
      throw const FormatException('同步文件包含不支持的服务器类型');
    }
    final address = text(row, 'address', 8192);
    // Keep the exact spelling of a blocked host. Uri normalization can turn
    // escaped digits into an otherwise allowed address.
    final blocked = preserveBlocked && isBlockedHttpAddress(address);
    final normalized = blocked
        ? parseStoredAddress(address)
        : normalizeAddress(address);
    final id = text(row, 'id', 128), device = text(row, 'deviceId', 128);
    if (!RegExp(r'^[a-zA-Z0-9._-]{1,128}$').hasMatch(id) ||
        !RegExp(r'^[a-zA-Z0-9._-]{1,128}$').hasMatch(device) ||
        ['__proto__', 'constructor', 'prototype'].contains(id) ||
        !ids.add(id)) {
      throw const FormatException('同步文件包含无效或重复身份');
    }
    if (row['authorizationOnly'] != null && row['authorizationOnly'] is! bool) {
      throw const FormatException('同步鉴权方式无效');
    }
    return Server(
      id: id,
      name: text(row, 'name', 8192),
      address: blocked ? address : normalized.toString(),
      needsHttpConsent: blocked,
      protocol: protocol,
      userId: text(row, 'userId', 1024),
      userName: row['userName'] == null ? '' : text(row, 'userName', 1024),
      token: text(row, 'token', 16384),
      deviceId: device,
      authorizationOnly: row['authorizationOnly'] == true,
      version: row['version'] == null ? '' : text(row, 'version', 1024),
      remoteServerId: row['remoteServerId'] == null
          ? ''
          : text(row, 'remoteServerId', 1024),
      clientName: row['clientName'] == null
          ? ''
          : text(row, 'clientName', 1024),
    );
  }).toList();
}

Future<SecretKey> _key(String passphrase, List<int> salt) {
  if (passphrase.length < 10 ||
      passphrase.length > 1024 ||
      passphrase.trim().isEmpty) {
    throw const FormatException('加密口令须为 10–1024 个字符');
  }
  return Pbkdf2(
    macAlgorithm: Hmac.sha256(),
    iterations: 600000,
    bits: 256,
  ).deriveKey(secretKey: SecretKey(utf8.encode(passphrase)), nonce: salt);
}

Future<String> encryptSnapshot(
  List<Server> servers,
  String passphrase, {
  Json? settings,
  AiBackup? ai,
  NetworkProxy? proxy,
}) => Isolate.run(
  () => _encryptSnapshot(
    servers,
    passphrase,
    settings: settings,
    ai: ai,
    proxy: proxy,
  ),
);

Future<String> _encryptSnapshot(
  List<Server> servers,
  String passphrase, {
  Json? settings,
  AiBackup? ai,
  NetworkProxy? proxy,
}) async {
  _validateServers(
    servers.map((s) => s.toJson()).toList(),
    preserveBlocked: true,
  );
  final validatedSettings = settings == null
      ? null
      : validateSettings(settings);
  final payload = utf8.encode(
    jsonEncode({
      'format': syncFormat,
      'version': 1,
      'servers': servers.map((s) => s.toJson()).toList(),
      'settings': ?validatedSettings,
      'ai': ?ai,
      'networkProxy': ?proxy,
    }),
  );
  if (payload.length > syncLimit ~/ 2) throw const FormatException('同步配置过大');
  final random = Random.secure();
  final salt = List.generate(16, (_) => random.nextInt(256));
  final nonce = List.generate(12, (_) => random.nextInt(256));
  final box = await AesGcm.with256bits().encrypt(
    payload,
    secretKey: await _key(passphrase, salt),
    nonce: nonce,
    aad: _aad,
  );
  return jsonEncode({
    'format': syncFormat,
    'version': 1,
    'algorithm': 'PBKDF2-SHA256/AES-256-GCM',
    'iterations': 600000,
    'salt': base64Encode(salt),
    'iv': base64Encode(nonce),
    'ciphertext': base64Encode([...box.cipherText, ...box.mac.bytes]),
  });
}

Future<SyncSnapshot> decryptSnapshot(String input, String passphrase) =>
    Isolate.run(() => _decryptSnapshot(input, passphrase));

Future<SyncSnapshot> _decryptSnapshot(String input, String passphrase) async {
  if (utf8.encode(input).length > syncLimit) {
    throw const FormatException('同步配置过大');
  }
  final j = object(jsonDecode(input));
  if (j['format'] != syncFormat ||
      j['version'] != 1 ||
      j['algorithm'] != 'PBKDF2-SHA256/AES-256-GCM' ||
      j['iterations'] != 600000) {
    throw const FormatException('不支持此同步格式或版本');
  }
  final salt = base64Decode(string(j['salt']));
  final iv = base64Decode(string(j['iv']));
  final ciphertext = base64Decode(string(j['ciphertext']));
  if (salt.length != 16 ||
      iv.length != 12 ||
      ciphertext.length < 16 ||
      ciphertext.length > syncLimit ~/ 2 + 16) {
    throw const FormatException('同步密文格式无效');
  }
  List<int> plaintext;
  try {
    plaintext = await AesGcm.with256bits().decrypt(
      SecretBox(
        ciphertext.sublist(0, ciphertext.length - 16),
        nonce: iv,
        mac: Mac(ciphertext.sublist(ciphertext.length - 16)),
      ),
      secretKey: await _key(passphrase, salt),
      aad: _aad,
    );
  } catch (_) {
    throw const FormatException('无法解密配置：口令不正确或文件已损坏');
  }
  final payload = object(jsonDecode(utf8.decode(plaintext)));
  if (payload['format'] != syncFormat || payload['version'] != 1) {
    throw const FormatException('同步配置版本无效');
  }
  final servers = _validateServers(payload['servers'], preserveBlocked: true);
  final rawSettings = payload['settings'];
  final settings = rawSettings == null ? null : validateSettings(rawSettings);
  return SyncSnapshot(
    servers: servers,
    settings: settings,
    ai: payload.containsKey('ai') ? AiBackup.fromJson(payload['ai']) : null,
    proxy: payload.containsKey('networkProxy')
        ? NetworkProxy.fromJson(payload['networkProxy'])
        : null,
  );
}

typedef ImportPlan = ({
  List<Server> servers,
  int added,
  int updated,
  int retained,
});

ImportPlan planImport(List<Server> local, List<Server> incoming) {
  (String, String, String) key(Server s) => (
    s.protocol,
    isBlockedHttpAddress(s.address)
        ? s.address
        : normalizeAddress(s.address).toString(),
    s.userId,
  );
  final byId = <String, Server>{};
  final byIdentity = <(String, String, String), Set<Server>>{};
  for (final server in local) {
    byId[server.id] = server;
    (byIdentity[key(server)] ??= <Server>{}).add(server);
  }
  final claimed = <String>{};
  var added = 0, updated = 0;
  final next = incoming.map((remote) {
    final identity = key(remote);
    final matches = byIdentity[identity];
    final existing =
        byId[remote.id] ?? (matches?.length == 1 ? matches!.single : null);
    final previousIdentity = existing == null ? null : key(existing);
    byIdentity[previousIdentity]?.remove(existing);
    final id = existing?.id ?? remote.id;
    if (!claimed.add(id)) throw const FormatException('同步配置身份冲突');
    existing == null ? added++ : updated++;
    final keepLocalSession =
        existing != null &&
        !existing.importedSession &&
        previousIdentity == identity &&
        (existing.remoteServerId.isEmpty ||
            remote.remoteServerId.isEmpty ||
            existing.remoteServerId == remote.remoteServerId);
    return Server.fromJson({
      ...remote.toJson(),
      'id': id,
      'importedSession': !keepLocalSession,
      if (keepLocalSession) ...{
        'token': existing.token,
        'deviceId': existing.deviceId,
        'authorizationOnly': existing.authorizationOnly,
        if (remote.remoteServerId.isEmpty)
          'remoteServerId': existing.remoteServerId,
      },
    }, needsHttpConsent: isBlockedHttpAddress(remote.address));
  }).toList();
  final retained = local.where((s) => !claimed.contains(s.id)).toList();
  return (
    servers: [...next, ...retained],
    added: added,
    updated: updated,
    retained: retained.length,
  );
}

Future<Map<Server, Object>> checkRestoredSessions(
  Iterable<Server> servers,
  RequestScope scope, {
  ClientIdentity identity = const ClientIdentity(),
  NetworkProxy? restoringProxy,
}) async {
  final failures = <Server, Object>{};
  Future<void> check(Server server) async {
    scope.check();
    if (server.needsHttpConsent) {
      failures[server] = const FormatException(mediaHttpConsentMessage);
      return;
    }
    final api = MediaApi(
      server,
      identity: identity,
      client: AppNetwork.client(restoring: restoringProxy),
    );
    try {
      final result = await api.get('/Users/${api.uid}/Views', scope: scope);
      if (object(result)['Items'] is! List) {
        throw const FormatException('媒体库响应无效');
      }
    } on Cancelled {
      rethrow;
    } catch (error) {
      failures[server] = error;
    } finally {
      api.close();
    }
  }

  final pending = servers.iterator;
  Future<void> worker() async {
    while (pending.moveNext()) {
      await check(pending.current);
    }
  }

  await Future.wait(List.generate(4, (_) => worker()));
  scope.check();
  return failures;
}

Uri syncAddress(String input) {
  final directory = normalizeAddress(input);
  return directory.replace(
    path:
        '${directory.path.replaceAll(RegExp(r'/+$'), '')}/myjellyfinclient-servers-v1.json',
  );
}

class WebDav {
  final http.Client client = AppNetwork.client();
  bool closed = false;
  void close() {
    closed = true;
    client.close();
  }

  Future<({String? body, String? etag})> read(
    Uri uri,
    String user,
    String password,
  ) async {
    final response = await send(uri, 'GET', user, password);
    if (response.statusCode == 404) return (body: null, etag: null);
    if (response.statusCode != 200) throw ApiException(response.statusCode);
    final bytes = <int>[];
    await for (final part in response.stream.timeout(
      const Duration(seconds: 30),
    )) {
      if (closed) throw const Cancelled();
      if (bytes.length + part.length > syncLimit) {
        throw const FormatException('同步配置过大');
      }
      bytes.addAll(part);
    }
    return (body: utf8.decode(bytes), etag: response.headers['etag']);
  }

  Future<http.StreamedResponse> send(
    Uri uri,
    String method,
    String user,
    String password, {
    String? body,
    String? etag,
    bool create = false,
  }) {
    if (closed) throw const Cancelled();
    checkHttpPolicy(uri);
    final request = http.Request(method, uri)..followRedirects = false;
    request.headers['Authorization'] =
        'Basic ${base64Encode(utf8.encode('$user:$password'))}';
    if (body != null) {
      request.body = body;
      request.headers['Content-Type'] = 'application/json';
    }
    if (etag != null) request.headers['If-Match'] = etag;
    if (create) request.headers['If-None-Match'] = '*';
    return client.send(request).timeout(const Duration(seconds: 30));
  }

  Future<void> write(
    Uri uri,
    String user,
    String password,
    String body, {
    String? etag,
    required bool create,
  }) async {
    if (!create &&
        (etag == null || etag.startsWith('W/') || !etag.startsWith('"'))) {
      throw const FormatException('服务器没有提供强 ETag，无法安全覆盖，请使用支持 ETag 的 WebDAV');
    }
    final response = await send(
      uri,
      'PUT',
      user,
      password,
      body: body,
      etag: etag,
      create: create,
    );
    if (response.statusCode == 412) {
      throw const FormatException('云端配置已改变，请重新预览后再同步');
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode);
    }
    await response.stream.drain<void>();
  }
}
