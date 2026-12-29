import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/player/mpv_metrics.dart';
import 'package:jellume/player/playback_health.dart';
import 'package:jellume/player/playback_timing.dart';

void main() {
  late PlaybackHealth health;
  setUp(() => health = PlaybackHealth(start: 0));

  PlaybackSymptom? poll(
    int now, {
    bool loading = false,
    bool playing = true,
    bool buffering = false,
    bool recovering = false,
    bool videoPending = false,
    int? first = 400,
    int? position,
    double rate = 1,
    Map<String, String>? counters,
    int? buffer,
    ({int input, int output})? traffic,
  }) => health.sample(
    now: now,
    loading: loading,
    playing: playing,
    bufferingNow: buffering,
    recovering: recovering,
    videoPending: videoPending,
    firstProgress: first,
    positionMs: position ?? now,
    rate: rate,
    mpv: counters == null ? null : MpvMetrics.parse(counters),
    bufferAheadMs: buffer,
    traffic: traffic,
  );

  test('phase timings and first progress do not expose a resume position', () {
    var now = 0;
    final timing = PlaybackTiming(clock: () => now);
    now = 35;
    timing.enter(PlaybackPhase.negotiation);
    now = 3400;
    expect(timing.snapshot()['negotiation_ms'], 3365);
    timing.enter(PlaybackPhase.open);
    now = 3700;
    timing
      ..openedPlayer()
      ..playing(true)
      ..buffering(true)
      ..position(87654321);
    expect(timing.firstProgress, isNull);
    now = 4000;
    timing
      ..video()
      ..audio()
      ..buffering(false)
      ..position(87654321);
    expect(timing.firstProgress, isNull);
    now = 4040;
    timing
      ..position(87654361)
      ..enter(PlaybackPhase.playback);
    final fields = timing.snapshot();
    expect(fields['open_returned_at_ms'], 3700);
    expect(fields['buffer_ms'], 300);
    expect(fields['first_video_params_ms'], 4000);
    expect(fields['first_progress_ms'], 4040);
    expect(fields['open_ms'], 640);
    expect(fields.toString(), isNot(contains('876543')));
  });

  test(
    'slow start includes negotiation and fires before a hung open returns',
    () {
      for (var t = 1000; t < 5000; t += 1000) {
        expect(poll(t, loading: true, playing: false, first: null), isNull);
      }
      expect(
        poll(5000, loading: true, playing: false, first: null),
        PlaybackSymptom.startupPending,
      );
      expect(poll(6000, first: null, buffering: true), isNull);
      expect(poll(7000, first: 6500), PlaybackSymptom.slowStart);
      expect(health.window['signals'], 'slowStart');
    },
  );

  test('a finished slow start is distinct from a normal resume', () {
    expect(poll(4000, first: 3100), PlaybackSymptom.slowStart);
    expect(health.window['signals'], 'slowStart');
    health = PlaybackHealth(start: 12000, resumed: true);
    expect(
      poll(13000, first: 3100, counters: {'frame-drop-count': '91'}),
      isNull,
    );
    expect(poll(14000, counters: {'frame-drop-count': '92'}), isNull);
  });

  test('slow UI during load is included without blaming the decoder', () {
    health.frame(3000, 150000, 16667);
    expect(poll(1000, loading: true, first: null), isNull);
    expect(poll(3500, first: 3200), PlaybackSymptom.slowStart);
    expect(health.window['signals'], 'slowStart');
    final recent = health.window['recent'] as List;
    expect(recent.first['max_raster_ms'], 150);
  });

  test('an unavailable output must persist after a seek or a buffer wait', () {
    expect(MpvMetrics.parse({}).outputUnavailable, isFalse);
    expect(MpvMetrics.parse({'current-vo': 'null'}).outputUnavailable, isTrue);
    expect(MpvMetrics.parse({'vo-configured': 'no'}).outputUnavailable, isTrue);
    for (var i = 1; i <= 4; i++) {
      health.position(i * 1000, i * 1000);
      expect(poll(i * 1000, videoPending: true), isNull);
    }
    health
      ..seek(4200)
      ..position(4400, 20000)
      ..position(4600, 20100);
    expect(poll(5000, videoPending: true), isNull);
    expect(poll(6000, videoPending: true), isNull);
    health
      ..buffering(6200, true)
      ..buffering(6500, false);
    for (var i = 7; i <= 12; i++) {
      health.position(i * 1000, 20000 + i * 1000);
      expect(
        poll(i * 1000, videoPending: true),
        i == 12 ? PlaybackSymptom.videoPending : null,
      );
    }
    expect(health.window['video_pending_ms'], 5000);
  });

  test(
    'a pause clears waits, counters and late polls, including before startup',
    () {
      expect(poll(1000, playing: false, first: null), isNull);
      expect(poll(64000, playing: false, first: null), isNull);
      expect(poll(65000, first: 64500), isNull);
      health.buffering(65100, true);
      health.suspend(65200);
      expect(
        poll(97000, counters: {'decoder-frame-drop-count': '123'}),
        isNull,
      );
      expect(health.window, isEmpty);
    },
  );

  test('user seek and bursty remote seeks need progress after the jump', () {
    expect(poll(1000), isNull);
    health
      ..seek(1200)
      ..seek(1900)
      ..position(2100, 30000);
    expect(poll(3000, buffering: true), isNull);
    expect(poll(4000, buffering: true), isNull);
    health.position(4600, 30040);
    expect(poll(5000), PlaybackSymptom.slowSeek);
    expect(health.window['seek_ms'], 2700);
    expect(health.window['rebuffer_ms'], 0);
    expect(health.window['signals'], isNot(contains('noProgress')));
    expect(poll(6000), isNull);
  });

  test('sustained player buffering and short repeated waits are captured', () {
    poll(1000);
    health.buffering(1100, true);
    expect(poll(2000, buffering: true), isNull);
    expect(poll(3000, buffering: true), PlaybackSymptom.rebuffer);
    expect(health.window['rebuffer_ms'], 1900);
    expect(poll(4000, buffering: true), isNull);
    health = PlaybackHealth(start: 0);
    poll(1000);
    for (final t in [1100, 2100, 3100]) {
      health
        ..buffering(t, true)
        ..buffering(t + 320, false);
      expect(poll(t + 900), t == 3100 ? PlaybackSymptom.rebuffer : null);
    }
    expect(health.window['waits_30s'], 3);
  });

  test(
    'frozen playback with no buffering signal is reported and coalesced',
    () {
      poll(1000);
      health
        ..position(1100, 100)
        ..position(1200, 140);
      expect(poll(2000), isNull);
      expect(poll(3000), isNull);
      expect(poll(4000), PlaybackSymptom.noProgress);
      expect(health.window['no_progress_ms'], 2800);
      for (var t = 5000; t < 64000; t += 1000) {
        expect(poll(t), isNull);
      }
      expect(poll(64000), PlaybackSymptom.noProgress);
    },
  );

  test('slow movement accounts for the requested playback speed', () {
    for (final speed in [0.25, 1.0, 2.0]) {
      health = PlaybackHealth(start: 0);
      for (var n = 1; n <= 5; n++) {
        final position = 200 * n;
        health.position(n * 1000, position);
        final result = poll(n * 1000, position: position, rate: speed);
        expect(
          result,
          n == 5 && speed > 0.25 ? PlaybackSymptom.slowProgress : null,
        );
      }
    }
  });

  test('decoder and output drops use independent rolling deltas', () {
    expect(
      poll(
        1000,
        counters: {'decoder-frame-drop-count': '1', 'frame-drop-count': '0'},
      ),
      isNull,
    );
    expect(
      poll(
        2000,
        counters: {'decoder-frame-drop-count': '2', 'frame-drop-count': '0'},
      ),
      isNull,
    );
    expect(
      poll(
        3000,
        counters: {'decoder-frame-drop-count': '3', 'frame-drop-count': '0'},
      ),
      PlaybackSymptom.decoderDrops,
    );
    expect(health.window['decoder_drops_delta'], 1);
    expect(health.window['decoder_drops_10s'], 3);
    expect(health.window['output_drops_delta'], 0);
    health
      ..position(3150, 550)
      ..position(3500, 990);
    expect(
      poll(
        4000,
        counters: {'decoder-frame-drop-count': '0', 'frame-drop-count': '7'},
      ),
      PlaybackSymptom.outputDrops,
    );
    expect(health.window, isNot(contains('decoder_drops_delta')));
    expect(health.window['output_drops_delta'], 7);
    expect(poll(5000, counters: {'frame-drop-count': '11'}), isNull);
  });

  test('a seek, counter reset or missing data breaks the counter baseline', () {
    poll(1000, counters: {'frame-drop-count': '1'});
    health
      ..seek(1010)
      ..position(1120, 5000)
      ..position(1200, 5080);
    expect(poll(2000, counters: {'frame-drop-count': '140'}), isNull);
    expect(poll(3000, counters: {'frame-drop-count': '0'}), isNull);
    health.position(3300, 7100);
    expect(poll(4000, counters: {'frame-drop-count': ''}), isNull);
    expect(poll(5000, counters: {'frame-drop-count': '200'}), isNull);
  });

  test('sync, display delays and UI timing remain separate observations', () {
    expect(
      poll(1000, counters: {'avsync': '-.25', 'vo-delayed-frame-count': '3'}),
      PlaybackSymptom.presentationDelay,
    );
    expect(poll(2000, counters: {'avsync': '-.22'}), PlaybackSymptom.avDrift);
    for (var i = 0; i < 4; i++) {
      health.frame(5000, 32000, 16667);
    }
    expect(poll(3000), PlaybackSymptom.uiJank);
    expect(health.window['max_raster_ms'], 32);
    expect(health.window['max_build_ms'], 5);
    expect(health.window['signals'], 'uiJank');
    health
      ..position(3100, 3400)
      ..position(4900, 5200);
    expect(poll(5000), PlaybackSymptom.eventLoopLag);
  });

  test(
    'a running clock without video parameters and a long recovery are distinct',
    () {
      for (var i = 1; i <= 6; i++) {
        final t = i * 1000;
        health.position(t, t);
        expect(
          poll(t, videoPending: true),
          i == 6 ? PlaybackSymptom.videoPending : null,
        );
      }
      for (var i = 7; i <= 10; i++) {
        expect(
          poll(i * 1000, recovering: true, playing: false),
          i == 10 ? PlaybackSymptom.recovery : null,
        );
      }
      expect(poll(11000), isNull);
    },
  );

  test(
    'a rebuffer keeps a bounded trend, without exact position or byte offsets',
    () {
      for (var i = 1; i <= 9; i++) {
        final t = i * 1000;
        if (i < 7) health.position(t, 123456789 + t);
        final signal = poll(
          t,
          position: 123456789 + t,
          buffer: (7 - i) * 1000,
          traffic: (
            input: 9988776655 + i * 65536,
            output: 9988776655 + i * 32768,
          ),
          buffering: i >= 7,
        );
        if (i == 9) expect(signal, PlaybackSymptom.rebuffer);
      }
      final window = health.window;
      final trend = window['recent'] as List;
      expect(trend, hasLength(6));
      expect(trend.first['age_ms'], 5000);
      expect(trend.first['ahead_ms'], 3000);
      expect(trend.last['ahead_ms'], 0);
      expect(trend.last['relay_in_kib_s'], 64);
      expect(trend.last['relay_out_kib_s'], 32);
      expect(window.toString(), isNot(contains('998877')));
      expect(window.toString(), isNot(contains('12345')));
      final revision = health.revision;
      health.seek(9900);
      expect(health.revision, greaterThan(revision));
      expect(poll(12500), PlaybackSymptom.slowSeek);
      expect(health.window['recent'], hasLength(1));
      expect(
        (health.window['recent'] as List).single,
        isNot(contains('relay_in_kib_s')),
      );
    },
  );

  test(
    'mpv property errors, missing counters and untrusted strings stay unknown',
    () async {
      final metrics = await MpvMetrics.read(
        (name) async => switch (name) {
          'decoder-frame-drop-count' => throw StateError('private failure'),
          'frame-drop-count' => '-3',
          'mistimed-frame-count' => '6000000000',
          'avsync' => 'NaN',
          'display-fps' => 'Infinity',
          'container-fps' => '23.976',
          'demuxer-cache-state/underrun' => 'yes',
          'demuxer-cache-state/fw-bytes' => '12345678',
          'demuxer-cache-state/file-cache-bytes' => '99999999999999',
          'cache-on-disk' => 'no',
          'current-ao' => 'opensles',
          'video-bitrate' => '31567899',
          'audio-bitrate' => '330111',
          'demuxer-cache-duration' => '2.2',
          'hwdec-current' => 'mediacodec-copy',
          'paused-for-cache' => 'yes',
          _ => 'private-token',
        },
        current: () => true,
      );
      expect(metrics.snapshot(), {
        'decoder_counter_available': false,
        'output_counter_available': false,
        'cache_pause': true,
        'container_fps': 23.976,
        'cache_underrun': true,
        'forward_mib': 11,
        'cache_on_disk': false,
        'current-ao': 'opensles',
        'video_mbps': 32,
        'audio_kbps': 330,
        'demux_cache_ms': 2200,
        'hwdec-current': 'mediacodec-copy',
      });
      final pending = Completer<String>();
      var current = true;
      var reads = 0;
      final reading = MpvMetrics.read((name) {
        reads++;
        return pending.future;
      }, current: () => current);
      current = false;
      pending.complete('0');
      await reading;
      expect(reads, 1);
    },
  );
}
