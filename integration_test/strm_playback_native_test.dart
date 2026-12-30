import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/apple_tv.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/network_proxy.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/static_media.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Emby STRM plays, seeks and reports the selected version on both routes',
    (tester) async {
      if (!isAppleTv) MediaKit.ensureInitialized();
      final androidTv = !isAppleTv && await TvMode.detectAndroidTv();
      const port = int.fromEnvironment(
        'JELLUME_FIXTURE_PORT',
        defaultValue: 5277,
      );
      final fixture = Uri.parse('http://127.0.0.1:$port/Videos/sample/stream');
      const server = Server(
        id: 'emby-fixture',
        name: 'Emby',
        address: 'http://192.168.1.27:8096/library/emby',
        protocol: 'emby',
        userId: 'u',
        userName: 'fixture',
        token: 'fixture-token',
        deviceId: 'fixture-device',
      );
      const source = {
        'Id': 'selected',
        'Container': 'mp4',
        'SupportsDirectPlay': true,
        'Protocol': 'Http',
        'IsRemote': true,
        'Path': 'http://192.168.1.27:8080/strm',
        'DefaultAudioStreamIndex': 1,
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
            'Channels': 2,
            'IsDefault': true,
          },
        ],
      };
      // No external service is involved. Bind the media API, link provider
      // and CDN to a single test proxy so all three requests are observable.
      final proxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      AppNetwork.configure(
        NetworkProxy.tryParse('http://127.0.0.1:${proxy.port}', enabled: true)!,
      );
      addTearDown(() async {
        AppNetwork.configure(NetworkProxy.off);
        await proxy.close(force: true);
      });
      final requests = <String>[];
      final progress = <Json>[];
      final agents = <String>{};
      final lookups = <(Uri, Json)>[];
      final streams = <(Uri, int)>[];
      var leaked = false;
      var blocked = false;
      var supportsStreaming = false;
      var serverUnavailable = false;
      var negotiations = 0;
      proxy.listen((req) async {
        final uri = req.uri;
        final path = uri.path;
        requests.add(path);
        final body = await utf8.decoder.bind(req).join();
        if (uri.port != 8096) {
          for (final name in [
            'x-emby-token',
            'x-emby-authorization',
            'authorization',
          ]) {
            if (req.headers.value(name) != null) leaked = true;
          }
          if (uri.query.contains(server.token)) leaked = true;
          agents.add(req.headers.value('user-agent')!);
          if (path == '/strm') {
            req.response.statusCode = blocked ? 403 : 302;
            if (!blocked) {
              req.response.headers.set(
                'location',
                'http://192.168.1.27:8081/cdn?sig=test',
              );
            }
          } else {
            await proxyFixture(req, fixture);
          }
        } else if (path.endsWith('/PlaybackInfo')) {
          final options = object(jsonDecode(body));
          lookups.add((uri, options));
          req.response.write(
            jsonEncode({
              'PlaySessionId': 'session-${++negotiations}',
              'MediaSources': [
                {
                  ...source,
                  'Id': 'other',
                  'Path': 'http://192.168.1.27:8080/wrong',
                },
                {
                  ...source,
                  if (supportsStreaming) 'SupportsDirectStream': true,
                },
              ],
            }),
          );
        } else if (path.endsWith('/stream')) {
          streams.add((uri, negotiations));
          if (serverUnavailable) {
            req.response.statusCode = 503;
          } else {
            await serveStaticFixture(req, fixture);
          }
        } else {
          if (path.endsWith('/Sessions/Playing/Progress')) {
            progress.add(object(jsonDecode(body)));
          }
          req.response.write('{"Items":[]}');
        }
        await req.response.close();
      });

      SharedPreferences.setMockInitialValues({});
      final app = AppState(await SharedPreferences.getInstance())
        ..servers = [server];
      addTearDown(app.dispose);
      await app.select(server);
      final session = PlaybackSession(
        app: app,
        server: server,
        appleTv: isAppleTv,
        androidTvDisplay: androidTv ? const Size(1920, 1080) : null,
        videoConfiguration: const bool.fromEnvironment('HEADLESS_VIDEO_TEST')
            ? const VideoControllerConfiguration(vo: 'null')
            : null,
        item: MediaItem({
          'Id': 'demo',
          'Name': 'Synthetic',
          'Type': 'Movie',
          'MediaType': 'Video',
          'MediaSources': [source],
        }),
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await session.stop();
        session.dispose();
      });
      Future<void> video(Widget child) => tester.pumpWidget(
        Directionality(textDirection: TextDirection.ltr, child: child),
      );
      if (!isAppleTv) {
        await video(Video(controller: session.video, controls: null));
        final native = session.player.platform as NativePlayer;
        await native.setProperty('mute', 'yes');
        await native.setProperty('ao', 'null');
      }
      Future<void> waitUntil(bool Function() success) async {
        for (var i = 0; i < 150 && session.error == null && !success(); i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(session.error, isNull, reason: session.diagnostics.join('\n'));
        expect(
          success(),
          isTrue,
          reason: '${session.lastPosition} ${requests.toSet()}',
        );
      }

      for (final (mode, deny, useServer, streaming, failServer) in [
        (StrmPlaybackMode.auto, false, false, false, false),
        (StrmPlaybackMode.auto, true, true, false, false),
        (StrmPlaybackMode.serverOnly, false, true, true, false),
        (StrmPlaybackMode.directOnly, false, false, true, false),
        if (androidTv) ...[
          (StrmPlaybackMode.auto, false, true, true, false),
          (StrmPlaybackMode.auto, false, false, true, true),
        ],
      ]) {
        blocked = deny;
        supportsStreaming = streaming;
        serverUnavailable = failServer;
        await app.setStrmPlaybackMode(server, mode);
        final start = requests.length;
        final previous = negotiations;
        await session.open(
          sourceId: 'selected',
          position: const Duration(seconds: 3),
        );
        if (isAppleTv) {
          await video(session.appleTvPlayer!.video(BoxFit.contain));
        }
        await waitUntil(() => session.lastPosition.inMilliseconds >= 4100);
        expect(session.ready, isTrue);
        expect(session.player.state.width, 1280);
        await session.seek(const Duration(seconds: 31));
        await waitUntil(() => session.lastPosition.inMilliseconds >= 32000);
        session.reportProgress();
        await waitUntil(
          () => progress.any(
            (p) =>
                p['PlaySessionId'] == session.playSessionId &&
                p['MediaSourceId'] == 'selected' &&
                p['PlayMethod'] == 'DirectPlay' &&
                number(p['PositionTicks']) >= 310000000,
          ),
        );
        final calls = requests.skip(start);
        expect(negotiations, previous + 1);
        expect(calls.contains('/strm'), !useServer || deny);
        expect(calls.contains('/cdn'), !useServer);
        const serverPath = '/library/emby/Videos/demo/stream';
        expect(calls.contains(serverPath), useServer || failServer);
        if (failServer) {
          expect(calls.where((p) => p == serverPath), hasLength(1));
        }
        if (deny) expect(calls.where((p) => p == '/strm'), hasLength(1));
      }
      // Detach the native video surface before the binding checks for leaks.
      await tester.pumpWidget(const SizedBox.shrink());
      await session.stop();
      expect(leaked, isFalse);
      expect(requests, isNot(contains('/wrong')));
      for (final (uri, options) in lookups) {
        expect(options['MediaSourceId'], 'selected');
        expect(options['EnableTranscoding'], isFalse);
        expect(uri.queryParameters['EnableDirectPlay'], 'true');
      }
      for (final (uri, index) in streams) {
        expect(uri.queryParameters['MediaSourceId'], 'selected');
        expect(uri.queryParameters['PlaySessionId'], 'session-$index');
      }
      expect(agents, {app.api(server).userAgent});
      expect(
        requests.where((p) => p.endsWith('/Sessions/Playing/Stopped')),
        hasLength(androidTv ? 6 : 4),
      );
    },
    semanticsEnabled: !isAppleTv,
  );
}
