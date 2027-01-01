import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/player/apple_tv_player.dart';
import 'package:jellume/player/media_relay.dart';
import 'package:jellume/player/playback_fields.dart';
import 'package:jellume/player/relay_metrics.dart';
import 'package:jellume/player/tv_disk_cache.dart';
import 'package:media_kit/media_kit.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const port = int.fromEnvironment('JELLUME_FIXTURE_PORT', defaultValue: 5279);

  test('tvOS bundle contains the OpenType subtitle font used by libass', () async {
    final app = File(Platform.resolvedExecutable).parent;
    final font = File(
      '${app.path}/SubtitleResources/Fonts/NotoSansSC-Regular.otf',
    );
    // Check the installed resource, including that it is not a Git LFS pointer.
    expect(
      await font.openRead(0, 4).expand((bytes) => bytes).toList(),
      ascii.encode('OTTO'),
    );
  });

  testWidgets(
    'AVPlayer diagnoses item failures and plays compatible fMP4 HLS',
    (tester) async {
      // Serve only tool/generate_tvos_fixture.py output on simulator loopback.
      const uhd = bool.fromEnvironment('TVOS_UHD_FIXTURE');
      const folder = uhd ? 'tvos-uhd' : 'tvos';
      const base = 'http://127.0.0.1:$port/fixture/$folder';
      final player = AppleTvPlayer(configuration: const PlayerConfiguration());
      final records = <String>[];
      player.onDiagnostic = records.add;
      final projected = <Map<String, Object>>[];
      player.onPlayerSnapshot = (data) => projected.add(avPlayerFields(data));
      addTearDown(player.dispose);

      final caps = await player.capabilities();
      expect(caps?['hevcHardware'], isA<bool>());
      debugPrint('Synthetic AVPlayer capabilities: $caps');
      await expectLater(
        player.open(Media('$base/missing.m3u8?api_key=diagnostic-test')),
        throwsFormatException,
      );
      final failure = records.singleWhere(
        (line) => line.contains('open-failed'),
      );
      expect(failure, isNot(contains('diagnostic-test')));
      expect(failure, isNot(contains('127.0.0.1')));
      final snapshot =
          jsonDecode(failure.substring(failure.indexOf('{'))) as Map;
      expect(snapshot['available'], true);
      expect(snapshot['itemError'], isNotEmpty);
      expect(projected.single, contains('itemError'));
      expect(projected.single, isNot(contains('positionSeconds')));
      expect(projected.single.toString(), isNot(contains('diagnostic-test')));

      final hdrOutput = caps?['hevcHardware'] == true && caps?['hdr10'] == true;
      final playlist = hdrOutput ? 'master.m3u8' : 'control.m3u8';
      await player.open(
        Media('$base/$playlist', start: const Duration(seconds: 2)),
      );
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: player.video(BoxFit.contain),
        ),
      );
      final deadline = DateTime.now().add(const Duration(seconds: 12));
      while (player.state.position < const Duration(seconds: 3) &&
          DateTime.now().isBefore(deadline)) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(
        player.state.position,
        greaterThanOrEqualTo(const Duration(seconds: 3)),
      );
      expect(player.state.width, hdrOutput && uhd ? 3840 : 640);
      expect(player.state.height, hdrOutput && uhd ? 2160 : 360);
      final ready = records.firstWhere(
        (line) => line.startsWith('AVPlayer ready '),
      );
      final active = jsonDecode(ready.substring(ready.indexOf('{'))) as Map;
      expect(active['available'], true);
      // An 8-bit video output attached to the AVPlayerLayer item can
      // disable Dolby Vision even if the app removes it a moment later.
      expect(active['videoOutputs'], 0);
      expect(active['usesHDRMetadata'], true);
      expect(
        tester.getSize(find.byType(UiKitView)),
        tester.view.physicalSize / tester.view.devicePixelRatio,
      );
      await player.pause();
      final directory = await Directory.systemTemp.createTemp('timing-test');
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/timing.srt');
      await file.writeAsString(
        '1\n00:00:00,000 --> 00:00:10,000\nNOW\n\n2\n00:00:10,000 --> 00:00:20,000\nLATER\n',
      );
      await player.setSubtitleTrack(SubtitleTrack.uri(file.uri.toString()));
      await tester.pump();
      expect(find.text('NOW'), findsOneWidget);
      await player.setSubtitleDelay(const Duration(seconds: 10));
      await tester.pump();
      expect(find.text('NOW'), findsNothing);
      await player.setSubtitleDelay(const Duration(seconds: -10));
      await tester.pump();
      expect(find.text('LATER'), findsOneWidget);
      await player.setSubtitleDelay(Duration.zero);
      await tester.pump();
      expect(find.text('NOW'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await player.stop();
    },
    semanticsEnabled: false,
  );
  testWidgets('local libmpv opens MKV and selects an embedded TrueHD track', (
    tester,
  ) async {
    const address = 'http://127.0.0.1:$port';
    final api = MediaApi(
      Server.fromJson({
        'id': 'fixture',
        'userId': 'fixture',
        'address': address,
      }),
    );
    final cache = await TvDiskCache.prepare(512, 96);
    expect(cache, isNotNull);
    final clock = Stopwatch()..start();
    final metrics = RelayMetrics(() => clock.elapsedMilliseconds);
    final relay = MediaRelay.local(
      api,
      Uri.parse('$address/fixture/truehd/sample.mkv'),
      {'Container': 'mkv'},
      cache: cache,
      metrics: metrics,
    );
    addTearDown(relay.close);
    final url = await relay.open();
    final player = AppleTvPlayer(configuration: const PlayerConfiguration())
      ..useLocalDecoder = true
      ..forwardCacheMiB = TvDiskCache.ramForward
      ..backCacheMiB = TvDiskCache.ramBack;
    addTearDown(player.dispose);
    await player.open(
      Media(url.toString(), start: const Duration(seconds: 2)),
      play: false,
    );
    await player.setSubtitleDelay(const Duration(milliseconds: -100));
    await player.setSubtitleDelay(const Duration(milliseconds: 100));
    await player.setSubtitleDelay(Duration.zero);
    expect(cache!.storedBytes, greaterThan(0));
    expect(metrics.bytes.output, greaterThan(0));
    final fields = metrics.snapshot();
    expect(fields, contains('first_media_output_ms'));
    expect(fields, contains('first_media_input_ms'));
    expect(fields.toString(), isNot(contains('127.0.0.1')));
    expect(player.localAudioTracks.keys, containsAll([1, 2]));
    await player.setAudioTrack(player.localAudioTracks[1]!);
    // A platform view uses logical screen coordinates, independent of the
    // file's pixel size and of whether mpv letterboxes or crops the picture.
    const viewport = Size(640, 400);
    for (final fit in [BoxFit.contain, BoxFit.cover, BoxFit.contain]) {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: SizedBox.fromSize(size: viewport, child: player.video(fit)),
          ),
        ),
      );
      expect(tester.getSize(find.byType(UiKitView)), viewport);
    }
    await player.play();
    final deadline = DateTime.now().add(const Duration(seconds: 12));
    while (player.state.position < const Duration(seconds: 3) &&
        DateTime.now().isBefore(deadline)) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(
      player.state.position,
      greaterThanOrEqualTo(const Duration(seconds: 3)),
    );
    expect(player.state.width, 160);
    await player.pause();
    await player.seek(const Duration(seconds: 10));
    await tester.pump(const Duration(milliseconds: 600));
    expect(player.state.position.inSeconds, greaterThanOrEqualTo(9));
    expect(player.state.playing, false);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
