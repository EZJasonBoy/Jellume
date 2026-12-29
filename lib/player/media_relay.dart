import 'dart:async';
import 'dart:io';

import 'package:uuid/uuid.dart';

import '../core/api.dart';
import '../core/models.dart';
import '../core/network_policy.dart';
import '../core/strm_playback.dart';
import 'hls_routes.dart';
import 'matroska_dolby_vision.dart';
import 'media_connection.dart';
import 'strm_relay.dart';
import 'tv_disk_cache.dart';

typedef MediaRangeObserver = void Function(List<int>)? Function(int offset);

/// Relays one original file or HLS session. DLNA accepts only original files.
/// The consumer receives a temporary URL without media server credentials.
class MediaRelay {
  final TvDiskCache? _cache;
  final HlsRoutes? _hls;
  int? _remainingBytes;
  int? _sampleSize;

  MediaRelay.sampling(
    MediaApi api,
    Uri source,
    Json media, {
    int byteLimit = 96 * 1024 * 1024,
  }) : this._(
         api,
         source,
         media,
         InternetAddress.loopbackIPv4,
         InternetAddress.loopbackIPv4.address,
         false,
         null,
         null,
         const Duration(seconds: 5),
         byteLimit,
       );
  final MediaApi api;
  final Uri source;
  final String mime, extension;
  final InternetAddress _bindAddress;
  final String _peer;
  final bool _followRedirects;
  final Duration _rangeIdleTimeout;
  static const playerTimeoutSeconds = 45;
  final _path = const Uuid().v4();
  final _clients = <MediaConnection>{};
  final StrmRelay? _strm;
  StrmRoute? get strmRoute => _strm?.route;
  StrmRoute? get pinnedStrmRoute => _strm?.pinnedRoute;
  StrmFailure? get strmFailure => _strm?.failure;
  int? get strmHttpStatus => _strm?.directStatus;
  FormatException? get strmError {
    if (strmRoute != StrmRoute.direct || strmFailure == null) return null;
    if (_strm?.plan.direct == null) return StrmRelay.unavailable;
    return const FormatException('STRM 直链播放失败，请重试或在服务器菜单中改为自动');
  }

  final void Function(String)? onDiagnostic;
  final MediaRangeObserver? _inspectRange;
  final MatroskaDolbyVision? _dolby;
  int _gets = 0, _heads = 0, _denied = 0;
  int? _httpStatus;
  String? _transportError;
  String get upstreamStatus =>
      _transportError ?? (_httpStatus == null ? 'none' : 'HTTP-$_httpStatus');

  Object? get upstreamFailure {
    if (_transportError == 'timeout') return TimeoutException('media');
    if (_transportError == 'TLS' || _transportError == 'socket') {
      return const SocketException('media');
    }
    final status = _httpStatus;
    return status != null && status >= 300 ? ApiException(status) : null;
  }

  String get diagnostic => [
    'GET=$_gets HEAD=$_heads denied=$_denied source=$upstreamStatus',
    if (strmRoute case final route?) 'strm=${route.name}',
    if (strmFailure case final failure?) 'direct=${failure.name}',
  ].join(' ');
  final firstRead = Completer<void>();
  HttpServer? _server;
  bool _closed = false;

  MediaRelay.local(
    MediaApi api,
    Uri source,
    Json media, {
    TvDiskCache? cache,
    bool hls = false,
    StrmPlayback? strm,
    MediaRangeObserver? inspectRange,
    MatroskaDolbyVision? dolbyVision,
    Duration rangeIdleTimeout = const Duration(seconds: 8),
  }) : this._(
         api,
         source,
         media,
         InternetAddress.loopbackIPv4,
         InternetAddress.loopbackIPv4.address,
         true,
         null,
         cache,
         rangeIdleTimeout,
         null,
         hls: hls,
         strm: hls ? null : strm,
         inspectRange: inspectRange,
         dolbyVision: hls || cache != null ? null : dolbyVision,
       );

  MediaRelay.forPeer(
    MediaApi api,
    Uri source,
    Json media, {
    required InternetAddress bindAddress,
    required String peer,
    void Function(String)? onDiagnostic,
  }) : this._(
         api,
         source,
         media,
         bindAddress,
         peer,
         false,
         onDiagnostic,
         null,
         const Duration(seconds: 30),
         null,
       );

  MediaRelay._(
    this.api,
    this.source,
    Json media,
    this._bindAddress,
    this._peer,
    this._followRedirects,
    this.onDiagnostic,
    this._cache,
    this._rangeIdleTimeout,
    this._remainingBytes, {
    bool hls = false,
    StrmPlayback? strm,
    this._inspectRange,
    MatroskaDolbyVision? dolbyVision,
  }) : _strm = strm == null ? null : StrmRelay(strm),
       _dolby = dolbyVision,
       _hls = hls ? HlsRoutes() : null,
       extension = string(media['Container']).split(',').first.toLowerCase(),
       mime = switch (string(media['Container'])
           .split(',')
           .first
           .toLowerCase()) {
         'mp4' || 'm4v' => 'video/mp4',
         'mkv' => 'video/x-matroska',
         'ts' || 'm2ts' => 'video/mp2t',
         'avi' => 'video/x-msvideo',
         'mov' => 'video/quicktime',
         'webm' => 'video/webm',
         'wmv' => 'video/x-ms-wmv',
         'mpeg' || 'mpg' => 'video/mpeg',
         _ => 'application/octet-stream',
       };

  String get path => _hls != null
      ? '/$_path/master.m3u8'
      : '/$_path/video.${RegExp(r'^[a-z0-9]{1,5}$').hasMatch(extension) ? extension : 'bin'}';

  Future<Uri> open() async {
    _strm?.checkAvailable();
    if (!{'http', 'https'}.contains(source.scheme) ||
        source.host.isEmpty ||
        source.userInfo.isNotEmpty) {
      throw const FormatException();
    }
    checkHttpPolicy(source, approvedServer: api.approvedHttpServer);
    if (!isAllowedHttpHost(_bindAddress.address) || !isAllowedHttpHost(_peer)) {
      throw const FormatException(httpPolicyMessage);
    }
    final server = await HttpServer.bind(_bindAddress, 0);
    if (_closed) {
      await server.close(force: true);
      throw const Cancelled();
    }
    _server = server;
    server.listen(_serve, onError: (Object _) {});
    return Uri(
      scheme: 'http',
      host: server.address.address,
      port: server.port,
      path: path,
    );
  }

  void addResponseHeaders(HttpRequest incoming) {}

  Future<void> _serve(HttpRequest incoming) async {
    final out = incoming.response;
    final revision = _dolby?.revision;
    MediaConnection? upstream;
    var downstreamClosed = false;
    try {
      if (_closed ||
          incoming.connectionInfo?.remoteAddress.address != _peer ||
          incoming.uri.hasQuery ||
          !{'GET', 'HEAD'}.contains(incoming.method)) {
        if (!_closed && incoming.uri.path == path) _denied++;
        out.statusCode = HttpStatus.notFound;
        return;
      }
      final child = _hls?[incoming.uri.path];
      if (incoming.uri.path != path && child == null) {
        out.statusCode = HttpStatus.notFound;
        return;
      }
      if (incoming.method == 'GET') {
        _gets++;
      } else {
        _heads++;
      }
      if (_gets + _heads <= 5) onDiagnostic?.call('relay-request $diagnostic');
      if (_clients.length >= 8) {
        out.statusCode = HttpStatus.serviceUnavailable;
        return;
      }
      final client = upstream = MediaConnection();
      _clients.add(client);
      unawaited(
        out.done.then<void>((_) {}, onError: (Object _) {}).whenComplete(() {
          downstreamClosed = true;
          client.close();
        }),
      );
      if (_cache != null && _hls == null && incoming.method == 'GET') {
        final served = await _cache.serve(
          incoming,
          (connection, range) => _openMedia(connection, incoming, range),
          mime,
        );
        if (served != null) {
          if (served.cursor < served.stop) {
            // Disk eviction during playback: resume from the first unsent byte.
            final rest = await _openMedia(
              client,
              incoming,
              'bytes=${served.cursor}-${served.stop - 1}',
            );
            if (rest.statusCode != 206 ||
                !(rest.headers.value('content-range') ?? '').startsWith(
                  'bytes ${served.cursor}-${served.stop - 1}/',
                )) {
              throw const HttpException('Invalid continuation');
            }
            await out.addStream(rest.timeout(const Duration(seconds: 30)));
          }
          if (!firstRead.isCompleted) firstRead.complete();
          return;
        }
      }
      final sampling = _remainingBytes != null;
      final range = incoming.headers.value('range') ?? 'bytes=0-';
      final requested = RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(range);
      if (sampling &&
          (requested == null || _remainingBytes! <= 0 || _gets + _heads > 64)) {
        out.statusCode = HttpStatus.badRequest;
        return;
      }
      final dolby = _dolby;
      // A bounded probe may end in the middle of an RPU. Read through the
      // enclosing block, then stop the upstream subscription at the boundary.
      final requestedEnd =
          dolby != null &&
              dolby.mode != DolbyVisionMode.original &&
              incoming.method == 'GET' &&
              requested != null
          ? int.tryParse(requested[2]!)
          : null;
      final response = await _openMedia(
        client,
        incoming,
        requestedEnd != null
            ? 'bytes=${requested![1]}-'
            : (sampling ? range : null),
      );
      if (_hls != null &&
          (child?.playlist ?? true) &&
          response.statusCode == 200) {
        out.headers.set('Content-Type', 'application/vnd.apple.mpegurl');
        if (incoming.method == 'GET') {
          final data = await _hls.rewrite(
            response.raw,
            response.uri,
            _path,
            api.mediaResourceTarget,
            approvedServer: api.approvedHttpServer,
          );
          out.contentLength = data.length;
          out.add(data);
        }
        return;
      }
      if (sampling) {
        final bounds = RegExp(r'^bytes (\d+)-(\d+)/(\d+)$')
            .firstMatch(response.headers.value('content-range') ?? '');
        if (response.statusCode != 206 ||
            bounds == null ||
            bounds[1] != requested![1] ||
            response.headers.value('content-encoding') != null) {
          throw const FormatException();
        }
        final size = int.parse(bounds[3]!);
        _sampleSize ??= size;
        final end = int.parse(bounds[2]!);
        final expected = int.tryParse(requested[2]!) ?? size - 1;
        if (size != _sampleSize ||
            end != (expected < size ? expected : size - 1) ||
            end < int.parse(bounds[1]!) ||
            response.contentLength != end - int.parse(bounds[1]!) + 1) {
          throw const FormatException();
        }
      }
      if (_gets + _heads <= 5 || response.statusCode >= 400) {
        onDiagnostic?.call('relay-response $diagnostic');
      }
      if (response.statusCode == 401 || response.statusCode == 403) {
        out.statusCode = response.statusCode;
        return;
      }
      if (!{200, 206, 416}.contains(response.statusCode) ||
          _isPlaylist(response) ||
          (_hls != null && (child?.playlist ?? true))) {
        out.statusCode = HttpStatus.badGateway;
        return;
      }
      out.statusCode = response.statusCode;
      if (response.statusCode == HttpStatus.requestedRangeNotSatisfiable) {
        final bounds = response.headers.value('content-range');
        if (bounds != null) out.headers.set('content-range', bounds);
        return;
      }
      for (final key in [
        'content-type',
        'content-length',
        'content-range',
        'accept-ranges',
      ]) {
        final value = response.headers.value(key);
        if (value != null) out.headers.set(key, value);
      }
      int? limit;
      if (requestedEnd != null && response.statusCode == 206) {
        final actual = RegExp(r'^bytes (\d+)-(\d+)/(\d+)$')
            .firstMatch(response.headers.value('content-range') ?? '');
        if (actual == null || actual[1] != requested![1]) {
          throw const HttpException('Invalid original media range');
        }
        final start = int.parse(actual[1]!);
        if (requestedEnd < start) throw const FormatException();
        if (requestedEnd < int.parse(actual[2]!)) {
          limit = requestedEnd - start + 1;
          out.contentLength = limit;
          out.headers.set(
            'content-range',
            'bytes $start-$requestedEnd/${actual[3]}',
          );
        }
      }
      if (_hls == null &&
          (out.headers.contentType == null ||
              out.headers.contentType?.mimeType ==
                  'application/octet-stream')) {
        out.headers.set('Content-Type', mime);
      }
      addResponseHeaders(incoming);
      if (incoming.method == 'GET') {
        // A local seek closes the downstream connection early. Keep sampling
        // on the direct stream so cancellation reaches the HTTP subscription.
        final bytes = sampling
            ? response.timeout(_rangeIdleTimeout)
            : _mediaBytes(client, incoming, response, () => downstreamClosed);
        final offset = dolby == null && _inspectRange == null
            ? null
            : _responseOffset(response);
        final inspect = offset == null ? null : _inspectRange?.call(offset);
        var stream = rejectNestedPlaylist(bytes);
        if (dolby != null) {
          if (dolby.revision != revision ||
              (offset == null && dolby.mode != DolbyVisionMode.original)) {
            throw const HttpException('Stale or invalid media range');
          }
          if (offset != null) {
            stream = dolby.transform(
              stream,
              offset,
              cancelled: () =>
                  downstreamClosed ||
                  _closed ||
                  incoming.connectionInfo == null,
            );
          }
          if (limit != null) stream = _takeBytes(stream, limit);
        }
        await out.addStream(
          stream.map((chunk) {
            if (sampling) {
              _remainingBytes = _remainingBytes! - chunk.length;
              if (_remainingBytes! < 0) throw const FormatException();
            }
            if (chunk.isNotEmpty && !firstRead.isCompleted) {
              firstRead.complete();
            }
            inspect?.call(chunk);
            return chunk;
          }),
        );
      }
    } catch (error) {
      // A seek or decoder teardown also cancels the upstream socket.
      if (!_closed &&
          !downstreamClosed &&
          revision == _dolby?.revision &&
          error is! Cancelled &&
          error is! DolbyVisionFormatException) {
        _transportError = switch (error) {
          TimeoutException() => 'timeout',
          HandshakeException() => 'TLS',
          SocketException() => 'socket',
          _ => 'stream-error',
        };
        onDiagnostic?.call('relay-error $diagnostic');
      }
      try {
        out.statusCode = HttpStatus.badGateway;
      } catch (_) {
        // The renderer may already have received the headers.
      }
    } finally {
      try {
        await out.close();
      } catch (_) {
        /* renderer disconnected */
      }
      upstream?.close();
      _clients.remove(upstream);
    }
  }

  static Stream<List<int>> _takeBytes(
    Stream<List<int>> stream,
    int length,
  ) async* {
    await for (final chunk in stream) {
      if (chunk.length >= length) {
        yield chunk.length == length ? chunk : chunk.sublist(0, length);
        return;
      }
      length -= chunk.length;
      yield chunk;
    }
  }

  // Observe exactly what reaches mpv, including a validated continuation of
  // an interrupted GET. Never concatenate independent seek or index requests.
  int? _responseOffset(MediaResponse response) {
    if (response.statusCode == HttpStatus.ok) return 0;
    final range = response.headers.value('content-range') ?? '';
    final start = RegExp(r'^bytes (\d+)-').firstMatch(range);
    return int.tryParse(start?[1] ?? '');
  }

  // Only resume known byte ranges. A server ignoring Range must never make
  // us append a second copy of the file to a response already in progress.
  Stream<List<int>> _mediaBytes(
    MediaConnection client,
    HttpRequest incoming,
    MediaResponse response,
    bool Function() downstreamClosed,
  ) async* {
    final bounds = RegExp(r'^bytes (\d+)-(\d+)/(\d+)$')
        .firstMatch(response.headers.value('content-range') ?? '');
    if (!_followRedirects || response.statusCode != 206 || bounds == null) {
      yield* response.timeout(const Duration(seconds: 30));
      return;
    }
    var cursor = int.parse(bounds[1]!);
    final last = int.parse(bounds[2]!);
    final total = int.parse(bounds[3]!);
    final etag = response.headers.value('etag');
    var end = last;
    var retries = 0;
    bool detached() =>
        client.closed || downstreamClosed() || incoming.connectionInfo == null;
    while (true) {
      if (cursor > end ||
          end >= total ||
          response.statusCode != 206 ||
          response.headers.value('content-range') !=
              'bytes $cursor-$end/$total' ||
          (response.contentLength >= 0 &&
              response.contentLength != end - cursor + 1) ||
          (etag != null && response.headers.value('etag') != etag) ||
          _isPlaylist(response)) {
        throw const FormatException('Invalid media continuation');
      }
      try {
        await for (final chunk in response.timeout(_rangeIdleTimeout)) {
          if (chunk.length > end - cursor + 1) {
            throw const FormatException('Oversized media range');
          }
          cursor += chunk.length;
          yield chunk;
        }
      } catch (error) {
        if (error is! TimeoutException &&
            error is! SocketException &&
            error is! HttpException) {
          rethrow;
        }
      }
      if (_closed || cursor > last) return;
      // A seek can tear down the player socket before response.done fires.
      // Only resume a truncated upstream range for a still-connected player.
      if (detached()) return;
      if (cursor <= end) {
        if (++retries > 2) throw const HttpException('Media range stalled');
        // Refresh the signed URL with a small bounded read, then return to
        // continuous streaming so healthy playback needs no extra requests.
        end = (cursor + 512 * 1024 - 1).clamp(cursor, last);
      } else {
        end = last;
      }
      try {
        response = await _openMedia(client, incoming, 'bytes=$cursor-$end');
      } catch (error) {
        // A seek or exit can cancel addStream while we wait for headers.
        // The cancelled subscription can no longer receive the socket error.
        if (detached() &&
            (error is IOException ||
                error is Cancelled ||
                error is TimeoutException)) {
          return;
        }
        rethrow;
      }
    }
  }

  static bool _isPlaylist(MediaResponse response) {
    final type = response.headers.contentType?.mimeType ?? '';
    return type.contains('mpegurl') || type == 'application/dash+xml';
  }

  static const _redirectCodes = {301, 302, 303, 307, 308};
  static const _maxRedirects = 5;
  Future<MediaResponse> _openMedia(
    MediaConnection connection,
    HttpRequest incoming, [
    String? requestedRange,
  ]) async {
    final child = _hls?[incoming.uri.path];
    final playlist = _hls != null && (child?.playlist ?? true);
    final range = playlist
        ? null
        : requestedRange ?? incoming.headers.value('range');
    Future<MediaResponse> request(Uri? direct) => _request(
      connection,
      incoming.method,
      direct ?? child?.uri ?? api.mediaResourceTarget(source),
      range,
      direct: direct != null,
    );
    final response =
        await (_strm?.open(connection, incoming.method, range, request) ??
            request(null));
    if (_closed || connection.closed) throw const Cancelled();
    _transportError = null;
    _httpStatus = response.statusCode;
    return response;
  }

  Future<MediaResponse> _request(
    MediaConnection connection,
    String method,
    Uri target,
    String? range, {
    required bool direct,
  }) async {
    final client = connection.client(
      allowAddress: direct
          ? (uri, address) => StrmPlayback.allowedAddress(
              api.base,
              uri,
              address,
              resolved: true,
            )
          : null,
    );
    for (var hop = 0; ; hop++) {
      if (!direct &&
          (_hls != null ||
              hop == 0 ||
              api.approvedHttpServer != null ||
              target.origin == api.base.origin)) {
        checkHttpPolicy(target, approvedServer: api.approvedHttpServer);
      }
      final request = await client.openUrl(method, target);
      request.followRedirects = false;
      if (direct) {
        request.headers.set(HttpHeaders.userAgentHeader, _strm!.plan.userAgent);
      } else {
        final headers = api.resourceHeaders(target);
        headers.forEach(request.headers.set);
        if (!headers.containsKey('User-Agent')) {
          request.headers.set(HttpHeaders.userAgentHeader, api.userAgent);
        }
      }
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      if (range != null) request.headers.set('Range', range);
      final response = await request.close().timeout(
        const Duration(seconds: 25),
      );
      if (!_followRedirects ||
          hop >= _maxRedirects ||
          !_redirectCodes.contains(response.statusCode)) {
        return MediaResponse(response, target);
      }
      final location = response.headers.value(HttpHeaders.locationHeader);
      if (direct) {
        target = StrmPlayback.target(api, location ?? '', from: target);
        await response.drain<void>().timeout(const Duration(seconds: 5));
        continue;
      }
      final parsed = location == null || location.isEmpty
          ? null
          : Uri.tryParse(location);
      final next = parsed == null ? null : target.resolveUri(parsed);
      if (next == null ||
          !{'http', 'https'}.contains(next.scheme) ||
          next.host.isEmpty ||
          next.userInfo.isNotEmpty) {
        return MediaResponse(response, target);
      }
      await response.drain<void>().timeout(const Duration(seconds: 5));
      target = api.mediaResourceTarget(next);
    }
  }

  void close() {
    _closed = true;
    _dolby?.onInvalid = null;
    unawaited(_cache?.close());
    for (final client in _clients) {
      client.close();
    }
    unawaited(_server?.close(force: true));
  }
}
