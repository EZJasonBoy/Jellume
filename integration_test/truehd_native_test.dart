import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/diagnostic_report.dart';
import 'package:jellume/core/error_reports.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/player/hardware_decoding.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/static_media.dart';

// Run bash tool/generate_truehd_fixture.sh and node tool/fixture_server.cjs.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('TrueHD direct playback, local track recovery without server encoding', (
    tester,
  ) async {
    MediaKit.ensureInitialized();
    const base =
        'http://127.0.0.1:${String.fromEnvironment('TRUEHD_FIXTURE_PORT', defaultValue: '5277')}/fixture/truehd';
    final host = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final requests = <Json>[];
    host.listen((request) async {
      if (request.uri.path.endsWith('/PlaybackInfo')) {
        final body =
            jsonDecode(await utf8.decoder.bind(request).join()) as Json;
        requests.add(body);
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({
            'PlaySessionId': 'session-${requests.length}',
            'MediaSources': [
              {
                'Id': 'source',
                'SupportsDirectPlay': true,
                'SupportsTranscoding': true,
                'DirectStreamUrl': '$base/sample.mkv',
                'TranscodingUrl':
                    '$base/master.m3u8?AudioStreamIndex=3&AudioCodec=aac&VideoCodec=h264',
                'MediaStreams': [
                  {'Type': 'Video', 'Codec': 'h264', 'Index': 0},
                  {
                    'Type': 'Audio',
                    'Codec': 'truehd',
                    'Index': 3,
                    'Language': 'jpn',
                    'IsDefault': true,
                  },
                  {
                    'Type': 'Audio',
                    'Codec': 'ac3',
                    'Index': 6,
                    'Language': 'jpn',
                  },
                ],
              },
            ],
          }),
        );
      } else if (request.uri.path == '/Videos/test/stream') {
        await serveStaticFixture(request, Uri.parse('$base/sample.mkv'));
      } else {
        await request.drain<void>();
        request.response.statusCode = 204;
      }
      await request.response.close();
    });
    final server = Server(
      id: 'truehd',
      name: 'test',
      address: 'http://127.0.0.1:${host.port}',
      protocol: 'jellyfin',
      userId: 'test',
      userName: 'test',
      token: 'test',
      deviceId: 'test',
    );
    final cache = Directory.systemTemp.createTempSync('decoder-reports-');
    final app = AppState(
      await SharedPreferences.getInstance(),
      reports: ErrorReports(
        dsn: 'https://public@errors.invalid/1',
        cache: cache,
        device: 'test',
      ),
    )..servers = [server];
    app.settings = {...AppState.defaults, 'rememberAudioTrack': false};
    final androidTv = await TvMode.detectAndroidTv();
    final session = PlaybackSession(
      app: app,
      androidTvDisplay: androidTv ? const Size(1920, 1080) : null,
      // Android test images without a working EGL surface still run the
      // video decoder and PCM chain with mpv's null video output.
      videoConfiguration: const bool.fromEnvironment('HEADLESS_AUDIO_TEST')
          ? const VideoControllerConfiguration(vo: 'null')
          : null,
      server: server,
      item: MediaItem({'Id': 'test', 'Type': 'Movie'}),
    );
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Video(controller: session.video, controls: null),
      ),
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await session.stop();
      await host.close(force: true);
      app.dispose();
      cache.deleteSync(recursive: true);
    });
    final mpv = session.player.platform as NativePlayer;
    await mpv.setProperty('mute', 'yes');
    // The headless simulator may have no output device. mpv's null output
    // still opens the real decoder and runs the PCM filter chain in real time.
    if (Platform.isIOS) await mpv.setProperty('ao', 'null');
    Future<void> waitForCodec(String codec) async {
      for (var i = 0; i < 120; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        if (session.ready &&
            !session.loading &&
            (await mpv.getProperty('audio-codec-name')) == codec &&
            (await mpv.getProperty('audio-out-params/samplerate')).isNotEmpty) {
          return;
        }
      }
      final props = {
        for (final key in [
          'audio-params/samplerate',
          'audio-out-params/samplerate',
          'pause',
          'aid',
          'eof-reached',
          'time-pos',
          'duration',
          'current-ao',
        ])
          key: await mpv.getProperty(key),
      };
      fail(
        'State $props. Expected $codec with active PCM output, got ${await mpv.getProperty("audio-codec-name")}, requests=${requests.length}, diagnostics=${session.diagnostics}, error=${session.error}',
      );
    }

    // Emulators normally disable hwdec. Exercise the same requested policy
    // without requiring a physical MediaCodec or VideoToolbox implementation.
    if (Platform.isAndroid && await mpv.getProperty('hwdec') == 'no') {
      // Do not start the emulator's unsupported H.264 MediaCodec.
      await mpv.setProperty('hwdec-codecs', 'hevc');
    }
    await mpv.setProperty('hwdec', 'auto-safe');
    await mpv.setProperty(mobileSoftwareFallbackOption, 'no');
    await session.open();
    await waitForCodec('truehd');
    expect(await mpv.getProperty(mobileSoftwareFallbackOption), 'yes');
    // On Android images without a working EGL context the VO fails before
    // deliberate decoder rejection. Test this separately from null output.
    if (const bool.fromEnvironment('EXPECT_VIDEO_OUTPUT_FAILURE')) {
      for (var i = 0; i < 50 && session.error == null; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(await mpv.getProperty('vid'), 'no');
      expect(session.error, isA<FormatException>());
      final report = session.takeReport()!;
      expect(report.kind, ReportKind.playback);
      expect(report.toEvent().tags, containsPair('stage', 'output'));
      expect(
        report.toEvent().contexts['playback_errors'],
        containsPair('output', true),
      );
      expect(
        report.toEvent().contexts['media_relay'],
        contains('first_media_input_ms'),
      );
      expect(report.toEvent().tags, containsPair('failure', 'video'));
      expect(session.takeReport(), isNull);
      return;
    }
    final policy = await mpv.getProperty('hwdec');

    final videoDecoders = await mpv.getProperty('vd');
    await session.seek(const Duration(seconds: 2));
    await session.player.pause();
    final caption = SubtitleTrack.data(
      '1\n00:00:00,000 --> 00:00:16,000\nTest\n',
      title: 'Recovery',
    );
    await session.selectSubtitle(caption);
    Future<void> rejectVideo() async {
      final failure = session.player.stream.log.firstWhere(isVideoDecoderError);
      // Suppress H.264 briefly so mpv rejects the video track. Restore the
      // decoder list before the delayed software retry.
      await mpv.setProperty('vid', 'no');
      await mpv.setProperty('vd', 'vp9,-');
      await mpv.setProperty('vid', 'auto');
      try {
        await failure.timeout(
          const Duration(seconds: 5),
          onTimeout: () async {
            final state = {
              for (final key in [
                'vo',
                'vid',
                'current-vo',
                'video-format',
                'pause',
                'idle-active',
                'eof-reached',
              ])
                key: await mpv.getProperty(key),
            };
            fail('No video rejection from mpv. Player state $state');
          },
        );
      } finally {
        await mpv.setProperty('vd', videoDecoders);
      }
    }

    await rejectVideo();
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      if (await mpv.getProperty('hwdec') == 'no' &&
          await mpv.getProperty('video-format') == 'h264' &&
          await mpv.getProperty('current-tracks/sub/title') == 'Recovery') {
        break;
      }
    }
    final properties = {
      for (final key in [
        'hwdec',
        'hwdec-current',
        'vid',
        'video-format',
        'idle-active',
        'pause',
        'time-pos',
      ])
        key: await mpv.getProperty(key),
    };
    expect(
      properties['hwdec'],
      'no',
      reason: '$properties ${session.diagnostics}',
    );
    expect(
      properties['video-format'],
      'h264',
      reason: '$properties ${session.diagnostics}',
    );
    expect(properties['pause'], 'yes');
    if (androidTv) {
      expect(await mpv.getProperty('cache-pause-initial'), 'yes');
      expect(double.parse(await mpv.getProperty('cache-pause-wait')), 2.5);
    }
    expect(await mpv.getProperty('current-tracks/sub/title'), 'Recovery');
    expect(double.parse(properties['time-pos']!), closeTo(2, 0.5));
    expect(await mpv.getProperty('audio-codec-name'), 'truehd');
    expect(
      session.diagnostics.where((s) => s == 'mpv video retry hwdec=no'),
      hasLength(1),
    );
    final fallback = session.takeReport(leaving: true)!;
    expect(fallback.kind, ReportKind.recovered);
    expect(fallback.toEvent().tags, containsPair('fallback', 'software'));
    expect(fallback.toEvent().tags, containsPair('decoder', 'software'));
    expect(
      fallback.toEvent().contexts['playback_timing'],
      containsPair('opens', 2),
    );
    final recovered = fallback.toEvent().contexts['playback_attempt'] as Map;
    expect((recovered['retries'] as List).single['step'], 'software');
    expect(session.takeReport(leaving: true), isNull);
    await rejectVideo();
    for (var i = 0; i < 20 && session.error == null; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(session.error, isA<FormatException>());
    final failed = session.takeReport()!;
    expect(failed.kind, ReportKind.playback);
    expect(failed.toEvent().tags, containsPair('failure', 'video'));
    expect(failed.toEvent().tags, containsPair('decoder', 'software'));
    expect(session.takeReport(), isNull);
    expect(
      session.diagnostics.where((s) => s == 'mpv video retry hwdec=no'),
      hasLength(1),
    );
    expect(requests, hasLength(1));
    await session.seek(const Duration(seconds: 3));
    await mpv.setProperty('ad', 'ac3,aac,-');
    await session.open(position: const Duration(seconds: 3));
    await waitForCodec('ac3');
    expect(
      session.hasReport(leaving: true),
      isTrue,
      reason: 'Ready AC-3 fallback, ${requests.length} negotiations',
    );
    final audio = session.takeReport(leaving: true)!;
    expect(audio.kind, ReportKind.recovered);
    expect(audio.toEvent().tags, containsPair('fallback', 'alternateAudio'));
    expect(audio.toEvent().tags, containsPair('audio', 'ac3'));
    final audioAttempt = audio.toEvent().contexts['playback_attempt'] as Map;
    expect(audioAttempt['negotiations'], 2);
    expect((audioAttempt['retries'] as List).single['audio'], 'truehd');
    expect(audio.toEvent().tags, containsPair('failure', 'audio'));
    expect(await mpv.getProperty('hwdec'), policy);
    expect(requests, hasLength(3));
    expect(requests.last['EnableDirectPlay'], true);
    final original = session.audioTracks.singleWhere(
      (t) => t.codec == 'truehd',
    );
    await session.selectAudio(original);
    for (var i = 0; i < 60 && session.error == null; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(session.error, isA<FormatException>());
    expect(
      session.takeReport()!.toEvent().tags,
      containsPair('failure', 'audio'),
    );
    expect(requests, hasLength(3));
    expect(requests.every((r) => r['EnableTranscoding'] == false), true);
    await session.selectAudio(
      session.audioTracks.singleWhere((t) => t.codec == 'ac3'),
    );
    await waitForCodec('ac3');
    expect(session.transcode, false);

    // Reject AC-3 on an explicit track switch. The video continues, so a
    // stalled playhead alone cannot detect this lost audio output.
    await mpv.setProperty('ad', 'truehd,ac3,-');
    await session.open(position: const Duration(seconds: 1));
    await session.selectAudio(original);
    await waitForCodec('truehd');
    await mpv.setProperty('ad', 'truehd,-');
    await session.selectAudio(
      session.audioTracks.singleWhere((t) => t.codec == 'ac3'),
    );
    for (var i = 0; i < 50 && !session.hasReport(); i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(await mpv.getProperty('video-format'), 'h264');
    expect(await mpv.getProperty('audio-out-params/samplerate'), isEmpty);
    final silent = session.takeReport()!;
    expect(silent.kind, ReportKind.playback);
    expect(silent.toEvent().tags, containsPair('failure', 'audio'));
    expect(silent.toEvent().tags, containsPair('audio', 'ac3'));
    expect(session.takeReport(), isNull);
  });
}
