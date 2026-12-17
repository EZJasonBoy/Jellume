import 'dart:async';

import '../core/api.dart';
import '../core/models.dart';
import '../core/remote/editor.dart';
import 'trakt_api.dart';
import 'trakt_coordinator.dart';

class RemoteTrakt {
  RemoteTrakt(this.trakt, this.confirm);
  final TraktCoordinator trakt;
  final ConfirmRemoteAction confirm;
  RequestScope? _login;
  TraktDeviceCode? _code;
  Object? _error;

  Json get status => {
    'connected': trakt.account != null,
    'username': trakt.account?.username,
    'expired': trakt.api.requiresLogin,
    'needsClientId': traktClientId.isEmpty,
    'enabled': trakt.enabled,
    'record': trakt.recordPreference,
    'resume': trakt.resumePreference,
    'pending': trakt.pending,
    'last': trakt.lastSync?.millisecondsSinceEpoch,
    if (_code case final code?) ...{
      'code': code.code,
      'url': code.verificationUrl.toString(),
      'expires': code.expiresAt.millisecondsSinceEpoch,
    },
  };

  void cancel() {
    _login?.cancel();
    _login = null;
    _error = null;
    _code = null;
  }

  Future<Json> handle(String action, Json data, RequestScope scope) async {
    scope.check();
    switch (action) {
      case 'traktConnect':
        cancel();
        final client = traktClientId.isEmpty
            ? remoteText(data['client'])
            : traktClientId;
        final local = _login = RequestScope.linked([scope]);
        final ready = Completer<void>();
        unawaited(() async {
          try {
            await trakt.connect(
              clientId: client,
              scope: local,
              onCode: (code) {
                if (local.cancelled) return;
                _code = code;
                ready.complete();
              },
            );
          } catch (error) {
            if (!local.cancelled) _error = error;
          } finally {
            if (identical(local, _login)) {
              _login = null;
              _code = null;
            }
            local.cancel();
            if (!ready.isCompleted) ready.complete();
          }
        }());
        await ready.future;
      case 'traktStatus':
        break;
      case 'traktCancel':
        cancel();
      case 'traktConfigure':
        if (data['enabled'] is! bool ||
            data['record'] is! bool ||
            data['resume'] is! bool) {
          throw const FormatException('无效的配置项');
        }
        final enabled = data['enabled'] as bool;
        await trakt.configure(
          enabled: enabled,
          record: enabled ? data['record'] as bool : null,
          resume: enabled ? data['resume'] as bool : null,
        );
      case 'traktSync':
        if (!trakt.record && !trakt.resume) {
          throw const FormatException('无效的配置项');
        }
        await trakt.sync();
      case 'traktDisconnect':
        if (!await confirm('断开 Trakt 连接', const [])) throw const Cancelled();
        scope.check();
        cancel();
        final revoked = await trakt.disconnect();
        return {...status, 'revoked': revoked};
      default:
        throw const FormatException('无效的配置项');
    }
    scope.check();
    final error = _error;
    _error = null;
    if (error != null) throw error;
    return status;
  }
}
