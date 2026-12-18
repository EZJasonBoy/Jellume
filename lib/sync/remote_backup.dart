import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/api.dart';
import '../core/models.dart';
import '../core/remote/editor.dart';
import '../core/state.dart';
import 'backup_coordinator.dart';
import 'cloud_backup.dart';
import 'server_sync.dart';

/// The store (and its version/ETag) belongs to exactly one preview. The
/// browser only gets counts and version dates, never a decrypted snapshot.
class RemoteBackup {
  RemoteBackup(this.app, this.confirm, {required bool appleTv, this.openStore})
    : providers = backupProviders(
        appleTv ? TargetPlatform.iOS : TargetPlatform.android,
        web: false,
        appleTv: appleTv,
      );
  final AppState app;
  final ConfirmRemoteAction confirm;
  final List<BackupProvider> providers;
  final BackupStore Function(BackupProvider, ChooseBackup?)? openStore;
  _Operation? _operation;

  Json get options {
    final selected = app.preferences.get('cloudBackup/provider');
    var directory = string(app.preferences.get('webdav/directory'));
    if (directory.isNotEmpty) {
      try {
        syncAddress(directory);
      } on FormatException {
        directory = '';
      }
    }
    return {
      'providers': [for (final provider in providers) provider.name],
      'provider':
          providers.where((v) => v.name == selected).firstOrNull?.name ??
          providers.first.name,
      'directory': directory,
      'user': string(app.preferences.get('webdav/user')),
    };
  }

  void cancel() {
    _operation?.close();
    _operation = null;
  }

  Future<Json> start(Json data) async {
    cancel();
    final selected = providers
        .where((v) => v.name == data['provider'])
        .firstOrNull;
    final secret = data['secret'];
    if (selected == null || data['upload'] is! bool) {
      throw const FormatException('无效的配置项');
    }
    if (secret is! String || secret.length < 10) {
      throw const FormatException('加密口令至少 10 个字符');
    }
    if (secret.length > 1024) throw const FormatException('加密口令须为 10–1024 个字符');
    final upload = data['upload'] as bool;
    final dav = selected == BackupProvider.webDav;
    final directory = dav ? remoteText(data['directory'], max: 8192) : '';
    final user = dav ? remoteText(data['user'], empty: true) : '';
    final address = dav ? syncAddress(directory) : null;
    final work = _Operation();
    final ChooseBackup? choose = upload ? null : work.choose;
    final store = work.store =
        openStore?.call(selected, choose) ??
        switch (selected) {
          BackupProvider.webDav => WebDavBackup(
            address!,
            user,
            string(data['password']),
          ),
          BackupProvider.iCloud => ICloudBackup(),
          BackupProvider.googleDrive => GoogleDriveBackup(
            chooseVersion: choose,
          ),
        };
    work.destination = switch (selected) {
      BackupProvider.webDav => directory,
      BackupProvider.iCloud => 'iCloud',
      BackupProvider.googleDrive => 'Google Drive',
    };
    _operation = work;
    work.timer = Timer(const Duration(minutes: 3), cancel);
    work.coordinator = BackupCoordinator(app, store);
    if (upload) work.secret = secret;
    try {
      if (address != null &&
          address.scheme == 'http' &&
          app.flag(networkSetting)) {
        if (!await confirm(davHttpWarning, [address.origin])) {
          throw const Cancelled();
        }
        store.check();
      }
      work.preview = work.coordinator.preview(upload, secret).then((preview) {
        store.check();
        work.result = preview;
        return <String, dynamic>{
          'upload': upload,
          'count': preview.servers.length,
          if (preview.hasBlockedHttp) 'blockedHttp': true,
          'ai': preview.ai?.services.length,
          'proxyEnabled': preview.proxy?.enabled,
          'account': store.account,
          if (preview is UploadPreview) ...{
            'remote': preview.remoteCount,
            'total': preview.settings.length,
          },
          if (preview is RestorePreview) ...{
            'added': preview.plan.added,
            'updated': preview.plan.updated,
            'retained': preview.plan.retained,
            'changed': preview.settings.included
                ? preview.settings.changed
                : null,
          },
        };
      });
      final result = await Future.any([work.preview, work.versions.future]);
      store.check();
      // Match the native form. Passwords and passphrases stay in this operation.
      if (dav) {
        await app.preferences.setString('webdav/directory', directory);
        await app.preferences.setString('webdav/user', user);
      }
      await app.preferences.setString('cloudBackup/provider', selected.name);
      store.check();
      return result;
    } catch (_) {
      if (identical(work, _operation)) cancel();
      rethrow;
    }
  }

  Future<Json> chooseVersion(Json data) async {
    final work = _operation;
    final index = data['index'];
    if (work == null ||
        work.store.closed ||
        work.choice.isCompleted ||
        index is! int ||
        index < 0 ||
        index >= work.ids.length) {
      throw const Cancelled();
    }
    work.choice.complete(work.ids[index]);
    try {
      return await work.preview;
    } catch (_) {
      if (identical(work, _operation)) cancel();
      rethrow;
    }
  }

  Future<Json> apply() async {
    final work = _operation;
    final preview = work?.result;
    if (work == null || preview == null) throw const Cancelled();
    work.store.check();
    try {
      final accepted = await confirm(
        preview is UploadPreview
            ? '允许将包含登录凭据的加密备份上传到 {0}？'
            : '允许从 {0} 恢复备份并修改电视配置？',
        [work.destination],
      );
      if (!accepted) throw const Cancelled();
      work.store.check();
      if (preview is UploadPreview) {
        await work.coordinator.upload(preview, work.secret!, work.beginSaving);
        return {'failed': 0};
      }
      final restore = preview as RestorePreview;
      await confirmProxyChange(app.networkProxy, restore.proxy, confirm);
      work.store.check();
      final destinations = restore.httpDestinations;
      if (destinations.isNotEmpty &&
          app.flag(networkSetting) &&
          !await confirm(httpWarning, [destinations])) {
        throw const Cancelled();
      }
      work.store.check();
      final failures = await work.coordinator.restore(
        restore,
        work.scope,
        work.beginSaving,
      );
      return {'failed': failures.length};
    } finally {
      if (identical(work, _operation)) cancel();
    }
  }
}

class _Operation {
  late final BackupStore store;
  late final BackupCoordinator coordinator;
  late final Future<Json> preview;
  late final String destination;
  final versions = Completer<Json>();
  final choice = Completer<String?>();
  final scope = RequestScope();
  List<String> ids = [];
  String? secret;
  BackupPreview? result;
  Timer? timer;

  Future<String?> choose(List<DriveVersion> items) {
    store.check();
    ids = [for (final v in items) v.id];
    versions.complete({
      'versions': [for (final v in items) v.created.millisecondsSinceEpoch],
    });
    return choice.future;
  }

  void beginSaving() {
    store.check();
    timer?.cancel();
  }

  void close() {
    timer?.cancel();
    if (!choice.isCompleted) choice.complete(null);
    scope.cancel();
    secret = null;
    result = null;
    store.close();
  }
}
