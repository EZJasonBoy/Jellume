import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';
import 'state.dart' show PersistenceError;

enum BackupProvider { iCloud, googleDrive, webDav }

/// The native page and the paired TV editor share the same local defaults.
/// Passwords and encryption passphrases stay with the active operation.
extension BackupPreferences on SharedPreferences {
  static const _provider = 'cloudBackup/provider';
  static const _directory = 'webdav/directory';
  static const _user = 'webdav/user';
  static final _writes = Expando<Future<void>>();

  ({BackupProvider provider, String directory, String user}) backupLocation(
    List<BackupProvider> available,
  ) {
    final saved = get(_provider);
    return (
      provider:
          available.where((p) => p.name == saved).firstOrNull ??
          available.first,
      directory: string(get(_directory)),
      user: string(get(_user)),
    );
  }

  Future<void> saveBackupLocation({
    BackupProvider? provider,
    ({String directory, String user})? webDav,
    void Function()? check,
  }) {
    final previous = _writes[this] ?? Future<void>.value();
    final write = previous.then((_) async {
      // A queued retry may have been cancelled. Once started, update both
      // cached fields together and finish both writes before the next pair.
      check?.call();
      try {
        final results = await Future.wait([
          if (webDav != null) ...[
            setString(_directory, webDav.directory),
            setString(_user, webDav.user),
          ],
          if (provider != null) setString(_provider, provider.name),
        ]);
        if (results.every((saved) => saved)) return;
      } catch (_) {
        // A platform error can contain the address or account.
      }
      throw PersistenceError('设置保存失败');
    });
    _writes[this] = write.catchError((Object _) {});
    return write;
  }
}
