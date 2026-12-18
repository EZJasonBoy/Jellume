import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/ai_service.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/player/player_page.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/player/subtitle_search.dart';
import 'package:jellume/player/subtitle_timing.dart';
import 'package:jellume/player/transport_controls.dart';
import 'package:jellume/ui/components.dart';

import 'support/static_media.dart';

// Dedicated simulator only. Video comes from tool/fixture_server.cjs;
// subtitle endpoints below require header authentication, not query tokens.
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'server subtitle selection really loads, switches, retries and cancels',
    (tester) async {
      MediaKit.ensureInitialized();
      final host = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final requests = <HttpRequest>[];
      final aiRequests = <HttpRequest>[];
      String? dialogue;
      var fail = true;
      final slowArrived = Completer<void>(), releaseSlow = Completer<void>();
      const srt = '1\n00:00:00,000 --> 00:01:00,000\nSYNTHETIC SRT CAPTION\n';
      const ass =
          '[Script Info]\nScriptType: v4.00+\n[V4+ Styles]\nFormat: Name, Fontname, Fontsize, PrimaryColour\nStyle: Default,Arial,24,&H00FFFFFF\n[Events]\nFormat: Layer, Start, End, Style, Text\nDialogue: 0,0:00:00.00,0:01:00.00,Default,SYNTHETIC ASS CAPTION\n';
      const fixturePort = int.fromEnvironment(
        'JELLUME_FIXTURE_PORT',
        defaultValue: 5277,
      );
      final cdn = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => cdn.close(force: true));
      final downloads = <HttpRequest>[];
      cdn.listen((request) async {
        downloads.add(request);
        request.response.write(srt);
        await request.response.close();
      });
      final source = <String, dynamic>{
        'Id': 'subtitle-source',
        'SupportsDirectPlay': true,
        'IsRemote': true,
        'Path':
            'http://127.0.0.1:$fixturePort/proxy/Videos/subtitle-test/stream',
        'DirectStreamUrl':
            'http://127.0.0.1:$fixturePort/proxy/Videos/subtitle-test/stream',
        'RequiredHttpHeaders': {'X-Media-Only': 'synthetic-media-header'},
        'MediaStreams': [
          {
            'Type': 'Subtitle',
            'Index': 2,
            'IsExternal': false,
            'Codec': 'subrip',
            'DisplayTitle': 'English - SUBRIP',
            'DeliveryMethod': 'External',
            'DeliveryUrl': '/captions/embedded',
          },
          {
            'Type': 'Subtitle',
            'Index': 7,
            'IsExternal': true,
            'Codec': 'subrip',
            'Path': r'\\fixture\share\Movies\Example.chi.srt',
            'DisplayTitle': 'Server SRT',
          },
          {
            'Type': 'Subtitle',
            'Index': 3,
            'IsExternal': true,
            'Codec': 'ass',
            'DisplayTitle': 'Server ASS',
            'Path': r'\\fixture\share\Movies\Example.chi.ass',
            'DeliveryUrl': r'\\fixture\share\Movies\Example.chi.ass',
          },
          {
            'Type': 'Subtitle',
            'Index': 4,
            'IsExternal': true,
            'Codec': 'srt',
            'DisplayTitle': 'Retry subtitle',
            'DeliveryUrl': '/captions/retry',
          },
          {
            'Type': 'Subtitle',
            'Index': 6,
            'IsExternal': true,
            'Codec': 'srt',
            'DisplayTitle': 'Invalid subtitle',
            'DeliveryUrl': '/captions/invalid',
          },
          {
            'Type': 'Subtitle',
            'Index': 5,
            'IsExternal': true,
            'Codec': 'srt',
            'DisplayTitle': 'Slow subtitle',
            'DeliveryUrl': '/captions/slow',
          },
        ],
      };
      host.listen((request) async {
        final route = request.uri.path;
        if (route == '/v1/chat/completions') {
          final payload = jsonDecode(await utf8.decoder.bind(request).join());
          aiRequests.add(request);
          dialogue = payload['messages'].last['content'] as String;
          request.response.headers.contentType = ContentType.json;
          request.response.write(
            jsonEncode({
              'choices': [
                {
                  'message': {
                    'content': jsonEncode({'0': '合成译文'}),
                  },
                },
              ],
            }),
          );
        } else if (route.endsWith('/PlaybackInfo')) {
          await request.drain<void>();
          request.response.headers.contentType = ContentType.json;
          request.response.write(
            jsonEncode({
              'PlaySessionId': 'subtitle-session',
              'MediaSources': [source],
            }),
          );
        } else if (route.endsWith('/stream')) {
          await serveStaticFixture(
            request,
            Uri.parse(source['DirectStreamUrl'] as String),
          );
        } else if (route.contains('/Subtitles/') ||
            route.contains('/captions/')) {
          requests.add(request);
          if (request.headers.value('x-emby-token') !=
              'synthetic-subtitle-token') {
            request.response.statusCode = 401;
          } else if (route.endsWith('/Stream.srt')) {
            request.response.statusCode = 302;
            request.response.headers.set(
              'location',
              'http://127.0.0.1:${cdn.port}/example.srt'
                  '?api_key=synthetic-subtitle-token&sig=fixture',
            );
          } else if (route.endsWith('/embedded')) {
            request.response.statusCode = 404;
          } else if (route.endsWith('/retry') && fail) {
            request.response.statusCode = 503;
          } else {
            if (route.endsWith('/slow')) {
              slowArrived.complete();
              await releaseSlow.future;
            }
            request.response.headers.contentType = ContentType.text;
            request.response.write(
              route.endsWith('/invalid')
                  ? 'not a subtitle'
                  : route.endsWith('/Stream.ass')
                  ? ass
                  : srt,
            );
          }
        } else {
          await request.drain<void>();
          request.response.statusCode = 204;
        }
        try {
          await request.response.close();
        } catch (_) {}
      });
      final app = AppState(await SharedPreferences.getInstance());
      final server = Server(
        id: 'subtitle-native',
        name: 'Synthetic subtitles',
        address: 'http://127.0.0.1:${host.port}/proxy',
        protocol: 'jellyfin',
        userId: 'fixture',
        userName: 'fixture',
        token: 'synthetic-subtitle-token',
        deviceId: 'subtitle-native',
      );
      app.servers = [server];
      app.activeId = server.id;
      app.settings = {...AppState.defaults, 'autoHideControlsSeconds': 0};
      // Older versions remembered the embedded track as a downloaded subtitle.
      await app.preferences.setString(
        'subtitle/${server.id}/subtitle-source',
        'server:2',
      );
      addTearDown(() async {
        if (!releaseSlow.isCompleted) releaseSlow.complete();
        await tester.pumpWidget(const SizedBox.shrink());
        await host.close(force: true);
        app.dispose();
      });
      final item = MediaItem({
        'Id': 'subtitle-item',
        'Name': 'Synthetic video',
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
                    child: const Text('Open synthetic video'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      Future<void> wait(bool Function() predicate) async {
        for (var i = 0; i < 200 && !predicate(); i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(predicate(), true);
      }

      dynamic page() => tester.state(find.byType(PlayerPage));
      PlaybackSession session() => page().session as PlaybackSession;
      Future<void> open() async {
        await tester.tap(find.text('Open synthetic video'));
        await wait(
          () =>
              find.byType(PlayerPage).evaluate().isNotEmpty && session().ready,
        );
      }

      Future<void> select(String title, {String? label = '服务器外挂字幕'}) async {
        await wait(() => find.byType(SheetHeader).evaluate().isEmpty);
        page().subtitles();
        final row = find.byWidgetPredicate(
          (w) =>
              w is ListTile &&
              w.title is Text &&
              (w.title as Text).data == title &&
              (label == null
                  ? w.subtitle == null
                  : w.subtitle is Text && (w.subtitle as Text).data == label),
        );
        // Video can keep scheduling frames after the sheet has finished opening.
        await wait(
          () =>
              row.evaluate().isNotEmpty &&
              ModalRoute.of(tester.element(row))?.animation?.isCompleted ==
                  true,
        );
        expect(find.text(title), findsOneWidget);
        await tester.ensureVisible(row);
        await tester.tap(row);
      }

      await open();
      await page().fullscreen();
      await session().seek(const Duration(seconds: 5));
      await wait(
        () => session().player.state.subtitle.join().contains(
          'SYNTHETIC EMBEDDED',
        ),
      );
      expect(session().reportBody()['SubtitleStreamIndex'], 2);
      // Supply an offline result at the network boundary of the nested sheet.
      await select('搜索字幕', label: null);
      final search = find.byType(SubtitleSearch);
      await wait(
        () =>
            search.evaluate().isNotEmpty &&
            ModalRoute.of(tester.element(search))?.animation?.isCompleted ==
                true,
      );
      tester.widget<SubtitleSearch>(search).onSelected((
        title: 'Demo ASS',
        language: 'en',
        autoSync: false,
        bytes: prepareOnlineSubtitle((
          bytes: utf8.encode(ass.replaceFirst('SYNTHETIC', 'DOWNLOADED')),
          appleTv: false,
        )),
      ));
      Navigator.of(tester.element(search)).pop();
      await wait(
        () =>
            !page().menuOpen &&
            session().importedCaptions.containsKey('Demo ASS'),
      );
      await wait(
        () => session().player.state.subtitle.join().contains('DOWNLOADED ASS'),
      );
      expect(session().selectedServerSubtitle, isNull);
      await session().player.pause();
      await select('字幕时间轴校准', label: '0.0 秒');
      await wait(() => find.byType(SubtitleTimingPanel).evaluate().isNotEmpty);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(PlaybackTransportControls), findsNothing);
      final backend = session().player.platform as NativePlayer;
      final paused = session().player.state.position;
      await tester.tap(find.text('+0.1 秒'));
      await wait(() => session().subtitleDelayMs == 100);
      expect(
        double.parse(await backend.getProperty('sub-delay')),
        closeTo(.1, .001),
      );
      await tester.tap(find.text('−1 秒'));
      await wait(() => session().subtitleDelayMs == -900);
      expect(
        double.parse(await backend.getProperty('sub-delay')),
        closeTo(-.9, .001),
      );
      await wait(() => find.textContaining('提前 0.9 秒').evaluate().isNotEmpty);
      await tester.pump(const Duration(milliseconds: 200));
      await binding.takeScreenshot('subtitle-native-timing');
      await session().adjustSubtitleDelay(65000);
      await wait(() => session().player.state.subtitle.join().isEmpty);
      await tester.tap(find.text('归零'));
      await wait(() => session().subtitleDelayMs == 0);
      expect(double.parse(await backend.getProperty('sub-delay')), 0);
      await wait(
        () => session().player.state.subtitle.join().contains('DOWNLOADED ASS'),
      );
      expect(session().player.state.position, paused);
      await tester.tap(find.byTooltip('完成'));
      await wait(() => find.byType(SubtitleTimingPanel).evaluate().isEmpty);
      Navigator.of(tester.element(find.byType(PlayerPage))).pop();
      await wait(() => find.byType(SheetHeader).evaluate().isEmpty);
      expect(find.byType(PlaybackTransportControls), findsOneWidget);
      await session().player.play();
      await session().selectSubtitle(SubtitleTrack.no());
      await select('English - SUBRIP', label: '内嵌字幕');
      await wait(
        () =>
            !page().menuOpen &&
            session().reportBody()['SubtitleStreamIndex'] == 2,
      );
      await wait(
        () => session().player.state.subtitle.join().contains(
          'SYNTHETIC EMBEDDED',
        ),
      );
      expect(requests, isEmpty);
      await session().player.pause();
      await select('Server SRT');
      await wait(
        () => session().selectedServerSubtitle == 7 && page().menuOpen == false,
      );
      await wait(
        () => session().player.state.subtitle.join().contains('SYNTHETIC SRT'),
      );
      expect(
        requests.last.uri.path,
        '/proxy/Videos/subtitle-item/subtitle-source/Subtitles/7/0/Stream.srt',
      );
      expect(requests.last.headers.value('x-media-only'), isNull);
      expect(downloads.single.uri.query, 'sig=fixture');
      expect(downloads.single.headers.value('authorization'), isNull);
      expect(downloads.single.headers.value('x-emby-token'), isNull);
      expect(
        app.preferences.getString('subtitle/${server.id}/subtitle-source'),
        'server:7',
      );
      expect(session().reportBody()['SubtitleStreamIndex'], 7);
      if (Platform.isAndroid) {
        await binding.convertFlutterSurfaceToImage();
      }
      final captionText = find.text('SYNTHETIC SRT CAPTION');
      await wait(() => captionText.evaluate().isNotEmpty);
      final caption = tester.widget<Text>(captionText);
      expect(caption.style?.backgroundColor, Colors.transparent);
      await wait(() => find.byType(SheetHeader).evaluate().isEmpty);
      await tester.tapAt(tester.getCenter(find.byType(PlayerPage)));
      await wait(
        () => find.byType(PlaybackTransportControls).evaluate().isEmpty,
      );
      await tester.pump();
      await binding.takeScreenshot('subtitle-native-srt');
      FlutterSecureStorage.setMockInitialValues({});
      await AiSettings(app).save([
        AiService(
          'Fixture',
          'http://127.0.0.1:${host.port}/v1',
          '',
          'test-model',
        ),
      ]);
      page().subtitles();
      final entry = find.text('AI 字幕翻译');
      await wait(
        () =>
            entry.evaluate().isNotEmpty &&
            ModalRoute.of(tester.element(entry))?.animation?.isCompleted ==
                true,
      );
      await tester.tap(entry);
      final apply = find.widgetWithText(TextButton, '应用');
      await wait(
        () =>
            apply.evaluate().isNotEmpty &&
            tester.widget<TextButton>(apply).onPressed != null &&
            ModalRoute.of(tester.element(apply))?.animation?.isCompleted ==
                true,
      );
      await tester.ensureVisible(apply);
      await tester.tap(apply);
      final allow = find.widgetWithText(TextButton, '允许');
      await wait(
        () =>
            allow.evaluate().isNotEmpty &&
            ModalRoute.of(tester.element(allow))?.animation?.isCompleted ==
                true,
      );
      expect(aiRequests, isEmpty);
      await tester.tap(allow);
      await wait(() => session().captions != null);
      await wait(() => find.byType(SheetHeader).evaluate().length == 1);
      Navigator.of(tester.element(find.byType(PlayerPage))).pop();
      await wait(() => find.byType(SheetHeader).evaluate().isEmpty);
      await wait(() => find.text('合成译文').evaluate().isNotEmpty);
      expect(aiRequests, hasLength(1));
      expect(aiRequests.single.headers.value('x-emby-token'), isNull);
      expect(aiRequests.single.headers.value('x-media-only'), isNull);
      expect(dialogue, contains('SYNTHETIC SRT CAPTION'));
      expect(captionText, findsOneWidget);
      expect(
        tester.getCenter(find.text('合成译文')).dy,
        lessThan(tester.getCenter(captionText).dy),
      );
      final transport = find.byType(PlaybackTransportControls);
      if (transport.evaluate().isNotEmpty) {
        expect(
          tester.getBottomLeft(captionText).dy,
          lessThan(tester.getTopLeft(transport).dy),
        );
      }
      await binding.takeScreenshot('subtitle-native-dual');
      await session().adjustSubtitleDelay(65000);
      await tester.pump();
      expect(captionText, findsNothing);
      expect(find.text('合成译文'), findsNothing);
      await session().adjustSubtitleDelay(null);
      await tester.pump();
      expect(captionText, findsOneWidget);
      expect(find.text('合成译文'), findsOneWidget);
      await select('Server ASS');
      await wait(
        () => session().selectedServerSubtitle == 3 && page().menuOpen == false,
      );
      await wait(
        () => session().player.state.subtitle.join().contains('SYNTHETIC ASS'),
      );
      expect(
        requests.last.uri.path,
        '/proxy/Videos/subtitle-item/subtitle-source/Subtitles/3/0/Stream.ass',
      );
      await select('Invalid subtitle');
      await wait(() => page().subtitleLoading == false);
      expect(page().menuOpen, true);
      expect(find.text('字幕加载失败，请重试'), findsOneWidget);
      expect(session().selectedServerSubtitle, 3);
      Navigator.of(tester.element(find.byType(PlayerPage))).pop();
      await wait(() => find.text('Server SRT').evaluate().isEmpty);
      await select('Retry subtitle');
      await wait(() => page().subtitleLoading == false);
      expect(page().menuOpen, true);
      await wait(() => find.textContaining('HTTP 503').evaluate().isNotEmpty);
      await binding.takeScreenshot('subtitle-native-error');
      expect(find.textContaining('HTTP 503'), findsOneWidget);
      expect(session().selectedServerSubtitle, 3);
      Navigator.of(tester.element(find.byType(PlayerPage))).pop();
      await wait(() => find.text('Server SRT').evaluate().isEmpty);
      fail = false;
      await select('Retry subtitle');
      await wait(
        () => session().selectedServerSubtitle == 4 && page().menuOpen == false,
      );
      await session().selectSubtitle(SubtitleTrack.no());
      expect(session().selectedServerSubtitle, isNull);
      await select('Server SRT');
      await wait(
        () => session().selectedServerSubtitle == 7 && page().menuOpen == false,
      );
      await page().exit();
      await tester.pumpAndSettle();
      await open();
      await wait(() => session().selectedServerSubtitle == 7);
      // A later explicit choice cancels a pending download and cannot be replaced
      // by that download's eventual response.
      final pending = session().selectServerSubtitle(
        session().serverSubtitles.last,
      );
      await slowArrived.future;
      await session().selectSubtitle(SubtitleTrack.no());
      releaseSlow.complete();
      await pending;
      expect(session().selectedServerSubtitle, isNull);
      expect(
        app.preferences.getString('subtitle/${server.id}/subtitle-source'),
        'no',
      );
      await page().exit();
      await tester.pumpAndSettle();
      // First playback of a STRM with no embedded subtitle or saved choice.
      final plain = 'http://127.0.0.1:$fixturePort/proxy/Videos/plain/stream';
      source['DirectStreamUrl'] = source['Path'] = plain;
      source['MediaStreams'] = [source['MediaStreams'][1]];
      await app.preferences.remove('subtitle/${server.id}/subtitle-source');
      await open();
      await wait(() => session().selectedServerSubtitle == 7);
      await wait(() => captionText.evaluate().isNotEmpty);
      expect(
        app.preferences.getString('subtitle/${server.id}/subtitle-source'),
        isNull,
      );
      await page().exit();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
}
