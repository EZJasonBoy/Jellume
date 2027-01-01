import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/core/subtitles.dart';
import 'package:jellume/player/apple_tv_player.dart';
import 'package:jellume/player/session.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/static_media.dart';

const _port = int.fromEnvironment('JELLUME_FIXTURE_PORT', defaultValue: 5279);
const _base = 'http://127.0.0.1:$_port/fixture';
const _capabilities = {
  'hevcHardware': true,
  'dolbyVision': true,
  'dolbyHls': true,
};

// The SDR simulator rejects a PQ-only playlist. Exercise the actual muxer,
// then use an AVC control for the layer, subtitles and playback clock.
class _SimulatorPlayer extends AppleTvPlayer {
  _SimulatorPlayer(PlayerConfiguration config) : super(configuration: config);

  @override
  Future<Json?> capabilities() async => _capabilities;

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    final media = playable as Media;
    final master = Uri.parse(media.uri);
    // An asynchronous player error can reopen the item during tester.pump.
    // Keep assertions that use Flutter's async guard on the test side.
    if (!master.path.endsWith('dolby.m3u8') ||
        !(await http.get(master)).body.contains('/db1p')) {
      throw StateError('Missing Dolby master');
    }
    final video = (await http.get(master.resolve('v0.m4s'))).bodyBytes;
    if (!latin1.decode(video).contains('\x7c\x01\x19')) {
      throw StateError('Missing RPU');
    }
    await setVolume(0);
    await super.open(
      Media('$_base/tvos/control.m3u8', start: media.start),
      play: play,
    );
  }
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // UIKit requests a semantics handle on its first platform view. Enable
  // semantics before taking the test baseline, as on tvOS.
  setUpAll(() => binding.platformDispatcher.semanticsEnabledTestValue = true);
  tearDownAll(binding.platformDispatcher.clearSemanticsEnabledTestValue);
  testWidgets(
    'iOS platform player keeps the HDR layer free of texture outputs',
    (tester) async {
      final player = AppleTvPlayer(configuration: const PlayerConfiguration());
      final records = <Map<Object?, Object?>>[];
      player.onDiagnostic = (_) {};
      player.onPlayerSnapshot = records.add;
      addTearDown(player.dispose);
      final caps = await player.capabilities();
      for (final key in _capabilities.keys) {
        expect(caps?[key], isA<bool>());
      }
      await player.setVolume(0);
      await player.open(Media('$_base/tvos/control.m3u8'));
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: player.video(BoxFit.contain),
        ),
      );
      for (
        var i = 0;
        i < 100 &&
            (records.isEmpty || player.state.position.inMilliseconds < 800);
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(records.single['available'], isTrue);
      expect(records.single['videoOutputs'], 0);
      expect(records.single['usesHDRMetadata'], true);
      expect(player.state.position.inMilliseconds, greaterThanOrEqualTo(800));
      expect(
        tester.getSize(find.byType(UiKitView)),
        tester.view.physicalSize / tester.view.devicePixelRatio,
      );
      expect(player.displayMatching, isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    semanticsEnabled: false,
  );

  testWidgets(
    'iOS MKV switches audio, preserves captions, then retries AAC and mpv once',
    (tester) async {
      MediaKit.ensureInitialized();
      final host = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var negotiations = 0;
      var sidecarRequests = 0;
      final lateSidecar = Completer<void>();
      final source = {
        'Id': 'version',
        'Container': 'mkv',
        'SupportsDirectPlay': true,
        'DefaultAudioStreamIndex': 1,
        'DefaultSubtitleStreamIndex': 3,
        'MediaStreams': [
          {
            'Index': 0,
            'Type': 'Video',
            'Codec': 'hevc',
            'DvProfile': 8,
            'DvBlSignalCompatibilityId': 1,
          },
          {'Index': 1, 'Type': 'Audio', 'Codec': 'truehd', 'Language': 'jpn'},
          {'Index': 2, 'Type': 'Audio', 'Codec': 'flac', 'Language': 'eng'},
          {'Index': 3, 'Type': 'Subtitle', 'Codec': 'srt', 'IsExternal': false},
          {'Index': 4, 'Type': 'Subtitle', 'Codec': 'pgs', 'IsExternal': false},
          {'Index': 5, 'Type': 'Subtitle', 'Codec': 'ass', 'IsExternal': false},
        ],
      };
      host.listen((request) async {
        try {
          if (request.uri.path == '/sidecar.srt') {
            if (++sidecarRequests == 1) await lateSidecar.future;
            request.response.write('1\n00:00:00,000 --> 00:00:06,000\nSIDE\n');
          } else if (request.uri.path.endsWith('/PlaybackInfo')) {
            negotiations++;
            final query =
                jsonDecode(await utf8.decoder.bind(request).join()) as Json;
            expect(query['AllowVideoStreamCopy'], isNot(false));
            request.response.headers.contentType = ContentType.json;
            request.response.write(
              jsonEncode({
                'PlaySessionId': 'session',
                'MediaSources': [source],
              }),
            );
          } else if (request.uri.path == '/Videos/test/stream') {
            await serveStaticFixture(
              request,
              Uri.parse('$_base/truehd/dolby-edit.mkv'),
            );
          } else {
            await request.drain<void>();
            request.response.statusCode = 204;
          }
          await request.response.close();
        } on IOException {
          // Cancelling an outstanding range when a new decoder opens is normal.
        }
      });
      final server = Server.fromJson({
        'id': 'ios-native',
        'protocol': 'jellyfin',
        'userId': 'test',
        'address': 'http://127.0.0.1:${host.port}',
        'token': 'synthetic',
      });
      final app = AppState(await SharedPreferences.getInstance())
        ..servers = [server]
        ..activeId = server.id
        ..settings = {
          ...AppState.defaults,
          'preferHwDecode': true,
          'rememberAudioTrack': false,
          'rememberSubtitle': false,
          'preferredSubtitleLanguage': 'auto',
        };
      final session = PlaybackSession(
        app: app,
        server: server,
        restart: true,
        item: MediaItem({
          'Id': 'test',
          'Type': 'Movie',
          'MediaSources': [source],
        }),
        appleTvPlayerFactory: _SimulatorPlayer.new,
      );
      final mpv = session.player.platform as NativePlayer;
      addTearDown(() async {
        if (!lateSidecar.isCompleted) lateSidecar.complete();
        await tester.pumpWidget(const SizedBox.shrink());
        await session.stop();
        session.dispose();
        await host.close(force: true);
        app.dispose();
      });
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: ListenableBuilder(
            listenable: session,
            builder: (context, _) =>
                session.applePlayer?.video(BoxFit.contain) ??
                Video(
                  controller: session.video,
                  controls: null,
                  pauseUponEnteringBackgroundMode: false,
                ),
          ),
        ),
      );
      await mpv.setProperty('ao', 'null');
      await mpv.setProperty('mute', 'yes');
      var received = false;
      session.cacheSpeed.addListener(() {
        if (session.cacheSpeed.value > 0) received = true;
      });
      Future<void> waitFor(bool Function() done) async {
        for (var i = 0; i < 120; i++) {
          await tester.pump(const Duration(milliseconds: 100));
          expect(session.error, isNull);
          if (done()) return;
        }
        fail(
          'Timed out waiting for the synthetic playback transition. '
          'Diagnostics: ${session.diagnostics}',
        );
      }

      await session.open();
      expect(session.error, isNull);
      expect(session.appleTvDolby?.audioPath, 'TrueHD → FLAC');
      await waitFor(
        () => received && session.lastPosition.inMilliseconds >= 550,
      );
      expect(session.audioTracks.map((t) => t.id), ['1', '2']);
      expect(session.reportBody()['AudioStreamIndex'], 1);
      expect(session.player.state.tracks.subtitle.map((s) => s.id), [
        'no',
        '1',
        '2',
        '3',
      ]);
      await session.player.pause();
      await session.selectSubtitle(session.player.state.tracks.subtitle.last);
      await session.adjustSubtitleDelay(100);
      await session.selectRate(1.25);
      await tester.pump(const Duration(milliseconds: 150));
      final checkpoint = session.lastPosition;
      await session.selectAudio(session.audioTracks.last);
      expect(session.error, isNull);
      expect(session.appleTvDolby?.channels, 2);
      expect(session.reportBody()['AudioStreamIndex'], 2);
      expect(session.reportBody()['SubtitleStreamIndex'], 5);
      expect(session.player.state.playing, isFalse);
      expect(session.player.state.rate, 1.25);
      expect(session.subtitleDelayMs, 100);
      expect(
        (session.lastPosition - checkpoint).abs().inMilliseconds,
        lessThan(350),
      );
      final pending = session.selectServerSubtitle(
        ServerSubtitle(
          index: 9,
          isExternal: true,
          title: 'SIDE',
          language: 'eng',
          uri: Uri.parse('http://127.0.0.1:${host.port}/sidecar.srt'),
        ),
      );
      await waitFor(() => sidecarRequests == 1);
      await session.selectAudio(session.audioTracks.first);
      expect(session.appleTvDolby?.audioPath, 'TrueHD → FLAC');
      await waitFor(() => session.selectedServerSubtitle == 9);
      expect(sidecarRequests, 2);
      await session.selectSubtitle(
        session.player.state.tracks.subtitle.singleWhere(
          (t) => t.codec == 'ass',
        ),
      );
      lateSidecar.complete();
      await pending;
      expect(session.reportBody()['SubtitleStreamIndex'], 5);
      final stale = session.applePlayer!.onTerminalError!;
      stale(null);
      await waitFor(
        () =>
            !session.loading &&
            session.appleTvDolby?.audioPath == 'TrueHD → AAC',
      );
      stale(null);
      await tester.pump(const Duration(milliseconds: 100));
      expect(session.reportBody()['SubtitleStreamIndex'], 5);
      expect(session.player.state.playing, isFalse);
      session.applePlayer!.onTerminalError!(null);
      await waitFor(() => session.applePlayer == null && !session.loading);
      expect(session.player.platform, same(mpv));
      expect(session.player.state.playing, isFalse);
      expect(negotiations, 1);
      expect(session.reportBody()['PlayMethod'], 'DirectPlay');
      await session.stop();
      expect(session.cacheSpeed.value, 0);
    },
    semanticsEnabled: false,
  );
}
