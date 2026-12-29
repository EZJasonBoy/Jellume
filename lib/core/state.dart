import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import 'api.dart';
import 'badge_pack.dart';
import 'client_identity.dart';
import 'error_reports.dart';
import 'models.dart';
import 'network_policy.dart';
import 'network_proxy.dart';
import '../sync/trakt_api.dart';
import '../sync/trakt_coordinator.dart';

class PersistenceError extends StateError {
  PersistenceError(super.message);
}

class AppState extends ChangeNotifier {
  final SharedPreferences preferences;
  final ErrorReports? reports;
  final bool supportsDirectMediaCodec;
  final bool supportsNetworkProxy;
  final FlutterSecureStorage secure;
  late final TraktCoordinator trakt;
  late final badges = BadgePack(secure);
  List<Server> servers = [];
  String? activeId;
  int revision = 0;
  int settingsRevision = 0;
  final Map<String, Json> userData = {};
  int cardSettingsRevision = 0, favoriteRevision = 0;
  Future<void> _writes = Future.value();
  static const _rollbackKey = 'backupRollback';
  static const _proxyKey = 'network.proxy.v1';
  static const _strmKey = 'embyStrmPlayback';
  NetworkProxy _proxy = NetworkProxy.off;
  NetworkProxy get networkProxy => _proxy;

  void _applyProxy(NetworkProxy value) {
    _proxy = value;
    if (!_disposed) AppNetwork.configure(value);
  }

  Future<void> _writeProxy(NetworkProxy value) => secure.write(
    key: _proxyKey,
    value: value.matches(NetworkProxy.off) ? null : jsonEncode(value.toJson()),
  );

  // Address edits retain the switch state at commit time.
  Future<void> saveNetworkProxy(String url, {bool? enabled, ProxyType? type}) =>
      _enqueue(() async {
        if (!supportsNetworkProxy) throw UnsupportedError('TV only');
        final next = NetworkProxy.tryParse(
          url,
          enabled: enabled ?? (_proxy.enabled && url.trim().isNotEmpty),
          type: type ?? _proxy.type,
        );
        if (next == null) {
          throw const FormatException(NetworkProxy.invalidMessage);
        }
        if (_proxy.matches(next)) return;
        try {
          await _writeProxy(next);
        } catch (_) {
          throw PersistenceError('设置保存失败');
        }
        _applyProxy(next);
        settingsWriteError = null;
        settingsRevision++;
        if (!_disposed) notifyListeners();
      });

  String? _pendingRollback;
  bool _storageUnavailable = false;
  bool _disposed = false;
  PersistenceError? settingsWriteError;
  static const cardSettings = {
    'showFolderTime',
    'showMediaDuration',
    'showResolution',
    'simplifyResolution',
    'showPreviewImage',
    'preferEmbeddedCover',
    'previewTimePercent',
    'showNewBadge',
    'showHdrBadge',
    'showPlayProgress',
    'thumbnailFill',
  };
  Object? _decode(Object? raw) {
    if (raw is! String) return null;
    try {
      return jsonDecode(raw);
    } on FormatException {
      return null;
    }
  }

  Json settings = {...defaults};
  final Map<Server, MediaApi> _apis = {};
  AppState(
    this.preferences, {
    this.reports,
    FlutterSecureStorage? secure,
    TraktApi? traktApi,
    this.supportsDirectMediaCodec = false,
    this.supportsNetworkProxy = false,
  }) : secure = secure ?? const FlutterSecureStorage() {
    trakt = TraktCoordinator(
      preferences,
      traktApi ?? TraktApi(this.secure),
      () => active,
      api,
    )..addListener(notifyListeners);
  }
  static const defaults = {...defaultAppSettings, 'tvSkia': false};
  String get libraryCoverSource =>
      settings['libraryCoverSource'] == 'collage' ? 'collage' : 'server';
  bool flag(String key) => settings[key] == true;
  double value(String key) => number(settings[key], number(defaults[key]));
  String text(String key) => string(settings[key], string(defaults[key]));
  Server? get selectedServer =>
      servers.where((s) => s.id == activeId).firstOrNull ?? servers.firstOrNull;
  Server? get active {
    final server = selectedServer;
    if (server == null || server.needsHttpConsent) {
      return null;
    }
    return server;
  }
  late final clientIdentity = ClientIdentity(text);
  MediaApi _createApi(Server server) =>
      MediaApi(server, identity: clientIdentity);
  MediaApi api(Server server) =>
      _apis.putIfAbsent(server, () => _createApi(server));
  @override
  void dispose() {
    _disposed = true;
    _aiScope.cancel();
    badges.dispose();
    trakt.dispose();
    for (final api in _apis.values) {
      api.close();
    }
    _apis.clear();
    super.dispose();
  }

  static const danmakuDurationScale = 1 / .7;
  static String _languageId(String value) => switch (value) {
    '默认' => 'auto',
    '关闭' => 'off',
    '简体中文' => 'zh-Hans',
    '繁体中文' => 'zh-Hant',
    _ => value,
  };
  Future<void> load() async {
    _storageUnavailable = false;
    settingsWriteError = null;
    Object? saved;
    Object? savedActive;
    Json? loadedSettings;
    String? savedProxy;
    try {
      _pendingRollback = await secure.read(key: _rollbackKey);
      if (supportsNetworkProxy) {
        savedProxy = await secure.read(key: _proxyKey);
        if (object(_decode(_pendingRollback)) case {
          'networkProxy': final previous,
        }) {
          savedProxy = previous as String?;
        }
      }
      await _recover();
      saved = await secure.read(key: 'servers');
      savedActive = preferences.get('activeServer');
      final raw = preferences.get('settings');
      loadedSettings = raw == null ? null : object(_decode(raw));
    } on PersistenceError catch (error) {
      // Never combine a partially written value with the other store.
      settingsWriteError = error;
      final previous = object(_decode(_pendingRollback));
      saved = previous['servers'];
      savedActive = previous.containsKey('activeServer')
          ? previous['activeServer']
          : preferences.get('activeServer');
      loadedSettings = object(previous['settings']);
    } catch (_) {
      // With no trustworthy snapshot, do not overwrite either store.
      _applyProxy(
        supportsNetworkProxy ? NetworkProxy.unavailable : NetworkProxy.off,
      );
      _storageUnavailable = true;
      settingsWriteError = PersistenceError('无法读取安全存储，请解锁设备后重启应用');
      return;
    }
    _applyProxy(NetworkProxy.restore(savedProxy));
    if (_proxy.blocked) {
      settingsWriteError ??= PersistenceError('无法读取代理设置，请重新保存');
    }
    if (loadedSettings != null) {
      final migratedCache = migrateCacheSettings(loadedSettings);
      settings = {...defaults, ...loadedSettings};
      var migrated = settings.remove('audioBoost') != null || migratedCache;
      for (final field in IdentityField.values) {
        final normalized = field.normalize(settings[field.key]) ?? '';
        if (normalized != settings[field.key]) {
          settings[field.key] = normalized;
          migrated = true;
        }
      }
      if (settings['accentColor'] == 0xffff9f0a) {
        settings['accentColor'] = defaults['accentColor'];
        migrated = true;
      }
      for (final key in [
        'preferredAudioLanguage',
        'preferredSubtitleLanguage',
      ]) {
        final old = settings[key];
        final next = _languageId(string(old, 'auto'));
        if (next != old) {
          settings[key] = next;
          migrated = true;
        }
      }
      if (migrated && _pendingRollback == null) {
        try {
          await _writeSettings(settings);
        } on PersistenceError catch (error) {
          settingsWriteError = error;
        }
      }
    }
    if (saved != null) {
      final list = _decode(saved);
      if (list is List) {
        servers = list
            .whereType<Map>()
            .map((s) => Server.fromStorage(object(s)))
            .toList();
      }
    }
    activeId = savedActive is String ? savedActive : null;
    await trakt.load();
  }

  // Evaluate edits inside the queue so edits made during restore are applied
  // to the committed snapshot, including when an earlier write fails.
  Future<void> _enqueue(Future<void> Function() action) {
    final result = _writes.then((_) async {
      try {
        await _recover();
        await action();
      } on PersistenceError catch (error) {
        settingsWriteError = error;
        if (!_disposed) notifyListeners();
        rethrow;
      }
    });
    // Keep the queue usable while returning the original error to the caller.
    _writes = result.catchError((Object _) {});
    return result;
  }

  Future<void> setSetting(String key, Object value) => _enqueue(() async {
    final field = IdentityField.byKey[key];
    if (field != null) {
      value = field.normalize(value) ?? (throw const FormatException('无效的配置项'));
    }
    if (key == 'danmakuApiUrl') {
      final address = value;
      if (address is! String) throw const FormatException('无效的配置项');
      if (address.trim().isNotEmpty) normalizeAddress(address);
      value = address.trim();
    }
    if (settings[key] == value) return;
    await _changeSettings({...settings, key: value});
  });

  StrmPlaybackMode strmPlaybackMode(Server server) {
    if (server.protocol != 'emby') return StrmPlaybackMode.auto;
    final name = object(settings[_strmKey])[server.id];
    return StrmPlaybackMode.values.asNameMap()[name] ?? StrmPlaybackMode.auto;
  }

  Future<void> setStrmPlaybackMode(Server server, StrmPlaybackMode mode) =>
      _enqueue(() async {
        if (_disposed ||
            server.protocol != 'emby' ||
            !servers.contains(server)) {
          return;
        }
        if (strmPlaybackMode(server) == mode) return;
        final overrides = object(settings[_strmKey]);
        if (mode == StrmPlaybackMode.auto) {
          overrides.remove(server.id);
        } else {
          overrides[server.id] = mode.name;
        }
        await _changeSettings(_withStrmModes(settings, overrides));
      });

  // Connection IDs are local. Never import another device's routing choices.
  Json _withStrmModes(Json base, Json modes) => {
    ...(Map.of(base)..remove(_strmKey)),
    if (modes.isNotEmpty) _strmKey: modes,
  };

  Json? _settingsForServers(List<Server> next, [Json? restored]) {
    final modes = object(settings[_strmKey]);
    final retained = {
      for (final server in next)
        if (server.protocol == 'emby' && modes.containsKey(server.id))
          server.id: modes[server.id],
    };
    if (restored == null && retained.length == modes.length) return null;
    return _withStrmModes(restored ?? settings, retained);
  }

  Future<void> resetSettings() => _enqueue(() async {
    if (_proxy.matches(NetworkProxy.off)) return _changeSettings({...defaults});
    await _commitBackup(
      servers,
      settingsSnapshot: {...defaults},
      nextProxy: NetworkProxy.off,
      selection: (previous: activeId, next: activeId),
    );
  });

  Future<void> _changeSettings(Json next) async {
    await _writeSettings(next);
    _applySettings(next);
    if (!_disposed) notifyListeners();
  }

  void _applySettings(Json next) {
    settingsWriteError = null;
    if (cardSettings.any((key) => settings[key] != next[key])) {
      cardSettingsRevision++;
    }
    settings = next;
    settingsRevision++;
  }

  Future<void> _writeSettings(Json next) async {
    try {
      if (await preferences.setString('settings', jsonEncode(next))) return;
    } catch (_) {
      // Storage exceptions may contain the serialized value.
    }
    // SharedPreferences updates its cache before the platform acknowledges.
    try {
      await preferences.reload();
    } catch (_) {
      throw PersistenceError('设置保存失败，无法重新读取本机设置');
    }
    throw PersistenceError('设置保存失败');
  }

  static const _aiServicesKey = 'subtitle.ai.services.v1';
  // Local permission is deliberately outside settings, backups and remote edits.
  static const _aiConsentKey = 'subtitle.ai.consent.v1';
  RequestScope _aiScope = RequestScope();
  RequestScope get aiScope => _aiScope;
  late String? _aiConsent = preferences.get(_aiConsentKey) as String?;
  String? get aiConsent => _aiConsent;

  Future<void> changeAiConsent(RequestScope expected, String? fingerprint) =>
      _enqueue(() async {
        expected.check();
        if (expected != _aiScope || _disposed) throw const Cancelled();
        await _writeAiConsent(
          fingerprint == null ? null : '$fingerprint.${const Uuid().v4()}',
        );
      });

  Future<void> _writeAiConsent(String? value) async {
    _aiScope.cancel();
    _aiScope = RequestScope();
    _aiConsent = null;
    if (value == null && preferences.get(_aiConsentKey) == null) return;
    try {
      final ok = value == null
          ? await preferences.remove(_aiConsentKey)
          : await preferences.setString(_aiConsentKey, value);
      if (ok) {
        _aiConsent = value;
        return;
      }
    } catch (_) {
      // The preferences cache may already reflect a failed write.
    }
    await preferences.reload();
    throw PersistenceError('设置保存失败');
  }

  static const _aiTargetKey = 'subtitle.ai.target';
  String? get aiTarget => preferences.get(_aiTargetKey) as String?;

  Future<String?> readAiServices() async {
    String? result;
    await _enqueue(() async {
      result = await secure.read(key: _aiServicesKey);
    });
    return result;
  }

  Future<void> saveAiServices(String data) => _enqueue(() async {
    await _writeAiConsent(null);
    await secure.write(key: _aiServicesKey, value: data);
    settingsRevision++;
  });

  Future<bool> saveAiTarget(String value) async {
    try {
      await _enqueue(() async {
        await _writeAiTarget(value);
        settingsRevision++;
      });
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _writeAiTarget(String? target) async {
    if (aiTarget == target) return;
    try {
      final ok = target == null
          ? await preferences.remove(_aiTargetKey)
          : await preferences.setString(_aiTargetKey, target);
      if (ok) return;
    } catch (_) {
      // Reload the preference cache on failure.
    }
    await preferences.reload();
    throw PersistenceError('设置保存失败');
  }

  Future<void> _recover() async {
    if (_storageUnavailable) {
      throw PersistenceError('无法读取安全存储，请解锁设备后重启应用');
    }
    final pending = _pendingRollback;
    if (pending == null) return;
    try {
      final previous = jsonDecode(pending) as Json;
      await secure.write(key: 'servers', value: previous['servers'] as String);
      if (previous.containsKey('aiServices')) {
        await secure.write(
          key: _aiServicesKey,
          value: previous['aiServices'] as String?,
        );
        await _writeAiTarget(previous['aiTarget'] as String?);
      }
      if (supportsNetworkProxy && previous.containsKey('networkProxy')) {
        await secure.write(
          key: _proxyKey,
          value: previous['networkProxy'] as String?,
        );
      }
      if (previous.containsKey('activeServer')) {
        await _writeSelection(previous['activeServer'] as String?);
      }
      await _writeSettings(previous['settings'] as Json);
      await secure.delete(key: _rollbackKey);
      _pendingRollback = null;
      settingsWriteError = null;
    } catch (_) {
      throw PersistenceError('备份回滚未完成，将在下次写入或启动时重试');
    }
  }

  Future<void> _writeSelection(String? id) async {
    if (preferences.get('activeServer') == id) return;
    try {
      final ok = id == null
          ? await preferences.remove('activeServer')
          : await preferences.setString('activeServer', id);
      if (ok) return;
    } catch (_) {
      // A platform error may contain the new value.
    }
    try {
      await preferences.reload();
    } catch (_) {
      throw PersistenceError('设置保存失败，无法重新读取本机设置');
    }
    throw PersistenceError('设置保存失败');
  }

  Future<void> select(Server server) => _enqueue(() async {
    if (!servers.contains(server) || _disposed) return;
    await _writeSelection(server.id);
    if (_disposed) return;
    final previous = active;
    activeId = server.id;
    if (!identical(previous, active)) trakt.select();
    notifyListeners();
  });

  Future<void> saveServers(List<Server> next, {int? expectedRevision}) {
    final baseRevision = expectedRevision ?? revision;
    final snapshot = List<Server>.unmodifiable(next);
    return _enqueue(() async {
      if (revision != baseRevision) {
        throw const FormatException('本机服务器列表已改变，请重新预览');
      }
      await _persistServers(snapshot);
    });
  }

  Future<void> restoreBackup(
    List<Server> nextServers, {
    Json? nextSettings,
    ({String services, String target})? nextAi,
    NetworkProxy? nextProxy,
    int? expectedRevision,
    int? expectedSettingsRevision,
    ({String? previous, String? next})? selection,
    RequestScope? scope,
  }) {
    final baseRevision = expectedRevision ?? revision;
    final baseSettingsRevision = expectedSettingsRevision ?? settingsRevision;
    if (!supportsNetworkProxy) nextProxy = null;
    final serverSnapshot = List<Server>.unmodifiable(nextServers);
    final settingsSnapshot = nextSettings == null
        ? null
        : Map<String, dynamic>.unmodifiable({...defaults, ...nextSettings});
    return _enqueue(() async {
      scope?.check();
      if (revision != baseRevision ||
          (selection != null &&
              (selection.previous != selectedServer?.id ||
                  (selection.next == null
                      ? serverSnapshot.isNotEmpty
                      : !serverSnapshot.any((s) => s.id == selection.next))))) {
        throw const FormatException('本机服务器列表已改变，请重新预览');
      }
      if ((settingsSnapshot != null ||
              nextAi != null ||
              nextProxy != null ||
              selection != null) &&
          settingsRevision != baseSettingsRevision) {
        throw const FormatException('本机设置已改变，请重新预览');
      }
      if (settingsSnapshot == null &&
          nextAi == null &&
          nextProxy == null &&
          selection == null &&
          scope == null) {
        await _persistServers(serverSnapshot);
        return;
      }
      await _commitBackup(
        serverSnapshot,
        settingsSnapshot: _settingsForServers(serverSnapshot, settingsSnapshot),
        nextAi: nextAi,
        nextProxy: nextProxy,
        selection: selection,
        scope: scope,
      );
    });
  }

  Future<void> _commitBackup(
    List<Server> serverSnapshot, {
    Json? settingsSnapshot,
    ({String services, String target})? nextAi,
    NetworkProxy? nextProxy,
    ({String? previous, String? next})? selection,
    RequestScope? scope,
  }) async {
    final serversChanged =
        selection == null || !listEquals(servers, serverSnapshot);
    final selectionChanged = selection != null && selection.next != activeId;
    // Only secure storage may hold the previous account credentials.
    // Removing the undo record commits all writes.
    try {
      final undo = jsonEncode({
        'servers': _encodeServers(servers),
        'settings': settings,
        if (selectionChanged) 'activeServer': activeId,
        if (nextProxy != null)
          'networkProxy': await secure.read(key: _proxyKey),
        if (nextAi != null) ...{
          'aiServices': await secure.read(key: _aiServicesKey),
          'aiTarget': aiTarget,
        },
      });
      scope?.check();
      await secure.write(key: _rollbackKey, value: undo);
      _pendingRollback = undo;
      if (serversChanged) {
        await secure.write(
          key: 'servers',
          value: _encodeServers(serverSnapshot),
        );
      }
      if (nextAi != null) {
        await _writeAiConsent(null);
        await secure.write(key: _aiServicesKey, value: nextAi.services);
        await _writeAiTarget(nextAi.target);
      }
      if (nextProxy != null) await _writeProxy(nextProxy);
      if (settingsSnapshot != null) await _writeSettings(settingsSnapshot);
      if (selectionChanged) await _writeSelection(selection.next);
      scope?.check();
      await secure.delete(key: _rollbackKey);
      _pendingRollback = null;
    } catch (error) {
      await _recover();
      if (error is Cancelled) rethrow;
      throw PersistenceError('备份保存失败');
    }
    if (nextProxy != null) _applyProxy(nextProxy);
    if (settingsSnapshot != null || nextAi != null || nextProxy != null) {
      _applySettings(
        settingsSnapshot == null ? settings : {...settingsSnapshot},
      );
    }
    if (serversChanged || selectionChanged) {
      _applyServers(serverSnapshot, selection: selection);
    } else if (!_disposed) {
      notifyListeners();
    }
  }

  String _encodeServers(List<Server> items) =>
      jsonEncode(items.map((s) => s.toStorageJson()).toList());

  Future<void> _persistServers(List<Server> next) async {
    final pruned = _settingsForServers(next);
    if (pruned != null) {
      await _commitBackup(next, settingsSnapshot: pruned);
      return;
    }
    try {
      await secure.write(key: 'servers', value: _encodeServers(next));
    } catch (_) {
      throw PersistenceError('服务器连接保存失败');
    }
    _applyServers(next);
  }

  void _applyServers(
    List<Server> next, {
    ({String? previous, String? next})? selection,
  }) {
    final previous = active;
    final retained = Set<Server>.identity()..addAll(next);
    for (final old in servers) {
      if (!retained.contains(old)) {
        old.httpApproval?.revoke();
        _apis.remove(old)?.close();
      }
    }
    servers = next;
    if (selection != null) activeId = selection.next;
    if (!identical(previous, active)) trakt.select();
    revision++;
    if (!_disposed) notifyListeners();
  }

  /// Only a prompt on this device can authorize a new HTTP exception. Never
  /// take consent from a setting, a paired browser or a backup record.
  Future<void> _confirmMediaHttp(
    Uri endpoint,
    Future<bool> Function(String origin)? confirm, {
    bool approved = false,
  }) async {
    if (endpoint.scheme != 'http' ||
        (!flag(networkSetting) &&
            (approved || isAllowedHttpHost(endpoint.host)))) {
      return;
    }
    if (confirm == null) throw const FormatException(mediaHttpConsentMessage);
    final before = revision;
    final selected = selectedServer;
    if (!await confirm(endpoint.origin) ||
        _disposed ||
        before != revision ||
        selected != selectedServer) {
      throw const Cancelled();
    }
  }

  Future<Server> confirmSavedHttp(
    Server server,
    Future<bool> Function(String origin) confirm,
  ) async {
    await _confirmMediaHttp(
      mediaServerAddress(server.address),
      confirm,
      approved: server.hasHttpException,
    );
    return server.needsHttpConsent ? server.approveHttp() : server;
  }

  Future<Server> connect({
    required String name,
    required String address,
    required String protocol,
    required String username,
    required String password,
    required RequestScope scope,
    Future<bool> Function(String origin)? confirmHttp,
    Server? existing,
    bool registerDevice = false,
  }) async {
    final baseRevision = revision;
    final previous = selectedServer?.id;
    final server = await authenticateServer(
      name: name,
      address: address,
      protocol: protocol,
      username: username,
      password: password,
      scope: scope,
      confirmHttp: confirmHttp,
      existing: existing,
      registerDevice: registerDevice,
    );
    scope.check();
    final next = [...servers];
    final index = next.indexWhere((s) => s.id == server.id);
    if (index < 0) {
      next.add(server);
    } else {
      next[index] = server;
    }
    if (server.hasHttpException) {
      // Commit the grant and the selection together. A cancelled or superseded
      // login must not leave a newly approved account on this device.
      await restoreBackup(
        next,
        expectedRevision: baseRevision,
        selection: (previous: previous, next: server.id),
        scope: scope,
      );
    } else {
      await saveServers(
        next,
        expectedRevision: existing != null ? baseRevision : null,
      );
      await select(server);
    }
    return server;
  }

  /// Login can be staged on the TV without changing the active account.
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
  }) async {
    scope.check();
    final endpoint = mediaServerAddress(address);
    await _confirmMediaHttp(endpoint, confirmHttp);
    scope.check();
    final entry = endpoint.toString();
    final mediaEntry = mediaServerAddress(
      address,
      stripWebPath: true,
    ).toString();
    final sameEntry =
        existing != null &&
        (existing.address == entry || existing.address == mediaEntry) &&
        existing.protocol == protocol;
    final normalized = sameEntry
        ? existing.address
        : mediaServerAddress(
            address,
            newProtocol: protocol,
            stripWebPath: true,
          ).toString();
    final reuse =
        existing != null && !registerDevice && !existing.importedSession;
    final deviceId = reuse
        ? existing.deviceId
        : protocol == 'emby'
        ? await _embyDeviceId(normalized, username, existing?.deviceId, scope)
        : const Uuid().v4();
    scope.check();
    Server withConsent(Server server) =>
        server.blockedHttp ? server.approveHttp() : server;
    final draft = Server(
      id: existing?.id ?? const Uuid().v4(),
      name: name,
      address: normalized,
      protocol: protocol,
      userId: '',
      userName: username,
      token: '',
      authorizationOnly: sameEntry && existing.authorizationOnly,
      deviceId: deviceId,
      clientName: existing?.clientName ?? '',
    );
    final api = _createApi(withConsent(draft));
    final result = await api
        .login(username, password, scope)
        .whenComplete(api.close);
    scope.check();
    final user = object(result['User']);
    final authenticated = Server.fromJson({
      ...draft.toJson(),
      'userId': user['Id'],
      'userName': string(user['Name']).trim().isEmpty ? username : user['Name'],
      'token': result['AccessToken'],
    });
    final metadata = _createApi(withConsent(authenticated));
    var info = <String, dynamic>{};
    try {
      info = object(await metadata.get('/System/Info/Public', scope: scope));
    } on Cancelled {
      rethrow;
    } catch (_) {
      /* Valid login survives unavailable public metadata. */
    } finally {
      metadata.close();
    }
    scope.check();
    return withConsent(
      Server(
        id: draft.id,
        name: name.trim().isEmpty
            ? string(info['ServerName'], Uri.parse(normalized).host)
            : name.trim(),
        address: normalized,
        protocol: protocol,
        userId: string(user['Id']),
        userName: authenticated.userName,
        token: string(result['AccessToken']),
        deviceId: draft.deviceId,
        authorizationOnly: draft.authorizationOnly,
        clientName: draft.clientName,
        version: string(info['Version']),
        remoteServerId: string(info['Id'], string(result['ServerId'])),
      ),
    );
  }

  // Emby administrators can approve a device after a denied login. Only a
  // random installation namespace is stored before login. Including the old
  // device in a replacement request keeps retries stable until the user saves.
  Future<String> _embyDeviceId(
    String address,
    String username,
    String? oldDevice,
    RequestScope scope,
  ) async {
    const key = 'emby.device.namespace.v1';
    const uuid = Uuid();
    late String namespace;
    await _enqueue(() async {
      scope.check();
      try {
        final saved = await secure.read(key: key);
        scope.check();
        if (saved != null && Uuid.isValidUUID(fromString: saved)) {
          namespace = saved;
        } else {
          namespace = uuid.v4();
          await secure.write(key: key, value: namespace);
        }
      } on Cancelled {
        rethrow;
      } catch (_) {
        throw PersistenceError('服务器连接保存失败');
      }
    });
    return uuid.v5(
      namespace,
      jsonEncode([address, username.trim(), oldDevice]),
    );
  }

  String _userDataKey(Server server, String itemId) =>
      '${server.id}/${server.userId}/${server.deviceId}/${server.token.hashCode}/$itemId';
  Json? itemPatch(Server server, MediaItem item) =>
      userData[_userDataKey(server, item.id)];
  MediaItem localItem(Server server, MediaItem item) {
    final patch = itemPatch(server, item);
    if (patch == null) return item;
    if (trakt.appliesTo(server) && patch.containsKey('LastPlayedDate')) {
      // The optimistic stop report must not mask a later play from another
      // client. The favorite action is independent of playback timestamps.
      final local = DateTime.tryParse(string(patch['LastPlayedDate']));
      final fetched = DateTime.tryParse(
        string(item.userData['LastPlayedDate']),
      );
      if (local != null &&
          fetched != null &&
          fetched.isAfter(local) &&
          !fetched.isAfter(trakt.api.now().add(const Duration(minutes: 2)))) {
        return patch.containsKey('IsFavorite')
            ? item.withUserData({'IsFavorite': patch['IsFavorite']})
            : item;
      }
    }
    return item.withUserData(patch);
  }

  MediaItem current(Server server, MediaItem item) =>
      trakt.preview(server, localItem(server, item));
  Future<MediaPage> resumePage(Server server, int offset, RequestScope scope) =>
      trakt.home(api(server), offset, scope, (item) => localItem(server, item));
  Future<void> toggleMediaStatus(
    Server server,
    MediaItem media,
    RequestScope scope, {
    required bool favorite,
  }) async {
    final item = current(server, media);
    final next = favorite ? !item.favorite : !item.played;
    if (favorite) {
      await api(server).favorite(item.id, next, scope);
    } else {
      await api(server).played(item.id, next, scope);
    }
    scope.check();
    final field = favorite ? 'IsFavorite' : 'Played';
    if (!favorite) trakt.mark(server, item);
    updateUserData(server, item, {
      field: next,
      if (!favorite && trakt.appliesTo(server)) ...{
        'PlaybackPositionTicks': 0,
        'PlayedPercentage': next ? 100.0 : 0.0,
        'LastPlayedDate': trakt.api.now().toUtc().toIso8601String(),
      },
    });
  }

  final Map<String, int> _historyRevisions = {};

  int historyRevision(Server server) =>
      _historyRevisions[_userDataKey(server, '')] ?? 0;

  void updateUserData(Server server, MediaItem item, Json patch) {
    if (!servers.any(
      (s) =>
          s.id == server.id &&
          s.userId == server.userId &&
          s.token == server.token &&
          s.deviceId == server.deviceId,
    )) {
      return;
    }
    final key = _userDataKey(server, item.id);
    if (patch.containsKey('IsFavorite')) favoriteRevision++;
    if (patch.containsKey('Played') ||
        patch.containsKey('PlaybackPositionTicks')) {
      _historyRevisions[_userDataKey(server, '')] = historyRevision(server) + 1;
    }
    userData[key] = {...?userData.remove(key), ...patch};
    if (userData.length > 4096) userData.remove(userData.keys.first);
    notifyListeners();
  }

  Json libraryPreference(Server server, String id) => object(
    _decode(
      preferences.get('library/${server.id}/${server.userId}/$id') ?? '{}',
    ),
  );
  Future<void> saveLibraryPreference(Server server, String id, Json value) =>
      preferences.setString(
        'library/${server.id}/${server.userId}/$id',
        jsonEncode(value),
      );
}
