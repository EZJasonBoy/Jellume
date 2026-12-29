import 'dart:convert';
import 'support/static_media.dart';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/player/session.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Run python3 tool/generate_pgs_fixture.py and node tool/fixture_server.cjs.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  int countBrightPixelsInPgsRegion(Uint8List bgra, int width, int height) {
    if (bgra.length < width * height * 4) return 0;
    var bright = 0;
    for (var y = 880; y < 960 && y < height; y++) {
      for (var x = 760; x < 1160 && x < width; x++) {
        final offset = (y * width + x) * 4;
        if (bgra[offset] > 200 &&
            bgra[offset + 1] > 200 &&
            bgra[offset + 2] > 200) {
          bright++;
        }
      }
    }
    return bright;
  }

  testWidgets('embedded PGSSUB renders natively via mpv without double-rendering SRT', (
    tester,
  ) async {
    MediaKit.ensureInitialized();
    const base =
        'http://127.0.0.1:${String.fromEnvironment('PGS_FIXTURE_PORT', defaultValue: '5277')}/fixture/pgs';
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
            'PlaySessionId': 'pgs-session-${requests.length}',
            'MediaSources': [
              {
                'Id': 'pgs-source',
                'SupportsDirectPlay': true,
                'SupportsDirectStream': true,
                'DirectStreamUrl': '$base/sample.mkv',
                'MediaStreams': [
                  {'Type': 'Video', 'Codec': 'h264', 'Index': 0},
                  {'Type': 'Audio', 'Codec': 'aac', 'Index': 1},
                  {
                    'Type': 'Subtitle',
                    'Codec': 'PGSSUB',
                    'Language': 'chi',
                    'DisplayTitle': 'Chinese Simplified (默认 PGSSUB)',
                    'DisplayLanguage': 'Chinese Simplified',
                    'IsDefault': true,
                    'IsExternal': false,
                    'IsTextSubtitleStream': false,
                    'SupportsExternalStream': false,
                    'Index': 2,
                  },
                  {
                    'Type': 'Subtitle',
                    'Codec': 'subrip',
                    'Language': 'eng',
                    'DisplayTitle': 'English (SRT)',
                    'IsDefault': false,
                    'IsExternal': false,
                    'IsTextSubtitleStream': true,
                    'Index': 3,
                  },
                ],
              },
            ],
          }),
        );
      } else if (request.uri.path == '/Videos/pgs-item/stream') {
        await serveStaticFixture(request, Uri.parse('$base/sample.mkv'));
      } else {
        await request.drain<void>();
        request.response.statusCode = 204;
      }
      await request.response.close();
    });

    final server = Server(
      id: 'pgs-native',
      name: 'test',
      address: 'http://127.0.0.1:${host.port}',
      protocol: 'jellyfin',
      userId: 'test',
      userName: 'test',
      token: 'test',
      deviceId: 'test',
    );
    final app = AppState(await SharedPreferences.getInstance())
      ..servers = [server]
      ..activeId = server.id;
    app.settings = {
      ...AppState.defaults,
      'rememberSubtitle': false,
      'preferredSubtitleLanguage': 'auto',
    };
    final session = PlaybackSession(
      app: app,
      server: server,
      item: MediaItem({'Id': 'pgs-item', 'Type': 'Movie'}),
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
    });

    final mpv = session.player.platform as NativePlayer;
    await mpv.setProperty('mute', 'yes');
    if (Platform.isIOS) await mpv.setProperty('ao', 'null');

    Future<void> waitUntil(
      Future<bool> Function() predicate,
      String description,
    ) async {
      for (var i = 0; i < 120; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        if (await predicate()) return;
      }
      fail(
        'Timed out waiting for $description; '
        'sid=${await mpv.getProperty("sid")}, '
        'codec=${await mpv.getProperty("current-tracks/sub/codec")}, '
        'sub-visibility=${await mpv.getProperty("sub-visibility")}, '
        'sub-text=${session.player.state.subtitle}, '
        'pos=${session.player.state.position}, '
        'error=${session.error}',
      );
    }

    await session.open();
    await waitUntil(() async => session.ready, 'session ready');

    // PlaybackInfo advertises embedded pgssub support for direct play.
    final profiles = objects(
      object(requests.single['DeviceProfile'])['SubtitleProfiles'],
    );
    expect(
      profiles.any((p) => p['Format'] == 'pgssub' && p['Method'] == 'Embed'),
      isTrue,
    );

    // Default embedded PGSSUB activates native mpv rendering automatically.
    await waitUntil(
      () async =>
          (await mpv.getProperty('current-tracks/sub/codec')) ==
              'hdmv_pgs_subtitle' &&
          (await mpv.getProperty('sub-visibility')) == 'yes' &&
          session.player.state.position >= const Duration(milliseconds: 500),
      'PGSSUB active with sub-visibility=yes',
    );
    expect(session.player.state.subtitle.join().trim(), isEmpty);

    var renderedPixels = 0;
    await waitUntil(() async {
      final raw = await session.player.screenshot(
        format: null,
        includeLibassSubtitles: true,
      );
      if (raw == null) return false;
      renderedPixels = countBrightPixelsInPgsRegion(raw, 1920, 1080);
      return renderedPixels > 20000;
    }, 'PGSSUB bitmap pixels rendered on video frame');
    expect(renderedPixels, greaterThan(20000));

    // Switching to embedded SRT turns off mpv sub-visibility and feeds SubtitleView.
    final srtTrack = session.player.state.tracks.subtitle.singleWhere(
      (t) => t.codec == 'subrip',
    );
    await session.selectSubtitle(srtTrack);
    await waitUntil(
      () async =>
          (await mpv.getProperty('sub-visibility')) == 'no' &&
          session.player.state.subtitle.join().contains('SYNTHETIC SRT'),
      'SRT active with sub-visibility=no and sub-text populated',
    );

    // Switching off subtitles keeps sub-visibility=no.
    await session.selectSubtitle(SubtitleTrack.no());
    await waitUntil(
      () async =>
          (await mpv.getProperty('sid')) == 'no' &&
          (await mpv.getProperty('sub-visibility')) == 'no',
      'subtitles disabled',
    );

    // Switching back to PGSSUB re-enables native mpv rendering.
    final pgsTrack = session.player.state.tracks.subtitle.singleWhere(
      (t) => t.codec == 'hdmv_pgs_subtitle',
    );
    await session.selectSubtitle(pgsTrack);
    await waitUntil(
      () async =>
          (await mpv.getProperty('current-tracks/sub/codec')) ==
              'hdmv_pgs_subtitle' &&
          (await mpv.getProperty('sub-visibility')) == 'yes',
      'PGSSUB re-enabled',
    );
    var reRenderedPixels = 0;
    await waitUntil(() async {
      final raw = await session.player.screenshot(
        format: null,
        includeLibassSubtitles: true,
      );
      if (raw == null) return false;
      reRenderedPixels = countBrightPixelsInPgsRegion(raw, 1920, 1080);
      return reRenderedPixels > 20000;
    }, 'PGSSUB bitmap re-rendered after switching back');
    expect(reRenderedPixels, greaterThan(20000));
  });
}
