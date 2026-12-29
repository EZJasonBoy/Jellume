import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:sentry/sentry.dart';

import 'diagnostic_report.dart';
import 'http_transport.dart';
import 'network_proxy.dart';

enum Delivery { sent, queued, failed }

/// One pending crash is kept separate from a small queue of reports for
/// which the user already chose Send. No general-purpose SDK capture hooks.
final class ErrorReports {
  final String device;
  final String _dsn;
  final Directory _directory;
  final http.Client Function() _client;
  final _approved =
      <String, ({DiagnosticReport report, DateTime acceptedAt})>{};
  final _sending = <String>{};
  DiagnosticReport? _previous;
  DiagnosticReport? get previous => _previous;
  bool _captured = false, _foreground = false;
  bool _stuttersEnabled = false;
  final _sampling = ValueNotifier(false);
  final _sampleClock = Stopwatch()..start();
  final _samples = <int>[];
  // A pending startup event can still be in flight when the clock starts
  // advancing. Keep the follow-up in memory until the current send ends.
  final _waiting =
      <({DiagnosticReport report, bool Function() current, int at})>[];
  _ReportClient? _activeSample;
  bool _sendingSamples = false;
  bool get supportsStutterReports => device == 'Android TV' && validDsn(_dsn);
  ValueListenable<bool> get sampling => _sampling;
  Timer? _retry;
  static const _retention = Duration(hours: 24);
  static const _limit = 5;

  ErrorReports({
    required String dsn,
    required Directory cache,
    required this.device,
    this._client = AppNetwork.client,
  }) : _dsn = dsn,
       _directory = Directory(
         '${cache.path}/reports-v1/${sha256.convert(utf8.encode(dsn))}',
       ) {
    _load();
  }

  static bool validDsn(String dsn) {
    final uri = Uri.tryParse(dsn);
    return uri != null &&
        uri.scheme == 'https' &&
        uri.host.isNotEmpty &&
        !uri.hasQuery &&
        !uri.hasFragment &&
        RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(uri.userInfo) &&
        RegExp(r'^/[0-9]+$').hasMatch(uri.path);
  }

  static Future<ErrorReports?> start(String device) async {
    const dsn = String.fromEnvironment('SENTRY_DSN');
    if (kIsWeb || !validDsn(dsn)) return null;
    try {
      final reports = ErrorReports(
        dsn: dsn,
        cache: await getTemporaryDirectory(),
        device: device,
      );
      reports._installHandlers();
      try {
        const channel = MethodChannel('app.altriayu.jellume/device');
        final raw = await channel.invokeMethod<String>('startCrashRecording');
        if (raw != null) {
          final native = DiagnosticReport.native(device, raw);
          reports._previous = native;
          reports._write('previous', native);
        }
      } catch (_) {
        // An unavailable recorder or an incomplete native file must not block startup.
      }
      return reports;
    } catch (_) {
      return null;
    }
  }

  void _installHandlers() {
    final framework = FlutterError.onError;
    FlutterError.onError = (details) {
      if (!details.silent && details.library != 'image resource service') {
        recordDart(details.exception, details.stack, framework: true);
      }
      framework?.call(details);
    };
    final dispatcher = PlatformDispatcher.instance;
    final unhandled = dispatcher.onError;
    dispatcher.onError = (error, stack) {
      recordDart(error, stack, framework: false);
      return unhandled?.call(error, stack) ?? false;
    };
  }

  void recordDart(Object error, StackTrace? stack, {required bool framework}) {
    if (error is Cancelled || (framework && _captured)) return;
    try {
      final snapshot = DiagnosticReport.dart(
        device: device,
        error: error,
        stack: stack,
        framework: framework,
      );
      // Synchronous because the isolate may be about to terminate. A new
      // failure must never overwrite a previous dialog's consent decision.
      _captured = _write('pending', snapshot);
    } catch (_) {
      // Diagnostics must never throw through the application's error handler.
    }
  }

  File _file(String name) => File('${_directory.path}/$name.json');

  // A changed payload must never inherit an earlier report's consent.
  String _approvedName(DiagnosticReport report) =>
      'approved-${sha256.convert(utf8.encode(report.encoded))}';

  bool _write(String name, DiagnosticReport report) {
    try {
      _directory.createSync(recursive: true);
      final file = _file(name);
      File('${file.path}.part')
        ..writeAsStringSync(report.encoded, flush: true)
        ..renameSync(file.path);
      return true;
    } on FileSystemException {
      return false;
    }
  }

  void _remove(File file) {
    try {
      if (file.existsSync()) file.deleteSync();
    } on FileSystemException {
      // The cache may already be inaccessible.
    }
  }

  void _load() {
    try {
      if (!_directory.existsSync()) return;
      for (final file
          in _directory.listSync(followLinks: false).whereType<File>()) {
        try {
          if (!file.path.endsWith('.json') || file.lengthSync() > 128 * 1024) {
            _remove(file);
            continue;
          }
          final report = DiagnosticReport.restore(file.readAsStringSync());
          final savedAt = file.lastModifiedSync();
          if (file.path == _file('previous').path ||
              file.path == _file('pending').path) {
            if (file.path == _file('pending').path || _previous == null) {
              _previous = report;
            }
          } else if (file.path == _file(_approvedName(report)).path &&
              DateTime.now().difference(savedAt) < _retention &&
              _approved.length < _limit) {
            _approved[report.id] = (report: report, acceptedAt: savedAt);
          } else {
            _remove(file);
          }
        } catch (_) {
          _remove(file);
        }
      }
      if (_previous case final pending?) {
        if (_write('previous', pending)) _remove(_file('pending'));
      }
    } on FileSystemException {
      // Start without cached reports.
    }
  }

  /// The prompt must pass the exact snapshot displayed to the user.
  Future<Delivery?> decide(
    DiagnosticReport report, {
    required bool send,
  }) async {
    if (identical(_previous, report)) {
      _previous = null;
      _remove(_file('previous'));
    } else if (report.kind != ReportKind.playback &&
        report.kind != ReportKind.recovered) {
      return null;
    }
    if (!send || _approved.containsKey(report.id)) return null;
    while (_approved.length >= _limit) {
      _forget(_approved.keys.first);
    }
    _approved[report.id] = (report: report, acceptedAt: DateTime.now());
    _write(_approvedName(report), report);
    return _send(report);
  }

  void _forget(String id) {
    final approved = _approved.remove(id);
    if (approved != null) _remove(_file(_approvedName(approved.report)));
    if (_approved.isEmpty) _retry?.cancel();
  }

  void setForeground(bool active) {
    if (_foreground == active) return;
    _foreground = active;
    _updateSampling();
    _retry?.cancel();
    if (active) _drain();
  }

  void setStutterReports(bool enabled) {
    _stuttersEnabled = enabled && supportsStutterReports;
    _updateSampling();
  }

  void _updateSampling() {
    _sampling.value = _foreground && _stuttersEnabled;
    if (!_sampling.value) {
      _waiting.clear();
      _activeSample?.close();
    }
  }

  /// Foreground only, single flight, at most twelve attempts in ten minutes
  /// across all items. Never use the approval queue, disk, or retry timer.
  Future<void> sendStutter(
    DiagnosticReport report, {
    required bool Function() current,
  }) async {
    if (report.kind != ReportKind.stutter ||
        !_sampling.value ||
        _waiting.length >= 12) {
      return;
    }
    _waiting.add((
      report: report,
      current: current,
      at: _sampleClock.elapsedMilliseconds,
    ));
    if (_sendingSamples) return;
    _sendingSamples = true;
    try {
      while (_sampling.value && _waiting.isNotEmpty) {
        final next = _waiting.removeAt(0);
        final now = _sampleClock.elapsedMilliseconds;
        _samples.removeWhere((at) => now - at >= 600000);
        if (_samples.length >= 12 || now - next.at > 15000) continue;
        try {
          if (!next.current()) continue;
          _samples.add(now);
          final client = _activeSample = _ReportClient(
            _client(),
            allow: () => _sampling.value && next.current(),
          );
          final sentry = _standalone(client);
          try {
            await _deliver(next.report.toEvent(), sentry);
          } finally {
            await sentry.close();
          }
        } catch (_) {
          // Each event gets one attempt. A failed upload must not block others.
        } finally {
          _activeSample?.close();
          _activeSample = null;
        }
      }
    } finally {
      _sendingSamples = false;
    }
  }

  void _drain() {
    for (final entry in _approved.values.toList()) {
      unawaited(_send(entry.report));
    }
  }

  Future<Delivery> _send(DiagnosticReport report) async {
    final id = report.id;
    if (!_sending.add(id)) return Delivery.queued;
    try {
      final entry = _approved[id];
      if (entry == null ||
          DateTime.now().difference(entry.acceptedAt) >= _retention) {
        _forget(id);
        return Delivery.failed;
      }
      final httpClient = _ReportClient(_client());
      final sentry = _standalone(httpClient);
      try {
        if (await _deliver(report.toEvent(), sentry)) {
          _forget(id);
          return Delivery.sent;
        }
        final status = httpClient.status;
        if (status != null &&
            status >= 300 &&
            status < 500 &&
            status != 408 &&
            status != 429) {
          _forget(id);
          return Delivery.failed;
        }
      } finally {
        await sentry.close();
      }
    } catch (_) {
      // Never submit an error from the reporting path itself.
    } finally {
      _sending.remove(id);
    }
    if (_foreground && _approved.isNotEmpty && _retry?.isActive != true) {
      _retry = Timer(const Duration(minutes: 5), _drain);
    }
    return Delivery.queued;
  }

  // A standalone client has no global integrations, user scope, session
  // tracking, replay, breadcrumbs, or uncaught-error uploader.
  SentryClient _standalone(_ReportClient client) {
    final options = SentryOptions(dsn: _dsn)
      ..attachStacktrace = false
      ..sendDefaultPii = false
      ..sendClientReports = false
      ..httpClient = client;
    return SentryClient(options);
  }

  Future<bool> _deliver(SentryEvent event, SentryClient sentry) async {
    final result = await sentry
        .captureEvent(event)
        .timeout(const Duration(seconds: 12));
    return result == event.eventId;
  }
}

final class _ReportClient extends http.BaseClient {
  final http.Client _inner;
  final bool Function()? allow;
  bool _closed = false;
  int? status;
  _ReportClient(this._inner, {this.allow});

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (_closed || allow?.call() == false) throw const Cancelled();
    request.followRedirects = false;
    final response = await _inner.send(request);
    status = response.statusCode;
    return response;
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    _inner.close();
  }
}
