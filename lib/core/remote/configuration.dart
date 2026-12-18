import '../../sync/remote_backup.dart';
import '../../sync/remote_trakt.dart';
import '../../sync/trakt_api.dart';
import '../ai_service.dart';
import '../api.dart';
import '../models.dart';
import '../network_policy.dart';
import '../network_proxy.dart';
import '../state.dart';
import 'editor.dart';
import 'preferences.dart';

/// A command boundary separate from both the LAN transport and the TV route.
/// Only explicit projections may cross it, never preferences, exceptions or
/// backup files as a whole.
class RemoteConfiguration {
  RemoteConfiguration(
    this.app, {
    required this.appleTv,
    required this.device,
    required this.confirm,
    required this.cache,
  });
  final AppState app;
  final bool appleTv;
  final Map<String, String> device;
  final ConfirmRemoteAction confirm;
  final Future<Json> Function(String? clear) cache;
  final _lifetime = RequestScope();
  late final _editor = RemoteEditor(
    app,
    TvPreferences(
      appleTv: appleTv,
      directMediaCodec: app.supportsDirectMediaCodec,
    ),
    confirm,
  );
  late final _backup = RemoteBackup(app, confirm, appleTv: appleTv);
  late final _trakt = RemoteTrakt(app.trakt, confirm);
  RequestScope? _request;

  void close() {
    _lifetime.cancel();
    _backup.cancel();
    _trakt.cancel();
    _editor.clear();
  }

  Future<Json> _state(RequestScope scope) async => {
    ...await _editor.snapshot(scope),
    'device': {
      'name': device['device'],
      'version': device['version'],
      'build': device['build'],
      'platform': appleTv ? 'Apple TV' : 'Android TV',
    },
    'fields': _editor.preferences.describe(),
    'languages': translationLanguages,
    'backup': _backup.options,
    'trakt': _trakt.status,
  };

  Future<Json> handle(String action, Json data) async {
    _lifetime.check();
    if (action == 'cancel') {
      _request?.cancel();
      _backup.cancel();
      _trakt.cancel();
      return {};
    }
    if (_request != null) throw const FormatException('请等待当前操作完成');
    final scope = _request = RequestScope.linked([_lifetime]);
    try {
      if (action != 'read' && action != 'cache' && action != 'traktCancel') {
        _editor.check(data);
      }
      switch (action) {
        case 'read':
          _backup.cancel();
          return await _state(scope);
        case 'prepare':
          return await _editor.prepare(data, scope);
        case 'save':
          _backup.cancel();
          _trakt.cancel();
          await _editor.save(data, scope);
          return await _state(scope);
        case 'aiModels':
        case 'aiTest':
          return await _editor.testAi(
            data,
            scope,
            models: action == 'aiModels',
          );
        case 'backupPreview':
          return await _backup.start(data);
        case 'backupVersion':
          return await _backup.chooseVersion(data);
        case 'backupApply':
          final result = await _backup.apply();
          return {...result, 'state': await _state(scope)};
        case 'cache':
          return await cache(null);
        case 'clearCache':
          final type = data['type'];
          if (type != 'images' && type != 'translations') {
            throw const FormatException('无效的配置项');
          }
          return await cache(type as String);
        case 'reset':
          _backup.cancel();
          await _editor.reset(data, scope);
          return await _state(scope);
        default:
          return await _trakt.handle(action, data, _lifetime);
      }
    } finally {
      scope.cancel();
      _request = null;
    }
  }
}

/// Never return platform/network error strings. They can contain request
/// bodies, credentials or endpoint URLs. Only known message keys are allowed.
String remoteError(Object error) => switch (error) {
  Cancelled() => '操作已取消',
  LoginException(:final message) => message,
  ApiException(status: 401 || 403) => '登录失败，请检查账号或密钥',
  TraktFailure.denied => '你拒绝了 Trakt 授权。',
  TraktFailure.expired => '授权码已过期，请重新连接。',
  TraktFailure.unauthorized => 'Trakt 授权已失效，请断开后重新连接。',
  TraktFailure.storage => '无法保存 Trakt 设置，请检查设备存储。',
  TraktFailure.unavailable => '暂时无法连接 Trakt，请稍后重试。',
  PersistenceError() => '保存失败',
  FormatException(:final message)
      when const {
        '电视上的配置已更改，请重新读取',
        '本机服务器列表已改变，请重新预览',
        '本机设置已改变，请重新预览',
        '请重新登录',
        '无效的配置项',
        '请等待当前操作完成',
        'AI 配置无效',
        NetworkProxy.invalidMessage,
        '无法读取代理设置，请重新保存',
        '云端配置已改变，请重新预览后再同步',
        '加密口令至少 10 个字符',
        '云端尚无同步文件，请先从其他客户端上传',
        httpPolicyMessage,
        '请输入有效的 HTTP 或 HTTPS 服务器地址，不含账号、参数或片段',
        aiHttpError,
        '请在系统设置中登录 iCloud 并允许本应用使用 iCloud',
        'Google Drive 授权失败，请检查账号和应用授权配置',
        '服务器没有提供强 ETag，无法安全覆盖，请使用支持 ETag 的 WebDAV',
        '无法解密配置：口令不正确或文件已损坏',
        '加密口令须为 10–1024 个字符',
        '服务器登录响应无效',
      }.contains(message) =>
    message,
  _ => '操作失败，请检查配置和网络后重试',
};
