import 'dart:async';
import 'dart:convert';
import 'dart:typed_data' show BytesBuilder;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

import '../core/api.dart';
import '../core/backup_preferences.dart';
import '../core/network_proxy.dart';
import 'server_sync.dart';

export '../core/backup_preferences.dart';

List<BackupProvider> backupProviders(
  TargetPlatform platform, {
  required bool web,
  bool appleTv = false,
}) {
  if (web) return [BackupProvider.webDav];
  if (appleTv) return [BackupProvider.iCloud, BackupProvider.webDav];
  return switch (platform) {
    TargetPlatform.iOS => BackupProvider.values,
    TargetPlatform.android => [
      BackupProvider.googleDrive,
      BackupProvider.webDav,
    ],
    _ => [BackupProvider.webDav],
  };
}

const backupConflict = '云端配置已改变，请重新预览后再同步';

/// A single preview and its confirmed write share an account and revision.
abstract class BackupStore {
  bool closed = false;
  String? get account => null;
  Future<String?> read();
  Future<void> write(String encrypted);
  void check() {
    if (closed) throw const Cancelled();
  }

  void close() => closed = true;
}

class WebDavBackup extends BackupStore {
  WebDavBackup(this.address, this.user, this.password);
  final Uri address;
  final String user, password;
  final _dav = WebDav();
  String? _etag;
  bool _create = false;

  @override
  Future<String?> read() async {
    final remote = await _dav.read(address, user, password);
    _etag = remote.etag;
    _create = remote.body == null;
    return remote.body;
  }

  @override
  Future<void> write(String encrypted) => _dav.write(
    address,
    user,
    password,
    encrypted,
    etag: _etag,
    create: _create,
  );

  @override
  void close() {
    super.close();
    _dav.close();
  }
}

class ICloudBackup extends BackupStore {
  static const channel = MethodChannel('app.altriayu.jellume/cloud');
  String? _account, _tag;

  Future<T?> _call<T>(String method, [Object? args]) async {
    check();
    try {
      final value = await channel.invokeMethod<T>(method, args);
      check();
      return value;
    } on PlatformException catch (error) {
      throw FormatException(switch (error.code) {
        'account' => '请在系统设置中登录 iCloud 并允许本应用使用 iCloud',
        'conflict' => backupConflict,
        'quota' => 'iCloud 储存空间不足',
        'size' => '同步配置过大',
        'configuration' => '此版本尚未配置 iCloud 容器',
        'permission' => 'iCloud 拒绝访问备份，请检查应用的 iCloud 授权',
        _ => '无法访问 iCloud，请检查网络后重试',
      });
    }
  }

  @override
  Future<String?> read() async {
    final result = await _call<Map>('read');
    _account = result?['account'] as String?;
    if (_account == null) throw const FormatException('无法访问 iCloud，请检查网络后重试');
    _tag = result?['tag'] as String?;
    return result?['body'] as String?;
  }

  @override
  Future<void> write(String encrypted) => _call<void>('write', {
    'account': _account,
    'tag': _tag,
    'body': encrypted,
  });
}

const _driveScope = 'https://www.googleapis.com/auth/drive.appdata';
Future<void>? _initialization;

Future<bool> iosDriveConfigured() async =>
    await ICloudBackup.channel.invokeMethod<bool>('googleConfigured') == true;

Future<String> authorizeDrive() async {
  final signIn = GoogleSignIn.instance;
  if (defaultTargetPlatform == TargetPlatform.iOS &&
      !await iosDriveConfigured()) {
    throw const FormatException('Google Drive 授权配置不可用');
  }
  try {
    await (_initialization ??= signIn.initialize());
  } catch (_) {
    _initialization = null;
    throw const FormatException('Google Drive 授权配置不可用');
  }
  try {
    var client = signIn.authorizationClient;
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      final account = await signIn.authenticate(scopeHint: [_driveScope]);
      client = account.authorizationClient;
    }
    final token = await client.authorizeScopes([_driveScope]);
    return token.accessToken;
  } on GoogleSignInException catch (error) {
    if (error.code == GoogleSignInExceptionCode.canceled) {
      throw const Cancelled();
    }
    throw const FormatException('Google Drive 授权失败，请检查账号和应用授权配置');
  }
}

typedef DriveVersion = ({String id, DateTime created});
typedef ChooseBackup = Future<String?> Function(List<DriveVersion> versions);

/// Drive filenames are not unique. Publish immutable snapshots so simultaneous
/// first writes (or a retry after a lost response) cannot destroy either copy.
class GoogleDriveBackup extends BackupStore {
  GoogleDriveBackup({
    this.chooseVersion,
    Future<String> Function()? authorize,
    http.Client? client,
  }) : _authorize = authorize ?? authorizeDrive,
       _client = client ?? AppNetwork.client();
  final ChooseBackup? chooseVersion;
  final Future<String> Function() _authorize;
  final http.Client _client;
  String? _token, _latest;
  @override
  String? account;
  static const _filename = 'myjellyfinclient-servers-v1.json';

  Future<String> _request(http.Request request) async {
    check();
    request.followRedirects = false;
    request.headers['Authorization'] = 'Bearer $_token';
    final response = await _client
        .send(request)
        .timeout(const Duration(seconds: 30));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      await response.stream.listen(null).cancel();
      check();
      if (response.statusCode == 401) {
        await GoogleSignIn.instance.authorizationClient.clearAuthorizationToken(
          accessToken: _token!,
        );
        throw const FormatException('Google Drive 授权已失效，请重试');
      }
      throw ApiException(response.statusCode);
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.stream.timeout(
      const Duration(seconds: 30),
    )) {
      check();
      if (bytes.length + chunk.length > syncLimit) {
        throw const FormatException('同步配置过大');
      }
      bytes.add(chunk);
    }
    check();
    return utf8.decode(bytes.takeBytes());
  }

  Future<String> _get(String path, Map<String, String> params) => _request(
    http.Request(
      'GET',
      Uri.https('www.googleapis.com', '/drive/v3/$path', params),
    ),
  );

  Future<List<DriveVersion>> _versions({bool latestOnly = false}) async {
    final versions = <DriveVersion>[];
    final seen = <String>{};
    String? page;
    do {
      final response = jsonDecode(
        await _get('files', {
          'spaces': 'appDataFolder',
          'q': "name = '$_filename' and trashed = false",
          'fields': 'nextPageToken,files(id,createdTime)',
          'orderBy': 'createdTime desc',
          'pageSize': latestOnly ? '1' : '100',
          'pageToken': ?page,
        }),
      ) as Map;
      for (final file in response['files'] as List) {
        versions.add((
          id: file['id'] as String,
          created: DateTime.parse(file['createdTime'] as String),
        ));
      }
      page = response['nextPageToken'] as String?;
      if (page != null && !seen.add(page)) {
        throw const FormatException('云端配置无效');
      }
    } while (page != null && !(latestOnly && versions.isNotEmpty));
    return versions;
  }

  @override
  Future<String?> read() async {
    _token = await _authorize();
    check();
    final info = jsonDecode(
      await _get('about', {'fields': 'user(emailAddress)'}),
    ) as Map;
    account = info['user']?['emailAddress'] as String?;
    final versions = await _versions(latestOnly: chooseVersion == null);
    if (versions.isEmpty) return null;
    _latest = versions.first.id;
    final id = versions.length > 1 && chooseVersion != null
        ? await chooseVersion!(versions)
        : _latest;
    if (id == null) throw const Cancelled();
    check();
    return _get('files/${Uri.encodeComponent(id)}', {'alt': 'media'});
  }

  @override
  Future<void> write(String encrypted) async {
    final latest = await _versions(latestOnly: true);
    if (latest.firstOrNull?.id != _latest) {
      throw const FormatException(backupConflict);
    }
    final boundary = const Uuid().v4();
    final metadata = jsonEncode({
      'name': _filename,
      'parents': ['appDataFolder'],
      'mimeType': 'application/json',
    });
    final request =
        http.Request(
            'POST',
            Uri.https('www.googleapis.com', '/upload/drive/v3/files', {
              'uploadType': 'multipart',
              'fields': 'id',
            }),
          )
          ..headers['Content-Type'] = 'multipart/related; boundary=$boundary'
          ..bodyBytes = utf8.encode(
            '--$boundary\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n$metadata\r\n--$boundary\r\nContent-Type: application/json\r\n\r\n$encrypted\r\n--$boundary--\r\n',
          );
    await _request(request);
  }

  @override
  void close() {
    super.close();
    _client.close();
    _token = null;
  }
}
