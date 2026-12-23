import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/player/matroska_dolby_vision.dart';
import 'package:jellume/player/media_relay.dart';
import 'package:jellume/player/player_cache.dart';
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

class _EvictedCache extends Fake implements TvDiskCache {
  _EvictedCache([this.remaining = 2]);
  final int remaining;

  @override
  Future<({int cursor, int stop})?> serve(
    HttpRequest request,
    OpenRange open,
    String mime,
  ) async {
    request.response
      ..bufferOutput = false
      ..contentLength = 2 + remaining
      ..add([1, 2]);
    await request.response.flush();
    return (cursor: 2, stop: 2 + remaining);
  }

  @override
  Future<void> close() async {}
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
    final relay = MediaRelay.local(api, source, {
      'Container': 'mkv',
    }, hls: true);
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
    });
  }

  test('invalid cache input never triggers a second, unchecked GET', () async {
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

  const binary = 'application/octet-stream';
  for (final (name, type, body) in [
    ('HLS MIME', 'application/vnd.apple.mpegurl', 'manifest'),
    ('DASH MIME', 'application/dash+xml', 'manifest'),
    ('HLS bytes', binary, '#EXTM3U\nfile.ts\n'),
    ('DASH bytes', binary, '<MPD></MPD>'),
    ('DASH with XML declaration', binary, '<?xml version="1.0"?>\n<MPD/>'),
  ]) {
    test('cache continuation rejects $name', () async {
      final stop = 2 + body.length;
      respond = (request) {
        request.response.statusCode = 206;
        request.response.headers.set('content-type', type);
        request.response.headers.set(
          'content-range',
          'bytes 2-${stop - 1}/$stop',
        );
        request.response.add(body.codeUnits);
      };
      final relay = MediaRelay.local(
        api,
        source,
        {},
        cache: _EvictedCache(body.length),
      );
      addTearDown(relay.close);
      final client = http.Client();
      addTearDown(client.close);
      final result = await client.send(http.Request('GET', await relay.open()));
      final received = <int>[];
      await expectLater(
        result.stream.forEach(received.addAll),
        throwsA(isA<http.ClientException>()),
      );
      expect(received, [1, 2]);
      expect(relay.firstRead.isCompleted, isFalse);
    });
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

  test('an evicted cache resumes only the unsent suffix of a GET', () async {
    respond = (request) {
      if (request.method == 'HEAD') return;
      request.response.statusCode = 206;
      request.response.headers.set('content-range', 'bytes 2-3/4');
      request.response.add([3, 4]);
    };
    final relay = MediaRelay.local(api, source, {}, cache: _EvictedCache());
    addTearDown(relay.close);
    final url = await relay.open();
    expect((await http.head(url)).statusCode, 200);
    expect(relay.firstRead.isCompleted, isFalse);
    expect((await http.get(url)).bodyBytes, [1, 2, 3, 4]);
    expect(relay.firstRead.isCompleted, isTrue);
    expect(requests, ['HEAD /video full', 'GET /video bytes=2-3']);
  });
}
