import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:jellume/core/diagnostic_report.dart';
import 'package:jellume/core/error_reports.dart';
import 'package:jellume/core/http_transport.dart';
import 'package:jellume/player/playback_diagnostics.dart';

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

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request);
    final raw = await request.finalize().toBytes();
    final bytes = raw.first == 0x1f ? gzip.decode(raw) : raw;
    final lines = const LineSplitter().convert(utf8.decode(bytes));
    expect(jsonDecode(lines[1])['type'], 'event');
    final event = jsonDecode(lines[2]) as Map<String, dynamic>;
    events.add(event);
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
      }
    },
  );
}
