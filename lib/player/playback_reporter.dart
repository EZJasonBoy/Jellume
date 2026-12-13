import 'dart:async';

import '../core/api.dart';
import '../core/models.dart';
import 'progress_recovery.dart';

/// One playback route. At most one request and one pending snapshot.
class PlaybackReporter {
  PlaybackReporter(this._api, {this.recovery});

  final ProgressRecovery? recovery;

  final MediaApi _api;
  Timer? _periodic;
  (Json, DateTime)? _pending;
  Future<void>? _running, _finished;
  Completer<void>? _interrupt;
  static const _closingBudget = Duration(milliseconds: 500);

  void start(Json Function() snapshot) {
    if (_periodic != null || _finished != null) return;
    _periodic = Timer.periodic(
      const Duration(seconds: 10),
      (_) => progress(snapshot()),
    );
    final body = snapshot();
    recovery?.begin(_api.server, string(body['ItemId']), this);
    _running = _drain('/Sessions/Playing', body);
  }

  void pauseTimer() => _periodic?.cancel();

  void progress(Json body) {
    if (_periodic == null || _finished != null) return;
    if (_running != null) {
      _pending = (body, DateTime.now());
    } else {
      _running = _drain('/Sessions/Playing/Progress', body);
    }
  }

  Future<void> _report(
    String path,
    Json body, {
    bool stopped = false,
    DateTime? captured,
  }) async {
    final observed = captured ?? DateTime.now();
    final sent = await _send(
      (scope) => _api.post(path, body: body, scope: scope),
    );
    if (recovery != null) {
      await recovery!.record(
        _api.server,
        this,
        body,
        observed: observed,
        sent: sent,
        stopped: stopped,
      );
    }
  }

  Future<void> _drain(String path, Json body) async {
    await _report(path, body);
    while (_pending != null) {
      final latest = _pending!;
      _pending = null;
      await _report(
        '/Sessions/Playing/Progress',
        latest.$1,
        captured: latest.$2,
      );
    }
    _running = null;
  }

  Future<void> finish(Json body, {required bool encoded}) =>
      _finished ??= _finish(body, encoded);

  Future<void> _finish(Json body, bool encoded) async {
    final captured = DateTime.now();
    pauseTimer();
    // Shorten the deadline of an already running request as well.
    final interrupt = _interrupt;
    final timer = interrupt == null
        ? null
        : Timer(_closingBudget, interrupt.complete);
    await _running;
    timer?.cancel();
    if (_periodic != null) {
      await _report(
        '/Sessions/Playing/Stopped',
        body,
        stopped: true,
        captured: captured,
      );
    }
    if (encoded && string(body['PlaySessionId']).isNotEmpty) {
      await _send(
        (scope) => _api.request(
          'DELETE',
          '/Videos/ActiveEncodings',
          params: {
            'DeviceId': _api.server.deviceId,
            'PlaySessionId': body['PlaySessionId'],
          },
          scope: scope,
        ),
      );
    }
  }

  Future<bool> _send(Future<Object?> Function(RequestScope) send) async {
    final scope = RequestScope();
    final interrupt = _interrupt = Completer<void>();
    try {
      return await Future.any<bool>([
        send(scope).then((_) => true),
        interrupt.future.then((_) => false),
      ]).timeout(
        _finished == null ? const Duration(seconds: 8) : _closingBudget,
      );
    } catch (_) {
      return false;
    } finally {
      _interrupt = null;
      scope.cancel();
    }
  }
}
