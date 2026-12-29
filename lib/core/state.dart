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
import '../player/external_player.dart' show externalPlayerSetting;
import '../sync/trakt_api.dart';
import '../sync/trakt_coordinator.dart';

part 'state_storage.dart';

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
  late final _storage = _StateStorage(
    preferences,
    secure,
    supportsNetworkProxy,
  );
  Future<void> _writes = Future.value();
  static const _strmKey = 'embyStrmPlayback';
  NetworkProxy _proxy = NetworkProxy.off;
  NetworkProxy get networkProxy => _proxy;

  void _applyProxy(NetworkProxy value) {
    _proxy = value;
    if (!_disposed) AppNetwork.configure(value);
  }

  Future<void>? _pendingProxyAuthority, _pendingProxyUrl;

  String? normalizeProxyAddress(String text) {
    final next = NetworkProxy.tryParse(text, type: _proxy.type, enabled: false);
    // A queued type change or pasted URL can still change the default scheme.
    return _pendingProxyUrl != null && !text.contains('://')
        ? next?.authority
        : next?.url;
  }

  Future<void> saveNetworkProxy(String url, {bool? enabled, ProxyType? type}) =>
      _saveProxy(url: url, enabled: enabled, type: type);

  Future<void> setNetworkProxyEnabled(bool enabled) =>
      _saveProxy(enabled: enabled);

  Future<void> setNetworkProxyType(ProxyType type) => _saveProxy(type: type);

  Future<void> _saveProxy({String? url, bool? enabled, ProxyType? type}) {
    // Changing the scheme only needs the host and port. Enabling needs the
    // entire URL, including the last selected scheme.
    final dependency = type != null ? _pendingProxyAuthority : _pendingProxyUrl;
    final write = _enqueue(() async {
      if (!supportsNetworkProxy) throw UnsupportedError('TV only');
      if (url == null && enabled != false && dependency != null) {
        await dependency;
      }
      final next = _proxy.edited(url: url, enabled: enabled, type: type);
      if (_proxy.matches(next)) return;
      if (next.blocked) {
        // Keep the selected type in memory until the address is replaced.
        _proxy = next;
      } else {
        try {
          await _storage.writeProxy(next);
        } catch (_) {
          throw PersistenceError('设置保存失败');
        }
        _applyProxy(next);
        settingsWriteError = null;
        settingsRevision++;
      }
      if (!_disposed) notifyListeners();
    });
    // A switch cannot replace a failed address or scheme in the queue.
    if (url == null && type == null) return write;
    if (url != null) _pendingProxyAuthority = write;
    _pendingProxyUrl = write;
    return write.whenComplete(() {
      if (identical(_pendingProxyUrl, write)) {
        _pendingProxyAuthority = _pendingProxyUrl = null;
      }
    });
  }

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
  // This choice belongs to the TV. Keep it out of defaultAppSettings
  // (the sync allowlist) and the paired phone's editable preferences.
  static const stutterSetting = 'reportPlaybackStutters';
  static const defaults = {
    ...defaultAppSettings,
    'tvSkia': false,
    stutterSetting: false,
    // Android-only and device-local: the external player is installed per
    // device, so this stays out of the synced defaultAppSettings allowlist.
    externalPlayerSetting: false,
  };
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
    reports?.setStutterReports(false);
    for (final pending in _pendingStatuses.values) {
      pending.cancel();
    }
    _pendingStatuses.clear();
    _storage.aiScope.cancel();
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

  static ({Json values, bool migrated}) _migrateSettings(Json saved) {
    // Split legacy cache budgets before defaults supply both new keys.
    final migratedCache = migrateCacheSettings(saved);
    final values = {...defaults, ...saved};
    var migrated = values.remove('audioBoost') != null || migratedCache;
    void update(String key, Object value) {
      if (values[key] == value) return;
      values[key] = value;
      migrated = true;
    }

    for (final field in IdentityField.values) {
      update(field.key, field.normalize(values[field.key]) ?? '');
    }
    if (values['accentColor'] == 0xffff9f0a) {
      update('accentColor', defaults['accentColor']);
    }
    for (final key in ['preferredAudioLanguage', 'preferredSubtitleLanguage']) {
      update(key, _languageId(string(values[key], 'auto')));
    }
    return (values: values, migrated: migrated);
  }

  Future<void> load() async {
    reports?.setStutterReports(false);
    settingsWriteError = null;
    late final _StoredState saved;
    try {
      saved = await _storage.load();
    } on PersistenceError catch (error) {
      _applyProxy(
        supportsNetworkProxy ? NetworkProxy.unavailable : NetworkProxy.off,
      );
      settingsWriteError = error;
      return;
    }
    settingsWriteError = saved.recoveryError;
    _applyProxy(saved.proxy);
    if (_proxy.blocked) {
      settingsWriteError ??= PersistenceError('无法读取代理设置，请重新保存');
    }
    if (saved.settings case final stored?) {
      final loaded = _migrateSettings(stored);
      settings = loaded.values;
      if (loaded.migrated && !_storage.hasPendingRollback) {
        try {
          await _storage.writeSettings(settings);
        } on PersistenceError catch (error) {
          settingsWriteError = error;
        }
      }
    }
    if (saved.servers case final list?) servers = list;
    activeId = saved.activeId;
    if (!_disposed) reports?.setStutterReports(flag(stutterSetting));
    await trakt.load();
  }

  // Evaluate edits inside the queue so edits made during restore are applied
  // to the committed snapshot, including when an earlier write fails.
  Future<T> _enqueue<T>(Future<T> Function() action) {
    final result = _writes.then((_) async {
      try {
        if (await _storage.recover()) settingsWriteError = null;
        return await action();
      } on PersistenceError catch (error) {
        settingsWriteError = error;
        if (!_disposed) notifyListeners();
        rethrow;
      }
    });
    // Keep the queue usable while returning the original error to the caller.
    _writes = result.then<void>((_) {}, onError: (Object _) {});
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
    await _storage.writeSettings(next);
    _applySettings(next);
    if (!_disposed) notifyListeners();
  }

  void _applySettings(Json next) {
    settingsWriteError = null;
    if (cardSettings.any((key) => settings[key] != next[key])) {
      cardSettingsRevision++;
    }
    settings = next;
    if (!_disposed) reports?.setStutterReports(flag(stutterSetting));
    settingsRevision++;
  }

  RequestScope get aiScope => _storage.aiScope;
  String? get aiConsent => _storage.aiConsent;
  String? get revocableAiConsent => _storage.revocableAiConsent;
  String? get aiTarget => _storage.aiTarget;

  Future<void> changeAiConsent(RequestScope expected, String? fingerprint) =>
      _enqueue(() async {
        expected.check();
        if (expected != _storage.aiScope || _disposed) throw const Cancelled();
        await _storage.writeAiConsent(
          fingerprint == null ? null : '$fingerprint.${const Uuid().v4()}',
        );
      });

  Future<String?> readAiServices() => _enqueue(_storage.readAiServices);

  Future<void> saveAiServices(String data) => _enqueue(() async {
    await _storage.writeAiServices(data);
    settingsRevision++;
  });

  Future<bool> saveAiTarget(String value) async {
    try {
      await _enqueue(() async {
        await _storage.writeAiTarget(value);
        settingsRevision++;
      });
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> select(Server server) => _enqueue(() async {
    if (!servers.contains(server) || _disposed) return;
    await _storage.writeSelection(server.id);
    if (_disposed) return;
    final previous = active;
    activeId = server.id;
    if (!identical(previous, active)) trakt.select();
    notifyListeners();
  });

  Future<void> saveServers(List<Server> next, {int? expectedRevision}) =>
      restoreBackup(next, expectedRevision: expectedRevision);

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
        : Map<String, dynamic>.unmodifiable({
            ...defaults,
            ...nextSettings,
            stutterSetting: flag(stutterSetting),
          });
    final includesSettings =
        settingsSnapshot != null ||
        nextAi != null ||
        nextProxy != null ||
        selection != null;

    bool validSelection() {
      if (selection == null) return true;
      if (selection.previous != selectedServer?.id) return false;
      return selection.next == null
          ? serverSnapshot.isEmpty
          : serverSnapshot.any((s) => s.id == selection.next);
    }

    return _enqueue(() async {
      scope?.check();
      if (revision != baseRevision || !validSelection()) {
        throw const FormatException('本机服务器列表已改变，请重新预览');
      }
      if (includesSettings && settingsRevision != baseSettingsRevision) {
        throw const FormatException('本机设置已改变，请重新预览');
      }
      // Even a server-only edit can prune local STRM settings. Derive those
      // from the latest queued state before choosing the single-store path.
      final updatedSettings = _settingsForServers(
        serverSnapshot,
        settingsSnapshot,
      );
      if (!includesSettings && scope == null && updatedSettings == null) {
        try {
          await _storage.writeServers(serverSnapshot);
        } catch (_) {
          throw PersistenceError('服务器连接保存失败');
        }
        _applyServers(serverSnapshot);
        return;
      }
      await _commitBackup(
        serverSnapshot,
        settingsSnapshot: updatedSettings,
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
    // The effective selection can be the first server with no stored ID.
    final selectionChange = selection != null && selection.next != activeId
        ? (previous: activeId, next: selection.next)
        : null;
    try {
      await _storage.writeBackup(
        previousServers: servers,
        previousSettings: settings,
        servers: serversChanged ? serverSnapshot : null,
        settings: settingsSnapshot,
        ai: nextAi,
        proxy: nextProxy,
        selection: selectionChange,
        scope: scope,
      );
    } catch (error) {
      if (await _storage.recover()) settingsWriteError = null;
      if (error is Cancelled) rethrow;
      throw PersistenceError('备份保存失败');
    }
    if (nextProxy != null) _applyProxy(nextProxy);
    if (settingsSnapshot != null || nextAi != null || nextProxy != null) {
      _applySettings(
        settingsSnapshot == null ? settings : {...settingsSnapshot},
      );
    }
    if (serversChanged || selectionChange != null) {
      _applyServers(serverSnapshot, selection: selection);
    } else if (!_disposed) {
      notifyListeners();
    }
  }

  void _applyServers(
    List<Server> next, {
    ({String? previous, String? next})? selection,
  }) {
    final previous = active;
    final retained = Set<Server>.identity()..addAll(next);
    final approvals = {for (final server in next) ?server.httpApproval};
    for (final old in servers) {
      if (!retained.contains(old)) {
        final approval = old.httpApproval;
        if (approval != null && !approvals.contains(approval)) approval.revoke();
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
    final namespace = await _enqueue(() => _storage.embyNamespace(scope));
    return const Uuid().v5(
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

  // A write can finish after its sheet closes or a new status arrives.
  final _pendingStatuses = <(String, String), RequestScope>{};

  Future<void> toggleMediaStatus(
    Server server,
    MediaItem media,
    RequestScope scope, {
    required bool favorite,
  }) async {
    scope.check();
    final item = current(server, media);
    final field = favorite ? 'IsFavorite' : 'Played';
    final next = favorite ? !item.favorite : !item.played;
    final key = _userDataKey(server, item.id);
    final status = (key, field);
    final previous = _pendingStatuses.remove(status);
    previous?.cancel();
    final work = _pendingStatuses[status] = RequestScope.linked([scope]);
    try {
      final response = favorite
          ? api(server).favorite(item.id, next, work)
          : api(server).played(item.id, next, work);
      // Returning to the account may race an outstanding HTTP response.
      await Future.any([response, work.whenCancelled]);
      scope.check();
      if (work.cancelled) return;
    } catch (error) {
      if (_pendingStatuses[status] != work) return;
      // A rejected retry tells us nothing about an earlier write that
      // might already have reached the server.
      if (previous != null || scope.cancelled || error is Cancelled) {
        _discardStatus(server, key, field);
      }
      rethrow;
    } finally {
      if (_pendingStatuses[status] == work) _pendingStatuses.remove(status);
      work.cancel();
    }
    final login = active;
    final mark =
        !favorite &&
        login != null &&
        server.sameLogin(login) &&
        trakt.appliesTo(login);
    if (mark) trakt.mark(login, item);
    updateUserData(server, item, {
      field: next,
      if (mark) ...{
        'PlaybackPositionTicks': 0,
        'PlayedPercentage': next ? 100.0 : 0.0,
        'LastPlayedDate': trakt.api.now().toUtc().toIso8601String(),
      },
    });
  }

  final Map<String, int> _historyRevisions = {};

  int historyRevision(Server server) =>
      _historyRevisions[_userDataKey(server, '')] ?? 0;

  // Cancellation cannot tell us whether the server accepted the change.
  // Let the next server value through without changing the other fields.
  void _discardStatus(Server server, String key, String field) {
    final patch = userData[key];
    if (patch == null || !patch.containsKey(field)) return;
    if (patch.length == 1) {
      userData.remove(key);
    } else {
      userData[key] = {...patch}..remove(field);
    }
    _userDataChanged(server, key, [field]);
  }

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
    userData[key] = {...?userData.remove(key), ...patch};
    if (userData.length > 4096) userData.remove(userData.keys.first);
    _userDataChanged(server, key, patch.keys);
  }

  void _userDataChanged(Server server, String key, Iterable<String> fields) {
    // A later write wins even if it assigns the same value. Independent
    // progress updates must not preserve a stale favorite or vice versa.
    for (final field in fields) {
      _pendingStatuses.remove((key, field))?.cancel();
    }
    if (fields.contains('IsFavorite')) favoriteRevision++;
    if (fields.contains('Played') || fields.contains('PlaybackPositionTicks')) {
      _historyRevisions[_userDataKey(server, '')] = historyRevision(server) + 1;
    }
    if (!_disposed) notifyListeners();
  }

  Json libraryPreference(Server server, String id) =>
      _storage.libraryPreference(server, id);
  Future<void> saveLibraryPreference(Server server, String id, Json value) =>
      _storage.saveLibraryPreference(server, id, value);
}
