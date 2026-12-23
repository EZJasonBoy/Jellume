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
  final _SamplingBudget? _sampling;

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
         _SamplingBudget(byteLimit),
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
  int get _requestCount => _gets + _heads;
  bool get _traceRequests => _requestCount <= 5;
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
    this._sampling, {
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
    checkHttpPolicy(source);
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

  _RelayRequest? _admit(HttpRequest incoming, int? dolbyRevision) {
    late final child = _hls?[incoming.uri.path];
    if (_closed ||
        incoming.connectionInfo?.remoteAddress.address != _peer ||
        incoming.uri.hasQuery ||
        !const {'GET', 'HEAD'}.contains(incoming.method) ||
        (incoming.uri.path != path && child == null)) {
      if (!_closed && incoming.uri.path == path) _denied++;
      incoming.response.statusCode = HttpStatus.notFound;
      return null;
    }
    if (incoming.method == 'GET') {
      _gets++;
    } else {
      _heads++;
    }
    if (_traceRequests) onDiagnostic?.call('relay-request $diagnostic');
    if (_clients.length >= 8) {
      incoming.response.statusCode = HttpStatus.serviceUnavailable;
      return null;
    }
    return _RelayRequest(
      incoming,
      child?.uri,
      playlist: _hls != null && (child?.playlist ?? true),
      dolbyRevision: dolbyRevision,
    );
  }

  Future<void> _serve(HttpRequest incoming) async {
    final out = incoming.response;
    final revision = _dolby?.revision;
    _RelayRequest? request;
    try {
      request = _admit(incoming, revision);
      if (request == null) return;
      final client = request.client;
      _clients.add(client);
      // A seek can disconnect the player before the upstream sends headers.
      unawaited(
        out.done
            .then<void>((_) {}, onError: (Object _) {})
            .whenComplete(client.close),
      );
      if (_cache != null &&
          _hls == null &&
          request.isGet &&
          await _serveCached(request, _cache)) {
        return;
      }
      await _serveUpstream(request);
    } catch (error) {
      // A seek or decoder teardown also cancels the upstream socket.
      if (!_closed &&
          request?.client.closed != true &&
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
      request?.client.close();
      _clients.remove(request?.client);
    }
  }

  Future<bool> _serveCached(_RelayRequest request, TvDiskCache cache) async {
    final served = await cache.serve(
      request.incoming,
      (connection, range) =>
          _openMedia(request, range, cacheClient: connection),
      mime,
    );
    if (served == null) return false;
    if (served.cursor < served.stop) {
      // Resume from the first unsent byte if the disk cache was evicted.
      final rest = await cache.openContinuation(
        served,
        (range) => _openMedia(request, range),
      );
      var remaining = served.stop - served.cursor;
      final bytes = rest.timeout(const Duration(seconds: 30)).map((chunk) {
        if (chunk.length > remaining) {
          throw const HttpException('Oversized continuation');
        }
        remaining -= chunk.length;
        return chunk;
      });
      await request.out.addStream(rejectNestedPlaylist(bytes));
      if (remaining != 0) throw const HttpException('Short continuation');
    }
    if (!firstRead.isCompleted) firstRead.complete();
    return true;
  }

  Future<void> _serveUpstream(_RelayRequest request) async {
    final sampling = _sampling;
    final header =
        request.incoming.headers.value('range') ??
        (sampling == null ? null : 'bytes=0-');
    final range = _parseRange(header);
    if (sampling != null &&
        (range == null || !sampling.allows(_requestCount))) {
      request.out.statusCode = HttpStatus.badRequest;
      return;
    }

    // A bounded probe may end inside an RPU. Convert the enclosing block
    // before clipping the output to the player's requested end.
    final converting =
        _dolby != null && _dolby.mode != DolbyVisionMode.original;
    final readAhead = converting && request.isGet && range?.end != null
        ? range
        : null;
    final response = await _openMedia(
      request,
      readAhead == null ? header : 'bytes=${readAhead.start}-',
    );
    if (request.playlist && response.statusCode == HttpStatus.ok) {
      await _servePlaylist(request, response);
      return;
    }

    sampling?.validate(range!, response);
    if (_traceRequests || response.statusCode >= 400) {
      onDiagnostic?.call('relay-response $diagnostic');
    }
    final out = request.out;
    final status = _mediaStatus(response, playlist: request.playlist);
    out.statusCode = status;
    if (status == HttpStatus.requestedRangeNotSatisfiable) {
      final bounds = response.headers.value('content-range');
      if (bounds != null) out.headers.set('content-range', bounds);
    }
    if (status != HttpStatus.ok && status != HttpStatus.partialContent) return;

    final limit = _writeHeaders(request, response, readAhead);
    if (request.isGet) {
      await out.addStream(_mediaBody(request, response, limit: limit));
    }
  }

  Future<void> _servePlaylist(
    _RelayRequest request,
    MediaResponse response,
  ) async {
    final out = request.out;
    out.headers.set('Content-Type', 'application/vnd.apple.mpegurl');
    if (!request.isGet) return;
    final data = await _hls!.rewrite(
      response.raw,
      response.uri,
      _path,
      api.mediaResourceTarget,
    );
    out.contentLength = data.length;
    out.add(data);
  }

  // A playlist outside the HLS rewrite path must never pass as media.
  static int _mediaStatus(MediaResponse response, {required bool playlist}) {
    final status = response.statusCode;
    return switch (status) {
      401 || 403 => status,
      200 ||
      206 ||
      416 when !playlist && !hasPlaylistMime(response.headers) => status,
      _ => HttpStatus.badGateway,
    };
  }

  int? _writeHeaders(
    _RelayRequest request,
    MediaResponse response,
    _RequestedRange? readAhead,
  ) {
    final out = request.out;
    for (final key in const [
      'content-type',
      'content-length',
      'content-range',
      'accept-ranges',
    ]) {
      final value = response.headers.value(key);
      if (value != null) out.headers.set(key, value);
    }
    final clip = _clipRange(readAhead, response);
    if (clip != null) {
      out.contentLength = clip.length;
      out.headers.set('content-range', clip.header);
    }
    if (_hls == null &&
        (out.headers.contentType == null ||
            out.headers.contentType?.mimeType == 'application/octet-stream')) {
      out.headers.set('Content-Type', mime);
    }
    addResponseHeaders(request.incoming);
    return clip?.length;
  }

  Stream<List<int>> _mediaBody(
    _RelayRequest request,
    MediaResponse response, {
    required int? limit,
  }) {
    // Sampling needs a direct subscription so a seek cancels the HTTP read.
    final bytes = _sampling != null
        ? response.timeout(_rangeIdleTimeout)
        : _mediaBytes(request, response);
    final dolby = _dolby;
    final offset = dolby == null && _inspectRange == null
        ? null
        : _responseOffset(response);
    final inspect = offset == null ? null : _inspectRange?.call(offset);
    var stream = rejectNestedPlaylist(bytes);
    if (dolby != null) {
      if (dolby.revision != request.dolbyRevision ||
          (offset == null && dolby.mode != DolbyVisionMode.original)) {
        throw const HttpException('Stale or invalid media range');
      }
      if (offset != null) {
        stream = dolby.transform(
          stream,
          offset,
          cancelled: () => _closed || request.detached,
        );
      }
      if (limit != null) stream = _takeBytes(stream, limit);
    }
    return stream.map((chunk) {
      _sampling?.consume(chunk.length);
      if (chunk.isNotEmpty && !firstRead.isCompleted) firstRead.complete();
      inspect?.call(chunk);
      return chunk;
    });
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
  Stream<List<int>> _mediaBytes(_RelayRequest request, MediaResponse initial) {
    final bounds = _contentRange(initial);
    if (!_followRedirects || initial.statusCode != 206 || bounds == null) {
      return initial.timeout(const Duration(seconds: 30));
    }
    var cursor = int.parse(bounds.start);
    final last = int.parse(bounds.end);
    final total = int.parse(bounds.size);
    final etag = initial.headers.value('etag');
    var retries = 0;

    Stream<List<int>> readRange(MediaResponse response, int end) async* {
      if (cursor > end ||
          end >= total ||
          response.statusCode != 206 ||
          response.headers.value('content-range') !=
              'bytes $cursor-$end/$total' ||
          (response.contentLength >= 0 &&
              response.contentLength != end - cursor + 1) ||
          (etag != null && response.headers.value('etag') != etag) ||
          hasPlaylistMime(response.headers)) {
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
      if (request.detached) return;
      if (cursor <= end) {
        if (++retries > 2) throw const HttpException('Media range stalled');
        // Refresh the signed URL with a small bounded read, then return to
        // continuous streaming so healthy playback needs no extra requests.
        end = (cursor + 512 * 1024 - 1).clamp(cursor, last);
      } else {
        end = last;
      }
      final MediaResponse next;
      try {
        next = await _openMedia(request, 'bytes=$cursor-$end');
      } catch (error) {
        // A seek or exit can cancel addStream while we wait for headers.
        // The cancelled subscription can no longer receive the socket error.
        if (request.detached &&
            (error is IOException ||
                error is Cancelled ||
                error is TimeoutException)) {
          return;
        }
        rethrow;
      }
      // Each retry adds at most a bounded read and a return to streaming.
      // Probe the whole suffix so a short prefix survives another disconnect
      // while the cursor above counts every byte already read.
      yield* rejectNestedPlaylist(readRange(next, end));
    }

    return readRange(initial, last);
  }

  static const _redirectCodes = {301, 302, 303, 307, 308};
  static const _maxRedirects = 5;
  Future<MediaResponse> _openMedia(
    _RelayRequest request,
    String? requestedRange, {
    MediaConnection? cacheClient,
  }) async {
    final connection = cacheClient ?? request.client;
    final method = request.incoming.method;
    final range = request.playlist ? null : requestedRange;
    Future<MediaResponse> fetch(Uri? direct) => _request(
      connection,
      method,
      direct ?? request.child ?? api.mediaResourceTarget(source),
      range,
      direct: direct != null,
    );
    final response =
        await (_strm?.open(connection, method, range, fetch) ?? fetch(null));
    // A retry still belongs to the mode that admitted the player's request.
    if (_closed ||
        connection.closed ||
        request.dolbyRevision != _dolby?.revision) {
      throw const Cancelled();
    }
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
          ? (uri, address) =>
                StrmPlayback.allowedAddress(api.base, uri, address)
          : null,
    );
    for (var hop = 0; ; hop++) {
      checkHttpPolicy(target);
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

// Resolve the session-local route once, including for retries and cache fills.
class _RelayRequest {
  _RelayRequest(
    this.incoming,
    this.child, {
    required this.playlist,
    required this.dolbyRevision,
  });

  final HttpRequest incoming;
  final Uri? child;
  final bool playlist;
  final int? dolbyRevision;
  final client = MediaConnection();

  HttpResponse get out => incoming.response;
  bool get isGet => incoming.method == 'GET';
  bool get detached => client.closed || incoming.connectionInfo == null;
}

typedef _RequestedRange = ({String start, int? end});

final _rangePattern = RegExp(r'^bytes=(\d+)-(\d*)$');
final _contentRangePattern = RegExp(r'^bytes (\d+)-(\d+)/(\d+)$');

_RequestedRange? _parseRange(String? header) {
  if (header == null) return null;
  final match = _rangePattern.firstMatch(header);
  if (match == null) return null;
  return (start: match[1]!, end: int.tryParse(match[2]!));
}

// Preserve the exact digits for matching the requested start and rewriting
// the total size. Each consumer validates the bounds it actually uses.
({String start, String end, String size})? _contentRange(
  MediaResponse response,
) {
  final header = response.headers.value('content-range');
  if (header == null) return null;
  final match = _contentRangePattern.firstMatch(header);
  if (match == null) return null;
  return (start: match[1]!, end: match[2]!, size: match[3]!);
}

// Derive the headers and body limit together so a Dolby read-ahead never
// exposes extra bytes to the player or the subtitle observer.
({int length, String header})? _clipRange(
  _RequestedRange? readAhead,
  MediaResponse response,
) {
  if (readAhead == null || response.statusCode != HttpStatus.partialContent) {
    return null;
  }
  final actual = _contentRange(response);
  if (actual == null || actual.start != readAhead.start) {
    throw const HttpException('Invalid original media range');
  }
  final start = int.parse(actual.start);
  final end = readAhead.end!;
  if (end < start) throw const FormatException();
  if (end >= int.parse(actual.end)) return null;
  return (length: end - start + 1, header: 'bytes $start-$end/${actual.size}');
}

// HEAD and GET share the same size and request cap across decoder seeks.
class _SamplingBudget {
  _SamplingBudget(this._remaining);

  int _remaining;
  int? _size;

  bool allows(int requests) => _remaining > 0 && requests <= 64;

  void validate(_RequestedRange requested, MediaResponse response) {
    final bounds = _contentRange(response);
    if (response.statusCode != 206 ||
        bounds == null ||
        bounds.start != requested.start ||
        response.headers.value('content-encoding') != null) {
      throw const FormatException();
    }
    final size = int.parse(bounds.size);
    _size ??= size;
    final start = int.parse(bounds.start);
    final end = int.parse(bounds.end);
    final expected = requested.end ?? size - 1;
    if (size != _size ||
        end != (expected < size ? expected : size - 1) ||
        end < start ||
        response.contentLength != end - start + 1) {
      throw const FormatException();
    }
  }

  void consume(int count) {
    _remaining -= count;
    if (_remaining < 0) throw const FormatException();
  }
}
