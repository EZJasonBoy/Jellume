import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import 'api.dart';
import 'models.dart';
import '../sync/trakt_api.dart';
import '../sync/trakt_coordinator.dart';

class PersistenceError extends StateError {
  PersistenceError(super.message);
}

class AppState extends ChangeNotifier {
  final SharedPreferences preferences;
  final bool supportsDirectMediaCodec;
  final FlutterSecureStorage secure;
  late final TraktCoordinator trakt;
  List<Server> servers = [];
  String? activeId;
  int revision = 0;
  int settingsRevision = 0;
  final Map<String, Json> userData = {};
  int cardSettingsRevision = 0, favoriteRevision = 0;
  Future<void> _writes = Future.value();
  static const _rollbackKey = 'backupRollback';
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
    FlutterSecureStorage? secure,
    TraktApi? traktApi,
    this.supportsDirectMediaCodec = false,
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
  Server? get active =>
      servers.where((s) => s.id == activeId).firstOrNull ?? servers.firstOrNull;
  MediaApi api(Server server) =>
      _apis.putIfAbsent(server, () => MediaApi(server));
  @override
  void dispose() {
    _disposed = true;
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
    Json? loadedSettings;
    try {
      _pendingRollback = await secure.read(key: _rollbackKey);
      await _recover();
      saved = await secure.read(key: 'servers');
      final raw = preferences.get('settings');
      loadedSettings = raw == null ? null : object(_decode(raw));
    } on PersistenceError catch (error) {
      // Never combine a partially written value with the other store.
      settingsWriteError = error;
      final previous = object(_decode(_pendingRollback));
      saved = previous['servers'];
      loadedSettings = object(previous['settings']);
    } catch (_) {
      // With no trustworthy snapshot, do not overwrite either store.
      _storageUnavailable = true;
      settingsWriteError = PersistenceError('无法读取安全存储，请解锁设备后重启应用');
      return;
    }
    if (loadedSettings != null) {
      final migratedCache = migrateCacheSettings(loadedSettings);
      settings = {...defaults, ...loadedSettings};
      var migrated = settings.remove('audioBoost') != null || migratedCache;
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
            .map((s) => Server.fromJson(object(s)))
            .toList();
      }
    }
    final savedActive = preferences.get('activeServer');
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
    if (settings[key] == value) return;
    await _changeSettings({...settings, key: value});
  });

  Future<void> resetSettings() =>
      _enqueue(() => _changeSettings({...defaults}));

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
      await _writeSettings(previous['settings'] as Json);
      await secure.delete(key: _rollbackKey);
      _pendingRollback = null;
      settingsWriteError = null;
    } catch (_) {
      throw PersistenceError('备份回滚未完成，将在下次写入或启动时重试');
    }
  }

  Future<void> select(Server server) async {
    final previous = active;
    activeId = server.id;
    if (!identical(previous, active)) trakt.select();
    notifyListeners();
    await preferences.setString('activeServer', server.id);
  }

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
    int? expectedRevision,
    int? expectedSettingsRevision,
  }) {
    final baseRevision = expectedRevision ?? revision;
    final baseSettingsRevision = expectedSettingsRevision ?? settingsRevision;
    final serverSnapshot = List<Server>.unmodifiable(nextServers);
    final settingsSnapshot = nextSettings == null
        ? null
        : Map<String, dynamic>.unmodifiable({...defaults, ...nextSettings});
    return _enqueue(() async {
      if (revision != baseRevision) {
        throw const FormatException('本机服务器列表已改变，请重新预览');
      }
      if ((settingsSnapshot != null || nextAi != null) &&
          settingsRevision != baseSettingsRevision) {
        throw const FormatException('本机设置已改变，请重新预览');
      }
      if (settingsSnapshot == null && nextAi == null) {
        await _persistServers(serverSnapshot);
        return;
      }
      // Only secure storage may hold the previous account credentials.
      // Removing the undo record commits all writes.
      try {
        final undo = jsonEncode({
          'servers': _encodeServers(servers),
          'settings': settings,
          if (nextAi != null) ...{
            'aiServices': await secure.read(key: _aiServicesKey),
            'aiTarget': aiTarget,
          },
        });
        await secure.write(key: _rollbackKey, value: undo);
        _pendingRollback = undo;
        await secure.write(
          key: 'servers',
          value: _encodeServers(serverSnapshot),
        );
        if (nextAi != null) {
          await secure.write(key: _aiServicesKey, value: nextAi.services);
          await _writeAiTarget(nextAi.target);
        }
        if (settingsSnapshot != null) await _writeSettings(settingsSnapshot);
        await secure.delete(key: _rollbackKey);
        _pendingRollback = null;
      } catch (_) {
        await _recover();
        throw PersistenceError('备份保存失败');
      }
      _applySettings(
        settingsSnapshot == null ? settings : {...settingsSnapshot},
      );
      _applyServers(serverSnapshot);
    });
  }

  String _encodeServers(List<Server> items) =>
      jsonEncode(items.map((s) => s.toStorageJson()).toList());

  Future<void> _persistServers(List<Server> next) async {
    try {
      await secure.write(key: 'servers', value: _encodeServers(next));
    } catch (_) {
      throw PersistenceError('服务器连接保存失败');
    }
    _applyServers(next);
  }

  void _applyServers(List<Server> next) {
    final previous = active;
    final retained = Set<Server>.identity()..addAll(next);
    for (final old in servers) {
      if (!retained.contains(old)) _apis.remove(old)?.close();
    }
    servers = next;
    if (!identical(previous, active)) trakt.select();
    revision++;
    if (!_disposed) notifyListeners();
  }

  Future<Server> connect({
    required String name,
    required String address,
    required String protocol,
    required String username,
    required String password,
    required RequestScope scope,
    Server? existing,
    bool registerDevice = false,
  }) async {
    final baseRevision = revision;
    final entry = normalizeAddress(address).toString();
    final mediaEntry = normalizeAddress(address, stripWebPath: true).toString();
    final sameEntry =
        existing != null &&
        (existing.address == entry || existing.address == mediaEntry) &&
        existing.protocol == protocol;
    final normalized = sameEntry
        ? existing.address
        : normalizeAddress(
            address,
            newProtocol: protocol,
            stripWebPath: true,
          ).toString();
    final draft = Server(
      id: existing?.id ?? const Uuid().v4(),
      name: name,
      address: normalized,
      protocol: protocol,
      userId: '',
      userName: username,
      token: '',
      authorizationOnly: sameEntry && existing.authorizationOnly,
      deviceId: registerDevice || existing?.importedSession == true
          ? const Uuid().v4()
          : existing?.deviceId ?? const Uuid().v4(),
      clientName: existing?.clientName ?? '',
    );
    final api = MediaApi(draft);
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
    final metadata = MediaApi(authenticated);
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
    final server = Server(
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
    );
    final next = [...servers];
    final index = next.indexWhere((s) => s.id == server.id);
    if (index < 0) {
      next.add(server);
    } else {
      next[index] = server;
    }
    await saveServers(
      next,
      expectedRevision: existing != null ? baseRevision : null,
    );
    await select(server);
    return server;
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
