import 'dart:async';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

class Cancelled implements Exception {
  const Cancelled();
}

class RequestScope {
  bool cancelled = false;
  final _requests = <Completer<void>>{};
  void check() {
    if (cancelled) throw const Cancelled();
  }

  void cancel() {
    cancelled = true;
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
  bool requireOk = false,
  bool apiRedirectErrors = false,
  // For progressive streams only. Stop at limit even if the body continues.
  bool prefixOnly = false,
}) async {
  scope?.check();
  final abort = Completer<void>();
  scope?._requests.add(abort);
  final deadline = prefixOnly ? (Stopwatch()..start()) : null;
  final timer = prefixOnly
      ? Timer(timeout, () {
          if (!abort.isCompleted) abort.complete();
        })
      : null;
  try {
    var target = uri;
    for (var hop = 0; ; hop++) {
      if (!{'http', 'https'}.contains(target.scheme) ||
          target.host.isEmpty ||
          target.userInfo.isNotEmpty) {
        throw FormatException(addressError);
      }
      final request =
          http.AbortableRequest(method, target, abortTrigger: abort.future)
            ..followRedirects = false
            ..headers.addAll(headers);
      if (body != null) request.body = body;
      final response = await client.send(request).timeout(timeout);
      if (scope?.cancelled == true) {
        await response.stream.listen(null).cancel();
        throw const Cancelled();
      }
      if (const {301, 302, 303, 307, 308}.contains(response.statusCode)) {
        final location = response.headers['location'];
        final next = location == null ? null : target.resolve(location);
        if (prefixOnly ||
            !redirects ||
            method != 'GET' ||
            hop >= 3 ||
            next == null ||
            next.scheme != target.scheme ||
            next.host != target.host ||
            next.port != target.port ||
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
      if (!prefixOnly && (response.contentLength ?? 0) > limit) {
        await response.stream.listen(null).cancel();
        throw FormatException(sizeError);
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.stream.timeout(timeout)) {
        scope?.check();
        if (deadline != null && deadline.elapsed >= timeout) {
          throw TimeoutException('Response deadline exceeded', timeout);
        }
        if (prefixOnly && chunk.length >= limit - bytes.length) {
          bytes.add(chunk.sublist(0, limit - bytes.length));
          break;
        }
        if (bytes.length + chunk.length > limit) {
          throw FormatException(sizeError);
        }
        bytes.add(chunk);
      }
      scope?.check();
      return bytes.takeBytes();
    }
  } catch (_) {
    if (!abort.isCompleted) abort.complete();
    scope?.check();
    rethrow;
  } finally {
    timer?.cancel();
    scope?._requests.remove(abort);
  }
}
