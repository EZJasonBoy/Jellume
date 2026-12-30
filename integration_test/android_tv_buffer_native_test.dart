import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/player/session.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Run unchanged on both revisions against tool/tv_buffer_fixture.py. This
// isolates buffering from the emulator's rendering and audio device limits.
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Android TV original video under controlled network stalls', (
    tester,
  ) async {
    MediaKit.ensureInitialized();
    const port = int.fromEnvironment(
      'JELLUME_FIXTURE_PORT',
      defaultValue: 5277,
    );
    const server = Server(
      id: 'fixture',
      name: 'fixture',
      address: 'http://10.0.2.2:$port',
      protocol: 'emby',
      userId: 'u',
      userName: 'test',
      token: 'fixture',
      deviceId: 'fixture',
    );
    SharedPreferences.setMockInitialValues({});
    final app = AppState(await SharedPreferences.getInstance())
      ..servers = [server]
      ..activeId = server.id;
    addTearDown(app.dispose);
    final results = <Json>[];
    const cases = String.fromEnvironment(
      'BUFFER_CASES',
      defaultValue: 'steady,short,long,outage,stuck,repeat,slow,ui',
    );
    const render = bool.fromEnvironment('BUFFER_RENDER');
    const complete = bool.fromEnvironment('BUFFER_COMPLETE');
    for (final scenario in cases.split(',')) {
      final session = PlaybackSession(
        app: app,
        server: server,
        restart: true,
        androidTvDisplay: const Size(1920, 1080),
        videoConfiguration: const VideoControllerConfiguration(
          vo: render ? 'gpu' : 'null',
          hwdec: 'no',
        ),
        item: MediaItem({
          'Id': scenario,
          'Name': 'Synthetic',
          'Type': 'Movie',
          'MediaType': 'Video',
        }),
      );
      try {
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Video(controller: session.video, controls: null),
          ),
        );
        final native = session.player.platform as NativePlayer;
        await native.setProperty('ao', 'null');
        await native.setProperty('mute', 'yes');
        if (render) {
          debugPrintSynchronously(
            'TV_BUFFER_BEGIN ms=${DateTime.now().millisecondsSinceEpoch}',
          );
        }
        final clock = Stopwatch()..start();
        final startup = const {
          'headers',
          'resume',
          'negotiation',
          'body',
        }.contains(scenario);
        final offset = scenario == 'resume' ? 8000 : 0;
        await session.open(position: Duration(milliseconds: offset));
        expect(session.error, isNull);
        var first = 0, pauses = 0, pausedMs = 0;
        int? zeroSpeedMs;
        var blocked = false;
        int? waitAt;
        final trace = <Json>[];
        var last = -500;
        final limit = complete
            ? 90000
            : startup
            ? 32000
            : scenario.startsWith('late')
            ? 23000
            : 16000;
        while (clock.elapsedMilliseconds < limit) {
          await tester.pump(const Duration(milliseconds: 100));
          expect(session.error, isNull);
          final position = session.player.state.position.inMilliseconds;
          final waiting = await native.getProperty('paused-for-cache') == 'yes';
          final now = clock.elapsedMilliseconds;
          if (position >= offset + 100 && first == 0 && !waiting) first = now;
          if (first != 0 && waiting) {
            if (waitAt == null) {
              waitAt = now;
              pauses++;
            }
            if (session.cacheSpeed.value == 0 && zeroSpeedMs == null) {
              zeroSpeedMs = now - waitAt;
            }
          } else if (waitAt != null) {
            pausedMs += now - waitAt;
            waitAt = null;
          }
          if (now - last >= 500) {
            last = now;
            trace.add({
              'wall_ms': now,
              'position_ms': position,
              'waiting': waiting,
              'ahead_s': await native.getProperty('demuxer-cache-duration'),
              'wait_s': await native.getProperty('cache-pause-wait'),
              'speed_bytes_s': session.cacheSpeed.value,
              'cache_secs': await native.getProperty('cache-secs'),
            });
          }
          if (complete &&
              (position >= 23000 || session.player.state.completed)) {
            break;
          }
          if (!complete && startup && first > 0 && position >= offset + 4100) {
            break;
          }
          if (scenario == 'ui' && !blocked && position > 1000) {
            // Synthetic UI contention. The upstream runs on the host. Use
            // clock progress, not pause counts, during this sampling gap.
            blocked = true;
            sleep(const Duration(seconds: 5));
          }
        }
        if (waitAt != null) pausedMs += clock.elapsedMilliseconds - waitAt;
        final result = {
          'case': scenario,
          'wall_ms': clock.elapsedMilliseconds,
          'start_ms': first,
          'rebuffer_count': pauses,
          'rebuffer_ms': pausedMs,
          'position_ms': session.player.state.position.inMilliseconds,
          'zero_speed_ms': zeroSpeedMs,
          'width': session.player.state.width,
          'decoder': await native.getProperty('hwdec-current'),
          'output': await native.getProperty('current-vo'),
          'configured': await native.getProperty('vo-configured'),
        };
        debugPrint('TV_BUFFER $result');
        results.add({...result, 'samples': trace});
        expect(first, greaterThan(0));
        if (render) {
          expect(result['output'], 'gpu');
          expect(result['configured'], 'yes');
        }
        if (complete) {
          expect(
            session.player.state.completed ||
                session.player.state.position.inMilliseconds >= 23000,
            isTrue,
          );
        } else {
          expect(
            session.player.state.position.inMilliseconds,
            greaterThanOrEqualTo(offset + 4000),
          );
        }
        if (scenario == 'steady') expect(pauses, 0);
      } finally {
        // Release the video output before the emulator destroys its texture.
        if (render) await session.player.stop();
        await tester.pumpWidget(const SizedBox.shrink());
        await session.stop();
        session.dispose();
      }
    }
    binding.reportData = {'runs': results};
  }, timeout: const Timeout(Duration(minutes: 6)));
}
