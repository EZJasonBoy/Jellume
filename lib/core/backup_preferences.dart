import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart' show parseStoredAddress;
import 'models.dart';
import 'state.dart' show PersistenceError;

enum BackupProvider { iCloud, googleDrive, webDav }

typedef _Location = ({String provider, String directory, String user});

final class _BackupWrites {
  Future<void> tail = Future.value();
  // SharedPreferences changes its cache before the platform acknowledges a
  // write. Keep the last confirmed value without reloading unrelated settings.
  _Location? previous;
}

/// The native page and the paired TV editor share the same local defaults.
/// Passwords and encryption passphrases stay with the active operation.
extension BackupPreferences on SharedPreferences {
  static const _key = 'cloudBackup/location';
  static final _queues = Expando<_BackupWrites>();
  _BackupWrites get _writes => _queues[this] ??= _BackupWrites();

  _Location _readLocation() {
    if (_writes.previous case final previous?) return previous;
    final raw = get(_key);
    try {
      final value = raw == null
          ? {
              'provider': string(get('cloudBackup/provider')),
              'directory': string(get('webdav/directory')),
              'user': string(get('webdav/user')),
            }
          : jsonDecode(string(raw));
      if (value case {
        'provider': String provider,
        'directory': String directory,
        'user': String user,
      }) {
        if (directory.isNotEmpty) parseStoredAddress(directory);
        return (provider: provider, directory: directory, user: user);
      }
    } on FormatException {
      // Never mix a malformed record with legacy credentials.
    }
    return (provider: '', directory: '', user: '');
  }

  ({BackupProvider provider, String directory, String user}) backupLocation(
    List<BackupProvider> available,
  ) {
    final saved = _readLocation();
    return (
      provider:
          available.where((p) => p.name == saved.provider).firstOrNull ??
          available.first,
      directory: saved.directory,
      user: saved.user,
    );
  }

  Future<void> saveBackupLocation({
    required BackupProvider provider,
    ({String directory, String user})? webDav,
    void Function()? check,
  }) {
    final queue = _writes;
    final write = queue.tail.then((_) async {
      check?.call();
      // Merge inside the queue. Switching providers must retain the latest
      // confirmed WebDAV pair even if an earlier preview was cancelled.
      final current = _readLocation();
      final next = (
        provider: provider.name,
        directory: webDav?.directory ?? current.directory,
        user: webDav?.user ?? current.user,
      );
      if (current == next && queue.previous == null) return;
      queue.previous = current;
      try {
        if (next.directory.isNotEmpty) parseStoredAddress(next.directory);
        final stored = await setString(
          _key,
          jsonEncode({
            'provider': next.provider,
            'directory': next.directory,
            'user': next.user,
          }),
        );
        if (stored) {
          queue.previous = null;
          return;
        }
      } catch (_) {
        // Platform errors can contain the address or account.
      }
      throw PersistenceError('设置保存失败');
    });
    queue.tail = write.catchError((Object _) {});
    return write;
  }
}
