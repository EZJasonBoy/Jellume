import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/error_reports.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/player/player_page.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/settings.dart';
import 'package:jellume/ui/theme.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Use the isolated test package and reverse tcp:5277 to tool/fixture_server.cjs.
// Only the player and media transport use native I/O. Capture Sentry in memory.
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('slow Android TV start is silent and device opt-in only', (
    tester,
  ) async {
    expect(await TvMode.detectAndroidTv(), isTrue);
    MediaKit.ensureInitialized();
    const server = Server(
      id: 'fixture-private',
      name: 'fixture-private',
      address: 'http://127.0.0.1:5277/proxy',
      protocol: 'jellyfin',
      userId: 'fixture-user',
      userName: 'fixture-private',
      token: 'synthetic-token',
      deviceId: 'fixture-private',
    );
    final uploads = <Json>[];
    final cache = Directory.systemTemp.createTempSync('tv-stutter-');
    final reports = ErrorReports(
      cache: cache,
      device: 'Android TV',
      dsn: 'https://public@errors.invalid/42',
      client: () => MockClient((request) async {
        final bytes = request.bodyBytes;
        final data = bytes.first == 0x1f ? gzip.decode(bytes) : bytes;
        final event = jsonDecode(utf8.decode(data).split('\n')[2]) as Json;
        uploads.add(event);
        return http.Response(jsonEncode({'id': event['event_id']}), 200);
      }),
    )..setForeground(true);
    final app =
        AppState(await SharedPreferences.getInstance(), reports: reports)
          ..servers = [server]
          ..activeId = server.id
          ..settings = {...AppState.defaults, 'autoFullscreenOnPlay': false};
    final control = Uri.parse('http://127.0.0.1:5277/fixture/control');
    Future<void> delay(int ms, {int stallMediaMs = 0}) async {
      final response = await http.post(
        control,
        body: jsonEncode({
          'delayPlaybackInfo': ms,
          'stallMediaMs': stallMediaMs,
        }),
      );
      expect(response.statusCode, 200);
    }

    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await app.setSetting(AppState.stutterSetting, false);
      app.dispose();
      cache.deleteSync(recursive: true);
      await delay(0);
    });

    final item = await app.api(server).item('movie-0', RequestScope());
    final theme = tvTheme(createAppTheme(Colors.white, Brightness.dark));
    final nav = GlobalKey<NavigatorState>();
    final entry = FocusNode();
    addTearDown(entry.dispose);
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: TvMode(
          enabled: true,
          child: MaterialApp(
            theme: theme,
            navigatorKey: nav,
            home: Scaffold(
              body: Center(
                child: FilledButton(
                  focusNode: entry,
                  autofocus: true,
                  onPressed: () => nav.currentState!.pushNamed('/settings'),
                  child: const Text('播放'),
                ),
              ),
            ),
            routes: {
              '/settings': (_) => const SettingsDetail(group: 'playback'),
              '/player': (_) =>
                  PlayerPage(server: server, item: item, restart: true),
            },
          ),
        ),
      ),
    );

    Future<void> waitUntil(
      bool Function() condition,
      String stage, {
      int seconds = 25,
    }) async {
      for (var i = 0; i < seconds * 10 && !condition(); i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(condition(), isTrue, reason: stage);
    }

    await tester.pump(const Duration(milliseconds: 500));
    expect(entry.hasFocus, isTrue);
    await delay(6500, stallMediaMs: 7400);
    expect(reports.sampling.value, isFalse);

    if (const bool.fromEnvironment('DIAGNOSTIC_REMOTE')) {
      // External D-pad: open playback settings, move down to diagnostics,
      // enable the switch, and go back to the same trigger.
      debugPrint('DIAGNOSTIC_REMOTE_READY');
      await waitUntil(
        () => reports.sampling.value,
        'remote opt-in',
        seconds: 100,
      );
      await waitUntil(
        () => entry.hasFocus,
        'remote back and focus restoration',
      );
    } else {
      Future<void> key(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key, platform: 'android');
        await tester.pump(const Duration(milliseconds: 350));
      }

      await key(LogicalKeyboardKey.select);
      for (var i = 0; i < 6; i++) {
        await key(LogicalKeyboardKey.arrowDown);
      }
      expect(find.text('自动上报播放卡顿').hitTestable(), findsOneWidget);
      await key(LogicalKeyboardKey.select);
      await waitUntil(() => reports.sampling.value, 'D-pad opt-in');
      await tester.binding.handlePopRoute();
      await waitUntil(() => entry.hasFocus, 'back and focus restoration');
    }
    expect(find.byType(AlertDialog), findsNothing);
    expect(uploads, isEmpty);
    unawaited(nav.currentState!.pushNamed('/player'));
    await waitUntil(
      () => find.byType(PlayerPage).evaluate().isNotEmpty,
      'open after opt-in',
    );
    final next =
        (tester.state(find.byType(PlayerPage)) as dynamic).session
            as PlaybackSession;
    bool pending(Json event) => event['tags']['symptom'] == 'startupPending';
    bool slowStart(Json event) => event['tags']['symptom'] == 'slowStart';
    await waitUntil(() => uploads.any(pending), 'pending negotiation sample');
    final waiting = uploads.firstWhere(pending);
    expect(waiting['tags'], containsPair('phase', 'negotiation'));
    expect(
      waiting['contexts']['playback_attempt'],
      containsPair('negotiation_step', 'headers'),
    );
    expect(
      waiting['contexts']['playback_timing'],
      isNot(contains('first_progress_ms')),
    );
    expect(
      waiting['contexts']['android_playback'],
      contains('process_cpu_pct'),
    );
    await waitUntil(() => uploads.any(slowStart), 'completed startup sample');
    final event = uploads.firstWhere(slowStart);
    expect(event['tags'], containsPair('category', 'stutter'));
    final contexts = event['contexts'] as Json;
    final timing = contexts['playback_timing'] as Json;
    expect(timing['negotiation_ms'], greaterThanOrEqualTo(6300));
    expect(timing['first_progress_ms'], greaterThanOrEqualTo(6300));
    expect(
      contexts['playback_attempt'],
      containsPair('negotiation_type', 'json'),
    );
    expect(contexts['playback_attempt'], contains('negotiation_body_ms'));
    expect(contexts['media_relay'], contains('first_media_input_ms'));
    expect(contexts['media_relay'], contains('first_media_output_ms'));
    expect(contexts['android_playback'], contains('api'));
    expect(contexts['mpv'], contains('decoder_counter_available'));
    expect(contexts['mpv'], contains('output_counter_available'));
    expect(contexts['stutter_window'], contains('signals'));
    expect(contexts['android_playback'], isNot(contains('cpuMs')));
    bool mediaWait(Json event) =>
        const {'rebuffer', 'noProgress'}.contains(event['tags']['symptom']);
    await waitUntil(
      () => uploads.any(mediaWait),
      'upstream paused during playback',
    );
    final stalled = uploads.firstWhere(mediaWait);
    final stallFields = stalled['contexts'] as Json;
    final relay = stallFields['media_relay'] as Json;
    expect(relay['since_input_ms'], greaterThanOrEqualTo(1250));
    expect(relay['oldest_step'], 'body');
    expect(relay['oldest_resource'], 'media');
    expect(relay['unpaused_input_wait_ms'], greaterThanOrEqualTo(1000));
    final recent = stallFields['stutter_window']['recent'] as List;
    expect(recent.last['phase'], 'playback');
    expect(recent.last['oldest_step'], 'body');
    expect(recent.last['unpaused_input_wait_ms'], greaterThanOrEqualTo(1000));
    await waitUntil(
      () => next.player.state.position > const Duration(seconds: 5),
      'clock resumed after waiting for media',
    );
    bool resolved(Json event) =>
        event['contexts']['stutter_window']['resolved_symptom'] ==
        stalled['tags']['symptom'];
    await waitUntil(() => uploads.any(resolved), 'completed stall duration');
    final completion = uploads.firstWhere(resolved);
    final end = completion['contexts']['stutter_window'] as Json;
    final finalRelay = completion['contexts']['media_relay'] as Json;
    expect(completion['tags']['resolved_symptom'], stalled['tags']['symptom']);
    if (completion['tags']['symptom'] == 'stallResolved') {
      expect(completion['level'], 'info');
    }
    expect(finalRelay['max_input_gap_ms'], greaterThanOrEqualTo(6500));
    expect(end['resolved_ms'], greaterThanOrEqualTo(end['initial_ms'] as int));
    binding.reportData = {
      'decoder_counter_available': contexts['mpv']['decoder_counter_available'],
      'output_counter_available': contexts['mpv']['output_counter_available'],
      'negotiation_ms': timing['negotiation_ms'],
      'first_progress_ms': timing['first_progress_ms'],
      'first_media_input_ms': contexts['media_relay']['first_media_input_ms'],
      'first_media_output_ms': contexts['media_relay']['first_media_output_ms'],
      'mpv_read_ms': contexts['mpv']['read_ms'],
      'stall_signal': stalled['tags']['symptom'],
      'initial_stall_ms': end['initial_ms'],
      'resolved_stall_ms': end['resolved_ms'],
      'max_input_gap_ms': finalRelay['max_input_gap_ms'],
      'max_unpaused_input_gap_ms': finalRelay['max_unpaused_input_gap_ms'],
      'resolution_level': completion['level'],
      'since_input_ms': relay['since_input_ms'],
      'unpaused_input_wait_ms': relay['unpaused_input_wait_ms'],
      'output_pause_ms': relay['output_pause_ms'],
      'event_bytes': utf8.encode(jsonEncode(stalled)).length,
    };
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('发送报告'), findsNothing);
    expect(next.error, isNull);
    await next.player.pause();
    await tester.pump(const Duration(milliseconds: 600));
    final count = uploads.length;
    await tester.pump(const Duration(seconds: 4));
    expect(uploads, hasLength(count));
    // Switch off during another delayed negotiation. No late event from
    // either the paused player or the outstanding request should be sent.
    await delay(3350);
    final reopening = next.open();
    await tester.pump(const Duration(milliseconds: 400));
    await app.setSetting(AppState.stutterSetting, false);
    expect(reports.sampling.value, isFalse);
    await reopening;
    await waitUntil(
      () =>
          next.ready &&
          next.player.state.playing &&
          next.player.state.position > const Duration(seconds: 1),
      'playback after opt-out',
    );
    expect(uploads, hasLength(count));
    expect(find.byType(AlertDialog), findsNothing);
    await next.stop();
    expect(cache.listSync(recursive: true).whereType<File>(), isEmpty);
    for (final private in [
      '127.0.0.1',
      'fixture-',
      'movie-0',
      item.name,
      'synthetic-token',
      'api_key',
      'audio-pts',
      'time-pos',
      '/proxy',
    ]) {
      expect(jsonEncode(uploads), isNot(contains(private)));
    }
  });
}
