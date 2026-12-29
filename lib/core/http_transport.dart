import 'dart:async';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'network_policy.dart';

class Cancelled implements Exception {
  const Cancelled();
}

/// Coarse types only. MIME parameters and arbitrary subtypes can identify a
/// server or file and must never reach an observer.
enum HttpContentKind {
  playlist,
  video,
  audio,
  html,
  json,
  binary,
  text,
  other;

  static HttpContentKind? parse(String? raw) {
    if (raw == null || raw.length > 256) return null;
    final mime = raw.split(';').first.trim().toLowerCase();
    if (mime.contains('mpegurl') || mime == 'application/dash+xml') {
      return playlist;
    }
    if (mime.startsWith('audio/')) return audio;
    if (mime.startsWith('video/')) return video;
    return switch (mime) {
      'text/html' || 'application/xhtml+xml' => html,
      'application/json' || 'application/problem+json' => json,
      'application/octet-stream' => binary,
      'text/plain' => text,
      _ => other,
    };
  }
}

typedef ResponseObserver = ({
  void Function(int status, HttpContentKind? kind) headers,
  void Function() firstByte,
  void Function() complete,
});

class RequestScope {
  RequestScope();

  /// A bounded subrequest may be abandoned independently. Cancelling any
  /// owner (e.g. the page or the selected account) aborts it immediately.
  RequestScope.linked(Iterable<RequestScope> parents) {
    for (final parent in parents) {
      if (parent.cancelled) {
        cancel();
        break;
      }
      _parents.add(parent);
      parent._children.add(this);
    }
  }

  ResponseObserver? responseObserver;
  bool cancelled = false;
  final _parents = <RequestScope>{};
  final _children = <RequestScope>{};
  final _requests = <Completer<void>>{};

  /// Completes once, including for late listeners. Use a linked scope and
  /// cancel it in finally when racing work that may ignore cancellation.
  late final Future<void> whenCancelled = _cancellationSignal();

  Future<void> _cancellationSignal() {
    if (cancelled) return Future.value();
    final signal = Completer<void>();
    _requests.add(signal);
    return signal.future;
  }

  Future<void> delay(Duration duration) async {
    check();
    final done = Completer<void>();
    _requests.add(done);
    final timer = Timer(duration, () {
      if (!done.isCompleted) done.complete();
    });
    try {
      await done.future;
      check();
    } finally {
      timer.cancel();
      _requests.remove(done);
    }
  }

  void check() {
    if (cancelled) throw const Cancelled();
  }

  void cancel() {
    cancelled = true;
    for (final parent in _parents) {
      parent._children.remove(this);
    }
    _parents.clear();
    for (final child in _children.toList()) {
      child.cancel();
    }
    for (final request in _requests) {
      if (!request.isCompleted) request.complete();
    }
    _requests.clear();
  }
}

class ApiException implements Exception {
  final int status;
  const ApiException(this.status);
  @override
  String toString() => status == 401 || status == 403
      ? '登录已失效或没有访问权限，请重新登录（HTTP $status）'
      : '服务器请求失败（HTTP $status），请重试';
}

// Cross-origin media GETs must pair URL sanitization with per-hop authentication.
typedef MediaResourcePolicy = ({
  Uri Function(Uri) target,
  Map<String, String> Function(Uri) headers,
});

Future<Uint8List> readHttpBytes(
  http.Client client,
  Uri uri, {
  required int limit,
  required String sizeError,
  required String addressError,
  Duration timeout = const Duration(seconds: 30),
  String method = 'GET',
  Map<String, String> headers = const {},
  String? body,
  RequestScope? scope,
  bool redirects = true,
  MediaHttpApproval? approvedServer,
  MediaResourcePolicy? mediaResource,
  bool requireOk = false,
  bool apiRedirectErrors = false,
  void Function(int status, Map<String, String> headers)? onResponse,
}) async {
  scope?.check();
  if (mediaResource != null &&
      (method != 'GET' || body != null || headers.isNotEmpty)) {
    throw ArgumentError('Media requests require GET and per-hop headers');
  }
  final abort = Completer<void>();
  scope?._requests.add(abort);
  try {
    var target = uri;
    for (var hop = 0; ; hop++) {
      if (!{'http', 'https'}.contains(target.scheme) ||
          target.host.isEmpty ||
          target.userInfo.isNotEmpty) {
        throw FormatException(addressError);
      }
      if (mediaResource != null) target = mediaResource.target(target);
      checkHttpPolicy(target, approvedServer: approvedServer);
      final request =
          http.AbortableRequest(method, target, abortTrigger: abort.future)
            ..followRedirects = false
            ..headers.addAll(mediaResource?.headers(target) ?? headers);
      if (body != null) request.body = body;
      final response = await client.send(request).timeout(timeout);
      if (scope?.cancelled == true) {
        await response.stream.listen(null).cancel();
        throw const Cancelled();
      }
      final observer = scope?.responseObserver;
      observer?.headers(
        response.statusCode,
        HttpContentKind.parse(response.headers['content-type']),
      );
      onResponse?.call(response.statusCode, response.headers);
      if (const {301, 302, 303, 307, 308}.contains(response.statusCode)) {
        final location = response.headers['location'];
        final parsed = location == null || location.trim().isEmpty
            ? null
            : Uri.tryParse(location);
        final next = parsed == null ? null : target.resolveUri(parsed);
        if (!redirects ||
            method != 'GET' ||
            hop >= (mediaResource == null ? 3 : 5) ||
            next == null ||
            (mediaResource == null &&
                (next.scheme != target.scheme ||
                    next.host != target.host ||
                    next.port != target.port)) ||
            next.userInfo.isNotEmpty) {
          await response.stream.listen(null).cancel();
          if (apiRedirectErrors) throw ApiException(response.statusCode);
          throw FormatException(addressError);
        }
        await response.stream.drain<void>().timeout(timeout);
        scope?.check();
        target = next;
        continue;
      }
      if (response.statusCode < 200 ||
          response.statusCode >= 300 ||
          (requireOk && response.statusCode != 200)) {
        await response.stream.listen(null).cancel();
        throw ApiException(response.statusCode);
      }
      if ((response.contentLength ?? 0) > limit) {
        await response.stream.listen(null).cancel();
        throw FormatException(sizeError);
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.stream.timeout(timeout)) {
        scope?.check();
        if (bytes.isEmpty && chunk.isNotEmpty) observer?.firstByte();
        if (bytes.length + chunk.length > limit) {
          throw FormatException(sizeError);
        }
        bytes.add(chunk);
      }
      scope?.check();
      observer?.complete();
      return bytes.takeBytes();
    }
  } catch (_) {
    if (!abort.isCompleted) abort.complete();
    scope?.check();
    rethrow;
  } finally {
    scope?._requests.remove(abort);
  }
}
