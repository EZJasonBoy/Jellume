import 'dart:convert';
import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/apple_tv.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/player/battery.dart';
import 'package:jellume/player/player_page.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/settings.dart';
import 'package:jellume/ui/theme.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/static_media.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('mobile bitrate at first open, with TV presets isolated', (
    tester,
  ) async {
    final appleTv = isAppleTv;
    final television = appleTv || await TvMode.detectAndroidTv();
    if (!appleTv) MediaKit.ensureInitialized();
    if (!television || appleTv) await Glass.initialize();

    const fixturePort = int.fromEnvironment(
      'JELLUME_FIXTURE_PORT',
      defaultValue: 5277,
    );
    const mediaUrl = 'http://127.0.0.1:$fixturePort/Videos/sample/stream';
    final host = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final policies = <String, Json>{
      'allow': {
        'Policy': {'EnableVideoPlaybackTranscoding': true},
      },
      'deny': {
        'Policy': {'EnableVideoPlaybackTranscoding': false},
      },
      'missing': {},
    };
    final users = <String>[];
    final policyTokens = <String?>[];
    final attempts = <({String item, Json body, String? embyBitrate})>[];
    final hlsRequests = <String>{};
    final staticItems = <String>{};
    final recoveryRanges = <String?>[];
    final source = <String, dynamic>{
      'Id': 'source',
      'Name': 'Synthetic test source',
      'Container': 'mp4',
      'SupportsDirectPlay': true,
      'SupportsTranscoding': true,
      'TranscodingUrl': 'http://127.0.0.1:${host.port}/proxy/hls/master.m3u8',
      'MediaStreams': [
        {'Type': 'Video', 'Index': 0, 'Codec': 'h264'},
        {'Type': 'Audio', 'Index': 1, 'Codec': 'aac', 'IsDefault': true},
      ],
    };
    host.listen((request) async {
      final segments = request.uri.pathSegments;
      final userRequest =
          segments.length >= 2 && segments[segments.length - 2] == 'Users';
      if (userRequest) {
        final user = segments.last;
        users.add(request.uri.path);
        policyTokens.add(request.headers.value('x-emby-token'));
        if (user == 'failure') {
          request.response.statusCode = 503;
        } else {
          request.response.write(jsonEncode(policies[user]));
        }
      } else if (segments.last == 'PlaybackInfo') {
        final id = segments[segments.length - 2];
        attempts.add((
          item: id,
          body: jsonDecode(await utf8.decoder.bind(request).join()) as Json,
          embyBitrate: request.uri.queryParameters['MaxStreamingBitrate'],
        ));
        request.response.write(
          jsonEncode({
            'PlaySessionId': 'fixture-${attempts.length}',
            'MediaSources': [source],
          }),
        );
      } else if (request.uri.path.startsWith('/proxy/hls/')) {
        if (request.headers.value('x-emby-token') != 'token-allow') {
          request.response.statusCode = HttpStatus.unauthorized;
        } else {
          hlsRequests.add(segments.last);
          await proxyFixture(
            request,
            Uri.parse(
              'http://127.0.0.1:$fixturePort/fixture/hls/${segments.last}',
            ),
          );
        }
      } else if (segments.last == 'stream') {
        staticItems.add(segments[segments.length - 2]);
        if (segments[segments.length - 2] == 'unknown-network') {
          final range = request.headers.value('range');
          recoveryRanges.add(range);
          if (recoveryRanges.length == 1 && range == 'bytes=0-') {
            final client = HttpClient();
            try {
              final head = await (await client.headUrl(Uri.parse(mediaUrl)))
                  .close();
              final size = head.contentLength;
              await head.drain<void>();
              request.response
                ..statusCode = 206
                ..contentLength = size
                ..headers.set('content-range', 'bytes 0-${size - 1}/$size');
              final stalled = await request.response.detachSocket();
              addTearDown(stalled.destroy);
              await stalled.flush();
              // Leave this body idle longer than media_kit's default timeout.
              return;
            } finally {
              client.close(force: true);
            }
          }
        }
        await serveStaticFixture(request, Uri.parse(mediaUrl));
      } else {
        await request.drain<void>();
        request.response.statusCode = 204;
      }
      await request.response.close();
    });

    Server account(String user, {bool emby = false}) => Server(
      id: '${emby ? 'emby' : 'jellyfin'}-$user',
      name: user,
      address: 'http://127.0.0.1:${host.port}/proxy${emby ? '/emby' : ''}',
      protocol: emby ? 'emby' : 'jellyfin',
      userId: user,
      userName: user,
      token: 'token-$user',
      deviceId: 'preset-test',
    );

    const channel = MethodChannel('app.altriayu.jellume/playback_network');
    String? nativeTransport;
    if (!appleTv) {
      nativeTransport = await channel.invokeMethod<String>('activeTransport');
    }
    const expectedTransport = String.fromEnvironment(
      'JELLUME_EXPECT_TRANSPORT',
    );
    if (expectedTransport.isNotEmpty) {
      expect(nativeTransport, expectedTransport);
    }
    if (television) expect(nativeTransport, isNull);
    debugPrint('Native playback transport: ${nativeTransport ?? 'unknown'}');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    String? network = 'cellular';
    var snapshots = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      snapshots++;
      return call.method == 'activeTransport' ? network : null;
    });

    final app = AppState(await SharedPreferences.getInstance())
      ..settings = {
        ...AppState.defaults,
        forwardCacheSetting: 91,
        backCacheSetting: 43,
        defaultWifiBitrateSetting: 40000000,
        defaultCellularBitrateSetting: 5000000,
        'autoHideControlsSeconds': 0,
        'language': 'zh-Hans',
      };
    addTearDown(() async {
      messenger.setMockMethodCallHandler(channel, null);
      await tester.pumpWidget(const SizedBox.shrink());
      await host.close(force: true);
      app.dispose();
    });
    Widget shell(Widget child) => AppScope(
      state: app,
      child: TvMode(
        enabled: television,
        appleTv: appleTv,
        child: MaterialApp(
          theme: createAppTheme(const Color(0xff007aff), Brightness.dark),
          home: child,
        ),
      ),
    );
    MediaItem item(String id) => MediaItem({
      'Id': id,
      'Name': id,
      'Type': 'Episode',
      'MediaType': 'Video',
      'SeriesId': 'series',
      'MediaSources': [source],
    });

    dynamic page() => tester.state(find.byType(PlayerPage));
    PlaybackSession session() => page().session as PlaybackSession;

    Future<void> waitReady() async {
      for (
        var i = 0;
        i < 140 && !session().hasValidPosition && session().error == null;
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(session().error, isNull, reason: session().diagnostics.join('\n'));
      expect(session().hasValidPosition, isTrue);
      if (!appleTv) {
        final native = session().player.platform as NativePlayer;
        expect(
          await native.getProperty('demuxer-max-bytes'),
          '${91 * 1024 * 1024}',
        );
        expect(
          await native.getProperty('demuxer-max-back-bytes'),
          '${43 * 1024 * 1024}',
        );
      }
    }

    Future<void> start(
      Server server,
      MediaItem initial, {
      List<MediaItem> queue = const [],
    }) async {
      if (find.byType(PlayerPage).evaluate().isNotEmpty) await session().stop();
      app.servers = [server];
      await app.select(server);
      await tester.pumpWidget(
        shell(
          PlayerPage(
            key: ValueKey((server.id, initial.id)),
            server: server,
            item: initial,
            queue: queue,
            batteryDevice: const _NoBattery(),
          ),
        ),
      );
      await waitReady();
    }

    Future<void> expectQuality(String id, int? bitrate) async {
      final attempt = attempts.last;
      expect(attempt.item, id);
      expect(
        attempt.body['MaxStreamingBitrate'],
        bitrate ?? 2147483647,
        reason:
            'Platform ${defaultTargetPlatform.name}, native $nativeTransport, '
            'network $network, snapshots $snapshots, policy requests $users',
      );
      expect(attempt.body['EnableTranscoding'], bitrate != null);
      expect(session().bitrate, bitrate);
      expect(session().transcode, bitrate != null);
      if (bitrate == null) {
        for (var i = 0; i < 60 && !staticItems.contains(id); i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(staticItems, contains(id));
      }
      debugPrint('Verified fixture playback $id at ${bitrate ?? 'original'}');
    }

    if (television) {
      await tester.pumpWidget(shell(const SettingsDetail(group: 'playback')));
      await tester.pumpAndSettle();
      expect(find.text('默认码率'), findsNothing);
      await start(account('allow'), item('tv-original'));
      await expectQuality('tv-original', null);
      expect(snapshots, 0);
      expect(users, isEmpty);
      return;
    }

    if (expectedTransport.isNotEmpty) {
      messenger.setMockMethodCallHandler(channel, null);
      await start(account('allow'), item('native-network'));
      await expectQuality(
        'native-network',
        expectedTransport == 'cellular' ? 5000000 : 40000000,
      );
      expect(users, ['/proxy/Users/allow']);
      return;
    }

    final first = item('first');
    final next = item('next');
    await start(account('allow'), first, queue: [first, next]);
    expect(attempts, hasLength(1));
    await expectQuality('first', 5000000);
    expect(users, ['/proxy/Users/allow']);
    expect(policyTokens, ['token-allow']);
    expect(snapshots, 1);

    for (
      var i = 0;
      i < 100 && session().player.state.position.inMilliseconds < 2500;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(
      session().player.state.position.inMilliseconds,
      greaterThanOrEqualTo(2500),
    );
    expect(session().player.state.width, 320);
    expect(
      hlsRequests,
      containsAll(['master.m3u8', 'video.m3u8', 'seg0.ts', 'seg1.ts']),
    );
    final local = Uri.parse(
      await (session().player.platform as NativePlayer).getProperty('path'),
    );
    expect(local.host, '127.0.0.1');
    expect(local.port, isNot(anyOf(host.port, fixturePort)));
    expect(local.query, isEmpty);
    debugPrint('Verified native HLS relay across two segments');
    await session().player.pause();
    await tester.tap(find.byTooltip('更多播放设置'));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.ensureVisible(find.text('媒体版本与码率'));
    await tester.tap(find.text('媒体版本与码率'));
    await tester.pump(const Duration(milliseconds: 500));
    ListTile qualityRow(String text) => tester.widget<ListTile>(
      find.ancestor(of: find.text(text), matching: find.byType(ListTile)).first,
    );
    expect(
      (qualityRow('5 Mbps · 服务器转码').trailing as Icon).icon,
      CupertinoIcons.checkmark,
    );
    expect(qualityRow('原画 · 直接播放').trailing, isNull);

    network = 'wifi';
    await tester.tap(find.byTooltip('关闭').last);
    for (
      var i = 0;
      i < 15 && find.text('原画 · 直接播放').evaluate().isNotEmpty;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('原画 · 直接播放'), findsNothing);
    // Closing the quality picker returns to the parent playback menu.
    await tester.pump(const Duration(milliseconds: 500));
    if (find.text('媒体版本与码率').evaluate().isNotEmpty) {
      await tester.tap(find.byTooltip('关闭').last);
      await tester.pump(const Duration(milliseconds: 500));
    }
    debugPrint('Verified fixed bitrate menu selection');
    policies['allow'] = {
      'Policy': {'EnableVideoPlaybackTranscoding': false},
    };
    await session().retry();
    await waitReady();
    await expectQuality('first', null);
    expect(snapshots, 1);
    expect(users, hasLength(2));

    policies['allow'] = {
      'Policy': {'EnableVideoPlaybackTranscoding': true},
    };
    await tester.tap(find.byTooltip('下一个视频'));
    for (var i = 0; i < 60 && session().item.id != next.id; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(session().item.id, next.id);
    await waitReady();
    await expectQuality('next', 40000000);
    expect(snapshots, 2);

    await session().open(maxBitrate: 2000000);
    await waitReady();
    await expectQuality('next', 2000000);
    await session().open();
    await waitReady();
    await expectQuality('next', null);
    await session().retry();
    await waitReady();
    await expectQuality('next', null);
    expect(snapshots, 2);
    expect(users, hasLength(3));

    for (final user in ['deny', 'missing', 'failure']) {
      network = 'cellular';
      await start(account(user, emby: true), item(user));
      await expectQuality(user, null);
      expect(attempts.last.embyBitrate, '2147483647');
      expect(users.last, '/proxy/emby/Users/$user');
      expect(policyTokens.last, 'token-$user');
    }
    await start(account('allow', emby: true), item('emby-allowed'));
    await expectQuality('emby-allowed', 5000000);
    expect(attempts.last.embyBitrate, '5000000');
    expect(users.last, '/proxy/emby/Users/allow');

    network = null;
    final policyRequests = users.length;
    await start(account('allow'), item('unknown-network'));
    await expectQuality('unknown-network', null);
    expect(recoveryRanges, contains('bytes=0-524287'));
    final native = session().player.platform as NativePlayer;
    expect(double.parse(await native.getProperty('network-timeout')), 45);
    expect(users, hasLength(policyRequests));
  }, timeout: const Timeout(Duration(seconds: 80)));
}

class _NoBattery implements BatteryDevice {
  const _NoBattery();

  @override
  Stream<BatterySnapshot?> watch() => const Stream.empty();
}
