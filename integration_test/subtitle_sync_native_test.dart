import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/player/player_page.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/player/subtitle_timing.dart';
import 'package:jellume/ui/components.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/static_media.dart';

String _timestamp(int ms) {
  String two(int value) => value.toString().padLeft(2, '0');
  return '${two(ms ~/ 3600000)}:${two(ms ~/ 60000 % 60)}:'
      '${two(ms ~/ 1000 % 60)},${(ms % 1000).toString().padLeft(3, '0')}';
}

// The short MKV supplies the playback clock. Simulate a full episode at the
// Jellyfin extraction endpoint, with two disjoint windows for the first cue.
({String reference, String target}) _dialogue() {
  final random = Random(5277);
  final reference = StringBuffer();
  final target = StringBuffer();
  var start = 4200;
  for (var i = 1; i <= 360; i++) {
    final end = start + (i == 1 ? 1600 : 800 + random.nextInt(130) * 10);
    void write(StringBuffer out, int delay, String speaker) {
      out.writeln(i);
      out.writeln(
        '${_timestamp(start + delay)} --> ${_timestamp(end + delay)}',
      );
      out.writeln('$speaker dialogue $i.');
      out.writeln();
    }

    write(reference, 0, 'Embedded');
    write(target, 2400, 'Imported');
    start = end + 2500 + random.nextInt(300) * 10;
  }
  return (reference: reference.toString(), target: target.toString());
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('preview, apply and undo alignment on a native subtitle track', (
    tester,
  ) async {
    MediaKit.ensureInitialized();
    const port = int.fromEnvironment(
      'JELLUME_FIXTURE_PORT',
      defaultValue: 5277,
    );
    final video = Uri.parse(
      'http://127.0.0.1:$port/proxy/Videos/subtitle-test/stream',
    );
    final dialogue = _dialogue();
    final host = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final server = Server(
      id: 'sync-native',
      name: 'Synthetic sync',
      address: 'http://127.0.0.1:${host.port}/proxy',
      protocol: 'jellyfin',
      userId: 'fixture',
      userName: 'fixture',
      token: 'synthetic-sync-token',
      deviceId: 'sync-native',
    );
    var extracted = false;
    host.listen((request) async {
      final path = request.uri.path;
      final response = request.response;
      await request.drain<void>();
      if (path.endsWith('/PlaybackInfo')) {
        response.headers.contentType = ContentType.json;
        response.write(
          jsonEncode({
            'PlaySessionId': 'sync-session',
            'MediaSources': [
              {
                'Id': 'sync-source',
                'SupportsDirectPlay': true,
                'DirectStreamUrl': video.toString(),
                'MediaStreams': [
                  {
                    'Type': 'Subtitle',
                    'Index': 2,
                    'IsExternal': false,
                    'IsTextSubtitleStream': true,
                    'Codec': 'subrip',
                    'Language': 'eng',
                    'DisplayTitle': 'Embedded English',
                    'DeliveryMethod': 'External',
                    'DeliveryUrl': '/Videos/sync-item/sync-source/Subtitles/2/0/Stream.srt',
                  },
                ],
              },
            ],
          }),
        );
      } else if (path.endsWith('/stream')) {
        await serveStaticFixture(request, video);
      } else if (path ==
          '/proxy/Videos/sync-item/sync-source/Subtitles/2/0/Stream.srt') {
        if (request.headers.value('x-emby-token') != server.token) {
          response.statusCode = HttpStatus.unauthorized;
        } else {
          extracted = true;
          response.headers.contentType = ContentType.text;
          response.write(dialogue.reference);
        }
      } else {
        response.statusCode = HttpStatus.noContent;
      }
      try {
        await response.close();
      } on SocketException {
        // mpv can close a range request on seek.
      }
    });

    final app = AppState(await SharedPreferences.getInstance())
      ..servers = [server]
      ..activeId = server.id
      ..settings = {...AppState.defaults, 'autoHideControlsSeconds': 0};
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await host.close(force: true);
      app.dispose();
    });
    final item = MediaItem({
      'Id': 'sync-item',
      'Name': 'Sync fixture',
      'Type': 'Movie',
    });
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => PlayerPage(server: server, item: item),
                    ),
                  ),
                  child: const Text('Play fixture'),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    Future<void> waitFor(bool Function() ready, String reason) async {
      for (var i = 0; i < 300; i++) {
        if (ready()) return;
        await tester.pump(const Duration(milliseconds: 100));
      }
      fail(reason);
    }

    Future<void> reveal(Finder control) async {
      await waitFor(
        () =>
            control.evaluate().length == 1 &&
            ModalRoute.of(tester.element(control))?.animation?.isCompleted ==
                true,
        'Missing control: $control',
      );
      await tester.ensureVisible(control);
      await tester.pump();
      expect(control.hitTestable(), findsOneWidget);
    }

    await tester.tap(find.text('Play fixture'));
    final playerPage = find.byType(PlayerPage);
    await waitFor(
      () => playerPage.evaluate().isNotEmpty,
      'Player did not open',
    );
    final dynamic page = tester.state(playerPage);
    await waitFor(() => page.session?.ready == true, 'Playback did not start');
    final session = page.session as PlaybackSession;
    await page.fullscreen();
    await session.player.pause();
    await waitFor(
      () =>
          !session.player.state.playing &&
          session.player.state.duration.inSeconds > 8,
      'Missing paused video',
    );
    await session.importSubtitle(
      'Late English',
      'eng',
      utf8.encode(dialogue.target),
    );
    await waitFor(() => session.syncTargets.length == 1, 'No imported target');
    expect(session.canUndoSync(0), isFalse);

    Future<void> checkCue(int ms, {required bool visible}) async {
      await session.seek(Duration(milliseconds: ms));
      await waitFor(() {
        final state = session.player.state;
        final text = state.subtitle.join().trim();
        return (state.position.inMilliseconds - ms).abs() < 250 &&
            (visible ? text == 'Imported dialogue 1.' : text.isEmpty);
      }, 'Expected visible=$visible at ${ms}ms');
    }

    await checkCue(7400, visible: true);
    await checkCue(5000, visible: false);
    page.subtitles();
    final timing = find.widgetWithText(ListTile, '字幕时间轴校准');
    await reveal(timing);
    await tester.tap(timing);
    final start = find.byKey(const ValueKey('subtitle-sync-start'));
    final apply = find.byKey(const ValueKey('subtitle-sync-apply'));
    final undo = find.byKey(const ValueKey('subtitle-sync-undo'));
    await reveal(start);
    await tester.tap(start);
    await reveal(apply);
    expect(extracted, isTrue);
    expect(session.canUndoSync(0), isFalse);
    expect(session.player.state.subtitle.join().trim(), isEmpty);

    await tester.tap(apply);
    await waitFor(() => session.canUndoSync(0), 'Sync was not applied');
    await checkCue(5000, visible: true);
    await checkCue(7400, visible: false);
    await reveal(undo);
    await tester.tap(undo);
    await waitFor(() => !session.canUndoSync(0), 'Sync was not reverted');
    await checkCue(7400, visible: true);
    await checkCue(5000, visible: false);
    expect(session.subtitleDelayMs, 0);

    final done = find.byTooltip('完成');
    await reveal(done);
    await tester.tap(done);
    await waitFor(
      () => find.byType(SubtitleTimingPanel).evaluate().isEmpty,
      'Timing panel did not close',
    );
    Navigator.of(tester.element(playerPage)).pop();
    await waitFor(() => page.menuOpen == false, 'Subtitle menu did not close');
    await page.exit();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
