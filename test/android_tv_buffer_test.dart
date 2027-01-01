import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/network_proxy.dart';
import 'package:jellume/player/android_tv_buffer.dart';
import 'package:jellume/player/cache_speed.dart';
import 'package:jellume/player/media_relay.dart';
import 'package:jellume/player/player_cache.dart';
import 'package:jellume/player/relay_metrics.dart';

void main() {
  test('only finite original TV videos get the time targets', () {
    for (final source in <Json>[
      {},
      {'Container': 'mkv'},
      {'LiveStreamId': ''},
    ]) {
      expect(
        AndroidTvBuffer.applies(source, transcode: false, audio: false),
        isTrue,
      );
    }
    expect(AndroidTvBuffer.applies({}, transcode: true, audio: false), isFalse);
    expect(AndroidTvBuffer.applies({}, transcode: false, audio: true), isFalse);
    for (final source in [
      {'IsInfiniteStream': true},
      {'LiveStreamId': 'live'},
    ]) {
      expect(
        AndroidTvBuffer.applies(source, transcode: false, audio: false),
        isFalse,
      );
    }
  });

  test(
    'prefetch respects total media bitrate, effective RAM and device limits',
    () {
      final cache = PlayerCachePolicy.resolve(forwardMB: 128, backMB: 32);
      int seconds(Object? bitrate, [Map<String, Object> fields = const {}]) =>
          AndroidTvBuffer.aheadSeconds({'Bitrate': bitrate}, cache, fields);
      expect(seconds(null), 30);
      expect(seconds(null, {'ram_gib': 4}), 60);
      expect(seconds(5e6, {'ram_gib': 2}), 30);
      expect(seconds(5e6, {'ram_gib': 4}), 60);
      expect(seconds(double.nan, {'low_memory': true}), 30);
      expect(seconds(0, {'low_ram': true}), 30);
      expect(seconds(50e6), 22);
      expect(seconds(100e6), 11);
      expect(seconds(800e6), 5);
      expect(cache.forwardBytes, 128 * 1024 * 1024);
    },
  );

  test(
    'motion raises the recovery target once and decoder reload rearms startup',
    () async {
      const original = {
        'cache-secs': '3600000',
        'cache-pause-initial': 'no',
        'cache-pause-wait': '1',
      };
      final current = {...original};
      final writes = <String>[];
      final buffer = AndroidTvBuffer(
        read: (k) async => current[k]!,
        write: (k, v) async {
          writes.add('$k=$v');
          current[k] = v;
        },
      );
      await buffer.configure(null);
      expect(writes, isEmpty);
      await buffer.configure(30);
      expect(current, {
        'cache-secs': '30',
        'cache-pause-initial': 'yes',
        'cache-pause-wait': '2.5',
      });
      buffer.advanced();
      buffer.advanced();
      await Future<void>.delayed(Duration.zero);
      expect(current['cache-pause-wait'], '5');
      expect(current['cache-pause-initial'], 'no');
      expect(writes.where((e) => e == 'cache-pause-wait=5'), hasLength(1));
      await buffer.restart();
      expect(current['cache-pause-wait'], '2.5');
      await buffer.retire();
      await buffer.configure(null);
      buffer.advanced();
      expect(current, original);
    },
  );

  test(
    'only a delayed startup with sustained headroom can start earlier',
    () async {
      final waits = <String>[];
      final buffer = AndroidTvBuffer(
        read: (_) async => '1',
        write: (k, v) async {
          if (k == 'cache-pause-wait') waits.add(v);
        },
      );
      await buffer.configure(30);
      void sample(
        int elapsed, {
        int rate = 8200000,
        num bitrate = 50e6,
        bool ready = true,
      }) => buffer.sample(
        elapsedMs: elapsed,
        videoReady: ready,
        bitrate: bitrate,
        bytesPerSecond: rate,
      );
      sample(4000);
      sample(4500);
      sample(5000, ready: false);
      sample(5500);
      sample(6000, rate: 5000000);
      sample(6500, bitrate: 0);
      sample(7000, bitrate: double.nan);
      sample(7500);
      expect(buffer.startupTargetMs, 2500);
      sample(8000);
      sample(8500);
      expect(buffer.startupTargetMs, 1500);
      buffer.advanced();
      await Future<void>.delayed(Duration.zero);
      sample(9000);
      sample(9500);
      expect(waits, ['2.5', '1.5', '5']);
      await buffer.restart();
      expect(buffer.startupTargetMs, 2500);
      sample(10000);
      expect(buffer.startupTargetMs, 2500);
      await buffer.retire();
    },
  );

  test(
    'tail buffering needs two live samples and restores the normal wait',
    () async {
      final waits = <String>[];
      final buffer = AndroidTvBuffer(
        read: (_) async => '1',
        write: (k, v) async {
          if (k == 'cache-pause-wait') waits.add(v);
        },
      );
      void sample(int remainingMs, int bytesPerSecond) => buffer.recoverySample(
        remainingMs: remainingMs,
        bitrate: 50e6,
        bytesPerSecond: bytesPerSecond,
      );
      await buffer.configure(30);
      buffer.advanced();
      sample(300000, 5000000);
      sample(300000, 5000000);
      sample(11000, 0);
      sample(11000, 5000000);
      buffer.endWait();
      await Future<void>.delayed(Duration.zero);
      expect(waits, ['2.5', '5']);
      sample(11000, 5000000);
      sample(11000, 5200000);
      buffer.endWait();
      await Future<void>.delayed(Duration.zero);
      expect(waits, ['2.5', '5', '3.5', '5']);
      await buffer.retire();
    },
  );

  test(
    'a delayed recovery write cannot leak into HLS or the next open',
    () async {
      final held = Completer<void>();
      final writes = <String>[];
      final buffer = AndroidTvBuffer(
        read: (key) async => key == 'cache-pause-initial' ? 'no' : '1',
        write: (key, v) async {
          if (v == 'no') await held.future;
          writes.add('$key=$v');
        },
      );
      await buffer.configure(30);
      buffer.advanced();
      final next = buffer.configure(null);
      held.complete();
      await next;
      expect(writes, isNot(contains('cache-pause-wait=5')));
      expect(writes.last, 'cache-pause-initial=no');
    },
  );

  test('relay throughput uses elapsed time and clears on idle and reset', () {
    final sample = RelaySpeedSample(27, 0);
    expect(sample.update(1027, 500), 2000);
    expect(sample.update(1027, 1000), 0);
    expect(sample.update(2027, 3000), 500);
    expect(sample.update(0, 3500), 0);
    expect(sample.update(500, 3500), 0);
  });

  group('TV relay worker', () {
    late HttpServer origin;
    late MediaRelay relay;
    setUp(() async {
      origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final base = 'http://127.0.0.1:${origin.port}';
      final api = MediaApi(
        Server.fromJson({
          'id': 'fixture',
          'address': base,
          'token': 'fixture-token',
        }),
      );
      addTearDown(api.close);
      relay = MediaRelay.local(api, Uri.parse('$base/movie'), {
        'Container': 'mkv',
      });
    });
    tearDown(() async {
      relay.close();
      await origin.close(force: true);
      AppNetwork.configure(NetworkProxy.off);
    });

    test(
      'abandoning the initial GET cannot tear down a pending Cues read',
      () async {
        final ranges = <String?>[];
        final indexRequested = Completer<void>();
        final discarded = Completer<void>();
        const deadline = Duration(seconds: 3);
        origin.listen((req) async {
          final range = req.headers.value('range');
          ranges.add(range);
          final out = req.response;
          if (range == null) {
            out.contentLength = 1048576;
            final socket = await out.detachSocket();
            socket.done.ignore();
            try {
              final bytes = Uint8List(32768);
              socket.add(bytes);
              await socket.flush();
              await indexRequested.future.timeout(deadline);
              // Let the relay observe the abandoned socket while the next
              // request is still waiting for headers.
              for (var i = 0; i < 8; i++) {
                socket.add(bytes);
                try {
                  await socket.flush().timeout(
                    const Duration(milliseconds: 100),
                  );
                } on TimeoutException {
                  // A pending flush may never complete after a peer reset.
                  break;
                }
                await Future<void>.delayed(const Duration(milliseconds: 2));
              }
            } on SocketException {
              // The obsolete upstream can also be reset by the relay.
            } finally {
              socket.destroy();
              discarded.complete();
            }
            return;
          }
          indexRequested.complete();
          await discarded.future.timeout(deadline);
          out
            ..statusCode = 206
            ..headers.set('content-range', 'bytes 1048573-1048575/1048576')
            ..contentLength = 3
            ..add([1, 2, 3]);
          await out.close();
        });
        final url = await relay.openForAndroidTv();
        final player = await Socket.connect(url.host, url.port);
        try {
          player.write(
            'GET ${url.path} HTTP/1.1\r\nHost: ${url.authority}\r\n\r\n',
          );
          await player.flush();
          await player
              .firstWhere((chunk) => chunk.length > 512)
              .timeout(deadline);
        } finally {
          player.destroy();
        }
        final cues = await http
            .get(url, headers: {'range': 'bytes=1048573-'})
            .timeout(deadline);
        expect(cues.statusCode, 206);
        expect(cues.bodyBytes, [1, 2, 3]);
        expect(ranges, [null, 'bytes=1048573-']);
        expect(relay.upstreamFailure, isNull);
        expect(relay.metrics!.snapshot()['range_retries'], 0);
      },
    );

    test(
      'a truncated active GET still fails and leaves the relay usable',
      () async {
        var gets = 0;
        origin.listen((req) async {
          final out = req.response;
          if (++gets == 1) {
            out.contentLength = 1048576;
            final socket = await out.detachSocket();
            socket.add(Uint8List(32768));
            await socket.flush();
            socket.destroy();
            return;
          }
          out
            ..contentLength = 3
            ..add([1, 2, 3]);
          await out.close();
        });
        final url = await relay.openForAndroidTv();
        const deadline = Duration(seconds: 3);
        await expectLater(
          http.get(url).timeout(deadline),
          throwsA(isA<http.ClientException>()),
        );
        expect(gets, 1);
        expect((await http.get(url).timeout(deadline)).bodyBytes, [1, 2, 3]);
        expect(gets, 2);
        expect(relay.metrics!.snapshot()['transport_errors'], 1);
      },
    );

    test('worker classifies only a final small range as a tail read', () async {
      final seen = <RelayRange>[];
      final done = Completer<void>();
      final metrics = RelayMetrics(
        () => 0,
        onOpening: (sample) {
          seen.add(sample.range);
          if (seen.length == 2) done.complete();
        },
      );
      relay = MediaRelay.local(relay.api, relay.source, {
        'Container': 'mkv',
      }, metrics: metrics);
      origin.listen((req) async {
        final end = req.headers.value('range') == 'bytes=32-' ? 63 : 95;
        req.response
          ..statusCode = 206
          ..headers.set('content-range', 'bytes ${end - 31}-$end/96')
          ..contentLength = 32
          ..add(List.filled(32, 1));
        await req.response.close();
      });
      final local = await relay.openForAndroidTv();
      for (final offset in [32, 64]) {
        final result = await http.get(
          local,
          headers: {'range': 'bytes=$offset-'},
        );
        expect(result.statusCode, 206);
      }
      await done.future.timeout(const Duration(seconds: 3));
      expect(seen, [RelayRange.offset, RelayRange.tail]);
    });

    test(
      'close while starting cancels even before a worker sends its URL',
      () async {
        final opening = relay.openForAndroidTv();
        relay.close();
        await expectLater(opening, throwsA(isA<Cancelled>()));
      },
    );

    test(
      'proxy change closes an in-flight socket, with no direct retry',
      () async {
        final pending = Completer<void>();
        origin.listen((req) {
          pending.complete();
        });
        final url = await relay.openForAndroidTv();
        final result = http
            .get(url)
            .then((r) => r.statusCode, onError: (Object _) => -1);
        await pending.future.timeout(const Duration(seconds: 4));
        AppNetwork.configure(NetworkProxy.unavailable);
        expect(await result.timeout(const Duration(seconds: 3)), isNot(200));
        await expectLater(http.get(url), throwsA(isA<http.ClientException>()));
      },
    );

    test('three interruptions separated by sustained reads use independent retry budgets', () async {
      const healthy = 4 * 1024 * 1024, bounded = 512 * 1024;
      const total = healthy * 3 + bounded * 3 + 32;
      final url = await relay.openForAndroidTv();
      final ranges = <String>[];
      origin.listen((req) async {
        final range = req.headers.value('range')!;
        ranges.add(range);
        final parts = range.substring(6).split('-');
        final start = int.parse(parts.first),
            end = int.tryParse(parts.last) ?? total - 1;
        final out = req.response;
        out.statusCode = 206;
        out.headers.set('content-range', 'bytes $start-$end/$total');
        out.contentLength = end - start + 1;
        if (ranges.length.isOdd && ranges.length <= 5) {
          final socket = await out.detachSocket();
          socket.add(Uint8List(healthy));
          await socket.flush();
          socket.destroy();
        } else {
          out.add(Uint8List(end - start + 1));
          await out.close();
        }
      });
      final result = await http.get(url, headers: {'range': 'bytes=0-'});
      expect(result.statusCode, 206);
      expect(result.bodyBytes.length, total);
      expect(ranges, hasLength(7));
      expect(ranges.last, 'bytes=${total - 32}-${total - 1}');
    });

    for (final outcome in [
      'replacement',
      'original',
      'simultaneous',
      'etag',
      'range',
      'playlist',
      'paused',
    ]) {
      test('bounded recovery only splices verified bytes: $outcome', () async {
        final started = Completer<void>();
        final resume = Completer<void>();
        final ranges = <String>[];
        final data = List.generate(128, (i) => i + 1);
        origin.listen((req) async {
          final range = req.headers.value('range')!;
          ranges.add(range);
          final out = req.response;
          final first = ranges.length == 1;
          out.statusCode = 206;
          out.headers.set(
            'etag',
            !first && outcome == 'etag' ? '"changed"' : '"original"',
          );
          out.headers.set(
            'content-range',
            first
                ? 'bytes 0-127/128'
                : outcome == 'range'
                ? 'bytes 32-95/128'
                : 'bytes 64-127/128',
          );
          out.contentLength = first ? 128 : 64;
          if (first) {
            final socket = await out.detachSocket();
            try {
              socket.add(data.take(64).toList());
              await socket.flush();
              started.complete();
              await resume.future;
              if (outcome != 'replacement') {
                socket.add(data.sublist(64));
                await socket.flush();
              }
            } on SocketException {
              // A validated alternate took over.
            } finally {
              socket.destroy();
            }
          } else {
            try {
              if (outcome == 'original') {
                resume.complete();
                await Future<void>.delayed(const Duration(milliseconds: 150));
              }
              if (outcome == 'simultaneous') {
                await Future<void>.delayed(const Duration(milliseconds: 350));
              }
              out.add(switch (outcome) {
                'replacement' => data.sublist(64),
                'playlist' => '#EXTM3U'.padRight(64).codeUnits,
                _ => List.filled(64, 255),
              });
              await out.close();
              if (outcome == 'simultaneous') {
                await Future<void>.delayed(const Duration(milliseconds: 30));
              }
            } on SocketException {
              // Original resumed before the probe.
            } finally {
              if (!resume.isCompleted && outcome != 'replacement') {
                resume.complete();
              }
            }
          }
        });
        final local = await relay.openForAndroidTv();
        relay.setDemand(
          outcome == 'paused' ? TvRelayDemand.normal : TvRelayDemand.lowBuffer,
        );
        final future = http.get(local, headers: {'range': 'bytes=0-'});
        try {
          await started.future.timeout(const Duration(seconds: 3));
          if (outcome == 'paused') {
            await Future<void>.delayed(const Duration(milliseconds: 2650));
            resume.complete();
          }
          final result = await future.timeout(const Duration(seconds: 6));
          expect(result.bodyBytes, data);
          expect(ranges, ['bytes=0-', if (outcome != 'paused') 'bytes=64-127']);
          expect(relay.upstreamFailure, isNull);
        } finally {
          if (!resume.isCompleted) resume.complete();
        }
      });
    }

    test('the worker strips credentials and reports bounded input on a redirect', () async {
      final cdn = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => cdn.close(force: true));
      origin.listen((req) async {
        expect(
          req.headers.value('x-emby-authorization'),
          contains('fixture-token'),
        );
        await req.response.redirect(
          Uri.parse(
            'http://127.0.0.1:${cdn.port}/media?api_key=fixture-token&sig=a%2Fb+c',
          ),
        );
      });
      cdn.listen((req) async {
        expect(req.headers.value('x-emby-authorization'), isNull);
        expect(req.headers.value('x-emby-token'), isNull);
        expect(req.headers.value('authorization'), isNull);
        expect(req.uri.query, 'sig=a%2Fb+c');
        req.response
          ..contentLength = 32
          ..add(List.filled(32, 1));
        await req.response.close();
      });
      final url = await relay.openForAndroidTv();
      expect((await http.get(url)).bodyBytes, List.filled(32, 1));
      await relay.firstRead.future.timeout(const Duration(seconds: 2));
      // The prefix probe forwards its first 16 bytes separately. The first
      // read can arrive before the worker publishes the completed response.
      expect(relay.metrics!.bytes.output, greaterThan(0));
      final elapsed = Stopwatch()..start();
      while (relay.metrics!.activity()['active'] != 0 &&
          elapsed.elapsed < const Duration(seconds: 2)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(relay.metrics!.activity()['active'], 0);
      expect(relay.metrics!.bytes, (input: 32, output: 32));
      expect(relay.metrics!.snapshot()['cross_origin_redirects'], 1);
      expect(
        relay.metrics!.snapshot().toString(),
        isNot(contains('fixture-token')),
      );
    });
  });
}
