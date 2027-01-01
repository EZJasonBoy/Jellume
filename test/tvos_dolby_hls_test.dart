import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:jellume/core/api.dart';
import 'package:jellume/player/tvos_dolby_hls.dart';

const data = {
  'profile': 7,
  'level': 6,
  'width': 3840,
  'height': 2160,
  'fps': 23.976,
  'codec': 'hvc1.2.4.L153.90',
  'audioChannels': 6,
  'audioRate': 48000,
  'audioFrame': 4608,
  'audioMode': 1,
  'times': [0, 2000000, 4000000, 6000000],
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('Dolby 8.1 uses an HDR10 base and the correct supplementary codec', () {
    final plan = TvDolbyManifest(data, bitrate: 72000000);
    expect(
      plan.master,
      contains('SUPPLEMENTAL-CODECS="dvh1.08.06/db1p",VIDEO-RANGE=PQ'),
    );
    expect(plan.master, contains('CODECS="hvc1.2.4.L153.90,fLaC"'));
    expect(plan.master, contains('CHANNELS="6"'));
    expect(plan.media(audio: true), contains('#EXTINF:2.016000,\na0.m4s'));
    expect(plan.media(audio: false), contains('#EXTINF:2.000000,\nv0.m4s'));
    expect(plan.media(audio: false), endsWith('#EXT-X-ENDLIST\n'));
    for (final audio in [false, true]) {
      expect(plan.media(audio: audio), contains('#EXT-X-TARGETDURATION:3\n'));
    }
    for (final kind in [0, 2]) {
      final aac = TvDolbyManifest({
        ...data,
        'audioMode': kind,
        'audioFrame': 1024,
      }, bitrate: 0);
      expect(aac.master, contains('mp4a.40.2'));
      expect(aac.master, isNot(contains('fLaC')));
    }
    final silent = TvDolbyManifest({...data, 'audioChannels': 0}, bitrate: 0);
    expect(silent.master, isNot(contains('#EXT-X-MEDIA:')));
    expect(silent.master, isNot(contains('AUDIO=')));
  });

  test(
    'bad timing, raw metadata and other profiles cannot enter a playlist',
    () {
      for (final change in [
        {'profile': 5},
        {'level': 0},
        {'codec': 'hvc1.2.4.L153.90\n#EXT-X-KEY:URI="https://other.invalid"'},
        {
          'times': [0, 0, 2],
        },
        {
          'times': [1, 2000000],
        },
        {
          'times': [0, 14000000],
        },
        {'fps': double.nan},
        {'width': 7680},
        {'audioRate': 0},
      ]) {
        expect(
          () => TvDolbyManifest({...data, ...change}, bitrate: 0),
          throwsFormatException,
        );
      }
    },
  );

  group('private VOD endpoint', () {
    const channel = MethodChannel('app.altriayu.jellume/tvos_dolby');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final original = Uri.parse(
      'http://127.0.0.1:12880/00000000-0000-0000-0000-000000000000/video.mkv',
    );
    late TvDolbyHls hls;
    late RequestScope scope;
    late Directory folder;
    late List<String> calls;
    Completer<void>? gate;
    Completer<void>? preparing, displayGate;
    int? error;
    setUp(() async {
      final previous = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = previous);
      folder = await Directory.systemTemp.createTemp('jellume-dv-test');
      scope = RequestScope();
      hls = TvDolbyHls(aac: false);
      calls = [];
      gate = null;
      preparing = displayGate = null;
      error = null;
      messenger.setMockMethodCallHandler(channel, (call) async {
        final args = call.arguments as Map;
        calls.add(call.method);
        switch (call.method) {
          case 'open':
            expect(args['url'], original.toString());
            expect(args['audio'], 2);
            await gate?.future;
            if (error != null) {
              throw PlatformException(code: 'dolby-mux', details: error);
            }
            return {...data, 'folder': folder.path};
          case 'segment':
            final index = args['index'];
            await gate?.future;
            for (final type in ['a', 'v']) {
              await File('${folder.path}/$type$index.m4s')
                  .writeAsBytes([1, 2, 3, 4, 5]);
              if (index == 0) {
                await File('${folder.path}/$type.mp4').writeAsBytes([8, 9]);
              }
            }
            return {'video': 5, 'audio': 5, 'rpu': 48};
          case 'prepareDisplay':
            preparing?.complete();
            await displayGate?.future;
            return null;
          case 'close':
            return null;
        }
        fail('unknown operation');
      });
    });
    tearDown(() async {
      scope.cancel();
      await hls.close();
      messenger.setMockMethodCallHandler(channel, null);
      await folder.delete(recursive: true);
    });
    Future<Uri> start([Uri? uri]) => hls.open(
      uri ?? original,
      audioIndex: 2,
      bitrate: 32000000,
      scope: scope,
    );

    test('only the original relay may be sent to the native muxer', () async {
      for (final uri in [
        original.replace(host: 'example.org'),
        original.replace(userInfo: 'u'),
        original.replace(query: 'api_key=x'),
        original.replace(fragment: 'x'),
        original.replace(path: '/video.mkv'),
      ]) {
        await expectLater(start(uri), throwsFormatException);
      }
      expect(calls, isEmpty);
    });

    test('parallel readers share a fragment, support byte ranges and lose access at stop', () async {
      final master = await start().timeout(const Duration(seconds: 2));
      final text = (await http.get(master)).body;
      expect(text, contains('dvh1.08.06/db1p'));
      expect(text, isNot(contains(original.authority)));
      final header = await http.head(master.resolve('v.mp4'));
      expect(header.headers['content-length'], '2');
      expect(header.bodyBytes, isEmpty);
      expect(
        (await http.get(master.resolve('v.m3u8'))).body,
        contains('v1.m4s'),
      );
      gate = Completer<void>();
      final readers = Future.wait([
        http.get(master.resolve('a1.m4s')),
        http.get(master.resolve('v1.m4s'), headers: {'Range': 'bytes=1-3'}),
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      gate!.complete();
      final parts = await readers;
      expect(parts.first.bodyBytes, [1, 2, 3, 4, 5]);
      expect(parts.last.statusCode, 206);
      expect(parts.last.bodyBytes, [2, 3, 4]);
      expect(parts.last.headers['content-range'], 'bytes 1-3/5');
      expect(calls, ['open', 'segment', 'prepareDisplay', 'segment']);
      expect(
        (await http.get(
          master.resolve('v1.m4s'),
          headers: {'Range': 'bytes=9-'},
        )).statusCode,
        416,
      );
      for (final name in [
        '../v1.m4s',
        'a3.m4s',
        'x0.m4s',
        'v1.m4s?q=x',
        'v00.m4s',
      ]) {
        expect((await http.get(master.resolve(name))).statusCode, 404);
      }
      await hls.close();
      await expectLater(http.get(master), throwsA(isA<http.ClientException>()));
      expect(calls.last, 'close');
    });

    test(
      'a late native open cannot start the server after cancellation',
      () async {
        gate = Completer<void>();
        final opening = start();
        await Future<void>.delayed(Duration.zero);
        scope.cancel();
        await expectLater(opening, throwsA(isA<Cancelled>()));
        await hls.close();
        gate!.complete();
        await Future<void>.delayed(Duration.zero);
        expect(calls, ['open', 'close']);
      },
    );

    test(
      'cancelling an HDMI switch retires its session before a late reply',
      () async {
        preparing = Completer<void>();
        displayGate = Completer<void>();
        final opening = start();
        await preparing!.future.timeout(const Duration(seconds: 2));
        scope.cancel();
        await expectLater(opening, throwsA(isA<Cancelled>()));
        await hls.close();
        displayGate!.complete();
        await Future<void>.delayed(Duration.zero);
        expect(calls, ['open', 'segment', 'prepareDisplay', 'close']);
      },
    );

    for (final failure in [-4, -5, -6, -9, -10, -11]) {
      test(
        'only a rejected audio path may request the AAC retry ($failure)',
        () async {
          error = failure;
          await expectLater(start(), throwsFormatException);
          expect(hls.canRetryAudio, failure == -5 || failure == -10);
          await hls.close();
          hls = TvDolbyHls(aac: true);
          await expectLater(start(), throwsFormatException);
          expect(hls.canRetryAudio, isFalse);
        },
      );
    }
  });
}
