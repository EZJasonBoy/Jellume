import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';
import 'state.dart' show PersistenceError;

enum BackupProvider { iCloud, googleDrive, webDav }

/// The native page and the paired TV editor share the same local defaults.
/// Passwords and encryption passphrases stay with the active operation.
extension BackupPreferences on SharedPreferences {
  static const _provider = 'cloudBackup/provider';
  static const _location = 'webdav/location';
  static final _queues = Expando<_BackupWrites>();

  _BackupWrites get _writes => _queues[this] ??= _BackupWrites(this);

  ({String directory, String user}) _readWebDav() {
    final raw = _writes.read(_location);
    if (raw == null) {
      return (
        directory: string(get('webdav/directory')),
        user: string(get('webdav/user')),
      );
    }
    try {
      if (jsonDecode(string(raw)) case {
        'directory': String directory,
        'user': String user,
      }) {
        return (directory: directory, user: user);
      }
    } on FormatException {
      // Never combine an incomplete record with a legacy account.
    }
    return (directory: '', user: '');
  }

  ({BackupProvider provider, String directory, String user}) backupLocation(
    List<BackupProvider> available,
  ) {
    final saved = _writes.read(_provider);
    final dav = _readWebDav();
    return (
      provider:
          available.where((p) => p.name == saved).firstOrNull ??
          available.first,
      directory: dav.directory,
      user: dav.user,
    );
  }

  Future<void> saveBackupLocation({
    BackupProvider? provider,
    ({String directory, String user})? webDav,
    void Function()? check,
  }) {
    final queue = _writes;
    final write = queue.tail.then((_) async {
      check?.call();
      // Persist the pair in one operation before selecting the provider.
      if (webDav != null) {
        await queue.save(
          _location,
          jsonEncode({'directory': webDav.directory, 'user': webDav.user}),
        );
      }
      if (provider != null) await queue.save(_provider, provider.name);
    });
    queue.tail = write.catchError((Object _) {});
    return write;
  }
}

final class _BackupWrites {
  _BackupWrites(this.preferences);
  final SharedPreferences preferences;
  Future<void> tail = Future.value();

  // SharedPreferences publishes values before the platform confirms them.
  // Keep the previous pair available without reloading unrelated settings.
  final _previous = <String, Object?>{};
  Object? read(String key) =>
      _previous.containsKey(key) ? _previous[key] : preferences.get(key);

  Future<void> save(String key, String value) async {
    _previous.putIfAbsent(key, () => preferences.get(key));
    try {
      if (await preferences.setString(key, value)) {
        _previous.remove(key);
        return;
      }
    } catch (_) {
      // Platform errors can contain the address or account.
    }
    throw PersistenceError('设置保存失败');
  }
}
