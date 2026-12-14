import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/player/media_relay.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/subtitle_audio.dart';
import 'package:jellume/player/subtitle_sync/audio_activity.dart';
import 'package:jellume/player/subtitle_sync/audio_reference.dart';

MediaApi _api(int port, [String protocol = 'jellyfin']) => MediaApi(
  Server(
    id: 's',
    name: 'test',
    address: 'http://127.0.0.1:$port/proxy',
    protocol: protocol,
    userId: 'u',
    userName: 'test',
    token: 'fake-token',
    deviceId: 'test',
  ),
);

const source = <String, dynamic>{
  'Id': 'version1',
  'Protocol': 'File',
  'Container': 'mkv',
  'SupportsTranscoding': false,
  'RunTimeTicks': 600000000,
  'MediaStreams': [
    {'Type': 'Audio', 'Index': 4},
  ],
};

Uint8List _pcm(int variant, {bool tone = false, bool noise = false}) {
  final data = ByteData(12 * 16000);
  final random = Random(variant);
  for (var i = 0; i < 12 * 8000; i++) {
    if (i ~/ 8000 != 1 && i ~/ 8000 != 5) continue;
    final angle = 2 * pi * (160 + variant * 5) * i / 8000;
    final signal = noise
        ? random.nextDouble() - 0.5
        : sin(angle) + (tone ? 0 : 0.5 * sin(4 * angle));
    data.setInt16(i * 2, (signal * 6000).round(), Endian.little);
  }
  return data.buffer.asUint8List();
}

void main() {
  for (final protocol in ['jellyfin', 'emby']) {
    test('$protocol samples sole selected track at absolute times', () async {
      final starts = <int>[];
      final host = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => host.close(force: true));
      var requests = 0;
      host.listen((r) async {
        requests++;
        expect(r.uri.path, '/proxy/Videos/item/stream');
        expect(r.uri.queryParameters, {
          'Static': 'true',
          'MediaSourceId': 'version1',
        });
        expect(r.headers.value('X-Emby-Token'), 'fake-token');
        expect(r.headers.value('range'), 'bytes=4-7');
        r.response.statusCode = 206;
        r.response.headers.set('content-range', 'bytes 4-7/10');
        r.response.contentLength = 4;
        r.response.add([1, 2, 3, 4]);
        await r.response.close();
      });
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final result = await sampleReference(
        _api(host.port, protocol),
        RequestScope(),
        'item',
        source,
        'server:4',
        () => true,
        decode: (uri, start, seconds) async {
          expect(uri.hasQuery, isFalse);
          expect(uri.host, '127.0.0.1');
          final request = await client.getUrl(uri);
          request.headers.set('range', 'bytes=4-7');
          final response = await request.close();
          expect(response.statusCode, 206);
          expect(await response.expand((c) => c).toList(), [1, 2, 3, 4]);
          starts.add(start);
          return _pcm(starts.length);
        },
      );
      expect(requests, 4);
      expect(starts, [1500, 16500, 31500, 46500]);

      expect(result.length, 8);
      for (var i = 0; i < 4; i++) {
        expect(result[2 * i].$1, closeTo(starts[i] + 1000, 20));
        expect(result[2 * i + 1].$2, closeTo(starts[i] + 6000, 20));
      }
    });
  }
  test('reject silence, isolated noise and tones', () {
    for (final samples in [
      Uint8List(32000),
      _pcm(0, tone: true),
      _pcm(0, noise: true),
    ]) {
      expect(detectSpeech(samples, 500), isEmpty);
    }
  });
  for (final status in [200, 302, 206]) {
    test('reject ignored, redirected or misaligned Range ($status)', () async {
      final host = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => host.close(force: true));
      var calls = 0;
      host.listen((r) async {
        calls++;
        r.response.statusCode = status;
        r.response.headers.set('location', '/redirect');
        r.response.headers.set('content-range', 'bytes 1-2/3');
        r.response.contentLength = 2;
        r.response.add([0, 1]);
        await r.response.close();
      });
      final api = _api(host.port);
      final relay = MediaRelay.sampling(
        api,
        api.staticAudioSource('item', 'source'),
        source,
      );
      addTearDown(relay.close);
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final response = await (await client.getUrl(await relay.open())).close();
      expect(response.statusCode, 502);
      expect(calls, 1);
    });
  }
  test(
    'refuse ambiguous, external or disabled tracks and unsafe IDs',
    () async {
      final api = _api(1);
      for (final s in [
        {
          ...source,
          'MediaStreams': [
            ...source['MediaStreams'],
            {'Type': 'Audio', 'Index': 7},
          ],
        },
        {
          ...source,
          'MediaStreams': [
            {'Type': 'Audio', 'Index': 4, 'IsExternal': true},
          ],
        },
        {...source, 'Protocol': 'Http'},
        {...source, 'SupportsDirectPlay': false},
        {...source, 'Container': 'm3u8'},
        {...source, 'Id': '../bad'},
      ]) {
        expect(
          await sampleReference(
            api,
            RequestScope(),
            'item',
            s,
            '1',
            () => true,
            decode: (_, _, _) => fail("unexpected decode"),
          ),
          isEmpty,
        );
      }
      expect(
        await sampleReference(
          api,
          RequestScope(),
          'item',
          source,
          'no',
          () => true,
        ),
        isEmpty,
      );
    },
  );
  test(
    'discard stale, repeated or truncated samples and decoder failures',
    () async {
      for (final mode in ['stale', 'repeat', 'short', 'error']) {
        var calls = 0;
        final result = await sampleReference(
          _api(1),
          RequestScope(),
          'item',
          source,
          '1',
          () => mode != 'stale' || calls == 0,
          decode: (_, _, _) async {
            calls++;
            if (mode == 'error') throw const FormatException();
            return mode == 'short' ? Uint8List(8) : _pcm(1);
          },
        );
        expect(result, isEmpty);
        expect(calls, mode == 'repeat' ? 2 : 1);
      }
    },
  );
  test('propagate cancellation during sampling', () async {
    final scope = RequestScope();
    await expectLater(
      sampleReference(
        _api(1),
        scope,
        'item',
        source,
        '1',
        () => true,
        decode: (_, _, _) async {
          scope.cancel();
          return _pcm(1);
        },
      ),
      throwsA(isA<Cancelled>()),
    );
  });
  test('share the byte limit across separate seeks', () async {
    final host = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => host.close(force: true));
    var calls = 0;
    host.listen((r) async {
      calls++;
      r.response.statusCode = 206;
      r.response.headers.set('content-range', 'bytes 0-3/4');
      r.response.contentLength = 4;
      r.response.add([1, 2, 3, 4]);
      await r.response.close();
    });
    final api = _api(host.port);
    final relay = MediaRelay.sampling(
      api,
      api.staticAudioSource('item', 'source'),
      source,
      byteLimit: 4,
    );
    addTearDown(relay.close);
    final uri = await relay.open();
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    final first = await (await client.getUrl(uri)).close();
    expect(await first.expand((chunk) => chunk).toList(), [1, 2, 3, 4]);
    final next = await (await client.getUrl(uri)).close();
    expect(next.statusCode, 400);
    expect(calls, 1);
  });
  test('limit higher bitrate files to two separated windows', () async {
    final starts = <int>[];
    final result = await sampleReference(
      _api(1),
      RequestScope(),
      'item',
      {...source, 'Bitrate': 8000000},
      '1',
      () => true,
      decode: (_, start, _) async {
        starts.add(start);
        return _pcm(starts.length);
      },
    );
    expect(starts, [9000, 39000]);
    expect(result.length, 4);
  });
}
