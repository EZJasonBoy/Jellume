import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:uuid/uuid.dart';

import '../core/api.dart';
import '../core/client_identity.dart';
import '../core/models.dart';
import '../core/network_policy.dart';
import '../core/network_proxy.dart';
import '../core/strm_playback.dart';
import 'hls_routes.dart';
import 'matroska_dolby_vision.dart';
import 'matroska_pgs.dart';
import 'media_connection.dart';
import 'relay_metrics.dart';
import 'strm_relay.dart';
import 'tv_disk_cache.dart';

part 'android_tv_relay.dart';

typedef MediaRangeObserver = void Function(List<int>)? Function(int offset);

/// Relays one original file or HLS session. DLNA accepts only original files.
/// The consumer receives a temporary URL without media server credentials.
class MediaRelay {
  final TvDiskCache? _cache;
  MediaConnection? _cacheReader;
  final HlsRoutes? _hls;
  final _SamplingBudget? _sampling;
  final RelayMetrics? _metrics;
  RelayStats? get metrics => _worker?.sample ?? _metrics;

  _TvRelayWorker? _worker;
  void Function()? _publish;
  bool get _inTvWorker => _publish != null;
  TvRelayDemand _demand = TvRelayDemand.normal;

  /// One dedicated worker owns the sockets and media bytes for a TV original.
  /// The main isolate retains only the controller and presentation state.
  Future<Uri> openForAndroidTv({MatroskaPgs? captions}) {
    if (_server != null ||
        _worker != null ||
        _closed ||
        _cache != null ||
        _hls != null ||
        _sampling != null ||
        !_followRedirects ||
        _inspectRange != null) {
      throw StateError('Expected a new local original relay');
    }
    _validate();
    final worker = _worker = _TvRelayWorker(this, captions);
    return worker.open();
  }

  void setDemand(TvRelayDemand value) => _worker?.setDemand(value);

  Future<void> syncDolbyVision() async {
    await _worker?.syncDolbyVision();
  }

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
    RelayMetrics? metrics,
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
         metrics: metrics,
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
    this._metrics,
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

  void _validate() {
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
  }

  Future<Uri> open() async {
    _validate();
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

  _RelayRequest? _admit(HttpRequest incoming) {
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
      _metrics?.busy();
      incoming.response.statusCode = HttpStatus.serviceUnavailable;
      return null;
    }
    final playlist = _hls != null && (child?.playlist ?? true);
    late final _RelayRequest request;
    request = _RelayRequest(
      incoming,
      child?.uri,
      playlist: playlist,
      timing: _metrics?.begin(
        get: incoming.method == 'GET',
        playlist: playlist,
        hls: _hls != null,
        current: () => _current(request),
      ),
      dolbyRevision: _dolby?.revision,
    );
    return request;
  }

  // A closed reader or an old playback mode can no longer publish diagnostics,
  // whether the upstream returned a status or failed before sending headers.
  bool _current(_RelayRequest request) =>
      !_closed &&
      !request.client.closed &&
      request.dolbyRevision == _dolby?.revision;

  Future<void> _serve(HttpRequest incoming) async {
    final out = incoming.response;
    _RelayRequest? request;
    try {
      request = _admit(incoming);
      if (request == null) return;
      final client = request.client;
      _clients.add(client);
      // A seek can disconnect the player before the upstream sends headers.
      unawaited(
        out.done
            .then<void>((_) {}, onError: (Object _) {})
            .whenComplete(client.close),
      );
      if (_cache != null && _hls == null && request.isGet) {
        await _serveCached(request, _cache);
      } else {
        await _serveUpstream(request);
      }
    } catch (error) {
      // A seek or decoder teardown also cancels the upstream socket.
      if (request != null &&
          _current(request) &&
          error is! Cancelled &&
          error is! DolbyVisionFormatException) {
        request.timing?.failed(error);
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
        // A rejected prefix may already have staged the media's range and
        // length. An empty error response must not promise those bytes.
        out.headers.removeAll(HttpHeaders.contentRangeHeader);
        out.contentLength = 0;
      } catch (_) {
        // The renderer may already have received the headers.
      }
    } finally {
      request?.timing?.reply(out.statusCode);
      try {
        await out.close();
      } catch (_) {
        /* renderer disconnected */
      }
      request?.client.close();
      request?.timing?.finish();
      _clients.remove(request?.client);
      _publish?.call();
    }
  }

  Future<void> _serveCached(_RelayRequest request, TvDiskCache cache) async {
    // A seek replaces the whole GET, including a direct fallback after the
    // cache fails. Keep that reader cancellable until the response is done.
    _cacheReader?.close();
    _cacheReader = request.client;
    try {
      final served = await cache.serve(
        request.incoming,
        (connection, range) =>
            _openMedia(request, range, cacheClient: connection),
        mime,
        onOutput: request.timing?.output,
      );
      request.timing?.cache(
        served: served != null,
        continuation: served != null && served.cursor < served.stop,
      );
      if (served == null) {
        await _serveUpstream(request);
        return;
      }
      if (served.cursor < served.stop) {
        await cache.serveContinuation(
          request.out,
          served,
          (range) => _openMedia(request, range),
          onOutput: request.timing?.output,
        );
      }
      if (!firstRead.isCompleted) firstRead.complete();
    } finally {
      if (_cacheReader == request.client) _cacheReader = null;
    }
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
      final body = _mediaBody(request, response, limit: limit);
      await out.addStream(request.timing?.watchOutput(body) ?? body);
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
      approvedServer: api.approvedHttpServer,
    );
    out.contentLength = data.length;
    request.timing?.playlistReady();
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
    var stream = _sampling != null
        ? rejectNestedPlaylist(response.timeout(_rangeIdleTimeout))
        : _mediaBytes(request, response);
    final dolby = _dolby;
    final offset = dolby == null && _inspectRange == null
        ? null
        : _responseOffset(response);
    final inspect = offset == null ? null : _inspectRange?.call(offset);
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
      request.timing?.output(chunk.length);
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
  Stream<List<int>> _mediaBytes(
    _RelayRequest request,
    MediaResponse response,
  ) async* {
    final bounds = _contentRange(response);
    if (!_followRedirects || response.statusCode != 206 || bounds == null) {
      // A Matroska seek can drop the first GET while opening the Cues
      // range. Closing that GET's upstream socket can still deliver a late
      // body error during cancellation. Keep it out of the next request.
      yield* rejectNestedPlaylist(
        response
            .timeout(const Duration(seconds: 30))
            .handleError(
              (Object _) {},
              test: (error) =>
                  request.client.closed && isRangeInterruption(error),
            ),
      );
      return;
    }
    var cursor = int.parse(bounds.start);
    final stop = int.parse(bounds.end) + 1;
    final total = int.parse(bounds.size);
    final etag = response.headers.value('etag');
    final probe = PlaylistProbe();
    // A seek can close the upstream client while the player is still reading.
    bool disconnected() => _closed || request.out.connectionInfo == null;
    var retries = 0;
    var requestStop = stop;
    final lastTakeover = Stopwatch();
    // Reset only after a substantial uninterrupted read. A successful
    // 512 KiB refresh by itself must not create an infinite retry loop.
    const stableBytes = 4 * 1024 * 1024;
    while (true) {
      if (!matchesMediaRange(
        response,
        cursor,
        total,
        stop: requestStop,
        etag: etag,
      )) {
        throw const FormatException('Invalid media continuation');
      }
      // A fresh bounded Range can recover a stuck connection. Keep the
      // original alive until the replacement has actually delivered data.
      final read = request.timing;
      Timer? watchdog;
      MediaConnection? alternate;
      MediaResponse? replacement;
      if (_inTvWorker && read != null && requestStop == stop) {
        bool waiting() {
          // A recently successful alternate is evidence of per-connection
          // stalls. Avoid draining two more seconds on each occurrence.
          final repeated =
              lastTakeover.isRunning &&
              lastTakeover.elapsed < const Duration(seconds: 20);
          final idle = repeated
              ? const Duration(milliseconds: 750)
              : _demand == TvRelayDemand.critical
              ? const Duration(milliseconds: 1250)
              : const Duration(seconds: 2);
          return _demand != TvRelayDemand.normal &&
              !disconnected() &&
              read.idleAfterInput(idle);
        }

        watchdog = Timer.periodic(const Duration(milliseconds: 250), (
          timer,
        ) async {
          if (!waiting() ||
              _clients.length >= 8 ||
              probe.pending != 0 ||
              (retries != 0 && probe.received < stableBytes)) {
            return;
          }
          final start = cursor + probe.received;
          if (start >= stop) return;
          timer.cancel();
          final other = alternate = MediaConnection();
          final elapsed = Stopwatch()..start();
          final candidate = await _tryContinuation(
            request,
            other,
            start,
            _refreshEnd(start, stop),
            total,
            etag,
          );
          // Both connections may have waited for the same outage. Give a
          // slow refresh one short grace period so a resumed continuous GET
          // can keep its buffered bytes and avoid another round trip.
          if (candidate != null &&
              alternate != null &&
              elapsed.elapsedMilliseconds >= 250) {
            await Future<void>.delayed(const Duration(milliseconds: 120));
          }
          if (candidate != null &&
              alternate != null &&
              waiting() &&
              start == cursor + probe.received) {
            replacement = candidate;
            request.client.reset();
          }
        });
      }
      try {
        await for (final chunk in probe.check(
          response.timeout(_rangeIdleTimeout),
          expectedBytes: requestStop - cursor,
          allowInterruptedEnd: () =>
              requestStop == stop && _current(request) && !disconnected(),
        )) {
          if (alternate != null) {
            alternate?.close();
            alternate = null;
            replacement = null;
          }
          yield chunk;
        }
      } catch (error) {
        if (!isRangeInterruption(error)) rethrow;
        if (_current(request) && !disconnected() && replacement == null) {
          read?.failed(error);
        }
      } finally {
        watchdog?.cancel();
        alternate?.close();
        alternate = null;
      }
      if (_inTvWorker && probe.received >= stableBytes) retries = 0;
      cursor += probe.received;
      if (cursor == stop && probe.pending == 0) return;
      if (disconnected()) return;
      // A normal end would make a truncated chunked response look complete.
      if (!_current(request)) throw const Cancelled();
      if (cursor < requestStop) {
        if (++retries > 2) throw const HttpException('Media range stalled');
        request.timing?.retry();
        // Refresh the signed URL with a small bounded read, then return to
        // continuous streaming so healthy playback needs no extra requests.
        requestStop = _refreshEnd(cursor, stop);
        if (replacement case final bytes?) {
          lastTakeover
            ..reset()
            ..start();
          read?.input(requestStop - cursor);
          response = bytes;
          continue;
        }
      } else {
        requestStop = stop;
      }
      try {
        response = await _openMedia(
          request,
          'bytes=$cursor-${requestStop - 1}',
        );
      } catch (error) {
        // A seek or exit can cancel addStream while we wait for headers.
        // The cancelled subscription can no longer receive the socket error.
        if (disconnected() &&
            (error is IOException ||
                error is Cancelled ||
                error is TimeoutException)) {
          return;
        }
        rethrow;
      }
    }
  }

  static int _refreshEnd(int cursor, int stop) =>
      cursor + (stop - cursor).clamp(0, 512 * 1024);

  Future<MediaResponse?> _tryContinuation(
    _RelayRequest request,
    MediaConnection connection,
    int start,
    int stop,
    int total,
    String? etag,
  ) async {
    _clients.add(connection);
    try {
      final candidate = await _openMedia(
        request,
        'bytes=$start-${stop - 1}',
        cacheClient: connection,
        speculative: true,
      );
      if (!matchesMediaRange(candidate, start, total, stop: stop, etag: etag)) {
        return null;
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in rejectNestedPlaylist(
        candidate.timeout(_rangeIdleTimeout),
      )) {
        if (bytes.length + chunk.length > stop - start) return null;
        bytes.add(chunk);
      }
      if (bytes.length != stop - start) return null;
      // The normal reader checks the prefix again together with any pending
      // bytes, and applies subtitle and Dolby processing exactly once.
      return MediaResponse(
        candidate.raw,
        candidate.uri,
        Stream.value(bytes.takeBytes()),
      );
    } catch (_) {
      // An unavailable alternate must never interrupt a working socket.
      return null;
    } finally {
      connection.close();
      _clients.remove(connection);
    }
  }

  static const _redirectCodes = {301, 302, 303, 307, 308};
  static const _maxRedirects = 5;
  Future<MediaResponse> _openMedia(
    _RelayRequest request,
    String? requestedRange, {
    MediaConnection? cacheClient,
    bool speculative = false,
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
      timing: speculative ? null : request.timing,
    );
    final response =
        await (_strm?.open(connection, method, range, fetch) ?? fetch(null));
    if (!_current(request) || cacheClient?.closed == true) {
      throw const Cancelled();
    }
    if (speculative) return response;
    _transportError = null;
    _httpStatus = response.statusCode;
    _publish?.call();
    return response;
  }

  Future<MediaResponse> _request(
    MediaConnection connection,
    String method,
    Uri target,
    String? range, {
    required bool direct,
    required RelayRead? timing,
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
      timing?.connecting(range != null, requestedRange: range);
      final request = await client.openUrl(method, target);
      timing?.connected();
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
      timing?.headers(
        response.statusCode,
        range: range != null,
        tail:
            response.statusCode == 206 &&
            _smallTail(
              response.headers[HttpHeaders.contentRangeHeader]?.firstOrNull,
            ),
        contentType:
            response.headers[HttpHeaders.contentTypeHeader]?.firstOrNull,
      );
      if (!_followRedirects ||
          hop >= _maxRedirects ||
          !_redirectCodes.contains(response.statusCode)) {
        if (_followRedirects &&
            hop >= _maxRedirects &&
            _redirectCodes.contains(response.statusCode)) {
          timing?.rejectedRedirect(limit: true);
        }
        if (timing != null &&
            method == 'GET' &&
            timing.step == RelayStep.body &&
            (response.statusCode == 200 || response.statusCode == 206)) {
          return MediaResponse(
            response,
            target,
            response.map((chunk) {
              timing.input(chunk.length);
              return chunk;
            }),
          );
        }
        return MediaResponse(response, target);
      }
      final location = response.headers.value(HttpHeaders.locationHeader);
      if (direct) {
        final next = StrmPlayback.target(api, location ?? '', from: target);
        timing?.redirect(next.origin != target.origin);
        target = next;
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
        timing?.rejectedRedirect(limit: false);
        return MediaResponse(response, target);
      }
      timing?.redirect(next.origin != target.origin);
      await response.drain<void>().timeout(const Duration(seconds: 5));
      target = api.mediaResourceTarget(next);
    }
  }

  void close() {
    _closed = true;
    _worker?.close();
    _metrics?.close();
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
    required this.timing,
    required this.dolbyRevision,
  });

  final HttpRequest incoming;
  final Uri? child;
  final bool playlist;
  final RelayRead? timing;
  final int? dolbyRevision;
  final client = MediaConnection();

  HttpResponse get out => incoming.response;
  bool get isGet => incoming.method == 'GET';
  bool get detached => client.closed || incoming.connectionInfo == null;
}

typedef _RequestedRange = ({String start, int? end});

final _rangePattern = RegExp(r'^bytes=(\d+)-(\d*)$');
final _contentRangePattern = RegExp(r'^bytes (\d+)-(\d+)/(\d+)$');

// A small response might be a server-imposed chunk size in the middle of
// a file. Only mark it as a tail read if the declared range reaches EOF.
bool _smallTail(String? header) {
  if (header == null) return false;
  final match = _contentRangePattern.firstMatch(header);
  if (match == null) return false;
  final start = int.tryParse(match[1]!);
  final end = int.tryParse(match[2]!);
  final size = int.tryParse(match[3]!);
  return start != null &&
      end != null &&
      size != null &&
      start > 0 &&
      start <= end &&
      end == size - 1 &&
      size - start <= 1048576;
}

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
