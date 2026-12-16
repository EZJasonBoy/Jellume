import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/apple_tv.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/sync/trakt_coordinator.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../test/support/trakt_fixture.dart';

// Run the synthetic media server and forward its port for Android.
// The player and session reporter use their normal native paths.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('native playback resumes across servers with missing runtimes', (
    tester,
  ) async {
    if (!isAppleTv) MediaKit.ensureInitialized();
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
    final duration = item.duration;
    final start = duration * .4;
    final seekTo = duration >= const Duration(minutes: 5)
        ? const Duration(minutes: 2)
        : const Duration(seconds: 36);
    fixture.playback.add(paused(fixture.now, 40, minutes: duration.inMinutes));
    final plan = await app.trakt.prepare(server, item, RequestScope());
    expect(plan?.position, start);
    Future<void> open(PlaybackSession session) async {
      final tv = session.appleTvPlayer;
      if (tv == null) {
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Video(
              key: ObjectKey(session),
              controller: session.video,
              controls: null,
            ),
          ),
        );
        final mpv = session.player.platform as NativePlayer;
        await mpv.setProperty('mute', 'yes');
        if (Platform.isIOS) await mpv.setProperty('ao', 'null');
      } else {
        await session.player.setVolume(0);
      }
      await session.open();
      expect(session.error, isNull);
      if (tv != null) {
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: tv.video(BoxFit.contain),
          ),
        );
      }
    }

    final session = PlaybackSession(
      app: app,
      server: server,
      item: item,
      appleTv: isAppleTv,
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
    await open(session);
    await waitFor(
      'video and first report',
      () =>
          session.ready &&
          session.hasValidPosition &&
          session.player.state.playing &&
          session.lastPosition.inSeconds >= start.inSeconds &&
          actions().isNotEmpty,
    );
    expect(session.lastPosition.inSeconds, lessThan(start.inSeconds + 8));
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
      ..add(paused(fixture.now, 85, minutes: duration.inMinutes));
    await app.trakt.sync();
    await tester.pump(const Duration(milliseconds: 350));
    expect((session.lastPosition - held).abs().inMilliseconds, lessThan(1000));
    fixture.now = fixture.now.add(const Duration(seconds: 10));
    await session.player.play();
    await waitFor('resume', () => actions().last == 'start');
    await session.seek(seekTo);
    await waitFor(
      'explicit seek',
      () => (session.lastPosition - seekTo).abs().inSeconds < 3,
    );
    fixture.now = fixture.now.add(const Duration(seconds: 15));
    await session.stop();
    await app.trakt.drained;
    expect(actions(), ['start', 'pause', 'start', 'stop']);
    expect(
      number(jsonDecode(fixture.scrobbles.last.body)['progress']),
      closeTo(
        100 * seekTo.inSeconds / duration.inSeconds,
        300 / duration.inSeconds,
      ),
    );
    expect(app.trakt.pending, 0);
    final response = await http.get(Uri.parse('$root/fixture/events'));
    final events = objects(jsonDecode(response.body))
        .where((row) => row['itemId'] == 'movie-1' && row['method'] == 'POST');
    expect(events.any((row) => row['path'] == '/Sessions/Playing'), isTrue);
    final stopped = events.lastWhere(
      (row) => row['path'] == '/Sessions/Playing/Stopped',
    );
    expect(
      number(stopped['position']),
      closeTo(seekTo.inMicroseconds * 10, 30000000),
    );

    // The second server has the same movie, but neither the detail nor
    // PlaybackInfo describes the runtime. Only the native player knows it.
    final posted = number(jsonDecode(fixture.scrobbles.last.body)['progress']);
    const secondPort = int.fromEnvironment(
      'JELLUME_SECOND_FIXTURE_PORT',
      defaultValue: port,
    );
    const secondRoot = 'http://127.0.0.1:$secondPort';
    Future<void> omitRuntime(String? id) async {
      final result = await http.post(
        Uri.parse('$secondRoot/fixture/control'),
        body: jsonEncode({'missingRuntimeFor': id}),
      );
      expect(result.statusCode, 200);
    }

    addTearDown(() => omitRuntime(null));
    final second = Server.fromJson({
      ...server.toJson(),
      'id': 'trakt-native-emby',
      'protocol': 'emby',
      'address': '$secondRoot/proxy',
      'remoteServerId': 'other-instance',
    });
    app.servers.add(second);
    await app.select(second);
    await app.trakt.configure(enabled: true);
    for (final differentCut in [false, true]) {
      final id = differentCut ? 'movie-3' : 'movie-2';
      final tmdb = differentCut ? 303 : 101;
      final factor = differentCut ? 2 : 1;
      final expected = differentCut ? const Duration(seconds: 20) : seekTo;
      final writes = actions().length;
      fixture.playback
        ..clear()
        ..add(
          paused(
            fixture.now,
            posted,
            tmdb: tmdb,
            minutes: duration.inMinutes * factor,
          ),
        );
      await omitRuntime(id);
      final page = RequestScope();
      final detail = await app.api(second).item(id, page);
      expect(detail.positionTicks, 0);
      expect(detail.ticks, 0);
      final copy = MediaItem({
        ...detail.data,
        'ProviderIds': {'Tmdb': tmdb.toString()},
        'UserData': {
          'PlaybackPositionTicks': 200000000,
          'LastPlayedDate': fixture.now
              .subtract(const Duration(minutes: 8))
              .toIso8601String(),
        },
      });
      final next = await app.trakt.prepare(second, copy, page);
      expect(next?.needsRuntime, isTrue);
      expect(
        next?.position.inMilliseconds,
        closeTo(seekTo.inMilliseconds * factor, 3000 * factor),
      );
      expect(
        app.current(second, copy).positionTicks,
        closeTo(number(stopped['position']) * factor, 10000000),
      );
      final resumed = PlaybackSession(
        app: app,
        server: second,
        item: copy,
        appleTv: isAppleTv,
        traktPlan: next,
        videoConfiguration: const bool.fromEnvironment('HEADLESS_VIDEO_TEST')
            ? const VideoControllerConfiguration(vo: 'null')
            : null,
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await resumed.stop();
        resumed.dispose();
      });
      await open(resumed);
      expect(resumed.source?['RunTimeTicks'], isNull);
      await waitFor(
        'second server started at the saved position (differentCut=$differentCut)',
        () =>
            resumed.ready &&
            resumed.hasValidPosition &&
            resumed.player.state.playing &&
            (resumed.player.state.position - expected).abs().inSeconds < 5 &&
            (resumed.lastPosition - expected).abs().inSeconds < 5 &&
            (differentCut || actions().last == 'start'),
      );
      // A startup seek can briefly be reported and then overwritten by the
      // decoder's initial position. Check the actual playhead again.
      await tester.pump(const Duration(milliseconds: 650));
      expect(
        (resumed.player.state.position - expected).abs().inSeconds,
        lessThan(5),
      );
      await resumed.stop();
      await app.trakt.drained;
      expect(
        actions().skip(writes),
        differentCut ? <String>[] : ['start', 'stop'],
      );
      final secondLog = await http.get(Uri.parse('$secondRoot/fixture/events'));
      final started = objects(jsonDecode(secondLog.body)).lastWhere(
        (row) => row['itemId'] == id && row['path'] == '/Sessions/Playing',
      );
      expect(
        number(started['position']),
        closeTo(expected.inMicroseconds * 10, 30000000),
      );
    }
  });
}
