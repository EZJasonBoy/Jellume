import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/sync/trakt_coordinator.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../test/support/trakt_fixture.dart';

// Run the synthetic media server and forward its port for Android.
// Only Trakt is simulated. mpv and Jellyfin's session reporter run normally.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('mpv resumes, reports pause and stop, and ignores remote seeks', (
    tester,
  ) async {
    MediaKit.ensureInitialized();
    const port = int.fromEnvironment(
      'JELLUME_FIXTURE_PORT',
      defaultValue: 5277,
    );
    const root = 'http://127.0.0.1:$port';
    const server = Server(
      id: 'trakt-native',
      name: 'Sample',
      address: '$root/proxy',
      protocol: 'jellyfin',
      userId: 'fixture-user',
      userName: 'fixture',
      token: 'synthetic-token',
      deviceId: 'native-test',
    );
    final fixture = TraktFixture()..seed();
    fixture.playback.add(paused(fixture.now, 40, minutes: 1));
    final app = await fixture.app(enabled: false);
    app.servers = [server];
    await app.select(server);
    app.trakt.select();
    await app.trakt.configure(enabled: true);
    final raw = await app.api(server).item('movie-1', RequestScope());
    final item = MediaItem({
      ...raw.data,
      'ProviderIds': {'Tmdb': '101'},
    });
    final plan = await app.trakt.prepare(server, item, RequestScope());
    expect(plan?.position, const Duration(seconds: 24));
    final session = PlaybackSession(
      app: app,
      server: server,
      item: item,
      traktPlan: plan,
      videoConfiguration: const bool.fromEnvironment('HEADLESS_VIDEO_TEST')
          ? const VideoControllerConfiguration(vo: 'null')
          : null,
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await session.stop();
      session.dispose();
      app.dispose();
    });
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Video(controller: session.video, controls: null),
      ),
    );
    final mpv = session.player.platform as NativePlayer;
    await mpv.setProperty('mute', 'yes');
    if (Platform.isIOS) await mpv.setProperty('ao', 'null');

    Future<void> waitFor(String reason, bool Function() ready) async {
      for (var i = 0; i < 160 && !ready(); i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(
        ready(),
        isTrue,
        reason: '$reason, player error ${session.error?.runtimeType}',
      );
    }

    List<String> actions() =>
        fixture.scrobbles.map((r) => r.url.pathSegments.last).toList();
    await session.open();
    await waitFor(
      'video and first report',
      () =>
          session.ready &&
          session.hasValidPosition &&
          session.player.state.playing &&
          session.lastPosition.inSeconds >= 24 &&
          actions().isNotEmpty,
    );
    expect(session.lastPosition.inSeconds, lessThan(32));
    expect(actions().first, 'start');
    expect(
      number(jsonDecode(fixture.scrobbles.first.body)['progress']),
      closeTo(40, 4),
    );
    fixture.now = fixture.now.add(const Duration(seconds: 10));
    await session.player.pause();
    await waitFor('pause', () => actions().last == 'pause');
    final held = session.lastPosition;
    fixture.playback
      ..clear()
      ..add(paused(fixture.now, 85, minutes: 1));
    await app.trakt.sync();
    await tester.pump(const Duration(milliseconds: 350));
    expect((session.lastPosition - held).abs().inMilliseconds, lessThan(1000));
    fixture.now = fixture.now.add(const Duration(seconds: 10));
    await session.player.play();
    await waitFor('resume', () => actions().last == 'start');
    await session.seek(const Duration(seconds: 36));
    await waitFor('explicit seek', () => session.lastPosition.inSeconds >= 36);
    fixture.now = fixture.now.add(const Duration(seconds: 15));
    await session.stop();
    await app.trakt.drained;
    expect(actions(), ['start', 'pause', 'start', 'stop']);
    expect(
      number(jsonDecode(fixture.scrobbles.last.body)['progress']),
      closeTo(60, 5),
    );
    expect(app.trakt.pending, 0);
    final response = await http.get(Uri.parse('$root/fixture/events'));
    final events = objects(jsonDecode(response.body))
        .where((row) => row['itemId'] == 'movie-1' && row['method'] == 'POST');
    expect(events.any((row) => row['path'] == '/Sessions/Playing'), isTrue);
    final stopped = events.lastWhere(
      (row) => row['path'] == '/Sessions/Playing/Stopped',
    );
    expect(number(stopped['position']), closeTo(360000000, 30000000));
  });
}
