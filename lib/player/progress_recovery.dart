import 'dart:async';
import 'dart:convert';

import 'package:cryptography/dart.dart';

import '../core/api.dart';
import '../core/models.dart';
import '../core/state.dart';

/// One queue per application. Preference cache changes happen synchronously
/// before awaiting platform writes, so concurrent routes see the latest edit.
class ProgressRecovery {
  static final _instances = Expando<ProgressRecovery>();
  factory ProgressRecovery(AppState app) =>
      _instances[app] ??= ProgressRecovery._(app);
  ProgressRecovery._(this._app);

  final AppState _app;
  final _playing = <(String, String), Object>{};
  Server? _server;
  Timer? _retry;
  RequestScope? _request;
  String? _checking;
  bool _foreground = false;
  bool _enabled = true;
  bool get _allowed => _app.settings['smartContinuation'] != false;

  String _key(Server server) {
    final identity = jsonEncode([
      server.id,
      server.protocol,
      server.address,
      server.remoteServerId,
      server.userId,
    ]);
    final digest = const DartSha256().hashSync(utf8.encode(identity));
    return 'pendingPlayback.v1.${base64Url.encode(digest.bytes)}';
  }

  Json _read(String key) {
    try {
      final raw = _app.preferences.getString(key);
      final queue = raw == null ? <String, dynamic>{} : object(jsonDecode(raw));
      queue.removeWhere(
        (id, data) =>
            id.isEmpty ||
            data is! Json ||
            data['ticks'] is! int ||
            data['ticks'] <= 0 ||
            data['time'] is! int,
      );
      return queue;
    } catch (_) {
      return {};
    }
  }

  Future<void> _write(String key, Json queue) async {
    try {
      if (queue.isEmpty) {
        await _app.preferences.remove(key);
      } else {
        await _app.preferences.setString(key, jsonEncode(queue));
      }
    } catch (_) {
      // Storage failures must not interrupt playback or transcode cleanup.
    }
  }

  void begin(Server server, String id, Object owner) {
    _playing[(_key(server), id)] = owner;
    if (_checking == id && identical(_server, server)) _request?.cancel();
  }

  Future<void> record(
    Server server,
    Object owner,
    Json body, {
    required DateTime observed,
    required bool sent,
    required bool stopped,
  }) async {
    final id = string(body['ItemId']);
    final key = _key(server);
    final route = (key, id);
    if (_playing[route] != owner) return;
    if (stopped) _playing.remove(route);
    final ticks = body['PositionTicks'];
    if (id.isEmpty || ticks is! int || ticks <= 0) {
      if (stopped) _schedule();
      return;
    }
    final queue = _read(key);
    final old = queue.remove(id);
    if (!sent && _allowed) {
      queue[id] = {'ticks': ticks, 'time': observed.microsecondsSinceEpoch};
      while (queue.length > 50) {
        queue.remove(queue.keys.first);
      }
    }
    if (old != null || (!sent && _allowed)) await _write(key, queue);
    if (stopped) _schedule();
  }

  void attach() {
    _app.addListener(_accountChanged);
    setForeground(true);
  }

  void detach() {
    _app.removeListener(_accountChanged);
    setForeground(false);
  }

  void _accountChanged() {
    if (!identical(_server, _app.active) || _enabled != _allowed) {
      setForeground(_foreground);
    }
  }

  void setForeground(bool value) {
    _foreground = value;
    _enabled = _allowed;
    _server = _app.active;
    _retry?.cancel();
    _retry = null;
    _request?.cancel();
    _request = null;
    if (value && _enabled) unawaited(_recover());
  }

  void _schedule() {
    final server = _server;
    if (!_foreground ||
        !_enabled ||
        server == null ||
        _retry != null ||
        _request != null) {
      return;
    }
    final key = _key(server);
    if (!_read(key).keys.any((id) => !_playing.containsKey((key, id)))) return;
    _retry = Timer(const Duration(minutes: 1), () {
      _retry = null;
      unawaited(_recover());
    });
  }

  Future<void> _recover() async {
    final server = _server;
    if (!_foreground || !_enabled || server == null || _request != null) return;
    final key = _key(server);
    for (final entry in _read(key).entries) {
      final id = entry.key;
      final ticks = entry.value['ticks'] as int;
      final time = entry.value['time'] as int;
      bool current() {
        if (!_foreground ||
            !_allowed ||
            !identical(server, _app.active) ||
            _playing.containsKey((key, id))) {
          return false;
        }
        final latest = _read(key)[id];
        return latest?['ticks'] == ticks && latest?['time'] == time;
      }

      if (!current()) continue;
      final scope = _request = RequestScope();
      _checking = id;
      var reading = true;
      const timeout = Duration(seconds: 8);
      try {
        final api = _app.api(server);
        final item = await api.item(id, scope).timeout(timeout);
        if (scope.cancelled || !current()) break;
        reading = false;
        if (item.id != id) continue;
        final data = item.userData;
        final remote = data['PlaybackPositionTicks'];
        final last = data['LastPlayedDate'];
        final date = DateTime.tryParse(string(last));
        // A later rewatch on another device can have a lower position.
        if (data['Played'] != true &&
            (date == null || date.microsecondsSinceEpoch < time)) {
          if (remote is! int || remote < 0 || (last != null && date == null)) {
            continue;
          }
          if (remote < ticks) {
            await api
                .post(
                  '/Sessions/Playing/Stopped',
                  body: {'ItemId': id, 'PositionTicks': ticks},
                  scope: scope,
                )
                .timeout(timeout);
          }
        }
        if (scope.cancelled || !current()) break;
        await _write(key, _read(key)..remove(id));
        if (scope.cancelled) break;
      } catch (error) {
        if (scope.cancelled || !current()) break;
        // A removed item must not starve the rest of the queue.
        if (reading && error is ApiException && error.status == 404) {
          await _write(key, _read(key)..remove(id));
          if (scope.cancelled) break;
        }
      } finally {
        scope.cancel();
        if (identical(_request, scope)) {
          _request = null;
          _checking = null;
        }
      }
    }
    _schedule();
  }
}
