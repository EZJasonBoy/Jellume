import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:jellume/core/api.dart';
import 'package:jellume/core/client_identity.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/network_proxy.dart';
import 'package:jellume/core/playback_quality.dart';
import 'package:jellume/core/strm_playback.dart';
import 'package:jellume/player/media_relay.dart';
import 'package:jellume/player/playback_diagnostics.dart';
import 'package:jellume/player/player_cache.dart';
import 'package:jellume/player/relay_metrics.dart';
import 'package:jellume/player/tv_disk_cache.dart';

const _host = 'http://192.168.1.27';
const _path = '/prefix/emby/Videos/film/stream';
const _source = <String, dynamic>{
  'Id': 'version-b',
  'Protocol': 'Http',
  'IsRemote': true,
  'SupportsDirectPlay': true,
  'Container': 'mp4',
  'Path': '$_host/strm?sig=a%2Fb+c&api_key=login-token&sig=2',
};
final _file = Uint8List.fromList(List.generate(1024, (i) => i % 251));
const _auto = StrmPlaybackMode.auto;
const _direct = StrmPlaybackMode.directOnly;
const _server = StrmPlaybackMode.serverOnly;

void _send(HttpRequest request) {
  final range = request.headers.value('range');
  final match = RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(range ?? '');
  final start = int.tryParse(match?[1] ?? '') ?? 0;
  final end = int.tryParse(match?[2] ?? '') ?? _file.length - 1;
  final out = request.response;
  out.headers.set('content-type', 'video/mp4');
  out.headers.set('accept-ranges', 'bytes');
  if (range != null) {
    out.statusCode = 206;
    out.headers.set('content-range', 'bytes $start-$end/${_file.length}');
  }
  out.contentLength = end - start + 1;
  if (request.method == 'GET') out.add(_file.sublist(start, end + 1));
}

void main() {
  late MediaApi api;
  late HttpServer proxy;
  late String agent;
  late List<HttpRequest> calls;
  late FutureOr<void> Function(HttpRequest) handler;

  setUp(() async {
    agent = 'Fixture/1';
    api = MediaApi(
      Server.fromJson({
        'address': '$_host/prefix/emby',
        'userId': 'user',
        'protocol': 'emby',
        'id': 'connection',
        'deviceId': 'tv-device',
        'token': 'login-token',
      }),
      identity: ClientIdentity(
        (key) => key == customUserAgentSetting ? agent : null,
      ),
    );
    calls = [];
    handler = _send;
    // All hosts and ports are synthetic. The relay must use the configured
    // proxy even for a LAN server, and the player only contacts loopback.
    proxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    AppNetwork.configure(
      NetworkProxy.tryParse('http://127.0.0.1:${proxy.port}', enabled: true)!,
    );
    proxy.listen((req) async {
      calls.add(req);
      await handler(req);
      await req.response.close();
    });
  });

  tearDown(() async {
    AppNetwork.configure(NetworkProxy.off);
    api.close();
    await proxy.close(force: true);
  });

  MediaRelay create([
    StrmPlaybackMode mode = _auto,
    Json media = _source,
    TvDiskCache? cache,
  ]) {
    final watch = Stopwatch()..start();
    final relay = MediaRelay.local(
      api,
      originalPlaybackUri(api, 'film', media, 'play-session'),
      media,
      strm: StrmPlayback.select(api, media, mode),
      metrics: RelayMetrics(() => watch.elapsedMilliseconds),
      cache: cache,
      rangeIdleTimeout: const Duration(milliseconds: 250),
    );
    addTearDown(relay.close);
    return relay;
  }

  MediaRelay tvRelay(StrmPlaybackMode mode, {bool directStream = true}) {
    final media = {..._source, 'SupportsDirectStream': directStream};
    final relay = MediaRelay.local(
      api,
      originalPlaybackUri(api, 'film', media, 'play-session'),
      media,
      strm: StrmPlayback.select(api, media, mode, preferServerForRemote: true),
    );
    addTearDown(relay.close);
    return relay;
  }

  for (final (mode, supported, path) in [
    (_auto, true, _path),
    (_auto, false, '/strm'),
    (_server, true, _path),
    (_direct, true, '/strm'),
  ]) {
    test(
      'TV worker keeps $mode route on seek, direct stream $supported',
      () async {
        final relay = tvRelay(mode, directStream: supported);
        final url = await relay.openForAndroidTv();
        expect((await http.get(url)).bodyBytes, _file);
        expect(
          (await http.get(url, headers: {'Range': 'bytes=517-'})).bodyBytes,
          _file.skip(517),
        );
        expect(calls.map((r) => r.uri.path), [path, path]);
        for (final request in calls) {
          expect(request.headers.value('user-agent'), 'Fixture/1');
          if (path == '/strm') {
            expect(request.uri.query, isNot(contains('login-token')));
            expect(request.headers.value('x-emby-token'), isNull);
          } else {
            expect(request.uri.queryParameters['Static'], 'true');
            expect(request.uri.queryParameters['MediaSourceId'], 'version-b');
          }
        }
      },
    );
  }

  test(
    'TV auto only switches before media arrives and validates direct fallback',
    () async {
      handler = (req) {
        if (req.uri.path == _path) {
          req.response.statusCode = 503;
        } else {
          expect(req.headers.value('x-emby-token'), isNull);
          expect(req.uri.query, isNot(contains('login-token')));
          _send(req);
        }
      };
      final relay = tvRelay(_auto);
      final local = await relay.openForAndroidTv();
      expect(
        (await http.get(local, headers: {'Range': 'bytes=0-'})).bodyBytes,
        _file,
      );
      expect(
        (await http.get(local, headers: {'Range': 'bytes=100-'})).bodyBytes,
        _file.skip(100),
      );
      expect(calls.map((r) => r.uri.path), [_path, '/strm', '/strm']);
      expect(relay.strmRoute, StrmRoute.direct);
    },
  );

  test('TV auto never treats an HTML login page as a network outage', () async {
    handler = (req) {
      req.response.headers.contentType = ContentType.html;
      req.response.write('<html>login</html>');
    };
    final relay = tvRelay(_auto);
    final local = await relay.openForAndroidTv();
    expect((await http.get(local)).statusCode, 502);
    expect(calls.map((r) => r.uri.path), [_path]);
  });

  test('TV auto never switches after a server GET or on HTTP 403', () async {
    handler = (req) {
      req.response.statusCode = 403;
    };
    final relay = tvRelay(_auto);
    final local = await relay.openForAndroidTv();
    expect((await http.get(local)).statusCode, 403);
    handler = _send;
    expect((await http.get(local)).bodyBytes, _file);
    handler = (req) {
      req.response.statusCode = 503;
    };
    expect(
      (await http.get(local, headers: {'Range': 'bytes=100-'})).statusCode,
      502,
    );
    expect(relay.upstreamStatus, 'HTTP-503');
    expect(calls.map((r) => r.uri.path), [_path, _path, _path]);
  });

  test(
    'redirect, CDN and seeks share a pinned UA, never Emby credentials',
    () async {
      handler = (request) {
        if (request.uri.path == '/strm') {
          request.response.statusCode = 302;
          request.response.headers.set(
            'location',
            '$_host:8800/cdn?sig=a%2Fb+c&sig=2&token=login-token',
          );
          agent = 'Changed/2';
        } else if (request.uri.path == '/cdn') {
          request.response.statusCode = 307;
          request.response.headers.set(
            'location',
            '$_host/media?sig=a%2Fb+c&sig=2',
          );
        } else {
          _send(request);
        }
      };
      final relay = create();
      final local = await relay.open();
      expect(local.toString(), isNot(contains('login-token')));
      expect((await http.head(local)).statusCode, 200);
      for (final (start, end) in [(0, 1023), (256, 320), (10, 11)]) {
        final range = 'bytes=$start-$end';
        final response = await http.get(
          local,
          headers: {'Range': range, 'Authorization': 'player'},
        );
        expect(response.statusCode, 206);
        expect(response.bodyBytes, _file.sublist(start, end + 1));
        expect(
          calls.reversed.take(3).map((r) => r.headers.value('range')),
          everyElement(range),
        );
      }
      expect(calls.length, 12);
      final snapshot = relay.metrics!.snapshot();
      expect(snapshot['redirects'], 8);
      expect(snapshot['cross_origin_redirects'], 8);
      expect(snapshot['get'], 3);
      expect(snapshot['head'], 1);
      expect(snapshot.toString(), isNot(contains('login-token')));
      expect(snapshot.toString(), isNot(contains(_host)));
      for (final request in calls) {
        expect(request.uri.query, 'sig=a%2Fb+c&sig=2');
        expect(request.headers.value('user-agent'), 'Fixture/1');
        expect(request.headers.value('accept-encoding'), 'identity');
        for (final name in [
          'authorization',
          'x-emby-authorization',
          'x-emby-token',
          'cookie',
        ]) {
          expect(request.headers.value(name), isNull);
        }
      }
      expect(relay.strmRoute, StrmRoute.direct);
      expect(relay.strmFailure, isNull);
      expect(relay.diagnostic, isNot(contains('sig=')));
    },
  );

  for (final problem in [
    '403',
    'internal redirect',
    'bad range',
    'html',
    'empty',
    'playlist',
    'mislabelled error',
    'json',
    '416',
    'oversized',
  ]) {
    test(
      'before any media, $problem retries original Range on Emby once',
      () async {
        handler = (request) {
          final out = request.response;
          if (request.uri.path == _path) {
            _send(request);
            return;
          }
          out.headers.set('content-type', 'application/octet-stream');
          switch (problem) {
            case '403':
              out.statusCode = 403;
            case 'internal redirect':
              out.statusCode = 302;
              out.headers.set('location', 'https://127.0.0.1:1234/private');
            case 'bad range':
              out.statusCode = 206;
              out.headers.set('content-range', 'bytes 1-3/10');
              out.add([1, 2, 3]);
            case 'html':
              out.headers.set('content-type', 'text/html');
              out.write('sign in');
            case 'empty':
              out.contentLength = 0;
            case 'playlist':
              out.bufferOutput = false;
              out.add('#EXT'.codeUnits);
              out.add('M3U\nnested.ts'.codeUnits);
            case 'mislabelled error':
              out.add('<html><title>denied'.codeUnits);
            case 'json':
              out.add('{"error":"denied"}'.codeUnits);
            case '416':
              out.statusCode = 416;
            case 'oversized':
              out.statusCode = 206;
              out.headers.set('content-range', 'bytes 0-99/100');
              out.add(_file.sublist(0, 100));
          }
        };
        final relay = create();
        final url = await relay.open();
        for (final start in [0, 444]) {
          final limited = problem == 'oversized' && start == 0;
          final range = 'bytes=$start-${limited ? "10" : ""}';
          final response = await http.get(url, headers: {'Range': range});
          expect(response.statusCode, 206);
          expect(response.bodyBytes, _file.sublist(start, limited ? 11 : null));
          expect(calls.last.headers.value('range'), range);
        }
        expect(calls.map((r) => r.uri.path), ['/strm', _path, _path]);
        for (final request in calls.skip(1)) {
          expect(request.headers.value('x-emby-token'), 'login-token');
          expect(request.uri.queryParameters, containsPair('Static', 'true'));
          expect(
            request.uri.queryParameters,
            containsPair('MediaSourceId', 'version-b'),
          );
          expect(
            request.uri.queryParameters,
            containsPair('PlaySessionId', 'play-session'),
          );
        }
        expect(relay.strmRoute, StrmRoute.server);
        expect(relay.strmFailure, isNotNull);
        if (problem == '403') {
          expect(relay.metrics!.snapshot()['last_bad_http'], 403);
          expect(relay.metrics!.snapshot()['last_http'], 206);
        }
        expect(relay.upstreamFailure, isNull);
      },
    );
  }

  Completer<void> stallAfterPrefix(void Function(HttpRequest) resume) {
    final release = Completer<void>();
    handler = (req) async {
      if (calls.length == 1) {
        final out = req.response;
        out.statusCode = 206;
        out.headers.set('content-type', 'video/mp4');
        out.headers.set('content-range', 'bytes 0-1023/1024');
        out.bufferOutput = false;
        out.add(_file.sublist(0, 32));
        await out.flush();
        await release.future;
      } else {
        resume(req);
      }
    };
    return release;
  }

  test('a stalled direct stream resumes at the first missing byte without switching', () async {
    final release = stallAfterPrefix(_send);
    final relay = create();
    try {
      final response = await http
          .get(await relay.open(), headers: {'Range': 'bytes=0-'})
          .timeout(const Duration(seconds: 3));
      expect(response.bodyBytes, _file);
      expect(calls.map((r) => r.uri.path), [
        '/strm',
        '/strm',
      ], reason: relay.diagnostic);
      expect(calls.map((r) => r.headers.value('range')), [
        'bytes=0-',
        'bytes=32-1023',
      ]);
      expect(relay.strmRoute, StrmRoute.direct);
      final stats = relay.metrics!.snapshot();
      expect(stats['range_retries'], 1);
      expect(stats['timeouts'], 1);
      expect(stats['last_error'], 'timeout');
    } finally {
      release.complete();
    }
  });

  for (final mode in [_auto, _server]) {
    test('closing in ${mode.name} mode cancels a pending continuation', () async {
      final relay = create(mode);
      final release = stallAfterPrefix((_) => relay.close());
      try {
        // Closing the relay interrupts the local player connection. There must
        // be no uncaught upstream error or request for an alternate route.
        await http
            .get(await relay.open(), headers: {'Range': 'bytes=0-'})
            .then<void>((_) {}, onError: (Object _) {})
            .timeout(const Duration(seconds: 3));
        await Future<void>.delayed(const Duration(milliseconds: 25));
        expect(calls.map((r) => r.headers.value('range')), [
          'bytes=0-',
          'bytes=32-1023',
        ]);
        expect(
          calls.map((r) => r.uri.path),
          everyElement(mode == _server ? _path : '/strm'),
        );
      } finally {
        release.complete();
      }
    });
  }

  test(
    'a stalled first GET is cancelled before replaying the seek on Emby',
    () async {
      final release = Completer<void>();
      handler = (req) async {
        if (req.uri.path == '/strm') {
          await release.future;
        } else {
          _send(req);
        }
      };
      final relay = create();
      try {
        final response = await http.get(
          await relay.open(),
          headers: {'Range': 'bytes=13-25'},
        );
        expect(response.bodyBytes, _file.sublist(13, 26));
        expect(relay.strmFailure, StrmFailure.timeout);
        expect(calls.map((req) => req.headers.value('range')), [
          'bytes=13-25',
          'bytes=13-25',
        ]);
        expect(calls.map((req) => req.uri.path), ['/strm', _path]);
      } finally {
        release.complete();
      }
    },
  );

  test(
    'direct sockets check resolved addresses before connecting without a proxy',
    () async {
      AppNetwork.configure(NetworkProxy.off);
      final local = Uri.parse('http://localhost:${proxy.port}/test');
      final client = AppNetwork.mediaClient(
        allowAddress: (uri, address) =>
            StrmPlayback.allowedAddress(api.base, uri, address),
      );
      addTearDown(() => AppNetwork.closeMedia(client));
      await expectLater(client.getUrl(local), throwsFormatException);
      expect(calls, isEmpty);
      final allowed = AppNetwork.mediaClient(
        allowAddress: (uri, address) => address.isLoopback,
      );
      addTearDown(() => AppNetwork.closeMedia(allowed));
      final response = await (await allowed.getUrl(local)).close();
      expect(await response.expand((c) => c).toList(), _file);
      expect(calls.single.uri.path, '/test');
    },
  );

  test(
    'simultaneous opens share one fallback and retain final error context',
    () async {
      final pending = Completer<void>(), release = Completer<void>();
      handler = (request) async {
        if (request.uri.path == _path) {
          request.response.statusCode = 500;
          return;
        }
        if (!pending.isCompleted) pending.complete();
        await release.future;
        request.response.statusCode = 403;
      };
      final relay = create();
      final local = await relay.open();
      final first = http.get(local);
      await pending.future;
      final second = http.get(local, headers: {'Range': 'bytes=128-'});
      await Future<void>.delayed(const Duration(milliseconds: 25));
      release.complete();
      expect((await first).statusCode, 502);
      expect((await second).statusCode, 502);
      expect(calls.map((r) => r.uri.path), ['/strm', _path, _path]);
      expect(relay.upstreamStatus, 'HTTP-500');
      expect(relay.strmHttpStatus, 403);
      final diag = PlaybackDiagnostics()
        ..backend = PlaybackBackend.mpv
        ..observeRelay(relay);
      final report = diag.take(
        device: 'Android TV',
        error: relay.upstreamFailure,
        source: _source,
        transcode: false,
        stopped: true,
      )!;
      final tags = report.toEvent().tags!;
      expect(tags['strm_route'], 'server');
      expect(tags['strm_direct_failure'], 'http');
      expect(tags['strm_direct_http'], '403');
      expect(tags['http'], '500');
      for (final secret in [
        'login-token',
        'sig=',
        'version-b',
        'play-session',
        '192.168.',
        'Fixture/1',
        'tv-device',
      ]) {
        expect(report.encoded, isNot(contains(secret)));
      }
    },
  );

  test(
    'server-only, direct-only, and unavailable links have no hidden route',
    () async {
      handler = (request) {
        if (request.uri.path == _path) {
          _send(request);
        } else {
          request.response.statusCode = 403;
        }
      };
      final server = create(_server);
      expect((await http.get(await server.open())).bodyBytes, _file);
      final direct = create(_direct);
      expect((await http.get(await direct.open())).statusCode, 403);
      expect(direct.strmError, isA<FormatException>());
      final unavailable = {..._source, 'Path': 'http://127.0.0.1:88/private'};
      final denied = create(_direct, unavailable);
      await expectLater(denied.open(), throwsFormatException);
      expect(denied.strmFailure, StrmFailure.policy);
      final safe = create(_auto, unavailable);
      expect((await http.get(await safe.open())).bodyBytes, _file);
      expect(calls.map((r) => r.uri.path), [_path, '/strm', _path]);
    },
  );

  test(
    'a successful HEAD does not pin the GET, a successful GET pins seeks',
    () async {
      handler = (request) {
        if (request.method == 'HEAD' || request.uri.path == _path) {
          _send(request);
        } else {
          request.response.statusCode = 500;
        }
      };
      final opening = create();
      final url = await opening.open();
      expect((await http.head(url)).statusCode, 200);
      expect((await http.get(url)).bodyBytes, _file);
      expect(opening.strmRoute, StrmRoute.server);
      handler = _send;
      final playing = create();
      final next = await playing.open();
      expect((await http.get(next)).bodyBytes, _file);
      handler = (r) {
        r.response.statusCode = 403;
      };
      expect(
        (await http.get(next, headers: {'Range': 'bytes=42-'})).statusCode,
        403,
      );
      expect(playing.strmRoute, StrmRoute.direct);
      expect(calls.where((r) => r.uri.path == _path), hasLength(1));
    },
  );

  test('TV disk cache receives the same first bytes on either route', () async {
    final root = await Directory.systemTemp.createTemp('strm-cache-');
    addTearDown(() => root.delete(recursive: true));
    final store = PlayerCacheStorage(
      rootDirectory: () async => root,
      availableBytes: (_) async => 4 * 1024 * 1024 * 1024,
    );
    for (final fallback in [false, true]) {
      final cache = (await TvDiskCache.prepare(193, 64, store: store))!;
      handler = (r) {
        if (fallback && r.uri.path != _path) {
          r.response.statusCode = 403;
        } else {
          _send(r);
        }
      };
      final relay = create(_auto, _source, cache);
      expect((await http.get(await relay.open())).bodyBytes, _file);
      expect(relay.strmRoute, fallback ? StrmRoute.server : StrmRoute.direct);
      expect(cache.storedBytes, _file.length);
      await cache.close();
    }
  });

  test('tearing down a pending direct request never starts Emby', () async {
    final pending = Completer<void>(), release = Completer<void>();
    handler = (r) async {
      if (!pending.isCompleted) pending.complete();
      await release.future;
      r.response.statusCode = 500;
    };
    final relay = create();
    final result = http
        .get(await relay.open())
        .then<void>((_) {}, onError: (Object _) {});
    await pending.future;
    relay.close();
    release.complete();
    await result;
    await Future<void>.delayed(const Duration(milliseconds: 25));
    expect(calls.map((r) => r.uri.path), ['/strm']);
  });

  test(
    'HTTPS Emby follows HTTP STRM direct link and cross-origin HTTP 302 without credentials',
    () async {
      final httpsApi = MediaApi(
        Server.fromJson({
          'address': 'https://emby.example.org:8443/emby',
          'userId': 'user',
          'protocol': 'emby',
          'id': 'https-emby',
          'deviceId': 'mobile-device',
          'token': 'login-token',
        }),
        identity: ClientIdentity(
          (key) => key == customUserAgentSetting ? agent : null,
        ),
      );
      addTearDown(httpsApi.close);
      const strmSource = <String, dynamic>{
        'Id': 'version-http',
        'Protocol': 'Http',
        'IsRemote': true,
        'SupportsDirectPlay': true,
        'Container': 'mp4',
        'Path':
            'http://strm.example.org:8080/d/sample.mp4?file=%C8%CB&api_key=login-token',
      };
      handler = (request) {
        if (request.uri.path == '/d/sample.mp4') {
          request.response.statusCode = 302;
          request.response.headers.set(
            'location',
            'http://cdn.example.org/file.mp4?sig=ok&token=login-token',
          );
        } else {
          _send(request);
        }
      };
      final relay = MediaRelay.local(
        httpsApi,
        originalPlaybackUri(httpsApi, 'film', strmSource, 'play-session'),
        strmSource,
        strm: StrmPlayback.select(httpsApi, strmSource, _auto),
      );
      addTearDown(relay.close);
      final response = await http.get(
        await relay.open(),
        headers: {'Range': 'bytes=0-127'},
      );
      expect(response.statusCode, 206);
      expect(response.bodyBytes, _file.sublist(0, 128));
      expect(relay.strmRoute, StrmRoute.direct);
      expect(relay.strmFailure, isNull);
      expect(calls.map((r) => r.uri.path), ['/d/sample.mp4', '/file.mp4']);
      expect(calls.first.uri.query, 'file=%C8%CB');
      expect(calls.last.uri.query, 'sig=ok');
      for (final req in calls) {
        expect(req.headers.value('x-emby-token'), isNull);
        expect(req.headers.value('authorization'), isNull);
        expect(req.headers.value('user-agent'), 'Fixture/1');
      }
    },
  );
}
