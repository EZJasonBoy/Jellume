import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/subtitle_audio.dart';
import 'package:jellume/player/subtitle_sync/audio_activity.dart';
import 'package:jellume/player/subtitle_sync/audio_reference.dart';

class _Api extends MediaApi {
  @override
  final http.Client client;
  _Api(this.client, [String protocol = 'jellyfin'])
    : super(
        Server(
          id: 's',
          name: 'test',
          address: 'https://example.invalid/proxy',
          protocol: protocol,
          userId: 'u',
          userName: 'test',
          token: 'fake-token',
          deviceId: 'test',
        ),
      );
}

const source = <String, dynamic>{
  'Id': 'version1',
  'Protocol': 'File',
  'RunTimeTicks': 600000000,
  'MediaStreams': [
    {'Type': 'Audio', 'Index': 4},
  ],
};

Uint8List _wave(int variant, {bool tone = false, bool noise = false}) {
  final data = ByteData(44 + 12 * 16000);
  data.setUint32(0, 0x52494646);
  data.setUint32(4, 0xffffffff);
  data.setUint32(8, 0x57415645);
  data.setUint32(12, 0x666d7420);
  data.setUint32(16, 16, Endian.little);
  data.setUint16(20, 1, Endian.little);
  data.setUint16(22, 1, Endian.little);
  data.setUint32(24, 8000, Endian.little);
  data.setUint32(28, 16000, Endian.little);
  data.setUint16(32, 2, Endian.little);
  data.setUint16(34, 16, Endian.little);
  data.setUint32(36, 0x64617461);
  data.setUint32(40, 0xffffffff);
  final random = Random(variant);
  for (var i = 0; i < 12 * 8000; i++) {
    if (i ~/ 8000 != 1 && i ~/ 8000 != 5) continue;
    final angle = 2 * pi * (160 + variant * 5) * i / 8000;
    final signal = noise
        ? random.nextDouble() - 0.5
        : sin(angle) + (tone ? 0 : 0.5 * sin(4 * angle));
    data.setInt16(44 + i * 2, (signal * 6000).round(), Endian.little);
  }
  return data.buffer.asUint8List();
}

void main() {
  for (final protocol in ['jellyfin', 'emby']) {
    test('$protocol samples sole selected track at absolute times', () async {
      final starts = <int>[];
      final sessions = <String>{};
      final api = _Api(
        MockClient((r) async {
          expect(r.url.path, '/proxy/Audio/item/stream.wav');
          expect(r.url.toString(), isNot(contains('fake-token')));
          expect(r.headers['X-Emby-Token'], 'fake-token');
          expect(r.followRedirects, isFalse);
          final q = r.url.queryParameters;
          expect(q['MediaSourceId'], 'version1');
          expect(q['AudioStreamIndex'], '4');
          expect(q['AudioCodec'], 'pcm_s16le');
          sessions.add(q['PlaySessionId']!);
          starts.add(int.parse(q['StartTimeTicks']!) ~/ 10000);
          return http.Response.bytes(_wave(starts.length), 200);
        }),
        protocol,
      );
      final result = await sampleReference(
        api,
        RequestScope(),
        'item',
        source,
        'server:4',
        () => true,
      );
      expect(starts, [1500, 16500, 31500, 46500]);
      expect(sessions.length, 4);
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
      waveSamples(_wave(0, tone: true), 12),
      waveSamples(_wave(0, noise: true), 12),
    ]) {
      expect(detectSpeech(samples, 500), isEmpty);
    }
  });
  test('reject malformed PCM, short response and redirected request', () async {
    final bad = _wave(0)..[22] = 2;
    expect(() => waveSamples(bad, 12), throwsFormatException);
    expect(() => waveSamples(_wave(1), 13), throwsFormatException);
    var calls = 0;
    final api = _Api(
      MockClient((r) async {
        calls++;
        return http.Response(
          '',
          302,
          headers: {'location': 'https://other.invalid/file'},
        );
      }),
    );
    expect(
      await sampleReference(
        api,
        RequestScope(),
        'item',
        source,
        '1',
        () => true,
      ),
      isEmpty,
    );
    expect(calls, 1);
  });
  test(
    'refuse ambiguous, external or disabled tracks and unsafe IDs',
    () async {
      final api = _Api(MockClient((r) async => fail('unexpected request')));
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
  test('ignore late responses and detect ignored seeks', () async {
    var calls = 0;
    final api = _Api(
      MockClient((r) async {
        calls++;
        return http.Response.bytes(_wave(0), 200);
      }),
    );
    expect(
      await sampleReference(
        api,
        RequestScope(),
        'item',
        source,
        '1',
        () => calls == 0,
      ),
      isEmpty,
    );
    expect(calls, 1);
    expect(
      await sampleReference(
        api,
        RequestScope(),
        'item',
        source,
        '1',
        () => true,
      ),
      isEmpty,
    );
    expect(calls, 3);
  });
  test('propagate cancellation during request', () async {
    final scope = RequestScope();
    final api = _Api(
      MockClient((r) async {
        scope.cancel();
        return http.Response('', 200);
      }),
    );
    await expectLater(
      sampleReference(api, scope, 'item', source, '1', () => true),
      throwsA(isA<Cancelled>()),
    );
  });
  test('stop reading a progressive response at the byte budget', () async {
    var cancelled = false;
    final stream = StreamController<List<int>>(
      onCancel: () {
        cancelled = true;
      },
    );
    final api = _Api(
      MockClient.streaming((r, body) async {
        stream.add(Uint8List(30000));
        return http.StreamedResponse(
          stream.stream,
          200,
          contentLength: 99999999,
        );
      }),
    );
    final bytes = await api.audioSample(
      itemId: 'item',
      sourceId: 'v',
      index: 1,
      startMs: 500,
      seconds: 1,
      scope: RequestScope(),
    );
    expect(bytes.length, 16000 + maxWaveHeader);
    expect(cancelled, isTrue);
    await stream.close();
  });
  test('ordinary API responses still reject oversized bodies', () async {
    final api = _Api(MockClient((r) async => http.Response('12345', 200)));
    await expectLater(
      api.request('GET', '/test', maxBytes: 4),
      throwsFormatException,
    );
  });
}
