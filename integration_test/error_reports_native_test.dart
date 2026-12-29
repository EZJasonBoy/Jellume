import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/apple_tv.dart';
import 'package:jellume/core/error_reports.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/player/player_page.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/theme.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  if (isAppleTv) {
    // The simulator can enable platform semantics after testWidgets has
    // counted its initial handles. Keep semantics on for the entire test
    // so that Flutter still detects any handles leaked by the application.
    setUpAll(() => binding.platformDispatcher.semanticsEnabledTestValue = true);
    tearDownAll(binding.platformDispatcher.clearSemanticsEnabledTestValue);
  }

  testWidgets('rejected negotiation and failed playback each ask once', (
    tester,
  ) async {
    final apple = isAppleTv;
    if (apple) expect(binding.semanticsEnabled, isTrue);
    final television = apple || await TvMode.detectAndroidTv();
    if (!apple) MediaKit.ensureInitialized();
    if (!television || apple) await Glass.initialize();

    final cache = Directory.systemTemp.createTempSync('opt-in-');
    final host = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final server = Server(
      id: 'private-server',
      name: 'private-server',
      address: 'http://127.0.0.1:${host.port}',
      protocol: 'jellyfin',
      userId: 'private-user',
      userName: 'private-name',
      token: 'private-token',
      deviceId: 'private-device',
    );
    final source = {
      'Id': 'private-source',
      'Container': 'mkv',
      'SupportsDirectPlay': true,
      'MediaStreams': [
        {'Type': 'Video', 'Index': 0, 'Codec': 'h264'},
        {'Type': 'Audio', 'Index': 1, 'Codec': 'aac'},
      ],
    };
    var negotiate = false;
    var rejectVersion = false, invalidJson = false, loginPage = false;
    var mediaRequests = 0;
    host.listen((request) async {
      await request.drain<void>();
      final path = request.uri.path;
      if (path.endsWith('/PlaybackInfo')) {
        if (!negotiate) {
          request.response.statusCode = HttpStatus.forbidden;
        } else if (invalidJson) {
          request.response.headers.contentType = ContentType.html;
          request.response.write('<html>private-sign-in</html>');
        } else if (rejectVersion) {
          request.response.headers.contentType = ContentType.json;
          request.response.write(
            jsonEncode({
              'ErrorCode': 'NoCompatibleStream',
              'Message': 'private-server-error',
              'MediaSources': [],
            }),
          );
        } else {
          request.response.write(
            jsonEncode({
              'PlaySessionId': 'private-session',
              'MediaSources': [source],
            }),
          );
        }
      } else if (path.contains('/Videos/')) {
        mediaRequests++;
        if (loginPage) {
          request.response.headers.contentType = ContentType.html;
          request.response.write('<html>private-sign-in</html>');
        } else {
          request.response.statusCode = HttpStatus.notFound;
        }
      } else {
        request.response.write('{}');
      }
      await request.response.close();
    });

    final uploads = <Json>[];
    final reports = ErrorReports(
      cache: cache,
      dsn: 'https://public@errors.invalid/42',
      device: 'test',
      client: () => MockClient((request) async {
        final bytes = request.bodyBytes;
        final data = bytes.first == 0x1f ? gzip.decode(bytes) : bytes;
        final event = jsonDecode(utf8.decode(data).split('\n')[2]) as Json;
        uploads.add(event);
        return http.Response(jsonEncode({'id': event['event_id']}), 200);
      }),
    );
    final app =
        AppState(await SharedPreferences.getInstance(), reports: reports)
          ..servers = [server]
          ..activeId = server.id
          ..settings = {...AppState.defaults, 'autoFullscreenOnPlay': false};
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await host.close(force: true);
      app.dispose();
      if (cache.existsSync()) cache.deleteSync(recursive: true);
    });
    final theme = createAppTheme(Colors.white, Brightness.dark);
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: TvMode(
          enabled: television,
          appleTv: apple,
          lightweightRendering: television && !apple,
          child: MaterialApp(
            theme: television ? tvTheme(theme) : theme,
            home: const Scaffold(),
            initialRoute: '/player',
            routes: {
              '/player': (_) => PlayerPage(
                server: server,
                restart: true,
                item: MediaItem({
                  'Id': 'private-item',
                  'Name': 'private-title',
                  'MediaType': 'Video',
                  'Type': 'Movie',
                  'MediaSources': [source],
                }),
              ),
            },
          ),
        ),
      ),
    );
    PlaybackSession session() =>
        (tester.state(find.byType(PlayerPage)) as dynamic).session
            as PlaybackSession;
    Future<void> waitFor(bool Function() ready) async {
      for (var i = 0; i < 200 && !ready(); i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        ready(),
        isTrue,
        reason: 'player error class ${session().error.runtimeType}',
      );
    }

    final send = find.text('发送报告');
    final view = find.text('查看报告');
    Future<void> declineAfterPreview() async {
      final close = find.text('关闭');
      await tester.tap(close);
      await waitFor(() => close.evaluate().isEmpty);
      await tester.tap(find.text('不发送'));
      await waitFor(() => send.evaluate().isEmpty);
    }

    await waitFor(() => send.evaluate().isNotEmpty);
    expect(uploads, isEmpty);
    await tester.tap(view);
    await waitFor(() => find.text('关闭').evaluate().isNotEmpty);
    final preview = tester
        .widget<Text>(find.textContaining('"event_id"'))
        .data!;
    expect(preview, contains('"http": "403"'));
    expect(preview, contains('"phase": "negotiation"'));
    expect(preview, contains('"negotiation_http": 403'));
    expect(preview, contains('"negotiation_step": "rejected"'));
    expect(preview, contains('"requested_source"'));
    expect(preview, contains('"video": "h264"'));
    if (apple) {
      expect(preview, contains('"tv_capabilities"'));
      expect(preview, contains('"hevcHardware"'));
    }
    expect(preview, isNot(contains('private-')));
    expect(preview, isNot(contains('127.0.0.1')));
    await declineAfterPreview();
    expect(uploads, isEmpty);
    expect(session().error, isNotNull);

    negotiate = true;
    Future<String> retryAndPreview() async {
      unawaited(session().retry());
      await waitFor(() => send.evaluate().isNotEmpty);
      await tester.tap(view);
      await waitFor(() => find.text('关闭').evaluate().isNotEmpty);
      final body = tester.widget<Text>(find.textContaining('"event_id"')).data!;
      expect(body, isNot(contains('private-')));
      expect(body, isNot(contains('127.0.0.1')));
      await declineAfterPreview();
      return body;
    }

    invalidJson = true;
    final invalid = await retryAndPreview();
    expect(invalid, contains('"negotiation_type": "html"'));
    expect(invalid, contains('"negotiation_step": "parse"'));
    expect(invalid, contains('"error_kind": "invalidResponse"'));
    invalidJson = false;
    rejectVersion = true;
    final rejected = await retryAndPreview();
    expect(rejected, contains('"server_error": "noCompatibleStream"'));
    expect(rejected, contains('"source_rejection": "noSources"'));
    expect(rejected, contains('"negotiation_type": "json"'));
    expect(rejected, contains('"negotiation_body_ms"'));
    expect(rejected, contains('"negotiation_parse_ms"'));
    expect(mediaRequests, 0);
    expect(uploads, isEmpty);
    rejectVersion = false;

    unawaited(session().retry());
    await waitFor(() => send.evaluate().isNotEmpty);
    expect(mediaRequests, greaterThan(0));
    expect(uploads, isEmpty);
    if (television) {
      for (var i = 0; i < 2; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump(const Duration(milliseconds: 200));
      }
      await tester.sendKeyEvent(
        apple ? LogicalKeyboardKey.enter : LogicalKeyboardKey.select,
      );
    } else {
      await tester.tap(send);
    }
    await waitFor(() => uploads.isNotEmpty);
    const device = MethodChannel('app.altriayu.jellume/device');
    final info = await device.invokeMapMethod<String, String>('appInfo');
    expect(
      uploads.single['release'],
      'jellume@${info!['version']}+${info['build']}',
    );
    expect(uploads.single['tags'], containsPair('category', 'playback'));
    expect(uploads.single['tags'], containsPair('http', '404'));
    final contexts = uploads.single['contexts'] as Json;
    expect(contexts['media_relay'], containsPair('last_bad_http', 404));
    expect(uploads.single['tags'], containsPair('relay_detail', 'http'));
    expect(
      (contexts['media_relay']['issues'] as List).last['resource'],
      'media',
    );
    expect(contexts['playback_timing'], contains('negotiation_ms'));
    expect(contexts['media_source'], containsPair('audio_tracks', 1));
    if (Platform.isAndroid) {
      expect(contexts['android_playback'], contains('api'));
    }
    expect(jsonEncode(uploads), isNot(contains('private-')));
    expect(jsonEncode(uploads), isNot(contains('127.0.0.1')));
    await tester.pump(const Duration(seconds: 3));
    expect(send, findsNothing);
    expect(uploads, hasLength(1));

    loginPage = true;
    final html = await retryAndPreview();
    expect(html, contains('"last_type": "html"'));
    expect(html, contains('"relay_detail": "unexpectedType"'));
    expect(html, contains('"last_http": 200'));
    if (!apple) {
      expect(html, contains('"player_errors"'));
      expect(html, contains('"component"'));
    } else {
      expect(html, contains('"stage": "format"'));
      expect(html, contains('"mpv": "-17"'));
    }
    expect(uploads, hasLength(1));

    // There is no HTTP response at all when the media server goes away.
    await host.close(force: true);
    unawaited(session().retry());
    await waitFor(() => send.evaluate().isNotEmpty);
    await tester.tap(view);
    await waitFor(() => find.text('关闭').evaluate().isNotEmpty);
    final connection = tester
        .widget<Text>(find.textContaining('"event_id"'))
        .data!;
    expect(connection, contains('"failure": "connection"'));
    expect(connection, isNot(contains('"http":')));
    expect(connection, isNot(contains('127.0.0.1')));
    expect(connection, isNot(contains('private-')));
    await declineAfterPreview();
    expect(uploads, hasLength(1));
    await session().stop();
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
