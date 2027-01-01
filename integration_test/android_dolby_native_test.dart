import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/player/android_dolby_player.dart';
import 'package:jellume/player/android_video_view.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/dolby_vision_mkv.dart';

/// On an SDR emulator the real extractor must identify DV and reject HEVC
/// as a substitute. A separate test injects a lost surface during playback.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'DV MKV uses the actual decoder, surface and one original relay',
    (tester) => _exercise(tester, _Scenario.playback),
  );
  testWidgets(
    'losing the surface while paused restores the same session in mpv',
    (tester) => _exercise(tester, _Scenario.surfaceLoss),
  );
  testWidgets(
    'access denied is not a codec fallback and manual retry starts once',
    (tester) => _exercise(tester, _Scenario.denied),
  );
}

enum _Scenario { playback, surfaceLoss, denied }

Future<void> _exercise(WidgetTester tester, _Scenario scenario) async {
  MediaKit.ensureInitialized();
  final loseSurface = scenario == _Scenario.surfaceLoss;
  var deny = scenario == _Scenario.denied;
  const expectDv = bool.fromEnvironment('EXPECT_DOLBY_VISION');
  const headless = bool.fromEnvironment('HEADLESS_VIDEO_TEST');
  final television = await TvMode.detectAndroidTv();
  final display = await supportsDolbyDisplay();
  if (expectDv) {
    expect(display, isTrue);
  } else {
    expect(
      display,
      isFalse,
      reason: 'Use EXPECT_DOLBY_VISION on a dedicated DV handset.',
    );
    const device = MethodChannel('app.altriayu.jellume/device');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      device,
      (call) async => call.method == 'dolbyVisionDisplay' ? true : null,
    );
    addTearDown(() => messenger.setMockMethodCallHandler(device, null));
  }
  final multi =
      const bool.fromEnvironment('DV_MULTIAUDIO') &&
      scenario == _Scenario.playback;
  final bytes = multi ? await _multiAudioFixture() : dolbyVisionMkv();
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  int negotiations = 0;
  final reads = <bool>[];
  final reports = <Json>[];
  final paths = <String>[];
  final source = {
    'Id': 'original',
    'SupportsDirectPlay': true,
    'Container': 'mkv',
    'RunTimeTicks': 80000000,
    'Bitrate': 42000,
    'MediaStreams': [
      {
        'Type': 'Video',
        'Index': 0,
        'Codec': 'hevc',
        'Width': 320,
        'Height': 180,
        'VideoRangeType': 'DOVIWithHDR10',
        'DvProfile': 8,
        'DvLevel': 1,
        'DvBlSignalCompatibilityId': 1,
      },
      if (multi)
        {
          'Type': 'Audio',
          'Index': 1,
          'Codec': 'truehd',
          'Language': 'jpn',
          'IsDefault': false,
        },
      {
        'Type': 'Audio',
        'Index': multi ? 2 : 1,
        'Codec': multi ? 'flac' : 'aac',
        'Language': 'eng',
        'IsDefault': true,
      },
      {
        'Type': 'Subtitle',
        'Index': multi ? 3 : 2,
        'Codec': 'subrip',
        'Language': 'eng',
        'IsExternal': false,
      },
    ],
  };
  server.listen((request) async {
    final path = request.uri.path;
    final out = request.response;
    try {
      if (path.endsWith('/PlaybackInfo')) {
        negotiations++;
        await request.drain<void>();
        out.headers.contentType = ContentType.json;
        out.write(
          jsonEncode({
            'PlaySessionId': 'session-$negotiations',
            'MediaSources': [source],
          }),
        );
      } else if (path == '/Videos/sample/stream') {
        reads.add(request.uri.queryParameters['Static'] == 'true');
        if (deny) {
          out.statusCode = HttpStatus.forbidden;
          return;
        }
        final range = request.headers.value('range');
        final match = RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(range ?? '');
        final start = int.tryParse(match?.group(1) ?? '') ?? 0;
        final end = (int.tryParse(match?.group(2) ?? '') ?? bytes.length - 1)
            .clamp(0, bytes.length - 1);
        if (start > end) {
          out.statusCode = 416;
          return;
        }
        out.headers.set('accept-ranges', 'bytes');
        out.headers.set('content-type', 'video/x-matroska');
        if (match != null) {
          out.statusCode = 206;
          out.headers.set('content-range', 'bytes $start-$end/${bytes.length}');
        }
        out.contentLength = end - start + 1;
        if (request.method != 'HEAD') out.add(bytes.sublist(start, end + 1));
      } else {
        if (path.contains('/Sessions/Playing')) {
          paths.add(path);
          reports.add(
            jsonDecode(await utf8.decoder.bind(request).join()) as Json,
          );
        } else {
          await request.drain<void>();
        }
        out.statusCode = 204;
      }
    } finally {
      await out.close();
    }
  });

  final account = Server(
    id: 'dv',
    name: 'Test',
    address: 'http://127.0.0.1:${server.port}',
    protocol: 'jellyfin',
    userId: 'synthetic',
    userName: 'synthetic',
    token: 'synthetic',
    deviceId: 'synthetic',
  );
  final app = AppState(
    await SharedPreferences.getInstance(),
    supportsDirectMediaCodec: television,
  )..servers = [account];
  app.settings = {
    ...AppState.defaults,
    'preferHwDecode': true,
    'rememberAudioTrack': multi,
    'rememberSubtitle': false,
    'preferredSubtitleLanguage': 'off',
  };
  if (multi) {
    await app.preferences.setString('audio/dv/original', '1');
  }
  final session = PlaybackSession(
    app: app,
    server: account,
    androidTvDisplay: television ? tester.view.physicalSize : null,
    videoConfiguration: expectDv
        ? null
        : const VideoControllerConfiguration(
            hwdec: 'auto-safe',
            vo: headless ? 'null' : null,
          ),
    item: MediaItem({
      'Id': 'sample',
      'Type': 'Movie',
      'MediaType': 'Video',
      'MediaSources': [source],
    }),
  );
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await session.stop();
    await server.close(force: true);
    session.dispose();
    app.dispose();
  });
  var tried = false;
  // The emulator has no DV decoder. Only in the loss scenario, inject
  // first-frame and clock events to reach the mid-playback recovery code.
  // The recovery still uses a real mpv instance, relay and video output.
  final simulate = loseSurface && !expectDv;
  if (simulate) _simulatePausedFrame(tester);
  await tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: ListenableBuilder(
        listenable: session,
        builder: (_, _) {
          final native = session.androidDolby;
          if (native != null) {
            tried = true;
            if (simulate) {
              native.attach(_fakeId);
              return const SizedBox.expand();
            }
            return AndroidDolbyVideoView(
              key: ObjectKey(native),
              player: native,
              fit: BoxFit.contain,
            );
          }
          return Video(
            controller: session.video,
            controls: null,
            pauseUponEnteringBackgroundMode: false,
          );
        },
      ),
    ),
  );
  Future<void> until(bool Function() predicate) async {
    for (int i = 0; i < 320 && !predicate(); i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(
      predicate(),
      isTrue,
      reason:
          'tried=$tried error=${session.error?.runtimeType} ready=${session.ready} ${session.diagnostics}',
    );
  }

  final opening = session.open(position: const Duration(seconds: 1));
  await until(() => session.ready || session.error != null);
  await opening;
  if (deny) {
    expect(tried, isTrue);
    expect(session.error, isNotNull);
    expect(session.ready, isFalse);
    expect(session.androidDolby, isNull);
    expect(session.diagnostics.where((s) => s.contains('fallback=')), isEmpty);
    expect(negotiations, 1);
    expect(reads, [true]);
    expect(reports, isEmpty);
    deny = false;
    tried = false;
    final retry = session.retry();
    await until(() => session.ready);
    await retry;
  }
  expect(session.error, isNull, reason: session.diagnostics.join(' '));
  expect(tried, isTrue, reason: session.diagnostics.join(' '));
  expect(session.showDolbyDecoder, isTrue);
  if (expectDv || simulate) {
    expect(session.androidDolby?.profile, 8);
  } else {
    expect(session.androidDolby, isNull);
    expect(
      session.diagnostics,
      contains('JellumeVideo backend=mpv fallback=video'),
    );
  }
  await until(() => session.player.state.position.inMilliseconds > 1400);
  if (expectDv) {
    expect(session.androidDolby?.decoder, isNotEmpty);
    expect(session.androidDolby?.rpuSeen, isTrue);
    if (multi) {
      final native = session.androidDolby!;
      final tracks = session.audioTracks;
      final trueHd = tracks.singleWhere((t) => t.id == '1');
      final flac = tracks.singleWhere((t) => t.id == '2');
      expect(trueHd.title, 'TrueHD 5.1');
      expect(flac.title, 'FLAC 2.0');
      expect(session.audioTrackId, '1');
      for (final (choice, mime) in [
        (trueHd, 'audio/true-hd'),
        (flac, 'audio/flac'),
        (trueHd, 'audio/true-hd'),
      ]) {
        if (choice.id != session.audioTrackId) {
          await session.selectAudio(choice);
        }
        await until(() => native.audioMime == mime && native.audioRendered > 0);
        expect(session.reportBody()['AudioStreamIndex'], int.parse(choice.id));
        expect(session.androidDolby, same(native));
        expect(native.audioPreferenceSkipped, isFalse);
      }
    }
  }
  expect(session.player.state.duration.inSeconds, 8);
  await session.player.pause();
  await until(() => !session.player.state.playing);
  await session.selectRate(1.25);
  await session.seek(const Duration(seconds: 4));
  await until(
    () => (session.player.state.position.inMilliseconds - 4000).abs() < 500,
  );
  expect(session.player.state.playing, isFalse);
  final sub = session.player.state.tracks.subtitle.firstWhere(
    (t) => t.id == '1',
  );
  await session.selectSubtitle(sub);
  await session.adjustSubtitleDelay(150);
  await session.importSubtitle(
    'External',
    'eng',
    utf8.encode('1\n00:00:03,000 --> 00:00:06,000\nExample\n'),
  );
  // mpv reports the selected file by URI but assigns a numeric ID in
  // the track list. Check selection and enumeration independently.
  await until(() => session.player.state.track.subtitle.title == 'External');
  expect(
    session.player.state.tracks.subtitle.singleWhere((t) => t.id == '2').title,
    'External',
  );
  expect(session.subtitleDelayMs, 150);
  if (loseSurface) {
    final old = session.androidDolby!;
    expect(old.externalCaptions?.at(4000), 'Example');
    old.surfaceFailed();
    old.surfaceFailed();
    await until(() => session.androidDolby == null && !session.recoveringVideo);
    expect(session.error, isNull, reason: session.diagnostics.join(' '));
    expect(session.player.state.playing, isFalse);
    expect(session.player.state.rate, 1.25);
    expect(session.player.state.track.subtitle.title, 'External');
    expect(session.subtitleDelayMs, 150);
    expect(
      session.diagnostics.where(
        (s) => s == 'JellumeVideo backend=mpv fallback=surface',
      ),
      hasLength(1),
    );
    await until(
      () => (session.player.state.position.inMilliseconds - 4000).abs() < 500,
    );
  }
  await session.player.play();
  await until(() => session.player.state.position.inMilliseconds > 4400);
  if (!headless) {
    final frame = await session.player.screenshot(format: 'image/png');
    expect(frame?.take(4), [137, 80, 78, 71]);
  }
  expect(session.player.state.rate, 1.25);
  expect(session.error, isNull);
  expect(session.androidDolby != null, expectDv && !loseSurface);
  await tester.pumpWidget(const SizedBox.shrink());
  await session.stop();
  expect(negotiations, scenario == _Scenario.denied ? 2 : 1);
  expect(reads, isNotEmpty);
  expect(reads, everyElement(isTrue));
  expect(reports, isNotEmpty);
  expect(
    reports.every(
      (r) =>
          r['PlayMethod'] == 'DirectPlay' &&
          r['PlaySessionId'] == 'session-$negotiations',
    ),
    isTrue,
  );
  expect(paths.where((path) => path.endsWith('/Playing')), hasLength(1));
  expect(
    reports[paths.indexWhere((path) => path.endsWith('/Playing'))]['IsPaused'],
    isFalse,
  );
  expect(paths.where((path) => path.endsWith('/Stopped')), hasLength(1));
}

const _fakeId = 1234567;

Future<List<int>> _multiAudioFixture() async {
  final client = HttpClient();
  try {
    final request = await client.getUrl(
      Uri.parse('http://127.0.0.1:5277/fixture/truehd/dolby.mkv'),
    );
    final response = await request.close();
    expect(response.statusCode, HttpStatus.ok);
    return await response.fold<List<int>>(
      [],
      (bytes, part) => bytes..addAll(part),
    );
  } finally {
    client.close(force: true);
  }
}

void _simulatePausedFrame(WidgetTester tester) {
  const channel = MethodChannel('${AndroidDolbyPlayer.viewType}/$_fakeId');
  final messenger = tester.binding.defaultBinaryMessenger;
  int position = 0;
  bool playing = false;
  messenger.setMockMethodCallHandler(channel, (call) async {
    final opening = call.method == 'open';
    switch (call.method) {
      case 'open':
        position = (call.arguments as Map)['startMs'] as int;
      case 'play':
        playing = true;
        position += 600;
      case 'pause':
        playing = false;
      case 'seek':
        position = call.arguments as int;
      default:
        return null;
    }
    final event = MethodCall(opening ? 'ready' : 'state', {
      if (opening) ...{
        'profile': 8,
        'width': 320,
        'height': 180,
        'audio': [
          {'language': 'eng', 'selected': true},
        ],
        'subtitles': [
          {'language': 'eng', 'selected': false},
        ],
      },
      'duration': 8000,
      'position': position,
      'playing': playing,
      'buffer': 8000,
    });
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(event),
      (_) {},
    );
    return null;
  });
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
}
