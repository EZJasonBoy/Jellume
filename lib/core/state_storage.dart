part of 'state.dart';

typedef _StoredState = ({
  List<Server>? servers,
  String? activeId,
  Json? settings,
  NetworkProxy proxy,
  PersistenceError? recoveryError,
});

// Owns the on-device formats and the undo record shared by the two stores.
// AppState serializes edits and publishes them after the writes complete.
final class _StateStorage {
  _StateStorage(this.preferences, this.secure, this.supportsNetworkProxy);

  final SharedPreferences preferences;
  final FlutterSecureStorage secure;
  final bool supportsNetworkProxy;
  static const _rollbackKey = 'backupRollback';
  static const _proxyKey = 'network.proxy.v1';
  static const _aiServicesKey = 'subtitle.ai.services.v1';
  static const _aiTargetKey = 'subtitle.ai.target';
  static const _aiConsentKey = 'subtitle.ai.consent.v1';
  static const _unavailable = '无法读取安全存储，请解锁设备后重启应用';
  bool _storageUnavailable = false;
  String? _pendingRollback;
  bool get hasPendingRollback => _pendingRollback != null;

  // SharedPreferences can outlive AppState. Pending writes cannot skip a
  // retry. For AI reads keep the last confirmed value, including absence.
  static final _pendingByCache = Expando<Map<String, Object?>>();
  late final _pendingWrites = _pendingByCache[preferences] ??= {};
  bool _matchesPreference(String key, String? value) =>
      !_pendingWrites.containsKey(key) && preferences.get(key) == value;

  Future<void> _reloadPreferences() async {
    await preferences.reload();
    // A reload may confirm a grant still needs removal. It cannot renew it.
    final revoked = _pendingWrites.containsKey(_aiConsentKey)
        ? preferences.get(_aiConsentKey)
        : null;
    _pendingWrites.clear();
    if (revoked is String) _pendingWrites[_aiConsentKey] = revoked;
  }

  Object? _decode(Object? raw) {
    if (raw is! String) return null;
    try {
      return jsonDecode(raw);
    } on FormatException {
      return null;
    }
  }

  Future<_StoredState> load() async {
    _storageUnavailable = false;
    Object? saved;
    Object? active;
    Json? settings;
    String? proxy;
    PersistenceError? recoveryError;
    try {
      _pendingRollback = await secure.read(key: _rollbackKey);
      if (supportsNetworkProxy) {
        proxy = await secure.read(key: _proxyKey);
        if (object(_decode(_pendingRollback)) case {
          'networkProxy': final previous,
        }) {
          proxy = previous as String?;
        }
      }
      await recover();
      saved = await secure.read(key: 'servers');
      active = preferences.get('activeServer');
      final raw = preferences.get('settings');
      settings = raw == null ? null : object(_decode(raw));
    } on PersistenceError catch (error) {
      // Never combine a partially written value with the other store.
      recoveryError = error;
      final previous = object(_decode(_pendingRollback));
      saved = previous['servers'];
      active = previous.containsKey('activeServer')
          ? previous['activeServer']
          : preferences.get('activeServer');
      settings = object(previous['settings']);
    } catch (_) {
      // With no trustworthy snapshot, do not overwrite either store.
      _storageUnavailable = true;
      throw PersistenceError(_unavailable);
    }
    final list = _decode(saved);
    return (
      servers: list is List
          ? list
                .whereType<Map>()
                .map((s) => Server.fromStorage(object(s)))
                .toList()
          : null,
      activeId: active is String ? active : null,
      settings: settings,
      proxy: NetworkProxy.restore(proxy),
      recoveryError: recoveryError,
    );
  }

  // Encode inside the guard. Both encoding and platform errors can contain
  // the serialized value. SharedPreferences caches edits before acknowledgement.
  Future<void> _writePreference(
    String key,
    String? Function() encode, {
    bool reportReloadFailure = true,
  }) async {
    try {
      final value = encode();
      final ok = value == null
          ? await preferences.remove(key)
          : await preferences.setString(key, value);
      if (ok) {
        _pendingWrites.remove(key);
        return;
      }
    } catch (_) {
      // A thrown write and a negative acknowledgement both require a reload.
    }
    try {
      await _reloadPreferences();
    } catch (_) {
      _pendingWrites.putIfAbsent(key, () => null);
      if (!reportReloadFailure) rethrow;
      throw PersistenceError('设置保存失败，无法重新读取本机设置');
    }
    throw PersistenceError('设置保存失败');
  }

  Future<void> writeSettings(Json next) =>
      _writePreference('settings', () => jsonEncode(next));

  Future<void> writeSelection(String? id) async {
    if (_matchesPreference('activeServer', id)) return;
    await _writePreference('activeServer', () => id);
  }

  String? _confirmedAiPreference(String key) {
    final value = _pendingWrites.containsKey(key)
        ? _pendingWrites[key]
        : preferences.get(key);
    return value as String?;
  }

  Future<void> _writeAiPreference(String key, String? value) {
    _pendingWrites.putIfAbsent(key, () => preferences.get(key));
    return _writePreference(key, () => value, reportReloadFailure: false);
  }

  // The target may reach disk before the rest of a backup. All readers of
  // this cache must see the previous value (including null) until commit.
  static final _backupTargets = Expando<({String? value})>();
  String? get aiTarget {
    final prior = _backupTargets[preferences];
    return prior == null ? _confirmedAiPreference(_aiTargetKey) : prior.value;
  }

  Future<void> writeAiTarget(String? target) async {
    if (_matchesPreference(_aiTargetKey, target)) return;
    await _writeAiPreference(_aiTargetKey, target);
  }

  // Permission stays local. Revoke old handles even if writing the new grant
  // fails or a subsequent backup rollback restores the previous services.
  RequestScope aiScope = RequestScope();
  late String? aiConsent = _pendingWrites.containsKey(_aiConsentKey)
      ? null
      : preferences.get(_aiConsentKey) as String?;
  String? get revocableAiConsent => _confirmedAiPreference(_aiConsentKey);
  Future<void> writeAiConsent(String? value) async {
    aiScope.cancel();
    aiScope = RequestScope();
    aiConsent = null;
    if (value == null && _matchesPreference(_aiConsentKey, null)) return;
    await _writeAiPreference(_aiConsentKey, value);
    aiConsent = value;
  }

  Future<String?> readAiServices() => secure.read(key: _aiServicesKey);
  Future<void> writeAiServices(String data) async {
    await writeAiConsent(null);
    await secure.write(key: _aiServicesKey, value: data);
  }

  Future<void> writeProxy(NetworkProxy value) => secure.write(
    key: _proxyKey,
    value: value.matches(NetworkProxy.off) ? null : jsonEncode(value.toJson()),
  );

  String _libraryKey(Server server, String id) =>
      'library/${server.id}/${server.userId}/$id';

  Json libraryPreference(Server server, String id) =>
      object(_decode(preferences.get(_libraryKey(server, id))));
  Future<void> saveLibraryPreference(Server server, String id, Json value) =>
      preferences.setString(_libraryKey(server, id), jsonEncode(value));

  Future<String> embyNamespace(RequestScope scope) async {
    const key = 'emby.device.namespace.v1';
    scope.check();
    try {
      final saved = await secure.read(key: key);
      scope.check();
      if (saved != null && Uuid.isValidUUID(fromString: saved)) return saved;
      final created = const Uuid().v4();
      await secure.write(key: key, value: created);
      return created;
    } on Cancelled {
      rethrow;
    } catch (_) {
      throw PersistenceError('服务器连接保存失败');
    }
  }

  String _encodeServers(List<Server> items) =>
      jsonEncode(items.map((s) => s.toStorageJson()).toList());

  Future<void> writeServers(List<Server> servers) =>
      secure.write(key: 'servers', value: _encodeServers(servers));

  Future<void> writeBackup({
    required List<Server> previousServers,
    required Json previousSettings,
    List<Server>? servers,
    Json? settings,
    ({String services, String target})? ai,
    NetworkProxy? proxy,
    ({String? previous, String? next})? selection,
    RequestScope? scope,
  }) async {
    if (ai != null && _pendingWrites.containsKey(_aiTargetKey)) {
      await _reloadPreferences();
    }
    // Only secure storage may hold the previous account credentials.
    final snapshot = <String, dynamic>{
      'servers': _encodeServers(previousServers),
      'settings': previousSettings,
      if (selection != null) 'activeServer': selection.previous,
      if (proxy != null) 'networkProxy': await secure.read(key: _proxyKey),
      if (ai != null) ...{
        'aiServices': await readAiServices(),
        'aiTarget': aiTarget,
      },
    };
    final undo = jsonEncode(snapshot);
    scope?.check();
    await secure.write(key: _rollbackKey, value: undo);
    _pendingRollback = undo;
    _retainBackupTarget(snapshot);
    if (servers != null) await writeServers(servers);
    if (ai != null) {
      await writeAiServices(ai.services);
      await writeAiTarget(ai.target);
    }
    if (proxy != null) await writeProxy(proxy);
    if (settings != null) await writeSettings(settings);
    if (selection != null) await writeSelection(selection.next);
    scope?.check();
    await _clearRollback();
  }

  void _retainBackupTarget(Json snapshot) {
    if (snapshot.containsKey('aiServices')) {
      _backupTargets[preferences] = (value: snapshot['aiTarget'] as String?);
    }
  }

  // A missing key predates that field or leaves it untouched. An explicit
  // null restores the absence of a previously unset selection, proxy or AI.
  Future<bool> recover() async {
    if (_storageUnavailable) throw PersistenceError(_unavailable);
    final pending = _pendingRollback;
    if (pending == null) return false;
    try {
      final previous = jsonDecode(pending) as Json;
      _retainBackupTarget(previous);
      await secure.write(key: 'servers', value: previous['servers'] as String);
      if (previous.containsKey('aiServices')) {
        await secure.write(
          key: _aiServicesKey,
          value: previous['aiServices'] as String?,
        );
        await writeAiTarget(previous['aiTarget'] as String?);
      }
      if (supportsNetworkProxy && previous.containsKey('networkProxy')) {
        await secure.write(
          key: _proxyKey,
          value: previous['networkProxy'] as String?,
        );
      }
      if (previous.containsKey('activeServer')) {
        await writeSelection(previous['activeServer'] as String?);
      }
      await writeSettings(previous['settings'] as Json);
      await _clearRollback();
      return true;
    } catch (_) {
      throw PersistenceError('备份回滚未完成，将在下次写入或启动时重试');
    }
  }

  // Deleting the secure undo record commits all writes.
  Future<void> _clearRollback() async {
    await secure.delete(key: _rollbackKey);
    _pendingRollback = null;
    _backupTargets[preferences] = null;
  }
}
