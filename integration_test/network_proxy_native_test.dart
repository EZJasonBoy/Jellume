import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/apple_tv.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/network_proxy.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/settings.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/static_media.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'only TVs use the saved proxy for negotiation, HLS, original and progress',
    (tester) async {
      final television = isAppleTv || await TvMode.detectAndroidTv();
      if (!isAppleTv) MediaKit.ensureInitialized();
      const fixturePort = int.fromEnvironment(
        'JELLUME_FIXTURE_PORT',
        defaultValue: 5277,
      );
      const fixture = 'http://127.0.0.1:$fixturePort';
      // Neither origin has a listener. Only this proxy can serve the two URLs.
      const server = Server(
        id: 'proxy-test',
        name: 'Synthetic',
        address: 'http://127.0.0.1:1/library',
        protocol: 'jellyfin',
        userId: 'u',
        userName: 'fixture',
        token: 'fixture-token',
        deviceId: 'fixture-device',
      );
      final proxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => proxy.close(force: true));
      final calls = <(Uri, String?, String?)>[];
      final progress = <String>{};
      final playlist = isAppleTv ? 'control.m3u8' : 'master.m3u8';
      final folder = isAppleTv ? 'tvos' : 'hls';
      proxy.listen((request) async {
        final uri = request.uri;
        calls.add((
          uri,
          request.headers.value('x-emby-token'),
          request.headers.value('authorization'),
        ));
        if (uri.path == '/library/Sessions/Playing/Progress') {
          final report =
              jsonDecode(await utf8.decoder.bind(request).join()) as Json;
          if ((report['PositionTicks'] as int) >= 22000000) {
            progress.add(report['PlaySessionId'] as String);
          }
        } else {
          await request.drain<void>();
        }
        if (uri.port == 2) {
          await proxyFixture(
            request,
            Uri.parse('$fixture/fixture/$folder/${uri.pathSegments.last}'),
          );
        } else {
          if (uri.path.endsWith('/PlaybackInfo')) {
            request.response.write(
              jsonEncode({
                'PlaySessionId': 'session-${calls.length}',
                'MediaSources': [
                  {
                    'Id': 'source',
                    'Container': 'mp4',
                    'SupportsDirectPlay': true,
                    'SupportsTranscoding': true,
                    'DefaultAudioStreamIndex': 1,
                    'TranscodingUrl':
                        'http://127.0.0.1:2/hls/$playlist?SegmentContainer=${isAppleTv ? "mp4" : "ts"}&AudioStreamIndex=1&VideoCodec=h264&AudioCodec=aac&AllowVideoStreamCopy=false',
                    'MediaStreams': [
                      {
                        'Type': 'Video',
                        'Index': 0,
                        'Codec': 'h264',
                        'Width': 1280,
                        'Height': 720,
                      },
                      {
                        'Type': 'Audio',
                        'Index': 1,
                        'Codec': 'aac',
                        'IsDefault': true,
                        'Channels': 2,
                      },
                    ],
                  },
                ],
              }),
            );
          } else if (uri.path.endsWith('/Users/u')) {
            request.response.write(
              '{"Policy":{"EnableVideoPlaybackTranscoding":true}}',
            );
          } else if (uri.path.endsWith('/stream')) {
            await proxyFixture(
              request,
              Uri.parse('$fixture/Videos/sample/stream'),
            );
          } else {
            request.response.write('{"Items":[]}');
          }
        }
        await request.response.close();
      });

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final saved = AppState(prefs, supportsNetworkProxy: television);
      const key = 'network.proxy.v1';
      final previous = await saved.secure.read(key: key);
      addTearDown(() async {
        AppNetwork.configure(NetworkProxy.off);
        await saved.secure.write(key: key, value: previous);
        saved.dispose();
      });
      final url = 'http://127.0.0.1:${proxy.port}';
      if (!television) {
        // Even an existing secure record must be inert on a phone or tablet.
        await saved.secure.write(
          key: key,
          value: jsonEncode(NetworkProxy.tryParse(url, enabled: true)),
        );
        await saved.load();
        expect(saved.networkProxy.matches(NetworkProxy.off), isTrue);
        final client = AppNetwork.client();
        addTearDown(client.close);
        await client.get(Uri.parse('$url/direct'));
        expect(calls.single.$1.isAbsolute, isFalse);
        await tester.pumpWidget(
          AppScope(
            state: saved,
            child: const MaterialApp(home: Scaffold(body: SettingsPage())),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('网络设置'));
        await tester.pumpAndSettle();
        final warning = find.text('HTTP 连接提醒');
        expect(warning, findsOneWidget);
        expect(find.text('代理类型'), findsNothing);
        expect(find.text('开启代理'), findsNothing);
        await tester.tap(warning);
        await tester.pumpAndSettle();
        expect(saved.flag(networkSetting), isTrue);
        expect(saved.networkProxy.matches(NetworkProxy.off), isTrue);
        return;
      }
      await saved.saveNetworkProxy(url, enabled: true);
      AppNetwork.configure(NetworkProxy.off);
      final app = AppState(prefs, supportsNetworkProxy: television);
      addTearDown(app.dispose);
      await app.load();
      expect(app.networkProxy.matches(saved.networkProxy), isTrue);
      app.servers = [server];
      await app.select(server);
      final session = PlaybackSession(
        app: app,
        server: server,
        appleTv: isAppleTv,
        androidTvDisplay: television && !isAppleTv
            ? const Size(1920, 1080)
            : null,
        videoConfiguration: const bool.fromEnvironment('HEADLESS_VIDEO_TEST')
            ? const VideoControllerConfiguration(vo: 'null')
            : null,
        item: MediaItem({
          'Id': 'demo',
          'Name': 'Synthetic',
          'Type': 'Movie',
          'MediaType': 'Video',
        }),
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await session.stop();
        session.dispose();
      });
      Future<void> video(Widget video) => tester.pumpWidget(
        Directionality(textDirection: TextDirection.ltr, child: video),
      );
      if (!isAppleTv) {
        await video(Video(controller: session.video, controls: null));
        final player = session.player.platform as NativePlayer;
        await player.setProperty('mute', 'yes');
        // Headless emulators may have no audio output to drive the clock.
        await player.setProperty('ao', 'null');
      }
      for (final rate in <int?>[5000000, null]) {
        final start = calls.length;
        await session.open(maxBitrate: rate, position: Duration.zero);
        if (isAppleTv) {
          await video(session.appleTvPlayer!.video(BoxFit.contain));
        }
        for (
          var i = 0;
          i < 150 &&
              session.error == null &&
              session.lastPosition.inMilliseconds < 2200;
          i++
        ) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(session.error, isNull, reason: session.diagnostics.join('\n'));
        expect(session.ready, isTrue);
        expect(
          session.lastPosition.inMilliseconds,
          greaterThanOrEqualTo(2200),
          reason:
              'rate=$rate, playing=${session.player.state.playing}, '
              'buffering=${session.player.state.buffering}, '
              'paths=${calls.map((c) => c.$1.path).toSet()}, '
              'diagnostics=${session.diagnostics}',
        );
        session.reportProgress();
        for (
          var i = 0;
          i < 50 && !progress.contains(session.playSessionId);
          i++
        ) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(progress, contains(session.playSessionId));
        final paths = calls.skip(start).map((call) => call.$1.path);
        expect(paths, contains('/library/Items/demo/PlaybackInfo'));
        expect(paths, contains('/library/Sessions/Playing'));
        if (rate != null) {
          expect(session.player.state.width, isAppleTv ? 640 : 320);
          expect(paths, contains('/hls/$playlist'));
          final segments = paths.where(
            (path) => path.endsWith(isAppleTv ? '.m4s' : '.ts'),
          );
          expect(segments.toSet().length, greaterThanOrEqualTo(2));
        } else {
          expect(session.player.state.width, 1280);
          expect(paths, contains('/library/Videos/demo/stream'));
        }
      }
      await session.stop();
      expect(progress, hasLength(2));
      expect(
        calls.where((c) => c.$1.path == '/library/Sessions/Playing/Stopped'),
        hasLength(2),
      );
      for (final (uri, token, auth) in calls) {
        expect(uri.isAbsolute, isTrue);
        expect(uri.host, '127.0.0.1');
        if (uri.port == 2) {
          expect(token, isNull);
          expect(auth, isNull);
          expect(uri.query, isNot(contains(server.token)));
        } else {
          expect(uri.port, 1);
          expect(uri.path, startsWith('/library/'));
          if (uri.path.endsWith('/PlaybackInfo')) {
            expect(token, server.token);
          }
        }
      }
    },
  );
}
