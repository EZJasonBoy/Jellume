import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/player/matroska_dolby_vision.dart';
import 'package:jellume/player/media_relay.dart';
import 'package:jellume/player/playback_diagnostics.dart';
import 'package:jellume/player/playback_timing.dart';
import 'package:jellume/player/player_cache.dart';
import 'package:jellume/player/relay_metrics.dart';
import 'package:jellume/player/tv_disk_cache.dart';

class _ConvertingTrack extends MatroskaDolbyVision {
  @override
  DolbyVisionMode get mode => DolbyVisionMode.profile81;

  @override
  Stream<List<int>> transform(
    Stream<List<int>> input,
    int offset, {
    bool Function()? cancelled,
  }) => input.map((bytes) => [for (final byte in bytes) byte + offset]);
}

void main() {
  late HttpServer origin;
  late MediaApi api;
  late Uri source;
  late FutureOr<void> Function(HttpRequest) respond;
  final requests = <String>[];

  setUp(() async {
    requests.clear();
    origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => origin.close(force: true));
    final address = 'http://127.0.0.1:${origin.port}';
    api = MediaApi(Server.fromJson({'id': 'lab', 'address': address}));
    addTearDown(api.close);
    source = Uri.parse('$address/video?sig=private');
    origin.listen((request) async {
      final range = request.headers.value('range') ?? 'full';
      requests.add('${request.method} ${request.uri.path} $range');
      await respond(request);
      await request.response.close();
    });
  });

  test(
    'refuses a ninth live request and releases slots after completion',
    () async {
      final full = Completer<void>();
      final release = Completer<void>();
      respond = (request) async {
        if (requests.length == 8) full.complete();
        await release.future;
        request.response.add([1]);
      };
      final logs = <String>[];
      final relay = MediaRelay.forPeer(
        api,
        source,
        {},
        bindAddress: InternetAddress.loopbackIPv4,
        peer: InternetAddress.loopbackIPv4.address,
        onDiagnostic: logs.add,
      );
      addTearDown(relay.close);
      final url = await relay.open();
      expect((await http.get(url.replace(path: '/other'))).statusCode, 404);
      expect((await http.get(url.replace(query: 'x=private'))).statusCode, 404);
      expect((await http.post(url)).statusCode, 404);
      expect(requests, isEmpty);
      expect(logs, isEmpty);

      final pending = Future.wait([for (var i = 0; i < 8; i++) http.get(url)]);
      try {
        await full.future.timeout(const Duration(seconds: 5));
        expect((await http.head(url)).statusCode, 503);
        expect(requests, hasLength(8));
        expect(relay.diagnostic, 'GET=8 HEAD=1 denied=2 source=none');
      } finally {
        release.complete();
      }
      expect((await pending).map((r) => r.statusCode), everyElement(200));
      expect((await http.get(url)).bodyBytes, [1]);
      expect(logs, hasLength(5));
      expect(logs.join(), isNot(contains('private')));
    },
  );

  test(
    'relay distinguishes waiting on media from forwarding it to the player',
    () async {
      var now = 50;
      respond = (request) {
        now += 1400;
        request.response.add(List.filled(32, 42));
      };
      final metrics = RelayMetrics(() => now);
      final relay = MediaRelay.local(
        api,
        source,
        {},
        metrics: metrics,
        inspectRange: (_) => (bytes) {
          now += 75;
        },
      );
      addTearDown(relay.close);
      final body = await http.get(
        await relay.open(),
        headers: {'Range': 'bytes=0-'},
      );
      expect(body.bodyBytes, List.filled(32, 42));
      final sample = metrics.snapshot();
      expect(sample['max_headers_wait_ms'], 1400);
      expect(sample['range_ignored'], 1);
      expect(sample['first_media_input_ms'], 1450);
      expect(sample['first_media_output_ms'], 1525);
      expect(sample['max_forward_ms'], 75);
      expect(sample['last_relay_http'], 200);
    },
  );

  test(
    'pause and resume stay transparent and isolate downstream backpressure',
    () async {
      var t = 0;
      final metrics = RelayMetrics(() => t);
      final read =
          metrics.begin(
              get: true,
              playlist: false,
              hls: false,
              current: () => true,
            )
            ..connecting(true)
            ..connected()
            ..headers(206, range: true);
      final input = StreamController<List<int>>(sync: true);
      final received = <List<int>>[];
      final output = read.watchOutput(input.stream).listen(received.add);
      final chunk = [1, 2, 3];
      read.input(3);
      input.add(chunk);
      expect(received.single, same(chunk));
      output.pause();
      output.pause();
      t = 500;
      output.resume();
      expect(input.isPaused, isTrue);
      expect(metrics.snapshot()['oldest_paused_ms'], 500);
      t = 2100;
      output.resume();
      expect(input.isPaused, isFalse);
      t = 2450;
      read.input(3);
      expect(metrics.snapshot(), containsPair('max_input_gap_ms', 2450));
      expect(
        metrics.snapshot(),
        containsPair('max_unpaused_input_gap_ms', 350),
      );
      expect(metrics.snapshot(), containsPair('max_output_pause_ms', 2100));
      final signal = Completer<void>();
      output.pause(signal.future);
      t = 2650;
      signal.complete();
      await Future<void>.delayed(Duration.zero);
      expect(output.isPaused, isFalse);
      expect(metrics.snapshot(), containsPair('output_pause_ms', 2300));
      await output.cancel();
      expect(input.hasListener, isFalse);
      await input.close();
      read.finish();
    },
  );

  test(
    'early EOF requires a recent failure, time remaining and prior motion',
    () async {
      var t = 12;
      var code = 503;
      respond = (request) => request.response.statusCode = code;
      final relay = MediaRelay.local(
        api,
        source,
        {},
        metrics: RelayMetrics(() => t),
      );
      addTearDown(relay.close);
      final uri = await relay.open();
      final diagnostic = PlaybackDiagnostics()..backend = PlaybackBackend.mpv;
      diagnostic.timing.enter(PlaybackPhase.open);
      bool completed({bool live = false, int seconds = 123}) =>
          diagnostic.observeCompletion(
            relay,
            duration: const Duration(minutes: 10),
            position: Duration(seconds: seconds),
            live: live,
          );
      await http.get(uri);
      expect(completed(), isFalse);
      diagnostic.timing
        ..position(123000)
        ..position(123040)
        ..enter(PlaybackPhase.playback);
      expect(completed(seconds: 598), isFalse);
      expect(completed(live: true), isFalse);
      t += 15000;
      expect(completed(), isFalse);
      code = 416;
      await http.get(uri);
      expect(completed(), isFalse);
      code = 403;
      await http.get(uri);
      expect(completed(), isTrue);
      final report = diagnostic.take(
        device: 'Android TV',
        error: null,
        source: null,
        transcode: false,
        stopped: true,
      )!;
      expect(
        report.toEvent().tags,
        containsPair('error_kind', 'interruptedEnd'),
      );
      expect(report.toEvent().tags, containsPair('category', 'playback'));
      expect(report.toEvent().tags, containsPair('http', '403'));
      expect(report.encoded, isNot(contains('123040')));
      expect(report.encoded, isNot(contains('private')));
      expect(diagnostic.available(null, stopped: true), isFalse);
    },
  );

  test('a 200 login page, empty body and rejected redirects leave bounded evidence', () async {
    final metrics = RelayMetrics(() => 45);
    final relay = MediaRelay.local(api, source, {}, metrics: metrics);
    addTearDown(relay.close);
    final url = await relay.open();
    respond = (request) {
      request.response.headers.set(
        'content-type',
        'text/html; charset=private',
      );
      request.response.write('<html>private</html>');
    };
    expect((await http.get(url)).statusCode, 200);
    expect(metrics.snapshot()['last_type'], 'html');
    expect(metrics.snapshot()['last_issue'], 'unexpectedType');
    respond = (request) {};
    expect((await http.get(url)).bodyBytes, isEmpty);
    expect(metrics.snapshot()['last_issue'], 'emptyBody');
    respond = (request) => request.response.statusCode = 302;
    expect((await http.get(url)).statusCode, 502);
    expect(metrics.snapshot()['last_issue'], 'invalidRedirect');
    respond = (request) {
      request.response.statusCode = 302;
      request.response.headers.set('location', '/again?private');
    };
    expect((await http.get(url)).statusCode, 502);
    expect(metrics.snapshot()['last_issue'], 'redirectLimit');
    respond = (request) => request.response.statusCode = 403;
    for (var i = 0; i < 8; i++) {
      expect((await http.get(url)).statusCode, 403);
    }
    final fields = metrics.snapshot();
    final issues = fields['issues'] as List;
    expect(issues, hasLength(6));
    expect(issues.first['kind'], 'unexpectedType');
    expect(issues.last['http'], 403);
    expect(issues.last['resource'], 'media');
    expect(issues.last['method'], 'GET');
    expect(fields.toString(), isNot(contains('private')));
    expect(fields.toString(), isNot(contains('127.0.0.1')));
  });

  test(
    'upstream HTTP 200 can still result in a rejected HLS manifest',
    () async {
      respond = (request) => request.response.write('<html>private</html>');
      final metrics = RelayMetrics(() => 0);
      final relay = MediaRelay.local(
        api,
        source,
        {},
        metrics: metrics,
        hls: true,
      );
      addTearDown(relay.close);
      final response = await http.get(await relay.open());
      expect(response.statusCode, 502);
      final stats = metrics.snapshot();
      expect(stats['last_http'], 200);
      expect(stats['last_bad_relay_http'], 502);
      expect(stats['relay_rejections'], 1);
      expect(stats['last_error'], 'playlist');
      expect((stats['issues'] as List).last['resource'], 'playlist');
      expect(stats.toString(), isNot(contains('private')));
    },
  );

  test('HLS ignores playlist ranges and resumes on the same segment', () async {
    respond = (request) {
      final out = request.response;
      switch (request.uri.path) {
        case '/video':
          if (request.method == 'GET') {
            out.write(
              '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=5\nchild?sig=private',
            );
          }
        case '/child':
          out.write('#EXTM3U\n#EXTINF:5,\nclip.ts?sig=private');
        case '/clip.ts':
          final resume = request.headers.value('range') == 'bytes=3-3';
          out.statusCode = 206;
          out.headers.set('content-range', 'bytes ${resume ? 3 : 2}-3/8');
          out.headers.set('content-type', 'application/octet-stream');
          if (request.method == 'HEAD') {
            out.contentLength = 2;
          } else {
            // The initial chunked GET closes one byte before its promised end.
            out.add([resume ? 3 : 2]);
          }
        default:
          fail('Unexpected route');
      }
    };
    final clock = Stopwatch()..start();
    final stats = RelayMetrics(() => clock.elapsedMilliseconds);
    final relay = MediaRelay.local(
      api,
      source,
      {'Container': 'mkv'},
      hls: true,
      metrics: stats,
    );
    addTearDown(relay.close);
    final url = await relay.open();
    const range = {'Range': 'bytes=2-3'};
    final head = await http.head(url, headers: range);
    expect(head.headers['content-type'], 'application/vnd.apple.mpegurl');
    Future<Uri> child(Uri parent) async {
      final body = await http.read(parent, headers: range);
      expect(body, isNot(contains('private')));
      return parent.resolve(body.trim().split('\n').last);
    }

    final segment = await child(await child(url));
    expect((await http.get(segment.replace(query: 'x=1'))).statusCode, 404);
    expect((await http.head(segment, headers: range)).statusCode, 206);
    expect(relay.firstRead.isCompleted, isFalse);
    final data = await http.get(segment, headers: range);
    expect(data.bodyBytes, [2, 3]);
    expect(data.headers['content-type'], 'application/octet-stream');
    expect(relay.firstRead.isCompleted, isTrue);
    expect(requests, [
      'HEAD /video full',
      'GET /video full',
      'GET /child full',
      'HEAD /clip.ts bytes=2-3',
      'GET /clip.ts bytes=2-3',
      'GET /clip.ts bytes=3-3',
    ]);
    final fields = stats.snapshot();
    expect(fields['head'], 2);
    expect(fields['playlists'], 2);
    expect(fields['segments'], 1);
    expect(fields['range_retries'], 1);
    expect((fields['issues'] as List).last['resource'], 'segment');
    expect((fields['issues'] as List).last['kind'], 'rangeRetry');
    expect(fields['range_requests'], 3);
    expect(fields, contains('first_playlist_ready_ms'));
    expect(fields, contains('first_media_input_ms'));
    expect(fields, contains('first_media_output_ms'));
    expect(fields.toString(), isNot(contains('private')));
  });

  test('independent HLS segments can finish in reverse order', () async {
    final started = Completer<void>();
    final release = Completer<void>();
    respond = (request) async {
      if (request.uri.path == '/video') {
        request.response.write('#EXTM3U\nfirst.ts\nsecond.ts');
        return;
      }
      if (request.uri.path == '/first.ts') {
        started.complete();
        await release.future;
      }
      request.response.write(request.uri.path);
    };
    var time = 0;
    final stats = RelayMetrics(() => time);
    final relay = MediaRelay.local(api, source, {}, hls: true, metrics: stats);
    addTearDown(relay.close);
    final url = await relay.open();
    final paths = (await http.read(url)).trim().split('\n');
    final first = http.get(url.resolve(paths[1]));
    try {
      await started.future.timeout(const Duration(seconds: 5));
      time = 1500;
      expect(await http.read(url.resolve(paths[2])), '/second.ts');
      expect(stats.snapshot()['oldest_step'], 'headers');
      expect(stats.snapshot()['oldest_step_ms'], 1500);
      expect(stats.snapshot()['peak_active'], 2);
      time = 1800;
    } finally {
      release.complete();
    }
    expect((await first).body, '/first.ts');
    expect(stats.snapshot()['max_headers_wait_ms'], 1800);
    expect(stats.snapshot()['first_media_input_ms'], 1500);
    expect(stats.snapshot()['max_input_gap_ms'], 0);
  });

  test(
    'sampling caps GET and HEAD together, including rejected ranges',
    () async {
      respond = (request) {
        request.response.statusCode = 206;
        request.response.headers.set('content-range', 'bytes 0-0/1');
        request.response.contentLength = 1;
      };
      final relay = MediaRelay.sampling(api, source, {});
      addTearDown(relay.close);
      final url = await relay.open();
      final client = http.Client();
      addTearDown(client.close);
      for (var i = 0; i < 63; i++) {
        final result = await client.get(url, headers: {'Range': 'bytes=-1'});
        expect(result.statusCode, 400);
      }
      expect((await client.head(url)).statusCode, 206);
      expect((await client.get(url)).statusCode, 400);
      expect(requests, ['HEAD /video bytes=0-']);
    },
  );

  test(
    'a playlist needs a full response and never becomes a media range',
    () async {
      var status = 206;
      respond = (request) {
        request.response.statusCode = status;
        request.response.headers.set('content-range', 'bytes 0-3/4');
        request.response.write('private');
      };
      final relay = MediaRelay.local(api, source, {}, hls: true);
      addTearDown(relay.close);
      final url = await relay.open();
      for (final code in [206, 416, 401, 403]) {
        status = code;
        final result = await http.get(url);
        expect(result.statusCode, code == 401 || code == 403 ? code : 502);
        expect(result.headers['content-range'], isNull);
        expect(result.bodyBytes, isEmpty);
      }
      expect(relay.firstRead.isCompleted, isFalse);
    },
  );

  test(
    '416 forwards only the unsatisfied range and skips inspection',
    () async {
      respond = (request) {
        final out = request.response;
        out.statusCode = 416;
        out.headers.set('content-range', 'bytes */4');
        out.headers.set('x-emby-token', 'private');
        out.headers.set('accept-ranges', 'bytes');
        out.write('private');
      };
      final relay = MediaRelay.local(
        api,
        source,
        {},
        inspectRange: (_) => fail('No media'),
      );
      addTearDown(relay.close);
      final result = await http.get(
        await relay.open(),
        headers: {'Range': 'bytes=8-'},
      );
      expect(result.statusCode, 416);
      expect(result.headers['content-range'], 'bytes */4');
      expect(result.headers['accept-ranges'], isNull);
      expect(result.headers['x-emby-token'], isNull);
      expect(result.bodyBytes, isEmpty);
      expect(relay.firstRead.isCompleted, isFalse);
    },
  );

  test('sampling pins size on HEAD and charges only valid GET bytes', () async {
    var size = 4;
    var encoded = false;
    respond = (request) {
      final out = request.response;
      final start = request.method == 'HEAD' ? 0 : 2;
      out.statusCode = 206;
      out.headers.set('content-range', 'bytes $start-${size - 1}/$size');
      if (encoded) out.headers.set('content-encoding', 'identity');
      out.contentLength = size - start;
      if (request.method == 'GET') {
        out.add([for (var i = start; i < size; i++) i]);
      }
    };
    final relay = MediaRelay.sampling(api, source, {}, byteLimit: 2);
    addTearDown(relay.close);
    final url = await relay.open();
    expect((await http.head(url)).statusCode, 206);
    expect(
      (await http.get(url, headers: {'range': 'bytes=-2'})).statusCode,
      400,
    );
    const range = {'Range': 'bytes=2-8'};
    size = 5;
    expect((await http.get(url, headers: range)).statusCode, 502);
    size = 4;
    encoded = true;
    expect((await http.get(url, headers: range)).statusCode, 502);
    expect(relay.firstRead.isCompleted, isFalse);
    encoded = false;
    expect((await http.get(url, headers: range)).bodyBytes, [2, 3]);
    expect((await http.head(url)).statusCode, 400);
    expect(requests, [
      'HEAD /video bytes=0-',
      ...List.filled(3, 'GET /video bytes=2-8'),
    ]);
  });

  test(
    'only a converting GET reads ahead, then clips before inspection',
    () async {
      respond = (request) {
        final out = request.response;
        final end = request.method == 'HEAD' ? 3 : 5;
        out.statusCode = 206;
        out.headers.contentType = ContentType.binary;
        out.headers.set('content-range', 'bytes 2-$end/6');
        out.contentLength = end - 1;
        if (request.method == 'GET') out.add([2, 3, 4, 5]);
      };
      final observed = <int, List<int>>{};
      final relay = MediaRelay.local(
        api,
        source,
        {'Container': 'mkv'},
        dolbyVision: _ConvertingTrack(),
        inspectRange: (offset) => (observed[offset] = []).addAll,
      );
      addTearDown(relay.close);
      final url = await relay.open();
      const range = {'Range': 'bytes=2-3'};
      final head = await http.head(url, headers: range);
      expect(head.headers['content-length'], '2');
      expect(observed, isEmpty);
      final result = await http.get(url, headers: range);
      expect(result.headers['content-type'], 'video/x-matroska');
      expect(result.headers['content-range'], 'bytes 2-3/6');
      expect(result.contentLength, 2);
      expect(result.bodyBytes, [4, 5]);
      expect(observed, {
        2: [4, 5],
      });
      expect(requests, ['HEAD /video bytes=2-3', 'GET /video bytes=2-']);
    },
  );

  test(
    'a stale Dolby GET cannot record a stream failure after a mode change',
    () async {
      final track = MatroskaDolbyVision();
      respond = (request) {
        track.select(DolbyVisionMode.original);
        request.response.add([1, 2]);
      };
      final relay = MediaRelay.local(api, source, {}, dolbyVision: track);
      addTearDown(relay.close);
      final result = await http.get(await relay.open());
      expect(result.statusCode, 502);
      expect(relay.upstreamStatus, 'none');
      expect(relay.firstRead.isCompleted, isFalse);
    },
  );

  for (final lateStatus in [403, 500]) {
    test('a late Dolby $lateStatus cannot replace newer diagnostics', () async {
      final started = Completer<void>();
      final release = Completer<void>();
      respond = (request) async {
        if (requests.length == 1) {
          started.complete();
          await release.future;
          request.response.statusCode = lateStatus;
        } else {
          request.response.write('media');
        }
      };
      final track = MatroskaDolbyVision();
      final relay = MediaRelay.local(
        api,
        source,
        {},
        dolbyVision: track,
        metrics: RelayMetrics(() => 0),
        inspectRange: lateStatus == 500
            ? (_) => throw const FormatException()
            : null,
      );
      addTearDown(relay.close);
      final url = await relay.open();
      final old = http.get(url);
      try {
        await started.future;
        track.select(DolbyVisionMode.original);
        final current = await http.get(url);
        expect(current.statusCode, lateStatus == 403 ? 200 : 502);
      } finally {
        release.complete();
      }
      final stale = await old;
      expect(
        relay.upstreamStatus,
        lateStatus == 403 ? 'HTTP-200' : 'stream-error',
      );
      expect(stale.statusCode, 502);
      expect(relay.metrics!.snapshot()['last_http'], 200);
      expect(relay.metrics!.snapshot()['http_errors'], 0);
    });
  }

  Future<MediaRelay> cachedRelay() async {
    final root = await Directory.systemTemp.createTemp('relay-cache');
    addTearDown(() => root.delete(recursive: true));
    final storage = PlayerCacheStorage(
      rootDirectory: () async => root,
      availableBytes: (_) async => 2 << 30,
    );
    final cache = (await TvDiskCache.prepare(193, 64, store: storage))!;
    final relay = MediaRelay.local(api, source, {}, cache: cache);
    addTearDown(relay.close);
    addTearDown(cache.close);
    return relay;
  }

  // A chunked fill ends after two bytes, forcing a real disk-cache resume.
  void shortFill(HttpRequest request, int size, {int start = 0, String? etag}) {
    final out = request.response;
    out.statusCode = 206;
    out.headers.set('content-range', 'bytes $start-${size - 1}/$size');
    if (etag != null) out.headers.set('etag', etag);
    out.add([1, 2]);
  }

  Future<void> expectRejectedSuffix(
    MediaRelay relay,
    http.StreamedResponse result, {
    List<int> prefix = const [1, 2],
  }) async {
    final received = <int>[];
    await expectLater(
      result.stream.forEach(received.addAll),
      throwsA(isA<http.ClientException>()),
    );
    expect(received, prefix);
    expect(relay.firstRead.isCompleted, isFalse);
  }

  test('invalid cache input never triggers a second, unchecked GET', () async {
    final relay = await cachedRelay();
    respond = (request) {
      const body = '#EXTM3U\nfile.ts\n';
      request.response.statusCode = 206;
      request.response.headers.set('content-range', 'bytes 0-15/16');
      request.response.headers.contentType = ContentType.binary;
      request.response.add(body.codeUnits);
    };
    final result = await http.get(
      await relay.open(),
      headers: {'Range': 'bytes=0-15'},
    );
    expect(requests, ['GET /video bytes=0-']);
    expect(result.statusCode, 502);
    expect(result.bodyBytes, isEmpty);
    expect(relay.firstRead.isCompleted, isFalse);
  });

  test('a cache hit cancels a pending miss before its late 403', () async {
    final started = Completer<void>();
    final release = Completer<void>();
    respond = (request) async {
      if (request.headers.value('range') == 'bytes=0-') {
        started.complete();
        await release.future;
        request.response.statusCode = 403;
        return;
      }
      request.response.statusCode = 206;
      request.response.headers.set('content-range', 'bytes 4-7/8');
      request.response.add([4, 5, 6, 7]);
    };
    final relay = await cachedRelay();
    final url = await relay.open();
    Future<http.Response> get(String range) =>
        http.get(url, headers: {'Range': 'bytes=$range'});
    expect((await get('4-')).bodyBytes, [4, 5, 6, 7]);
    final miss = get('0-');
    try {
      await started.future.timeout(const Duration(seconds: 5));
      final hit = await get('5-6');
      expect(hit.statusCode, 206);
      expect(hit.bodyBytes, [5, 6]);
      expect((await miss.timeout(const Duration(seconds: 5))).statusCode, 502);
    } finally {
      release.complete();
    }
    expect((await get('4-5')).bodyBytes, [4, 5]);
    expect(relay.upstreamStatus, 'HTTP-206');
    expect(relay.upstreamFailure, isNull);
    expect(requests, ['GET /video bytes=4-', 'GET /video bytes=0-']);
  });

  test('a late 403 after cache fallback cannot replace a newer 206', () async {
    final started = Completer<void>();
    final release = Completer<void>();
    respond = (request) async {
      if (requests.length == 1) return; // Ignoring Range disables this cache.
      if (request.headers.value('range') == null) {
        started.complete();
        await release.future;
        request.response.statusCode = 403;
        return;
      }
      request.response.statusCode = 206;
      request.response.headers.set('content-range', 'bytes 3-4/5');
      request.response.add([3, 4]);
    };
    final relay = await cachedRelay();
    final url = await relay.open();
    final old = http.get(url);
    try {
      await started.future.timeout(const Duration(seconds: 5));
      final current = await http.get(url, headers: {'Range': 'bytes=3-'});
      expect(current.statusCode, 206);
      expect(current.bodyBytes, [3, 4]);
    } finally {
      release.complete();
    }
    final stale = await old;
    expect(relay.upstreamStatus, 'HTTP-206');
    expect(relay.upstreamFailure, isNull);
    expect(stale.statusCode, 502);
    expect(requests, [
      'GET /video bytes=0-',
      'GET /video full',
      'GET /video bytes=3-',
    ]);
  });

  Future<void> stallFallback(String prefix, String? suffix) {
    final resuming = Completer<void>();
    final release = Completer<void>();
    addTearDown(release.complete);
    respond = (request) async {
      final out = request.response;
      switch (request.headers.value('range')) {
        case 'bytes=0-':
          return; // Ignoring Range forces a direct GET.
        case null:
          out.statusCode = 206;
          out.headers.set('content-range', 'bytes 0-6/7');
          out.add(prefix.codeUnits);
        case 'bytes=4-6':
          if (suffix != null) {
            out.bufferOutput = false;
            out.statusCode = 206;
            out.headers.set('content-range', 'bytes 4-6/7');
            out.add(suffix.codeUnits);
            await out.flush();
          }
          resuming.complete();
          await release.future;
        default:
          out.statusCode = 403;
      }
    };
    return resuming.future.timeout(const Duration(seconds: 5));
  }

  for (final (stage, prefix, suffix) in [
    ('headers', '#EXT', null),
    ('body', 'data', 'a'),
    ('terminator', '#EXT', 'abc'),
  ]) {
    test('a seek aborts a chunked fallback awaiting retry $stage', () async {
      final relay = await cachedRelay();
      final url = await relay.open();
      final resuming = stallFallback(prefix, suffix);
      final old = http.get(url);
      await resuming;
      final current = http.get(url, headers: {'Range': 'bytes=5-'});
      await Future.wait([
        expectLater(
          old.timeout(const Duration(seconds: 5)),
          throwsA(isA<http.ClientException>()),
        ),
        expectLater(current.then((r) => r.statusCode), completion(403)),
      ]);
      expect(relay.upstreamStatus, 'HTTP-403');
      expect(relay.firstRead.isCompleted, prefix == 'data');
      expect(requests, [
        'GET /video bytes=0-',
        'GET /video full',
        'GET /video bytes=4-6',
        'GET /video bytes=5-',
      ]);
    });
  }

  test('a player can disconnect before a fallback retry is replaced', () async {
    final relay = await cachedRelay();
    final url = await relay.open();
    final resuming = stallFallback('#EXT', null);
    final player = http.Client();
    addTearDown(player.close);
    final old = player.get(url);
    await resuming;
    player.close();
    await expectLater(
      old.timeout(const Duration(seconds: 5)),
      throwsA(isA<http.ClientException>()),
    );
    expect(
      (await http.get(url, headers: {'Range': 'bytes=5-'})).statusCode,
      403,
    );
    expect(relay.upstreamStatus, 'HTTP-403');
    expect(relay.firstRead.isCompleted, isFalse);
    expect(requests, hasLength(4));
  });

  for (final (lateStatus, latestStatus) in [(403, 206), (206, 403)]) {
    test(
      'a late cache $lateStatus cannot overwrite a newer direct $latestStatus',
      () async {
        final started = Completer<void>();
        final release = Completer<void>();
        respond = (request) async {
          final range = request.headers.value('range');
          if (range == 'bytes=0-') return shortFill(request, 5);
          final old = range == 'bytes=2-4';
          if (old) {
            started.complete();
            await release.future;
          }
          final out = request.response;
          out.statusCode = old ? lateStatus : latestStatus;
          if (out.statusCode == 206) {
            out.headers.set('content-range', 'bytes ${old ? 2 : 3}-4/5');
            out.add([if (old) 2, 3, 4]);
          }
        };
        final relay = await cachedRelay();
        final url = await relay.open();
        final client = http.Client();
        addTearDown(client.close);
        final old = client.send(http.Request('GET', url));
        try {
          await started.future.timeout(const Duration(seconds: 5));
          final current = await http.get(url, headers: {'Range': 'bytes=3-'});
          expect(current.statusCode, latestStatus);
          expect(current.bodyBytes, latestStatus == 206 ? [3, 4] : isEmpty);
        } finally {
          release.complete();
        }
        await expectLater(
          (await old).stream.drain<void>(),
          throwsA(isA<http.ClientException>()),
        );
        expect(requests, [
          'GET /video bytes=0-',
          'GET /video bytes=2-4',
          'GET /video bytes=3-',
        ]);
        expect(relay.upstreamStatus, 'HTTP-$latestStatus');
        if (latestStatus == 206) {
          expect(relay.upstreamFailure, isNull);
        } else {
          expect((relay.upstreamFailure as ApiException).status, latestStatus);
        }
      },
    );
  }

  for (final (name, prefix, suffix, allowed) in [
    ('split HLS', '#EXT', 'M3U\nfile.ts\n', false),
    ('split UTF-8 BOM', '\xef\xbb', '\xbf#EXTM3U\nfile.ts\n', false),
    ('split DASH', '<?xml version="1.0"?><!-- note -->\n<MP', 'D/>', false),
    ('TTML comment', '<!-- ', '<MPD/> --><tt/>', true),
    ('similar XML tag', '<MP', 'Data/>', true),
    ('replacement DASH', '<!-- ', '<MPD/>', false),
    ('replacement HLS', '#EXT', '#EXTM3U\nfile.ts\n', false),
  ]) {
    test('a short cache fill and its suffix check $name together', () async {
      final size = prefix.length + suffix.length;
      respond = (request) {
        final fill = requests.length == 1;
        final start = fill ? 0 : prefix.length;
        final out = request.response;
        out.statusCode = 206;
        out.headers.set('content-range', 'bytes $start-${size - 1}/$size');
        out.headers.contentType = ContentType.binary;
        out.add((fill ? prefix : suffix).codeUnits);
      };
      final relay = await cachedRelay();
      final result = await http.get(
        await relay.open(),
        headers: {'Range': 'bytes=0-'},
      );
      expect(result.statusCode, allowed ? 206 : 502);
      expect(result.bodyBytes, allowed ? (prefix + suffix).codeUnits : isEmpty);
      expect(
        result.headers['content-range'],
        allowed ? 'bytes 0-${size - 1}/$size' : isNull,
      );
      expect(relay.firstRead.isCompleted, allowed);
      expect(requests, [
        'GET /video bytes=0-',
        'GET /video bytes=${prefix.length}-${size - 1}',
      ]);
    });
  }

  // Send a four-byte cache fill, then omit the final zero-length chunk.
  void unterminatedSuffix(
    String prefix,
    String suffix, {
    Completer<void>? stall,
  }) {
    respond = (request) async {
      final out = request.response;
      if (requests.length == 1) {
        out.statusCode = 206;
        out.headers.set('content-range', 'bytes 0-6/7');
        out.add(prefix.codeUnits);
        return;
      }
      final socket = await out.detachSocket(writeHeaders: false);
      socket.write(
        'HTTP/1.1 206 Partial Content\r\nContent-Range: bytes 4-6/7\r\n'
        'Transfer-Encoding: chunked\r\n\r\n'
        '${suffix.length.toRadixString(16)}\r\n$suffix\r\n',
      );
      await socket.flush();
      if (stall == null) {
        socket.destroy();
      } else {
        addTearDown(socket.destroy);
        stall.complete();
      }
    };
  }

  for (final (name, prefix, suffix, allowed) in [
    ('forwarded prefix', 'data', 'abc', true),
    ('pending prefix', '#EXT', 'abc', true),
    ('split HLS', '#EXT', 'M3U', false),
    ('short body', '#EXT', 'ab', false),
    ('oversized body', '#EXT', 'abcd', false),
  ]) {
    test(
      'cache continuation without a chunk terminator checks $name',
      () async {
        final relay = await cachedRelay();
        unterminatedSuffix(prefix, suffix);
        final result = await http.get(
          await relay.open(),
          headers: {'Range': 'bytes=0-'},
        );
        expect(result.statusCode, allowed ? 206 : 502);
        expect(
          result.bodyBytes,
          allowed ? (prefix + suffix).codeUnits : isEmpty,
        );
        expect(relay.firstRead.isCompleted, allowed);
        expect(requests, ['GET /video bytes=0-', 'GET /video bytes=4-6']);
      },
    );
  }

  test('a seek discards a cache suffix awaiting its terminator', () async {
    final relay = await cachedRelay();
    final url = await relay.open();
    final sent = Completer<void>();
    unterminatedSuffix('#EXT', 'abc', stall: sent);
    final old = http.get(url, headers: {'Range': 'bytes=0-'});
    await sent.future.timeout(const Duration(seconds: 5));
    respond = (request) => request.response.statusCode = 403;
    final current = await http.get(url, headers: {'Range': 'bytes=5-'});
    expect(current.statusCode, 403);
    final stale = await old.timeout(const Duration(seconds: 5));
    expect(stale.statusCode, 502);
    expect(stale.bodyBytes, isEmpty);
    expect(relay.firstRead.isCompleted, isFalse);
    expect(relay.upstreamStatus, 'HTTP-403');
  });

  test('a cut cache socket resumes at the first missing TTML byte', () async {
    const start = 7;
    const prefix = '<?xml version="1.0"?><!-- ';
    const suffix = '<MPD/> --><tt/>';
    final resume = start + prefix.length;
    final stop = resume + suffix.length;
    final size = stop + 10;
    respond = (request) async {
      final fill = requests.length == 1;
      final out = request.response;
      out.statusCode = 206;
      out.headers.set('etag', '"same"');
      if (fill) {
        out.headers.set('content-range', 'bytes $start-${size - 1}/$size');
        out.contentLength = size - start;
        final socket = await out.detachSocket();
        socket.add(prefix.codeUnits);
        await socket.flush();
        socket.destroy();
        return;
      }
      out.headers.set('content-range', 'bytes $resume-${stop - 1}/$size');
      out.contentLength = suffix.length;
      out.add(suffix.codeUnits);
    };
    final relay = await cachedRelay();
    final result = await http.get(
      await relay.open(),
      headers: {'Range': 'bytes=$start-${stop - 1}'},
    );
    expect(result.statusCode, 206);
    expect(result.headers['content-range'], 'bytes $start-${stop - 1}/$size');
    expect(result.bodyBytes, (prefix + suffix).codeUnits);
    expect(requests, [
      'GET /video bytes=$start-',
      'GET /video bytes=$resume-${stop - 1}',
    ]);
  });

  test(
    'a bounded GET ending inside a short cache prefix needs no retry',
    () async {
      respond = (request) {
        request.response.statusCode = 206;
        request.response.headers.set('content-range', 'bytes 0-15/16');
        request.response.add('#EXT'.codeUnits);
      };
      final relay = await cachedRelay();
      final result = await http.get(
        await relay.open(),
        headers: {'Range': 'bytes=0-1'},
      );
      expect(result.statusCode, 206);
      expect(result.headers['content-range'], 'bytes 0-1/16');
      expect(result.bodyBytes, '#E'.codeUnits);
      expect(requests, ['GET /video bytes=0-']);
    },
  );

  for (final (name, range, etag, encoding) in [
    ('valid', 'bytes 4-5/8', '"one"', 'identity'),
    ('wrong start', 'bytes 3-5/8', '"one"', null),
    ('wrong end', 'bytes 4-6/8', '"one"', null),
    ('changed total', 'bytes 4-5/9', '"one"', null),
    ('unknown total', 'bytes 4-5/*', '"one"', null),
    ('changed ETag', 'bytes 4-5/8', '"two"', null),
    ('lost ETag', 'bytes 4-5/8', null, null),
    ('encoded body', 'bytes 4-5/8', '"one"', 'br'),
  ]) {
    test('bounded cache continuation with $name response', () async {
      respond = (request) {
        if (requests.length == 1) {
          return shortFill(request, 8, start: 2, etag: '"one"');
        }
        final out = request.response;
        out.statusCode = 206;
        out.headers.set('content-range', range);
        if (etag != null) out.headers.set('etag', etag);
        if (encoding != null) out.headers.set('content-encoding', encoding);
        out.contentLength = 2;
        out.add([3, 4]);
      };
      final relay = await cachedRelay();
      final client = http.Client();
      addTearDown(client.close);
      final result = await client.send(
        http.Request('GET', await relay.open())..headers['Range'] = 'bytes=2-5',
      );
      expect(result.statusCode, 206);
      expect(result.headers['content-range'], 'bytes 2-5/8');
      expect(result.contentLength, 4);
      if (name == 'valid') {
        expect(await result.stream.toBytes(), [1, 2, 3, 4]);
        expect(relay.firstRead.isCompleted, isTrue);
      } else {
        await expectRejectedSuffix(relay, result);
      }
      expect(requests, ['GET /video bytes=2-', 'GET /video bytes=4-5']);
    });
  }

  void rejectBody(
    String name,
    List<int> body, {
    int? expectedBytes,
    String? type,
    bool chunked = true,
    List<int> prefix = const [1, 2],
  }) {
    test('cache continuation rejects $name', () async {
      final stop = 2 + (expectedBytes ?? body.length);
      respond = (request) {
        if (requests.length == 1) return shortFill(request, stop);
        final out = request.response;
        out.statusCode = 206;
        out.headers.set('content-range', 'bytes 2-${stop - 1}/$stop');
        if (type != null) out.headers.set('content-type', type);
        if (!chunked) out.contentLength = body.length;
        out.add(body);
      };
      final relay = await cachedRelay();
      final client = http.Client();
      addTearDown(client.close);
      final result = await client.send(http.Request('GET', await relay.open()));
      await expectRejectedSuffix(relay, result, prefix: prefix);
      expect(requests, [
        'GET /video bytes=0-',
        'GET /video bytes=2-${stop - 1}',
      ]);
    });
  }

  rejectBody('wrong Content-Length', [3], expectedBytes: 2, chunked: false);
  rejectBody('short chunked body', [3], expectedBytes: 2, prefix: [1, 2, 3]);
  rejectBody('oversized chunked body', [3, 4, 5], expectedBytes: 2);

  const binary = 'application/octet-stream';
  for (final (name, type, body) in [
    ('HLS MIME', 'application/vnd.apple.mpegurl', 'manifest'),
    ('DASH MIME', 'application/dash+xml', 'manifest'),
    ('HLS bytes', binary, '#EXTM3U\nfile.ts\n'),
    ('DASH bytes', binary, '<MPD></MPD>'),
    ('DASH with XML declaration', binary, '<?xml version="1.0"?>\n<MPD/>'),
  ]) {
    rejectBody(name, body.codeUnits, type: type);
  }

  test('XML subtitle segments pass the DASH check intact', () async {
    final text = '<?xml version="1.0"?>\n<tt>${'x' * 512}</tt>';
    respond = (request) {
      request.response.write(
        request.uri.path == '/video' ? '#EXTM3U\nsub.ttml' : text,
      );
    };
    final relay = MediaRelay.local(api, source, {}, hls: true);
    addTearDown(relay.close);
    final url = await relay.open();
    final path = (await http.read(url)).trim().split('\n').last;
    expect(await http.read(url.resolve(path)), text);
  });

  test('a short cache fill resumes only the unsent suffix of a GET', () async {
    respond = (request) {
      if (request.method == 'HEAD') return;
      request.response.headers.set('content-encoding', 'iDeNtItY');
      if (request.headers.value('range') == 'bytes=0-') {
        return shortFill(request, 4);
      }
      request.response.statusCode = 206;
      request.response.headers.set('content-range', 'bytes 2-3/4');
      request.response.add([3, 4]);
    };
    final relay = await cachedRelay();
    final url = await relay.open();
    expect((await http.head(url)).statusCode, 200);
    expect(relay.firstRead.isCompleted, isFalse);
    expect((await http.get(url)).bodyBytes, [1, 2, 3, 4]);
    expect(relay.firstRead.isCompleted, isTrue);
    expect(requests, [
      'HEAD /video full',
      'GET /video bytes=0-',
      'GET /video bytes=2-3',
    ]);
  });
}
