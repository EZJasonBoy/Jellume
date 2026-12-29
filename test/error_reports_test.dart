import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:jellume/core/diagnostic_report.dart';
import 'package:jellume/core/error_reports.dart';
import 'package:jellume/core/http_transport.dart';
import 'package:jellume/player/mpv_metrics.dart';
import 'package:jellume/player/playback_diagnostics.dart';
import 'package:jellume/player/playback_fields.dart';
import 'package:jellume/player/playback_health.dart';
import 'package:jellume/player/playback_timing.dart';
import 'package:media_kit/media_kit.dart';

const _dsn = 'https://public@errors.invalid/42';
const _private = 'private-name?api_key=private-token';
final _stack = StackTrace.fromString(
  '#0      Player.open (package:jellume/player/session.dart:17:42)\n'
  '#1      helper (file:///Users/private-name/media.dart:23:1)\n'
  '#2      run (dart:async/zone.dart:1:2)\n',
);

class _Transport extends http.BaseClient {
  final requests = <http.BaseRequest>[];
  final events = <Map<String, dynamic>>[];
  int status = 200;
  void Function()? onClose;
  Completer<void>? hold;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request);
    final raw = await request.finalize().toBytes();
    final bytes = raw.first == 0x1f ? gzip.decode(raw) : raw;
    final lines = const LineSplitter().convert(utf8.decode(bytes));
    expect(jsonDecode(lines[1])['type'], 'event');
    final event = jsonDecode(lines[2]) as Map<String, dynamic>;
    events.add(event);
    await hold?.future;
    if (status == 0) throw const SocketException(_private);
    return http.StreamedResponse(
      Stream.value(utf8.encode(jsonEncode({'id': event['event_id']}))),
      status,
    );
  }

  @override
  void close() => onClose?.call();
}

DiagnosticReport _playback([Object? error = const ApiException(403)]) =>
    (PlaybackDiagnostics()
          ..backend = PlaybackBackend.mpv
          ..decoder = DecoderMode.software
          ..stack = _stack)
        .take(
          device: 'Android TV',
          error: error,
          source: {
            'Id': _private,
            'Path': _private,
            'Container': 'mkv',
            'MediaStreams': [
              {'Type': 'Video', 'Codec': 'AV1', 'Width': 3840, 'Height': 2160},
              {'Type': 'Audio', 'Codec': _private},
            ],
          },
          transcode: false,
          stopped: false,
        )!;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory cache;
  late _Transport transport;
  ErrorReports start([String dsn = _dsn]) => ErrorReports(
    cache: cache,
    device: 'Android TV',
    dsn: dsn,
    client: () => transport,
  );

  List<File> files() =>
      cache.listSync(recursive: true).whereType<File>().toList();

  setUp(() {
    cache = Directory.systemTemp.createTempSync('jellume-reports-');
    transport = _Transport();
  });
  tearDown(() => cache.deleteSync(recursive: true));

  DiagnosticReport stutter([
    PlaybackSymptom symptom = PlaybackSymptom.decoderDrops,
  ]) =>
      (PlaybackDiagnostics()
            ..backend = PlaybackBackend.mpv
            ..observeDecoder('mediacodec-copy'))
          .stutter(
            symptom: symptom,
            source: {
              'Path': _private,
              'Id': _private,
              'Container': 'mkv',
              'MediaStreams': [
                {
                  'Type': 'Video',
                  'Title': _private,
                  'Codec': 'hevc',
                  'Profile': _private,
                },
              ],
            },
            audioTrackId: _private,
            transcode: false,
            contexts: {
              'mpv': MpvMetrics.parse({
                'decoder-frame-drop-count': '7',
                'frame-drop-count': '0',
                'current-vo': _private,
                'path': _private,
              }).snapshot(),
            },
          );

  test(
    'a late Android probe cannot turn pending negotiation into active playback',
    () {
      final diagnostic = PlaybackDiagnostics()..beginNegotiation();
      diagnostic.timing.enter(PlaybackPhase.negotiation);
      final snapshot = diagnostic.captureStutter(
        symptom: PlaybackSymptom.startupPending,
        source: null,
        audioTrackId: null,
        transcode: false,
        contexts: const {},
      );
      final beforeReply = DateTime.now().toUtc();
      diagnostic
        ..negotiationHeaders(200)
        ..backend = PlaybackBackend.mpv
        ..recordFallback(PlaybackRecovery.software)
        ..timing.enter(PlaybackPhase.playback);
      final environment = AndroidPlaybackEnvironment()
        ..update({'link': 'wifi', 'name': _private}, 500);
      final event = snapshot.report(environment: environment).toEvent();
      expect(event.tags, containsPair('phase', 'negotiation'));
      expect(event.tags, containsPair('backend', 'negotiation'));
      expect(
        event.contexts['playback_attempt'],
        isNot(contains('negotiation_http')),
      );
      expect(event.contexts['playback_attempt'], isNot(contains('retries')));
      expect(event.contexts['android_playback'], {'link': 'wifi'});
      expect(event.timestamp!.isAfter(beforeReply), isFalse);
    },
  );

  test('a pre-session lookup failure has no previous player or media data', () {
    final preparation = PlaybackPreparation()..details.start();
    final failure = preparation.failureReport(
      'Android TV',
      const ApiException(404),
      _stack,
    )!;
    expect(failure.kind, ReportKind.playback);
    expect(failure.toEvent().tags, containsPair('phase', 'episodeLookup'));
    expect(failure.toEvent().tags, containsPair('backend', 'preparation'));
    expect(failure.toEvent().tags, containsPair('http', '404'));
    expect(failure.toEvent().contexts, isNot(contains('media_source')));
    expect(failure.toEvent().contexts, isNot(contains('player_state')));
    expect(preparation.phase, isNull);
    preparation.resumeCheck.start();
    expect(
      preparation.failureReport('Android TV', const Cancelled(), _stack),
      isNull,
    );
    expect(preparation.phase, isNull);
  });

  test('only continuously opted-in visible preparation can report', () async {
    final reports = start()..setForeground(true);
    final stopped = PlaybackPreparation()..details.start();
    expect(stopped.watchStartup(reports, current: () => true), isNull);
    reports.setStutterReports(true);
    stopped.watchStartup(reports, current: () => true);
    reports.setForeground(false);
    reports.setForeground(true);
    final hidden = PlaybackPreparation()..details.start();
    final cancelHidden = hidden.watchStartup(reports, current: () => false);
    final pre = PlaybackPreparation()..details.start();
    final done = Completer<void>();
    transport.onClose = done.complete;
    final cancelActive = pre.watchStartup(reports, current: () => true);
    try {
      await done.future.timeout(const Duration(seconds: 8));
      expect(stopped.pendingReportedAt, isNull);
      expect(hidden.pendingReportedAt, isNull);
      expect(pre.pendingReportedAt, isNotNull);
      final event = transport.events.single;
      expect(event['tags']['phase'], 'episodeLookup');
      expect(event['tags']['symptom'], 'startupPending');
      expect(files(), isEmpty);
    } finally {
      cancelHidden?.call();
      cancelActive?.call();
    }
  });

  test('a denied preset does not masquerade as a failed media negotiation', () {
    final diagnostic = PlaybackDiagnostics()
      ..bitratePreset(5000000, error: const ApiException(403))
      ..beginNegotiation()
      ..requestedTranscode = false
      ..negotiationHeaders(200)
      ..backend = PlaybackBackend.mpv;
    final event = diagnostic
        .take(
          device: 'iOS',
          error: const SocketException(_private),
          source: null,
          transcode: false,
          stopped: true,
        )!
        .toEvent();
    expect(event.tags, containsPair('failure', 'connection'));
    expect(event.tags, containsPair('delivery', 'original'));
    final attempt = event.contexts['playback_attempt'] as Map;
    expect(attempt, containsPair('preset_mbps', 5));
    expect(attempt, containsPair('preset_http', 403));
    expect(attempt, containsPair('negotiation_http', 200));
  });

  test(
    'an old HTTP observer cannot complete or label a replacement request',
    () {
      final diagnostic = PlaybackDiagnostics()..beginNegotiation();
      final previous = diagnostic.negotiationObserver;
      diagnostic.beginNegotiation();
      diagnostic.negotiationObserver.headers(200, HttpContentKind.json);
      previous.headers(403, HttpContentKind.html);
      previous.firstByte();
      previous.complete();
      final snapshot =
          diagnostic
                  .take(
                    device: 'tvOS',
                    error: TimeoutException(_private),
                    source: null,
                    transcode: false,
                    stopped: true,
                  )!
                  .toEvent()
                  .contexts['playback_attempt']
              as Map;
      expect(snapshot['negotiations'], 2);
      expect(snapshot['negotiation_http'], 200);
      expect(snapshot['negotiation_type'], 'json');
      expect(snapshot['negotiation_step'], 'firstByte');
      expect(snapshot, isNot(contains('negotiation_body_ms')));
    },
  );

  test(
    'first decoder fault survives repeated and unrelated follow-up messages',
    () async {
      final diagnostic = PlaybackDiagnostics()..backend = PlaybackBackend.mpv;
      diagnostic.timing.enter(PlaybackPhase.open);
      for (var i = 0; i < 90; i++) {
        diagnostic.observeLog(
          const PlayerLog(
            prefix: 'vd',
            level: 'error',
            text: "Failed to initialize a decoder for codec '$_private'",
          ),
        );
      }
      for (var i = 0; i < 20; i++) {
        diagnostic.observeLog(
          PlayerLog(
            prefix: i.isEven ? 'demux/$_private' : 'cplayer',
            level: 'error',
            text: _private,
          ),
        );
      }
      diagnostic.observeLog(
        const PlayerLog(
          prefix: 'cplayer',
          level: 'fatal',
          text: 'Failed to recognize file format. $_private',
        ),
      );
      diagnostic.capture(const {});
      diagnostic.timing.enter(PlaybackPhase.retire);
      diagnostic.observeLog(
        const PlayerLog(prefix: 'ao/$_private', level: 'error', text: _private),
      );
      final report = diagnostic.take(
        device: 'android',
        error: const FormatException(_private),
        source: null,
        transcode: false,
        stopped: true,
      )!;
      expect(report.encoded, isNot(contains('private')));
      final event = report.toEvent();
      expect(event.tags, containsPair('phase', 'open'));
      expect(event.tags, containsPair('player_detail', 'noPlayableStream'));
      expect(event.tags, containsPair('failure', 'format'));
      final errors = event.contexts['playback_errors'] as Map;
      expect(errors, isNot(contains('audio_output_errors')));
      expect(errors['omitted_groups'], 16);
      final history = errors['recent'] as List;
      expect(history, hasLength(6));
      expect(history.first, containsPair('detail', 'videoDecoderInit'));
      expect(history.first, containsPair('count', 90));
      expect(history.last, containsPair('detail', 'noPlayableStream'));
      expect(await start().decide(report, send: true), Delivery.sent);
      expect(
        transport.events.single['contexts']['playback_errors']['recent'],
        history,
      );
    },
  );

  test(
    'source rejection describes negotiation without exposing server values',
    () {
      for (final (source, reason) in <(Map<String, Object>, String)>[
        ({'Id': 'other'}, 'versionMismatch'),
        ({'Id': _private}, 'transcodeDisabled'),
        ({'Id': _private, 'SupportsTranscoding': true}, 'missingTranscodeUrl'),
      ]) {
        final diagnostic = PlaybackDiagnostics()
          ..beginNegotiation()
          ..requestedTranscode = true
          ..negotiationResponse({
            'PlaySessionId': _private,
            'ErrorCode': _private,
            'Message': _private,
            'MediaSources': [source],
          }, _private);
        final report = diagnostic.take(
          device: 'iOS',
          error: const FormatException(_private),
          source: null,
          transcode: false,
          stopped: false,
        )!;
        expect(report.encoded, isNot(contains('private')));
        expect(report.toEvent().tags, containsPair('source_rejection', reason));
        expect(report.toEvent().tags, containsPair('server_error', 'other'));
      }
    },
  );

  test(
    'AVPlayer failure retains only known domains, error codes and aggregates',
    () {
      final attempt = PlaybackDiagnostics()
        ..backend = PlaybackBackend.avPlayer
        ..observeAvPlayer({
          'available': true,
          'playerStatus': 2,
          'itemError': [
            {
              'domain': 'AVFoundationErrorDomain',
              'code': -11800,
              'details': _private,
            },
            {'domain': 'NSURLErrorDomain', 'code': -1001},
            {'domain': _private, 'code': 42},
          ],
          'playerError': [
            {'domain': 'HTTP', 'code': _private},
          ],
          'accessLog': [
            {
              'stalls': 3,
              'droppedFrames': 42,
              'observedBps': 12805000,
              'bytes': 876543210,
              'startupSeconds': 3.25,
              'uri': _private,
            },
          ],
          'positionSeconds': 876543210,
          'tracks': [
            {'id': _private},
          ],
        });
      final report = attempt.take(
        device: 'Apple TV',
        error: TimeoutException(_private),
        source: null,
        transcode: false,
        stopped: false,
      )!;
      final snapshot = report.toEvent().contexts['av_player'] as Map;
      expect(
        snapshot['itemError'],
        'AVFoundationErrorDomain/-11800,NSURLErrorDomain/-1001',
      );
      expect(snapshot['startup_ms'], 3250);
      expect(snapshot['droppedFrames'], 42);
      expect(snapshot['observed_mbps'], 13);
      expect(snapshot, isNot(contains('playerError')));
      expect(report.encoded, isNot(contains('876543210')));
      expect(report.encoded, isNot(contains(_private)));
    },
  );

  test(
    'TV automatic samples require opt-in, foreground and a live owner',
    () async {
      final reports = start()..setForeground(true);
      final sample = stutter();
      expect(sample.kind, ReportKind.stutter);
      expect(await reports.decide(sample, send: true), isNull);
      expect(
        () => DiagnosticReport.restore(sample.encoded),
        throwsFormatException,
      );
      await reports.sendStutter(sample, current: () => true);
      reports.setForeground(false);
      reports.setStutterReports(true);
      await reports.sendStutter(sample, current: () => true);
      reports.setForeground(true);
      await reports.sendStutter(_playback(), current: () => true);
      await reports.sendStutter(sample, current: () => false);
      var checks = 0;
      await reports.sendStutter(sample, current: () => ++checks == 1);
      expect(transport.requests, isEmpty);

      await reports.sendStutter(sample, current: () => true);
      final event = transport.events.single;
      expect(event['tags'], containsPair('category', 'stutter'));
      expect(event['tags'], containsPair('symptom', 'decoderDrops'));
      expect(event['tags'], containsPair('hwdec', 'mediacodec-copy'));
      expect(event['tags'], isNot(contains('failure')));
      expect(event['level'], 'warning');
      expect(event['contexts']['mpv']['decoder_drops'], 7);
      expect(transport.requests.single.followRedirects, isFalse);
      expect(jsonEncode(event), isNot(contains('private')));
      for (final key in ['user', 'request', 'breadcrumbs', 'transaction']) {
        expect(event, isNot(contains(key)));
      }
      expect(event..remove('sdk'), jsonDecode(sample.encoded));
      reports.setStutterReports(false);
      await reports.sendStutter(sample, current: () => true);
      expect(transport.events, hasLength(1));
      expect(files(), isEmpty);
    },
  );

  test('no automatic sample for a phone, tvOS or invalid DSN', () async {
    for (final (device, dsn) in [
      ('android', _dsn),
      ('tvOS', _dsn),
      ('Android TV', ''),
    ]) {
      final reports =
          ErrorReports(
              cache: cache,
              dsn: dsn,
              device: device,
              client: () => transport,
            )
            ..setForeground(true)
            ..setStutterReports(true);
      expect(reports.sampling.value, isFalse);
      await reports.sendStutter(stutter(), current: () => true);
    }
    expect(transport.requests, isEmpty);
  });

  test(
    'offline samples never persist, retry or displace manual approvals',
    () async {
      final reports = start();
      transport.status = 503;
      final manual = _playback();
      expect(await reports.decide(manual, send: true), Delivery.queued);
      final approved = files().single;
      reports.setStutterReports(true);
      reports.setForeground(true);
      final sample = stutter();
      for (var i = 0; i < 16; i++) {
        await reports.sendStutter(sample, current: () => true);
      }
      reports.setForeground(false);
      expect(files().single.path, approved.path);
      expect(approved.readAsStringSync(), manual.encoded);
      expect(
        transport.events.where((e) => e['tags']['category'] == 'stutter'),
        hasLength(12),
      );
      transport.events.clear();
      final done = Completer<void>();
      transport
        ..status = 200
        ..onClose = done.complete;
      final restarted = start()..setForeground(true);
      await done.future.timeout(const Duration(seconds: 3));
      restarted.setForeground(false);
      expect(transport.events.single['event_id'], manual.id);
      expect(files(), isEmpty);
    },
  );

  test('an automatic resolution is informational, remains opt-in and never retries', () async {
    final reports = start()..setForeground(true);
    final report = PlaybackDiagnostics().stutter(
      symptom: PlaybackSymptom.stallResolved,
      source: null,
      audioTrackId: null,
      transcode: false,
      contexts: const {
        'stutter_window': {'resolved_symptom': 'slowSeek', 'resolved_ms': 4100},
      },
    );
    await reports.sendStutter(report, current: () => true);
    expect(transport.events, isEmpty);
    reports.setStutterReports(true);
    transport.status = 503;
    await reports.sendStutter(report, current: () => true);
    final event = transport.events.single;
    expect(event['tags'], containsPair('resolved_symptom', 'slowSeek'));
    expect(event['tags'], containsPair('symptom', 'stallResolved'));
    expect(event['level'], 'info');
    expect(files(), isEmpty);
    expect(await reports.decide(report, send: true), isNull);
  });

  test(
    'slow HTTP delivery preserves a new symptom and drops a stale owner',
    () async {
      final reports = start()
        ..setForeground(true)
        ..setStutterReports(true);
      final held = transport.hold = Completer<void>();
      final first = reports.sendStutter(
        stutter(PlaybackSymptom.startupPending),
        current: () => true,
      );
      while (transport.events.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      var old = true;
      await reports.sendStutter(stutter(), current: () => old);
      await reports.sendStutter(
        stutter(PlaybackSymptom.slowStart),
        current: () => true,
      );
      expect(transport.requests, hasLength(1));
      old = false;
      held.complete();
      await first;
      expect(transport.events.map((event) => event['tags']['symptom']), [
        'startupPending',
        'slowStart',
      ]);
      expect(files(), isEmpty);
    },
  );

  test(
    'disabling during upload cancels only the one automatic transfer',
    () async {
      final reports = start()
        ..setForeground(true)
        ..setStutterReports(true);
      final held = transport.hold = Completer<void>();
      var closes = 0;
      transport.onClose = () => closes++;
      final first = reports.sendStutter(stutter(), current: () => true);
      await reports.sendStutter(stutter(), current: () => true);
      while (transport.requests.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      reports.setStutterReports(false);
      expect(closes, 1);
      held.complete();
      await first;
      expect(closes, 1);
      expect(transport.requests, hasLength(1));
      expect(files(), isEmpty);
    },
  );

  test('failure fields are useful even when the source, logs and device contain secrets', () async {
    final diagnostic = PlaybackDiagnostics()
      ..backend = PlaybackBackend.mpv
      ..observeDecoder('mediacodec-copy')
      ..observeDecoder(_private)
      ..observeLog(
        const PlayerLog(prefix: 'vd/$_private', level: 'fatal', text: _private),
      )
      ..playerError()
      ..negotiationHeaders(200);
    diagnostic.timing
      ..enter(PlaybackPhase.negotiation)
      ..enter(PlaybackPhase.open);
    final report = diagnostic.take(
      device: 'Android TV',
      error: const SocketException(_private, osError: OSError(_private, 111)),
      source: {
        'Id': _private,
        'Path': _private,
        'Container': 'mkv',
        'Bitrate': 69123456,
        'TranscodingUrl': _private,
        'IsRemote': _private,
        'RequiredHttpHeaders': {'X': _private},
        'MediaStreams': [
          {
            'Type': 'Video',
            'Codec': 'hevc',
            'Profile': 'Main 10',
            'BitDepth': 10,
            'RealFrameRate': 23.976,
            'AverageFrameRate': double.infinity,
            'DvProfile': '7.6',
            'VideoRangeType': 'DOVI',
            'Language': _private,
          },
          {
            'Type': 'Audio',
            'Codec': 'truehd',
            'Channels': 8,
            'SampleRate': 48000,
            'Profile': _private,
          },
          {'Type': 'Subtitle', 'Title': _private, 'Codec': _private},
        ],
      },
      transcode: false,
      stopped: false,
      contexts: {
        'android_playback': androidPlaybackFields({
          'api': 34,
          'bits': 32,
          'device': _private,
          'link': _private,
          'thermal': 100,
          'memory_free_pct': 47,
          'power_save': _private,
          'ram_gib': 4,
          'ssid': _private,
        }),
        'player_state': playbackStateFields(
          PlayerState(
            position: const Duration(milliseconds: 987654321),
            duration: const Duration(milliseconds: 1234567890),
            track: Track(
              audio: const AudioTrack(
                _private,
                _private,
                _private,
                codec: _private,
              ),
              subtitle: SubtitleTrack.uri(_private),
            ),
            subtitle: const [_private],
            videoParams: const VideoParams(
              primaries: _private,
              pixelformat: _private,
            ),
          ),
        ),
      },
    )!;
    final event = jsonDecode(report.encoded);
    expect(event['tags']['phase'], 'open');
    expect(event['tags']['error_kind'], 'socket');
    expect(event['tags']['hwdec'], 'mediacodec-copy');
    final fields = event['contexts'];
    expect(fields['media_source']['video_profile'], 'main 10');
    expect(fields['media_source']['real_fps'], 23.976);
    expect(fields['media_source']['audio_channels'], 8);
    expect(fields['media_source']['source_mbps'], 69);
    expect(fields['playback_errors']['video_decoder_errors'], 1);
    expect(fields['playback_errors']['errno'], 111);
    expect(fields['android_playback'], {
      'api': 34,
      'bits': 32,
      'ram_gib': 4,
      'memory_free_pct': 40,
    });
    expect(fields['playback_attempt']['negotiation_http'], 200);
    for (final value in ['private', '987654321', '1234567890', '69123456']) {
      expect(report.encoded, isNot(contains(value)));
    }
    expect(await start().decide(report, send: true), Delivery.sent);
    expect(transport.events.single..remove('sdk'), event);
  });

  test('coarse CPU load and link transitions never expose process lifetime or network identity', () {
    final environment = AndroidPlaybackEnvironment()
      ..update({
        'api': 35,
        'cores': 8,
        'link': 'wifi',
        'cpuMs': 12345678,
        'validated': true,
        'memory_free_pct': 54,
        'ssid': _private,
      }, 1000);
    expect(environment.fields, isNot(contains('cpuMs')));
    expect(environment.fields, isNot(contains('process_cpu_pct')));
    environment.update({
      'api': 35,
      'cores': 8,
      'link': 'ethernet',
      'cpuMs': 12351334,
      'validated': false,
      'memory_free_pct': 25,
      'name': _private,
    }, 6000);
    final fields = environment.fields;
    expect(fields['process_cpu_pct'], 110);
    expect(fields['cpu_window_ms'], 5000);
    expect(fields['initial_link'], 'wifi');
    expect(fields['link'], 'ethernet');
    expect(fields['initial_memory_free_pct'], 50);
    expect(fields['memory_free_pct'], 20);
    expect(fields['initial_validated'], isTrue);
    expect(fields.toString(), isNot(contains('1235')));
    expect(fields.toString(), isNot(contains(_private)));
    environment.update({'api': 35, 'cpuMs': 12361334}, 64000);
    expect(environment.fields, isNot(contains('process_cpu_pct')));
  });

  test('only public HTTPS project DSNs can enable capture', () {
    expect(ErrorReports.validDsn(_dsn), isTrue);
    for (final dsn in [
      '',
      'http://public@errors.invalid/1',
      'https://user:pass@errors.invalid/1',
      'https://public@errors.invalid/1?token=test',
      'https://errors.invalid/1',
      'https://public@errors.invalid/path',
    ]) {
      expect(ErrorReports.validDsn(dsn), isFalse);
    }
  });

  test('no upload before consent, and back or refusal deletes only the shown crash', () async {
    final first = start();
    first.recordDart(const Cancelled(), _stack, framework: false);
    expect(files(), isEmpty);
    first.recordDart(StateError(_private), _stack, framework: false);
    expect(first.previous, isNull);
    final second = start()..setForeground(true);
    final shown = second.previous!;
    expect(shown.kind, ReportKind.unhandled);
    expect(shown.encoded, isNot(contains('private')));
    expect(
      shown.toEvent().exceptions!.single.stackTrace!.frames.last.lineNo,
      17,
    );
    second.recordDart(const FormatException(_private), _stack, framework: true);
    expect(await second.decide(shown, send: false), isNull);
    expect(await second.decide(shown, send: true), isNull);
    final third = start();
    expect(third.previous!.kind, ReportKind.framework);
    await third.decide(third.previous!, send: false);
    expect(start().previous, isNull);
    expect(files(), isEmpty);
    expect(transport.requests, isEmpty);
  });

  test(
    'SDK sends the previewed event without credentials, logs or redirects',
    () async {
      final reports = start();
      final report = _playback();
      final preview = jsonDecode(report.encoded);
      expect(await reports.decide(report, send: true), Delivery.sent);
      final request = transport.requests.single;
      expect(request.followRedirects, isFalse);
      expect(request.url.host, 'errors.invalid');
      expect(request.url.path, '/api/42/envelope/');
      final event = transport.events.single;
      expect(event['event_id'], report.id);
      expect(event['tags'], containsPair('http', '403'));
      expect(event['tags'], containsPair('resolution', '3840×2160'));
      expect(event['tags'], containsPair('video', 'av1'));
      expect(event['tags'], isNot(contains('audio')));
      expect(jsonEncode(event), isNot(contains('private')));
      expect(event..remove('sdk'), preview);
      expect(files(), isEmpty);
    },
  );

  test(
    'rotation only expires approved retries, never unreviewed crashes',
    () async {
      start().recordDart(StateError(_private), _stack, framework: false);
      final twoDaysAgo = DateTime.now().subtract(const Duration(days: 2));
      files().single.setLastModifiedSync(twoDaysAgo);
      final second = start();
      transport.status = 0;
      final shown = second.previous!;
      expect(await second.decide(shown, send: true), Delivery.queued);
      expect(second.previous, isNull);
      final approved = files().single;
      expect(approved.path, contains('/approved-'));
      approved.setLastModifiedSync(twoDaysAgo);
      final third = start()..setForeground(true);
      expect(third.previous, isNull);
      expect(files(), isEmpty);
      expect(transport.requests, hasLength(1));
    },
  );

  test(
    'offline approval survives restart and is isolated from a declined crash',
    () async {
      transport.status = 503;
      final a = start();
      final approved = _playback(const SocketException(_private));
      expect(await a.decide(approved, send: true), Delivery.queued);
      a.recordDart(StateError(_private), _stack, framework: false);
      final b = start('https://public@other.invalid/1')..setForeground(true);
      expect(b.previous, isNull);
      expect(transport.requests, hasLength(1));
      final c = start();
      await c.decide(c.previous!, send: false);
      final sent = Completer<void>();
      transport
        ..status = 200
        ..onClose = sent.complete;
      c.setForeground(true);
      await sent.future.timeout(const Duration(seconds: 3));
      c.setForeground(false);
      expect(transport.events.map((e) => e['event_id']), [
        approved.id,
        approved.id,
      ]);
      expect(transport.events.last['tags']['failure'], 'connection');
      expect(files(), isEmpty);
    },
  );

  test('changed or incomplete files cannot inherit consent', () async {
    final first = start();
    transport.status = 429;
    expect(await first.decide(_playback(), send: true), Delivery.queued);
    final file = files().single;
    file.writeAsStringSync(
      file.readAsStringSync().replaceAll('Android TV', _private),
    );
    File('${file.parent.path}/pending.json').writeAsStringSync('{');
    File('${file.path}.part').writeAsStringSync(file.readAsStringSync());
    final second = start()..setForeground(true);
    expect(second.previous, isNull);
    expect(transport.requests, hasLength(1));
    expect(files(), isEmpty);
  });

  test(
    'only the five most recent offline approvals survive a restart',
    () async {
      final first = start();
      final ids = <String>[];
      transport.status = 503;
      for (var i = 0; i < 7; i++) {
        final event = _playback();
        ids.add(event.id);
        expect(await first.decide(event, send: true), Delivery.queued);
      }
      expect(files(), hasLength(5));
      transport.events.clear();
      final sent = Completer<void>();
      var closed = 0;
      transport
        ..status = 200
        ..onClose = () {
          if (++closed == 5) sent.complete();
        };
      final second = start();
      expect(transport.events, isEmpty);
      second.setForeground(true);
      await sent.future.timeout(const Duration(seconds: 3));
      second.setForeground(false);
      expect(
        transport.events.map((e) => e['event_id']),
        unorderedEquals(ids.skip(2)),
      );
      expect(files(), isEmpty);
    },
  );

  test('permanent rejection and redirects do not leave retry work', () async {
    for (final status in [307, 400, 403, 413]) {
      transport.status = status;
      expect(await start().decide(_playback(), send: true), Delivery.failed);
    }
    expect(transport.requests, hasLength(4));
    expect(files(), isEmpty);
  });

  test('native stack keeps only matching images and safe code locations', () {
    for (final platform in ['native', 'cocoa']) {
      final report = DiagnosticReport.native(
        'tvOS',
        jsonEncode({
          'platform': platform,
          'type': 'SIGABRT',
          'timestamp': '2026-12-01T03:04:05Z',
          'message': _private,
          'release': '1.2.3',
          'dist': '456',
          'frames': [
            {
              'instruction_addr': '0x1023',
              'package': '/Users/private-name/libmpv.so',
            },
            {'instruction_addr': _private},
          ],
          'images': [
            for (final base in ['0x1000', '0x2000'])
              {
                'image_addr': base,
                'image_size': 4096,
                'debug_id': '01010101-aaab-bbbb-abcd-101010101010',
                'code_file': '/private-name/libmpv.so',
              },
          ],
        }),
      );
      final event = report.toEvent();
      expect(event.release, 'jellume@1.2.3+456');
      expect(event.timestamp, DateTime.utc(2026, 12, 1, 3, 4, 5));
      expect(event.debugMeta!.images.single.imageAddr, '0x1000');
      expect(
        event.exceptions!.single.stackTrace!.frames.single.package,
        'libmpv.so',
      );
      expect(report.encoded, isNot(contains('private')));
      expect(DiagnosticReport.restore(report.encoded).encoded, report.encoded);
    }
    final java = DiagnosticReport.native(
      'android',
      jsonEncode({
        'platform': 'java',
        'type': 'java.lang.IllegalStateException',
        'timestamp': 1700000000000,
        'mapping_id': '01010101-aaab-bbbb-abcd-101010101010',
        'message': _private,
        'frames': [
          {
            'function': 'start',
            'module': 'app.altriayu.jellume.MainActivity',
            'filename': 'MainActivity.kt',
            'lineno': 73,
          },
          {'function': _private, 'module': 'Unsafe'},
        ],
      }),
    );
    expect(java.encoded, isNot(contains('private')));
    expect(java.toEvent().timestamp!.millisecondsSinceEpoch, 1700000000000);
    expect(
      java.toEvent().debugMeta!.images.single.uuid,
      '01010101-aaab-bbbb-abcd-101010101010',
    );
    expect(
      java.toEvent().exceptions!.single.stackTrace!.frames.single.lineNo,
      73,
    );
  });

  test(
    'a cancelled attempt stays silent and a recovered attempt waits for pause',
    () async {
      final attempt = PlaybackDiagnostics()
        ..backend = PlaybackBackend.mpv
        ..decoder = DecoderMode.hardwareRequested;
      attempt.observeDecoder('mediacodec-copy');
      expect(attempt.decoder, DecoderMode.mediaCodec);
      attempt.observeDecoder('no', fallback: true);
      final fallbackRecorded = DateTime.now().toUtc();
      expect(attempt.available(const Cancelled(), stopped: true), isFalse);
      expect(attempt.available(null, stopped: false), isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final report = attempt.take(
        device: 'android',
        error: null,
        source: null,
        transcode: false,
        stopped: true,
      )!;
      expect(report.kind, ReportKind.recovered);
      expect(report.toEvent().timestamp!.isAfter(fallbackRecorded), isFalse);
      expect(report.toEvent().tags, containsPair('decoder', 'software'));
      expect(report.toEvent().tags, containsPair('failure', 'video'));
      expect(attempt.available(null, stopped: true), isFalse);
      final later = attempt.take(
        device: 'android',
        error: const SocketException(_private),
        source: null,
        transcode: false,
        stopped: false,
      )!;
      expect(later.toEvent().tags, containsPair('failure', 'connection'));
      expect(later.encoded, isNot(contains('private')));
      expect(
        attempt.available(const ApiException(502), stopped: true),
        isFalse,
      );
    },
  );

  test(
    'known network details do not forward the hostname or any exception text',
    () {
      for (final (error, detail) in [
        (const SocketException("Failed host lookup: '$_private'"), 'dns'),
        (
          const SocketException(
            _private,
            osError: OSError('Connection refused', 61),
          ),
          'refused',
        ),
        (const SocketException('SOCKS5 handshake failed'), 'socksHandshake'),
        (
          const HandshakeException('CERTIFICATE_VERIFY_FAILED $_private'),
          'certificate',
        ),
        (
          http.ClientException(
            'Connection closed before full header was received $_private',
          ),
          'shortHeaders',
        ),
      ]) {
        final report = _playback(error);
        expect(report.toEvent().tags, containsPair('network_detail', detail));
        expect(report.encoded, isNot(contains('private')));
      }
      expect(
        _playback(const SocketException(_private)).toEvent().tags,
        isNot(contains('network_detail')),
      );
    },
  );

  test(
    'TLS, timeout and network messages are replaced by fixed categories',
    () {
      for (final (error, expected) in [
        (const HandshakeException(_private), 'tls'),
        (TimeoutException(_private), 'timeout'),
        (const HttpException(_private), 'connection'),
        (http.ClientException(_private), 'connection'),
      ]) {
        final report = _playback(error);
        expect(report.toEvent().tags, containsPair('failure', expected));
        expect(report.encoded, isNot(contains('private')));
      }
    },
  );

  test(
    'silent playback uses the selected audio codec and never a track name',
    () {
      for (final id in ['2', 'server:6']) {
        final attempt = PlaybackDiagnostics()
          ..backend = PlaybackBackend.mpv
          ..missingAudio = true;
        final report = attempt.take(
          device: 'test',
          error: null,
          audioTrackId: id,
          source: {
            'MediaStreams': [
              {'Type': 'Audio', 'Index': 1, 'Codec': 'aac', 'IsDefault': true},
              {
                'Type': 'Audio',
                'Index': 4,
                'Codec': 'flac',
                'IsExternal': true,
              },
              {'Type': 'Audio', 'Index': 6, 'Codec': 'ac3', 'Title': _private},
            ],
          },
          transcode: false,
          stopped: false,
        )!;
        expect(report.kind, ReportKind.playback);
        expect(report.toEvent().tags, containsPair('audio', 'ac3'));
        expect(report.toEvent().tags, containsPair('failure', 'audio'));
        expect(report.encoded, isNot(contains(_private)));
        expect(attempt.available(null, stopped: true), isFalse);
        final later = attempt.take(
          device: 'test',
          error: const ApiException(403),
          source: null,
          transcode: false,
          stopped: true,
        )!;
        expect(later.toEvent().tags, containsPair('failure', 'http'));
        expect(later.id, isNot(report.id));
        expect(
          attempt.available(const ApiException(403), stopped: true),
          isFalse,
        );
      }
    },
  );
}
