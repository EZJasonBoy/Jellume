import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/player/android_tv_start_log.dart';
import 'package:jellume/player/media_relay.dart';
import 'package:jellume/player/playback_diagnostics.dart';
import 'package:jellume/player/playback_timing.dart';
import 'package:jellume/player/relay_metrics.dart';

class _LongSample extends Fake implements MediaRelay, RelayStats {
  @override
  RelayStats get metrics => this;
  @override
  Null get strmRoute => null;
  @override
  int get sampledAtMs => 123456789012345;
  @override
  Map<String, Object> snapshot() => {
    for (final key in const [
      'active',
      'get',
      'first_request_ms',
      'first_headers_ms',
      'first_media_input_ms',
      'first_media_output_ms',
      'last_http',
      'range_retries',
      'redirects',
      'oldest_step_ms',
      'oldest_paused_ms',
      'unpaused_input_wait_ms',
      'max_headers_wait_ms',
      'max_input_gap_ms',
      'max_unpaused_input_gap_ms',
      'max_output_pause_ms',
      'max_forward_ms',
      'input_mib',
      'output_mib',
    ])
      key: sampledAtMs,
    'oldest_step': 'secret',
    'private': 'secret',
  };
}

void main() {
  const secret = 'https://server.invalid/private?api_key=secret';
  final lines = <String>[];
  late PlaybackDiagnostics diagnostic;
  late AndroidTvStartLog log;

  AndroidTvStartLog create(Future<String> Function(String) read) =>
      AndroidTvStartLog(
        diagnostic,
        state: () => (
          playing: true,
          buffering: false,
          surface: true,
          startupTargetMs: 2500,
          kibPerSecond: 7880,
        ),
        read: read,
        write: lines.add,
      );

  setUp(() {
    lines.clear();
    diagnostic = PlaybackDiagnostics();
    log = create(
      (key) async => switch (key) {
        'paused-for-cache' => 'yes',
        'demuxer-cache-duration' => '1.751',
        'hwdec-current' => 'mediacodec',
        _ => secret,
      },
    );
  });

  testWidgets('distinguishes negotiation, media input, mpv and clock advance', (
    tester,
  ) async {
    log.start();
    diagnostic.timing.enter(PlaybackPhase.negotiation);
    diagnostic.beginNegotiation();
    await tester.pump(const Duration(seconds: 3));
    expect(lines.last, contains('phase=negotiation'));
    expect(lines.last, isNot(contains('cache_pause')));
    diagnostic.negotiationHeaders(200);
    diagnostic.negotiationResponse({
      'PlaySessionId': secret,
      'MediaSources': [
        {'Id': secret, 'Path': secret, 'Name': secret, 'Bitrate': 50300000},
      ],
    }, secret);
    diagnostic.resumeRequested = true;
    diagnostic.timing
      ..enter(PlaybackPhase.open)
      ..openedPlayer()
      ..enter(PlaybackPhase.playback);
    await tester.pump(const Duration(seconds: 3));
    expect(lines.last, contains('phase=playback'));
    expect(lines.last, contains('negotiation_http=200'));
    expect(lines.last, contains('source_mbps=50'));
    expect(lines.last, contains('cache_pause=true'));
    expect(lines.last, contains('demux_cache_ms=1751'));
    expect(lines.last, contains('hwdec-current=mediacodec'));
    expect(lines.last, contains('resume=true'));
    diagnostic.timing
      ..position(1453678)
      ..position(1453778);
    log.advanced();
    log.advanced();
    await tester.pump(const Duration(minutes: 1));
    expect(lines, hasLength(4));
    expect(lines.last, contains('event=progress'));
    diagnostic.timing.video();
    log.videoReady();
    expect(lines.last, contains('event=late_video_params'));
    expect(lines.join(), isNot(contains('1453678')));
    expect(lines.join(), isNot(contains('1453778')));
    expect(lines.join(), isNot(contains('secret')));
    log.dispose();
  });

  testWidgets('silent clock freezes are bounded and omit the user position', (
    tester,
  ) async {
    log.start();
    diagnostic.timing.enter(PlaybackPhase.open);
    log.advanced();
    const stopped = Duration(milliseconds: 1256789);
    for (var i = 0; i < 4; i++) {
      log.sampleClock(stopped);
    }
    log.sampleClock(null);
    for (var i = 0; i < 4; i++) {
      log.sampleClock(stopped);
    }
    expect(lines, hasLength(2));
    for (var i = 0; i < 12; i++) {
      log.sampleClock(stopped);
    }
    await tester.pump();
    expect(lines, hasLength(3));
    expect(lines.last, contains('event=no_progress'));
    log.sampleClock(stopped + const Duration(milliseconds: 100));
    expect(lines.last, contains('event=wait_end'));
    expect(lines.join(), isNot(contains('1256789')));
    log.dispose();
  });

  testWidgets('logcat chunks preserve complete fields and one sample time', (
    tester,
  ) async {
    log.start();
    log.relay = _LongSample();
    diagnostic
      ..beginNegotiation()
      ..negotiationHeaders(200)
      ..negotiationResponse({'MediaSources': <Object>[]}, null)
      ..resumeRequested = true
      ..requestedTranscode = false
      ..initialPrebuffer = true;
    diagnostic.timing.enter(PlaybackPhase.open);
    await tester.pump(const Duration(seconds: 3));
    expect(lines.last, contains('event=detail sample=pending'));
    expect(lines.last, contains('hwdec-current=mediacodec'));
    final stamps = lines
        .skip(1)
        .map((line) => RegExp(r'elapsed_ms=\d+').firstMatch(line)![0]);
    expect(stamps.toSet(), hasLength(1));
    expect(lines.every((line) => line.length <= 900), isTrue);
    expect(lines.join(), isNot(contains('secret')));
    log.dispose();
  });

  testWidgets('stale native sample and later requests cannot outlive a stop', (
    tester,
  ) async {
    final result = Completer<String>();
    log = create((_) => result.future)..start();
    diagnostic.timing.enter(PlaybackPhase.open);
    await tester.pump(const Duration(seconds: 3));
    log.dispose(failed: true);
    result.complete(secret);
    await tester.pump(const Duration(minutes: 2));
    expect(lines, hasLength(2));
    expect(lines.last, contains('event=failed'));
  });

  test('relay publishes the first output and the completed gap on resume', () {
    var now = 0;
    final stats = RelayMetrics(() => now);
    final samples = <Map<String, Object>>[];
    stats.onOutputResumed = () => samples.add(stats.snapshot());
    final read = stats.begin(
      get: true,
      playlist: false,
      hls: false,
      current: () => true,
    );
    read.connecting(true);
    read.connected();
    read.headers(206, range: true);
    for (final at in [25, 55, 120, 7520, 7530]) {
      now = at;
      read.input(16);
      read.output(16);
    }
    read.finish();
    expect(samples, hasLength(2));
    expect(samples.first['first_media_output_ms'], 25);
    expect(samples.last['max_unpaused_input_gap_ms'], 7400);
    expect(samples.last['since_output_ms'], 0);
  });

  testWidgets('limits persistent waits and ignores momentary buffering', (
    tester,
  ) async {
    log.start();
    for (var i = 0; i < 70; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(lines.where((s) => s.contains('event=pending')), hasLength(6));
    log.advanced();
    log.buffering(true);
    log.buffering(false);
    for (var i = 0; i < 8; i++) {
      log.buffering(true);
      await tester.pump(const Duration(seconds: 2));
      log.buffering(false);
    }
    expect(lines.where((s) => s.contains('event=waiting')), hasLength(4));
    expect(lines.where((s) => s.contains('event=wait_end')), hasLength(4));
    log.dispose();
  });

  test(
    'logs each HTTP exchange once without range offsets or response text',
    () {
      var now = 0;
      final stats = RelayMetrics(() => now, onOpening: log.opening);
      final read = stats.begin(
        get: true,
        playlist: false,
        hls: false,
        current: () => true,
      );
      read.connecting(true, requestedRange: 'bytes=0-');
      now += 5;
      read.connected();
      now += 2040;
      read.headers(302, range: true, contentType: secret);
      read.redirect(true);
      read.connecting(true, requestedRange: 'bytes=987654321-');
      now += 3;
      read.connected();
      now += 100;
      read.headers(206, range: true, tail: true);
      now += 7010;
      read.input(1);
      read.input(247);
      expect(lines, hasLength(2));
      expect(lines.first, contains('connect_ms=5 headers_ms=2040 http=302'));
      expect(lines.last, contains('range=tail'));
      expect(lines.last, contains('headers_ms=100 body_ms=7010 http=206'));
      for (var i = 0; i < 12; i++) {
        read.connecting(true, requestedRange: 'bytes=987654321-987654322');
        read.connected();
        read.headers(206, range: true);
        read.input(2);
      }
      read.finish();
      expect(lines, hasLength(8));
      expect(lines.join(), isNot(contains('987654321')));
      expect(lines.join(), isNot(contains('secret')));
      log.dispose();
    },
  );
}
