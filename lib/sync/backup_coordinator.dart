import 'dart:convert';

import '../core/ai_service.dart';
import '../core/api.dart';
import '../core/client_identity.dart';
import '../core/models.dart';
import '../core/network_proxy.dart';
import '../core/state.dart';
import 'cloud_backup.dart';
import 'server_sync.dart';

/// Captures the local revision and keeps the same store (and its ETag) from
/// preview through confirmation. The passphrase is never stored on the object.
class BackupCoordinator {
  BackupCoordinator(this._app, this._store)
    : _revision = _app.revision,
      _settingsRevision = _app.settingsRevision,
      _local = List.unmodifiable(_app.servers),
      _settings = Map.unmodifiable(_app.settings);

  final AppState _app;
  final BackupStore _store;
  final int _revision, _settingsRevision;
  final List<Server> _local;
  final Json _settings;

  Future<BackupPreview> preview(bool upload, String passphrase) async {
    _store.check();
    if (upload && _app.networkProxy.blocked) {
      throw const FormatException('无法读取代理设置，请重新保存');
    }
    final remote = await _store.read();
    _store.check();
    if (!upload && remote == null) {
      throw const FormatException('云端尚无同步文件，请先从其他客户端上传');
    }
    final incoming = remote == null
        ? const SyncSnapshot(servers: [])
        : await decryptSnapshot(remote, passphrase);
    _store.check();
    if (upload) {
      final ai = await AiSettings(_app).snapshot();
      _checkRevision(true);
      return UploadPreview(
        _local,
        exportSettings(_settings),
        incoming.servers.length,
        ai,
        // A phone updating a shared snapshot preserves the TV's settings
        // without importing or activating its proxy on the phone.
        _app.supportsNetworkProxy ? _app.networkProxy : incoming.proxy,
      );
    }
    return RestorePreview(
      planImport(_local, incoming.servers),
      planSettingsImport(_settings, incoming.settings),
      incoming.ai,
      proxy: _app.supportsNetworkProxy ? incoming.proxy : null,
    );
  }

  void _checkRevision(bool includesSettings) {
    _store.check();
    if (_revision != _app.revision) {
      throw const FormatException('本机服务器列表已改变，请重新预览');
    }
    if (includesSettings && _settingsRevision != _app.settingsRevision) {
      throw const FormatException('本机设置已改变，请重新预览');
    }
  }

  Future<void> upload(
    UploadPreview preview,
    String passphrase,
    void Function() saving,
  ) async {
    _checkRevision(true);
    final encrypted = await encryptSnapshot(
      preview.servers,
      passphrase,
      settings: preview.settings,
      ai: preview.ai,
      proxy: preview.proxy,
    );
    _checkRevision(true);
    saving();
    await _store.write(encrypted);
  }

  Future<Map<Server, Object>> restore(
    RestorePreview preview,
    RequestScope scope,
    void Function() saving,
  ) async {
    final plan = preview.plan;
    final settings = preview.settings;
    final ai = preview.ai;
    final proxy = _app.supportsNetworkProxy ? preview.proxy : null;
    final includesSettings = settings.included || ai != null || proxy != null;
    _checkRevision(includesSettings);
    final failures = await checkRestoredSessions(
      // Restored exceptions stay offline. Selecting each server explicitly
      // prompts on this device before its token can be used.
      preview._incoming.where((s) => !s.needsHttpConsent),
      scope,
      restoringProxy: proxy,
      identity: settings.included
          ? ClientIdentity((key) => settings.settings[key])
          : _app.clientIdentity,
    );
    _checkRevision(includesSettings);
    scope.check();
    saving();
    await _app.restoreBackup(
      plan.servers,
      nextAi: ai == null
          ? null
          : (services: jsonEncode(ai.services), target: ai.target),
      nextSettings: settings.included ? settings.settings : null,
      nextProxy: proxy,
      expectedRevision: _revision,
      expectedSettingsRevision: _settingsRevision,
      scope: scope,
    );
    return failures;
  }
}

sealed class BackupPreview {
  bool get hasBlockedHttp =>
      servers.any((server) => server.blockedHttp || server.hasHttpException);
  List<Server> get servers;
  AiBackup? get ai;
  NetworkProxy? get proxy;
}

final class UploadPreview extends BackupPreview {
  UploadPreview(
    this.servers,
    this.settings,
    this.remoteCount,
    this.ai,
    this.proxy,
  );
  @override
  final NetworkProxy? proxy;
  @override
  final AiBackup ai;
  @override
  final List<Server> servers;
  final Json settings;
  final int remoteCount;
}

final class RestorePreview extends BackupPreview {
  RestorePreview(this.plan, this.settings, this.ai, {this.proxy});
  @override
  final NetworkProxy? proxy;
  @override
  final AiBackup? ai;
  final ImportPlan plan;
  final SettingsImportPlan settings;
  @override
  List<Server> get servers => plan.servers;

  // Local connections retained by the merge keep their current permission.
  Iterable<Server> get _incoming => servers.take(plan.added + plan.updated);
  Iterable<Server> get pendingHttp =>
      _incoming.where((s) => s.needsHttpConsent);
  @override
  bool get hasBlockedHttp => pendingHttp.isNotEmpty;

  String get httpDestinations => _incoming
      .where((server) => !server.blockedHttp)
      .map((server) => normalizeAddress(server.address))
      .where((uri) => uri.scheme == 'http')
      .map((uri) => uri.origin)
      .toSet()
      .join('、');
}
