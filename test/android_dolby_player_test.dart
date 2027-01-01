import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/http_transport.dart';
import 'package:jellume/player/android_dolby_player.dart';
import 'package:jellume/player/android_video_view.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';

const _url =
    'http://127.0.0.1:5277/12345678-1234-4123-a123-123456789abc/video.mkv';
const _hevc = {'Type': 'Video', 'Codec': 'hevc', 'DvProfile': 8};
const _source = {
  'Container': 'mkv',
  'MediaStreams': [
    _hevc,
    {'Type': 'Audio', 'Codec': 'aac'},
    {'Type': 'Subtitle', 'Codec': 'subrip'},
    {'Type': 'Subtitle', 'IsExternal': true},
  ],
};
const _state = {
  'duration': 24000,
  'position': 6500,
  'buffer': 21000,
  'playing': false,
  'buffering': false,
  'completed': false,
};
const _ready = {
  ..._state,
  'profile': 8,
  'decoder': 'c2.test.dv.decoder',
  'width': 3840,
  'height': 2160,
  'pixelRatio': 1.0,
  'audio': [
    {'selected': true, 'title': 'Test audio', 'language': 'en'},
  ],
  'subtitles': [
    {'selected': false, 'title': 'Test captions', 'language': 'en'},
  ],
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const device = MethodChannel('app.altriayu.jellume/device');
  const channel = MethodChannel('${AndroidDolbyPlayer.viewType}/41');
  Future<void> emit(String name, Object value) async {
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(MethodCall(name, value)),
      (_) {},
    );
  }

  test('only eligible Android originals can use the DV renderer', () {
    bool can(
      Map<String, dynamic> s, {
      bool tv = false,
      bool direct = false,
      bool hw = true,
      bool encode = false,
    }) => androidDolbyCandidate(
      s,
      hardware: hw,
      transcode: encode,
      television: tv,
      directMediaCodec: direct,
    );
    expect(can(_source), isTrue);
    expect(can(_source, hw: false), isFalse);
    expect(can(_source, tv: true), isFalse);
    expect(can(_source, tv: true, direct: true), isTrue);
    expect(can(_source, tv: true, direct: true, hw: false), isFalse);
    expect(can(_source, tv: true, direct: true, encode: true), isFalse);
    expect(can(_source, encode: true), isFalse);
    for (final video in [
      {..._hevc, 'DvProfile': '8.1'},
      {..._hevc, 'DvProfile': 5},
      {..._hevc, 'DvProfile': 7},
      {..._hevc, 'DvProfile': null, 'VideoRangeType': 'DOVIWithHDR10'},
      {..._hevc, 'DvProfile': null, 'ExtendedVideoType': 'Dolby Vision'},
      {..._hevc, 'DvProfile': null, 'Codec': 'dvh1'},
    ]) {
      expect(
        can({
          'Container': 'MP4,mov',
          'MediaStreams': [video],
        }),
        isTrue,
      );
    }
    for (final invalid in [
      {..._source, 'Container': 'ts'},
      {..._source, 'IsInfiniteStream': true},
      {..._source, 'LiveStreamId': 'stream'},
      {
        ..._source,
        'MediaStreams': [_hevc, _hevc],
      },
      for (final fields in [
        {'IsExternal': true},
        {'IsAttachedPic': true},
        {'Codec': 'h264'},
        {'Rotation': 90},
        {'DvProfile': 9},
        {'DvProfile': double.infinity},
        {'DvProfile': null, 'VideoRangeType': 'HDR10'},
      ])
        {
          ..._source,
          'MediaStreams': [
            {..._hevc, ...fields},
          ],
        },
    ]) {
      expect(can(invalid), isFalse, reason: invalid.toString());
    }
  });

  test('missing platform support and errors leave mpv available', () async {
    expect(await supportsDolbyDisplay(), isFalse);
    addTearDown(() => messenger.setMockMethodCallHandler(device, null));
    messenger.setMockMethodCallHandler(
      device,
      (_) async => throw PlatformException(code: 'unavailable'),
    );
    expect(await supportsDolbyDisplay(), isFalse);
    messenger.setMockMethodCallHandler(
      device,
      (call) async => call.method == 'dolbyVisionDisplay',
    );
    expect(await supportsDolbyDisplay(), isTrue);
  });

  late RequestScope scope;
  late AndroidDolbyPlayer native;
  late List<DolbyFailure> failures;
  late List<MethodCall> calls;
  late Completer<void> accepted;
  String? rejected;
  setUp(() {
    scope = RequestScope();
    failures = [];
    calls = [];
    accepted = Completer();
    rejected = null;
    native = AndroidDolbyPlayer(
      configuration: const PlayerConfiguration(),
      source: {..._source},
      scope: scope,
      bufferBytes: 32 * 1024 * 1024,
      onFailure: failures.add,
    );
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == rejected) throw PlatformException(code: 'control');
      if (call.method == 'open') accepted.complete();
      if (call.method == 'play') return {..._state, 'playing': true};
      if (call.method == 'pause') return _state;
      return null;
    });
  });
  tearDown(() async {
    scope.cancel();
    await native.dispose();
    messenger.setMockMethodCallHandler(channel, null);
  });
  Future<void> start({
    bool play = true,
    Map<String, Object> ready = _ready,
  }) async {
    native.attach(41);
    final opened = native.output.open(
      Media(_url, start: const Duration(milliseconds: 6500)),
      play: play,
    );
    await accepted.future;
    expect(native.profile, isNull);
    expect(calls.map((c) => c.method), ['open']);
    await emit('ready', ready);
    await opened;
  }

  testWidgets('a narrow decoder row only shows observed evidence', (
    tester,
  ) async {
    Future<void> show(AndroidDolbyPlayer? player) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.8)),
            child: SingleChildScrollView(
              child: SizedBox(width: 300, child: AndroidDolbyStatus(player)),
            ),
          ),
        ),
      ),
    );
    await show(native);
    expect(find.byType(ListTile), findsNothing);
    // The channel and its completers were installed outside the fake clock.
    await tester.runAsync(start);
    await show(native);
    expect(find.textContaining('Dolby Vision Profile 8'), findsOneWidget);
    expect(find.textContaining('c2.test.dv.decoder'), findsOneWidget);
    expect(find.textContaining('尚未确认'), findsOneWidget);
    expect(find.textContaining('BT.2020 PQ'), findsNothing);
    await tester.runAsync(
      () => emit('state', {..._state, 'rpu': true, 'bt2020Pq': true}),
    );
    await show(native);
    expect(find.textContaining('检测到动态元数据 RPU'), findsOneWidget);
    expect(find.textContaining('BT.2020 PQ'), findsOneWidget);
    await show(null);
    expect(find.textContaining('mpv'), findsOneWidget);
    expect(find.textContaining('SurfaceView'), findsNothing);
    expect(find.textContaining('Dolby Vision Profile'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test(
    'only loopback URLs created by the original-file relay cross the bridge',
    () async {
      native.attach(41);
      for (final url in [
        _url.replaceFirst('127.0.0.1', 'example.invalid'),
        _url.replaceFirst('127.0.0.1', 'user@127.0.0.1'),
        '$_url?signed=1',
        '$_url#section',
        _url.replaceFirst('video.mkv', 'master.m3u8'),
        _url.replaceFirst(':5277', ''),
        'http://127.0.0.1:5277/video.mkv',
      ]) {
        await expectLater(
          native.open(Media(url)),
          throwsFormatException,
          reason: url,
        );
      }
      expect(calls, isEmpty);
    },
  );
  test(
    'first frame, original start, local tracks, controls and state',
    () async {
      await start();
      expect(calls.first.arguments, {
        'url': _url,
        'startMs': 6500,
        'bufferBytes': 32 * 1024 * 1024,
      });
      expect(calls.last.method, 'play');
      expect(native.state.playing, isTrue);
      expect(native.profile, 8);
      expect(native.decoder, 'c2.test.dv.decoder');
      expect(native.rpuSeen, isFalse);
      expect(native.bt2020Pq, isFalse);
      expect(native.aspect, closeTo(16 / 9, .001));
      expect(native.state.track.audio.id, '1');
      expect(native.state.track.subtitle.id, 'no');
      expect(native.state.duration, const Duration(seconds: 24));
      expect(native.state.buffer, const Duration(seconds: 21));
      expect(native.state.tracks.audio.last.title, 'Test audio');
      await emit('state', {
        ..._state,
        'playing': true,
        'position': 7000,
        'rpu': true,
        'bt2020Pq': true,
      });
      expect(native.rpuSeen, isTrue);
      expect(native.bt2020Pq, isTrue);
      expect(native.state.position, const Duration(seconds: 7));
      await native.output.playOrPause();
      expect(native.state.playing, isFalse);
      await native.output.seek(const Duration(seconds: 11));
      await native.output.setRate(1.5);
      await native.output.setVolume(40);
      await native.output.setAudioTrack(AudioTrack.no());
      await native.output.setSubtitleTrack(native.state.tracks.subtitle.last);
      await native.setSubtitleDelay(200);
      expect(calls.skip(2).map((c) => (c.method, c.arguments)), [
        ('pause', null),
        ('seek', 11000),
        ('speed', 1.5),
        ('volume', .4),
        ('audio', 'no'),
        ('subtitle', '1'),
        ('delay', 200),
      ]);
      expect(native.state.rate, 1.5);
      expect(native.state.track.subtitle.id, '1');
      await emit('state', {..._state, 'completed': true, 'position': 24000});
      expect(native.state.completed, isTrue);
    },
  );
  test('local sidecar gets a numeric ID, can be disabled and restored without sending a path', () async {
    await start(play: false);
    expect(calls.length, 1);
    final dir = await Directory.systemTemp.createTemp('dv-sub-');
    addTearDown(() => dir.delete(recursive: true));
    final file = await File('${dir.path}/captions')
        .writeAsString('1\n00:00:06,000 --> 00:00:07,000\nExample\n');
    await native.setSubtitleTrack(
      SubtitleTrack.uri(file.uri.toString(), title: 'Test'),
    );
    final added = native.state.track.subtitle;
    expect(added.id, '2');
    expect(added.title, 'Test');
    expect(native.externalCaptions!.at(6500), 'Example');
    expect(calls.last.arguments, 'no');
    await native.setSubtitleTrack(SubtitleTrack.no());
    expect(native.externalCaptions, isNull);
    await native.setSubtitleTrack(added);
    expect(native.externalCaptions!.at(6500), 'Example');
    expect(
      calls.map((e) => e.arguments).toString(),
      isNot(contains(file.path)),
    );
  });
  test(
    'late frame and failures after cancellation cannot affect a new item',
    () async {
      native.attach(41);
      final opened = native.open(Media(_url));
      await accepted.future;
      scope.cancel();
      await expectLater(opened, throwsA(isA<Cancelled>()));
      await emit('ready', _ready);
      await emit('failure', 'decode');
      expect(failures, isEmpty);
      expect(native.profile, isNull);
      expect(calls.map((c) => c.method), ['open']);
    },
  );
  test('cancel while waiting for a surface does not open or play', () async {
    final opened = native.open(Media(_url));
    scope.cancel();
    native.attach(41);
    await expectLater(opened, throwsA(isA<Cancelled>()));
    expect(calls, isEmpty);
  });
  test(
    'a non-Dolby video cannot produce a successful first-frame status',
    () async {
      native.attach(41);
      final opened = native.open(Media(_url));
      await accepted.future;
      final check = expectLater(opened, throwsFormatException);
      await emit('ready', {..._ready, 'profile': 0});
      await check;
      expect(native.failure, DolbyFailure.format);
      expect(native.profile, isNull);
      expect(calls.length, 1);
    },
  );
  test(
    'a missing audio track prompts compatibility recovery before play',
    () async {
      native.attach(41);
      final opened = native.open(Media(_url));
      await accepted.future;
      final check = expectLater(opened, throwsFormatException);
      await emit('ready', {..._ready, 'audio': []});
      await check;
      expect(native.failure, DolbyFailure.format);
      expect(failures, isEmpty);
      expect(calls.length, 1);
    },
  );
  test('network failure is distinct from a decoder fallback', () async {
    native.attach(41);
    final opened = native.open(Media(_url));
    await accepted.future;
    final check = expectLater(opened, throwsFormatException);
    await emit('failure', 'network');
    await check;
    expect(native.failure, DolbyFailure.network);
    expect(failures, isEmpty);
  });
  test(
    'terminal events and stop are idempotent and late clocks stay retired',
    () async {
      await start();
      await emit('failure', 'decode');
      await emit('failure', 'surface');
      await emit('state', {..._state, 'position': 12000});
      expect(native.state.position.inMilliseconds, 6500);
      expect(failures, [DolbyFailure.decode]);
      await native.stop();
      await native.stop();
      expect(calls.where((c) => c.method == 'stop'), hasLength(1));
    },
  );
  test('unsupported audio selection is retained for the mpv retry', () async {
    await start();
    rejected = 'audio';
    await native.setAudioTrack(const AudioTrack('2', null, null));
    expect(failures, [DolbyFailure.audio]);
    expect(native.state.track.audio.id, '2');
  });

  test(
    'restoring the selected track does not reconfigure the decoder',
    () async {
      await start();
      rejected = 'audio';
      final track = native.state.track.audio;
      expect(await native.restoreAudioTrack(track), isTrue);
      await native.setAudioTrack(track);
      expect(calls.where((c) => c.method == 'audio'), isEmpty);
      expect(failures, isEmpty);
    },
  );

  for (final supported in [false, true]) {
    test(
      'TrueHD preference with playable FLAC, native support $supported',
      () async {
        native.source['MediaStreams'] = [
          _hevc,
          {'Type': 'Audio', 'Codec': 'truehd', 'DisplayTitle': 'TrueHD 5.1'},
          {'Type': 'Audio', 'Codec': 'flac'},
          {'Type': 'Subtitle', 'Codec': 'subrip'},
        ];
        await start(
          ready: {
            ..._ready,
            'audio': [
              {'selected': false, 'supported': supported},
              {'selected': true, 'supported': true},
            ],
          },
        );
        final first = native.state.tracks.audio.firstWhere((t) => t.id == '1');
        expect(first.title, 'TrueHD 5.1');
        expect(native.state.track.audio.codec, 'flac');
        expect(await native.restoreAudioTrack(first), supported);
        expect(native.audioPreferenceSkipped, !supported);
        expect(native.state.track.audio.codec, supported ? 'truehd' : 'flac');
        expect(
          calls.where((c) => c.method == 'audio').map((c) => c.arguments),
          supported ? ['1'] : isEmpty,
        );
        expect(failures, isEmpty);
        if (!supported) {
          rejected = 'audio';
          await native.setAudioTrack(first);
          expect(failures, [DolbyFailure.audio]);
        }
      },
    );
  }

  test('a rejected embedded subtitle remains selected for retry', () async {
    await start();
    rejected = 'subtitle';
    await native.setSubtitleTrack(native.state.tracks.subtitle.last);
    expect(failures, [DolbyFailure.subtitle]);
    expect(native.state.track.subtitle.id, '1');
  });
}
