import 'dart:convert';

import 'package:uuid/uuid.dart';

import '../../sync/server_sync.dart';
import '../ai_service.dart';
import '../api.dart';
import '../models.dart';
import '../network_proxy.dart';
import '../state.dart';
import 'preferences.dart';

typedef ConfirmRemoteAction = Future<bool> Function(
  String message,
  List<Object> arguments,
);

Future<void> confirmProxyChange(
  NetworkProxy current,
  NetworkProxy? next,
  ConfirmRemoteAction confirm,
) async {
  if (next == null || current.matches(next)) return;
  final approved = next.enabled
      ? await confirm('允许通过 {0} 转发应用内的 HTTP 和 HTTPS 请求？代理可以读取未加密的 HTTP 内容。', [
          next.url,
        ])
      : await confirm('允许更新代理设置并关闭代理？', const []);
  if (!approved) throw const Cancelled();
}

String remoteText(Object? value, {int max = 1024, bool empty = false}) {
  if (value is! String ||
      value.length > max ||
      (!empty && value.trim().isEmpty) ||
      RegExp(r'[\x00-\x1f\x7f]').hasMatch(value)) {
    throw const FormatException('无效的配置项');
  }
  return value.trim();
}

/// A browser can refer to TV-side drafts, never supply a serialized Server.
/// The snapshot and all drafts are scoped to a single pairing.
class RemoteEditor {
  RemoteEditor(this.app, this.preferences, this.confirm);
  final AppState app;
  final TvPreferences preferences;
  final ConfirmRemoteAction confirm;
  final _servers = <String, Server>{};
  List<AiService> _ai = [];
  String? _snapshot, _active;
  int _revision = -1, _settingsRevision = -1;

  void clear() {
    _snapshot = null;
    _servers.clear();
    _ai = [];
  }

  Json _describeServer(String id, Server server) => {
    'ref': id,
    'name': server.name,
    'address': _publicAddress(server.address),
    'protocol': server.protocol,
    'username': server.userName,
    'version': server.version,
    'imported': server.importedSession,
    if (server.isHttp)
      'httpStatus': server.needsHttpConsent ? 'pending' : 'plain',
  };

  String _publicAddress(String address) {
    try {
      parseStoredAddress(address);
      return address;
    } on FormatException {
      return '';
    }
  }

  Future<Json> snapshot(RequestScope scope) async {
    scope.check();
    final revision = app.revision, settingsRevision = app.settingsRevision;
    final ai = await AiSettings(app).snapshot();
    scope.check();
    if (app.revision != revision || app.settingsRevision != settingsRevision) {
      throw const FormatException('电视上的配置已更改，请重新读取');
    }
    clear();
    _revision = revision;
    _settingsRevision = settingsRevision;
    _active = app.selectedServer?.id;
    _snapshot = const Uuid().v4();
    _ai = ai.services;
    String? current;
    for (final server in app.servers) {
      final ref = const Uuid().v4();
      _servers[ref] = server;
      if (server.id == _active) current = ref;
    }
    return {
      'revision': _snapshot,
      'servers': [
        for (final e in _servers.entries) _describeServer(e.key, e.value),
      ],
      'active': current,
      'settings': preferences.read(app.settings),
      if (app.supportsNetworkProxy)
        'proxy': {
          'type': app.networkProxy.type.name,
          'url': app.networkProxy.url,
          'enabled': app.networkProxy.enabled,
          'blocked': app.networkProxy.blocked,
        },
      'services': [
        for (final (index, service) in _ai.indexed)
          {
            'ref': index,
            'name': service.name,
            'url': service.url,
            'model': service.model,
            'configured': service.key.isNotEmpty,
          },
      ],
      'target': ai.target,
    };
  }

  void check(Json data) {
    if (_snapshot == null ||
        data['revision'] != _snapshot ||
        _revision != app.revision ||
        _settingsRevision != app.settingsRevision ||
        _active != app.selectedServer?.id) {
      throw const FormatException('电视上的配置已更改，请重新读取');
    }
  }

  static String _address(String value) {
    // Only browser links to the media web UI may have a query or fragment.
    // Drop that entire suffix, preserving any reverse proxy prefix.
    final uri = Uri.tryParse(value.contains('://') ? value : 'https://$value');
    if (uri != null &&
        RegExp(r'/web(?:/|$)', caseSensitive: false).hasMatch(uri.path)) {
      return value.split(RegExp('[?#]')).first;
    }
    return value;
  }

  Future<Json> prepare(Json data, RequestScope scope) async {
    check(data);
    final old = _servers[data['ref']];
    if (data['ref'] != null && old == null ||
        _servers.length >= app.servers.length + 256) {
      throw const FormatException('无效的配置项');
    }
    final name = remoteText(data['name'], empty: true);
    final address = _address(remoteText(data['address'], max: 8192));
    final protocol = remoteText(data['protocol']);
    final user = remoteText(data['username']);
    if (!const ['emby', 'jellyfin'].contains(protocol)) {
      throw const FormatException('无效的配置项');
    }
    final endpoint = mediaServerAddress(address);
    final sameAddress =
        old != null &&
        old.protocol == protocol &&
        (old.address == endpoint.toString() ||
            old.address ==
                mediaServerAddress(address, stripWebPath: true).toString());
    final password = data['password'];
    final register = data['register'] == true;
    final login =
        !sameAddress ||
        old.userName != user ||
        register ||
        data['login'] == true ||
        password != null;
    if (login && (password is! String || password.length > 8192)) {
      throw const FormatException('请重新登录');
    }
    Future<bool> approveHttp(String origin) async {
      final allowed = await confirm(httpWarning, [origin]);
      scope.check();
      check(data);
      return allowed;
    }

    final Server next;
    if (login) {
      next = await app.authenticateServer(
        name: name,
        address: address,
        protocol: protocol,
        username: user,
        password: password,
        scope: scope,
        existing: old,
        confirmHttp: approveHttp,
        registerDevice: register || !sameAddress,
      );
    } else {
      var saved = old;
      if (data['test'] == true) {
        saved = await app.confirmSavedHttp(saved, approveHttp);
        scope.check();
        check(data);
        final failures = await checkRestoredSessions(
          [saved],
          scope,
          identity: app.clientIdentity,
        );
        if (failures.isNotEmpty) throw failures.values.first;
      }
      next = name.isEmpty || name == saved.name
          ? saved
          : Server.fromStorage({...saved.toStorageJson(), 'name': name});
    }
    scope.check();
    check(data);
    final ref = identical(old, next)
        ? data['ref'] as String
        : const Uuid().v4();
    _servers[ref] = next;
    return _describeServer(ref, next);
  }

  AiService _service(Json item, {bool fetching = false}) {
    final ref = item['ref'];
    if (ref != null && (ref is! int || ref < 0 || ref >= _ai.length)) {
      throw const FormatException('AI 配置无效');
    }
    final old = ref is int ? _ai[ref] : null;
    final url = aiAddress(remoteText(item['url'], max: 8192));
    // A different base URL (including its path) never inherits a saved key.
    final key = item['key'] != null
        ? remoteText(item['key'], max: 8192, empty: true)
        : url == old?.url
        ? old!.key
        : '';
    return AiService.fromJson({
      'name': remoteText(item['name']),
      'url': url,
      'key': key,
      'model': fetching ? '-' : remoteText(item['model']),
    });
  }

  Future<Json> testAi(
    Json data,
    RequestScope scope, {
    required bool models,
  }) async {
    check(data);
    final service = _service(object(data['service']), fetching: models);
    Future<bool> approve(String message, List<Object> args) async {
      final allowed = await confirm(message, args);
      scope.check();
      check(data);
      return allowed;
    }
    if (models) {
      final ids = await service.models(scope, approve);
      scope.check();
      check(data);
      return {'models': ids};
    }
    await service.testConnection(scope, approve);
    scope.check();
    check(data);
    return {};
  }

  Future<void> save(Json data, RequestScope scope) async {
    scope.check();
    check(data);
    final refs = data['servers'],
        active = data['active'],
        edits = data['settings'];
    if (refs is! List ||
        edits is! Json ||
        (refs.isEmpty ? active != null : !refs.contains(active))) {
      throw const FormatException('无效的配置项');
    }
    final next = <Server>[];
    final ids = <String>{};
    for (final ref in refs) {
      final server = _servers[ref];
      if (server == null || !ids.add(server.id)) {
        throw const FormatException('无效的配置项');
      }
      next.add(server);
    }
    final selected = _servers[active];
    if (selected != null &&
        selected.needsHttpConsent &&
        !(selected.blockedHttp && selected.id == _active)) {
      next[next.indexOf(selected)] = await app.confirmSavedHttp(
        selected,
        (origin) => confirm(httpWarning, [origin]),
      );
      scope.check();
      check(data);
    }
    final settings = preferences.apply(app.settings, edits);
    if (data.containsKey('proxy') && !app.supportsNetworkProxy) {
      throw const FormatException('无效的配置项');
    }
    final proxy = data.containsKey('proxy')
        ? NetworkProxy.fromJson(data['proxy'])
        : null;
    ({String services, String target})? ai;
    if (data.containsKey('services')) {
      final services = data['services'];
      if (services is! List || services.length > 256) {
        throw const FormatException('AI 配置无效');
      }
      final used = <int>{};
      final parsed = <AiService>[];
      for (final item in services) {
        final fields = object(item);
        final ref = fields['ref'];
        if (ref is int && !used.add(ref)) {
          throw const FormatException('AI 配置无效');
        }
        parsed.add(_service(fields));
      }
      final backup = AiBackup(parsed, remoteText(data['target']));
      ai = (services: jsonEncode(backup.services), target: backup.target);
    }
    final removed = app.servers.where((s) => !ids.contains(s.id)).length;
    if (removed > 0 && !await confirm('允许从电视移除 {0} 个服务器连接？', [removed])) {
      throw const Cancelled();
    }
    scope.check();
    check(data);
    await confirmProxyChange(app.networkProxy, proxy, confirm);
    scope.check();
    check(data);
    await app.restoreBackup(
      next,
      nextSettings: edits.isEmpty ? null : settings,
      nextAi: ai,
      nextProxy: proxy,
      expectedRevision: _revision,
      expectedSettingsRevision: _settingsRevision,
      selection: (previous: _active, next: _servers[active]?.id),
      scope: scope,
    );
    clear();
  }

  Future<void> reset(Json data, RequestScope scope) async {
    if (!await confirm(
      app.networkProxy.matches(NetworkProxy.off) ? '恢复默认设置' : '恢复默认设置并清除代理？',
      const [],
    )) {
      throw const Cancelled();
    }
    scope.check();
    check(data);
    await app.restoreBackup(
      app.servers,
      nextSettings: AppState.defaults,
      nextProxy: NetworkProxy.off,
      expectedRevision: _revision,
      expectedSettingsRevision: _settingsRevision,
      selection: (previous: _active, next: _active),
      scope: scope,
    );
    clear();
  }
}
