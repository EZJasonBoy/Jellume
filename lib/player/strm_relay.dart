import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/http_transport.dart';
import '../core/models.dart';
import '../core/strm_playback.dart';
import 'media_connection.dart';

/// Serialize only the initial decision. Once the first GET yields media,
/// all seeks, cache fills and interrupted reads must use the same route.
class StrmRelay {
  StrmRelay(this.plan)
    : route =
          !plan.preferServer &&
              (plan.direct != null || plan.mode == StrmPlaybackMode.directOnly)
          ? StrmRoute.direct
          : StrmRoute.server,
      failure = plan.unavailable;

  final StrmPlayback plan;
  StrmRoute route;
  StrmFailure? failure;
  int? directStatus;
  Completer<void>? _deciding;
  bool _started = false;
  StrmRoute? get pinnedRoute =>
      route == StrmRoute.server || _started ? route : null;

  static const unavailable = FormatException(
    '此 STRM 片源没有可安全使用的直链，请在服务器菜单中更改 STRM 播放方式',
  );

  void checkAvailable() {
    if (route == StrmRoute.direct && plan.direct == null) {
      throw unavailable;
    }
  }

  Future<MediaResponse> open(
    MediaConnection connection,
    String method,
    String? range,
    Future<MediaResponse> Function(Uri? direct) request,
  ) async {
    while (_deciding != null) {
      await _deciding!.future;
    }
    if (connection.closed) throw const Cancelled();
    final fromServer = route == StrmRoute.server;
    if (fromServer && (!plan.preferServer || _started)) return request(null);
    if (_started) return _read(request, method, range, inspect: false);

    final deciding = _deciding = Completer<void>();
    try {
      final response = await _read(
        request,
        method,
        range,
        inspect: true,
      ).timeout(const Duration(seconds: 8));
      if (connection.closed) throw const Cancelled();
      if (response.statusCode == 200 || response.statusCode == 206) {
        failure = null;
        directStatus = null;
        _started = method == 'GET';
        return response;
      }
      if (response.statusCode == 416 &&
          range != null &&
          !range.startsWith('bytes=0-')) {
        return response;
      }
      if (fromServer) {
        // Never switch routes to work around a server authorization failure.
        if (response.statusCode != 404 &&
            (response.statusCode < 500 || response.statusCode > 599)) {
          return response;
        }
      } else {
        directStatus = response.statusCode;
        failure = StrmFailure.http;
        if (plan.mode == StrmPlaybackMode.directOnly || plan.preferServer) {
          return response;
        }
      }
    } on Cancelled {
      rethrow;
    } catch (error) {
      if (connection.closed) throw const Cancelled();
      if (fromServer) {
        if (error is TlsException ||
            error is HttpException && error.message == 'Invalid STRM media' ||
            (error is! SocketException &&
                error is! HttpException &&
                error is! TimeoutException)) {
          rethrow;
        }
      } else {
        failure = switch (error) {
          TimeoutException() => StrmFailure.timeout,
          FormatException() => StrmFailure.policy,
          HttpException() => StrmFailure.invalidMedia,
          _ => StrmFailure.connection,
        };
        if (plan.mode == StrmPlaybackMode.directOnly || plan.preferServer) {
          rethrow;
        }
      }
    } finally {
      _deciding = null;
      deciding.complete();
    }
    // The decoder still has no headers or bytes from this GET. Cancel the
    // old socket (also on timeout) and replay the original Range exactly.
    connection.reset();
    if (fromServer) {
      route = StrmRoute.direct;
      return open(connection, method, range, request);
    }
    route = StrmRoute.server;
    return request(null);
  }

  Future<MediaResponse> _read(
    Future<MediaResponse> Function(Uri? direct) request,
    String method,
    String? range, {
    required bool inspect,
  }) async {
    final response = await request(
      route == StrmRoute.direct ? plan.direct : null,
    );
    if (response.statusCode != 200 && response.statusCode != 206) {
      return response;
    }
    final type = response.headers.contentType?.mimeType ?? '';
    final encoding = response.headers.value('content-encoding');
    const invalid = HttpException('Invalid STRM media');
    if (type.contains('mpegurl') ||
        type.startsWith('text/') ||
        type.contains('json') ||
        type.contains('xml') ||
        (encoding != null && encoding.toLowerCase() != 'identity')) {
      throw invalid;
    }
    if (method == 'HEAD') return response;
    final requested = RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(range ?? '');
    if (response.statusCode == 206) {
      final bounds = RegExp(r'^bytes (\d+)-(\d+)/(\d+)$')
          .firstMatch(response.headers.value('content-range') ?? '');
      final start = int.tryParse(bounds?[1] ?? '') ?? -1;
      final end = int.tryParse(bounds?[2] ?? '') ?? -1;
      final size = int.tryParse(bounds?[3] ?? '') ?? -1;
      final requestedEnd = int.tryParse(requested?[2] ?? '');
      if (start < 0 ||
          end < start ||
          size <= end ||
          (requested != null && requested[1] != bounds?[1]) ||
          (requestedEnd != null && end > requestedEnd) ||
          (response.contentLength >= 0 &&
              response.contentLength != end - start + 1)) {
        throw invalid;
      }
    } else if (requested != null &&
        (requested[1] != '0' || requested[2]!.isNotEmpty)) {
      throw invalid;
    }
    return inspect ? _prime(response) : response;
  }

  // Inspect the real GET, never a separate probe that could consume a
  // single-use URL. Keep the HTTP subscription directly cancellable: an
  // async* loop waiting for the next chunk would block stalled-range recovery.
  static Future<MediaResponse> _prime(MediaResponse response) {
    final ready = Completer<MediaResponse>();
    final prefix = <int>[];
    late final StreamSubscription<List<int>> input;
    final body = StreamController<List<int>>(
      sync: true,
      onListen: () => input.resume(),
      onPause: () => input.pause(),
      onResume: () => input.resume(),
      onCancel: () => input.cancel(),
    );
    void check() {
      final text = utf8
          .decode(prefix, allowMalformed: true)
          .trimLeft()
          .toLowerCase();
      if (prefix.isEmpty ||
          text.startsWith('#extm3u') ||
          text.startsWith('<html') ||
          text.startsWith('<!doctype') ||
          text.startsWith('<?xml') ||
          text.startsWith('<mpd') ||
          text.startsWith('{"')) {
        ready.completeError(const HttpException('Invalid STRM media'));
        unawaited(input.cancel());
        return;
      }
      ready.complete(MediaResponse(response.raw, response.uri, body.stream));
    }

    input = response.listen(
      (chunk) {
        body.add(chunk);
        if (ready.isCompleted) return;
        prefix.addAll(chunk.take(16 - prefix.length));
        if (prefix.length == 16) {
          input.pause();
          check();
        }
      },
      onError: (Object error, StackTrace stack) {
        if (ready.isCompleted) {
          body.addError(error, stack);
        } else {
          ready.completeError(error, stack);
        }
      },
      onDone: () {
        if (!ready.isCompleted) check();
        unawaited(body.close());
      },
    );
    return ready.future;
  }
}
