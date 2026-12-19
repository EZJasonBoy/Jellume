import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jellume/core/ai_service.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/player/translated_subtitles.dart';
import 'package:jellume/ui/ai_settings.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FakeTranslator extends AiService {
  FakeTranslator()
    : super('fixture', 'https://example.invalid/v1', 'synthetic', 'test');
  final calls = <int>[];
  bool fail = false;
  Completer<void>? delay;
  @override
  Future<Map<int, String>> translate(
    Map<int, String> lines,
    String language,
    RequestScope scope, {
    List<String> context = const [],
  }) async {
    calls.add(lines.keys.first);
    if (fail) throw const ApiException(401);
    await delay?.future;
    return lines.map((i, t) => MapEntry(i, '$language-$t'));
  }
}

void main() {
  test(
    'model discovery preserves prefixes and never follows redirects with a key',
    () async {
      const service = AiService(
        'fixture',
        'https://example.invalid/proxy/v1/',
        'synthetic',
        'test',
      );
      var calls = 0;
      await http.runWithClient(
        () async {
          expect(await service.models(RequestScope(), (_, _) async => true), ['a', 'b']);
          await expectLater(
            service.models(RequestScope(), (_, _) async => true),
            throwsFormatException,
          );
        },
        () => MockClient((request) async {
          expect(request.url.path, '/proxy/v1/models');
          expect(request.url.query, isEmpty);
          expect(request.headers['Authorization'], 'Bearer synthetic');
          expect(request.followRedirects, isFalse);
          if (++calls == 1) {
            return http.Response('{"data":[{"id":"b"},{"id":"a"}]}', 200);
          }
          return http.Response(
            '',
            302,
            headers: {'location': 'https://other.invalid/'},
          );
        }),
      );
      expect(calls, 2);
    },
  );
  test(
    'SRT, WebVTT and styled ASS preserve timing, overlapping cues and commas',
    () {
      final lines = parseCaptions(
        'WEBVTT\n\n00:01.001 --> 00:03.012 align:start\n<i>Hi</i>\n\nb\n00:02.003 --> 00:02.700\nWorld',
      );
      final track = CaptionTrack(lines, 'English');
      expect(track.at(1000), '');
      expect(track.at(2003), 'Hi\nWorld');
      expect(track.at(2700), 'Hi');
      expect(track.at(3012), '');
      track.translated[0] = 'Hello';
      expect(parseCaptions(track.srt).first.start, 1001);
      expect(parseCaptions(track.srt).first.text, 'Hello');
      final ass = parseCaptions(
        '[Events]\r\nFormat: Layer, Start, End, Style, Text\r\nDialogue: 0,0:00:01.21,0:00:05.00,Default,{\\i1}one,two\\Nthree',
      );
      expect(ass.single.text, 'one,two\nthree');
      expect(ass.single.start, 1210);
      expect(() => parseCaptions('invalid'), throwsFormatException);
    },
  );
  test('reject missing, empty and mismatched ids and unsafe endpoints', () {
    for (final data in [
      {},
      {'5': ''},
      {'4': 'hello'},
      {'5': 'ok', '6': 'oops'},
    ]) {
      expect(() => validateTranslations(data, [5]), throwsFormatException);
    }
    expect(FakeTranslator().endpoint('models').path, '/v1/models');
    for (final url in [
      'http://example.invalid',
      'http://localhost',
      'https://u:p@example.invalid',
      'https://example.invalid?key=value',
    ]) {
      expect(
        () => AiService('', url, 'synthetic', '').endpoint('models'),
        throwsFormatException,
      );
    }
  });
  CaptionTrack makeTrack() => CaptionTrack(
    List.generate(60, (i) => CaptionLine(i * 1000, (i + 1) * 1000, 'line$i')),
    'English',
  );
  test('seek priority, cached restart and account isolation', () async {
    final dir = await Directory.systemTemp.createTemp('caption-test');
    addTearDown(() => dir.delete(recursive: true));
    final cache = TranslationCache(dir);
    final service = FakeTranslator();
    var time = 26000;
    final job = CaptionTranslation([makeTrack(), null], () => time);
    job.addListener(() {
      if (job.done > 0) time = 0;
    });
    await job.run(service, 'a', cache);
    expect(service.calls, [24, 0, 48]);
    expect(job.done, 60);
    expect(job.tracks.first!.at(25000), 'English-line25');
    final replay = CaptionTranslation([makeTrack()], () => 0);
    await replay.run(service, 'a', cache);
    expect(service.calls.length, 3);
    expect(replay.done, 60);
    await CaptionTranslation([makeTrack()], () => 0).run(service, 'b', cache);
    expect(service.calls.length, 6);
  });
  test(
    'auth failure stops requests, retry resumes and late results are ignored',
    () async {
      final service = FakeTranslator()..fail = true;
      final job = CaptionTranslation([makeTrack()], () => 0);
      await job.run(service, 'a', null);
      expect(job.failed, true);
      expect(job.tracks.first!.at(0), 'line0');
      expect(service.calls, [0]);
      service.fail = false;
      service.delay = Completer<void>();
      final retry = job.run(service, 'a', null);
      job.dispose();
      service.delay!.complete();
      await retry;
      expect(job.done, 0);
      expect(service.calls, [0, 0]);
    },
  );
  test(
    'hidden playback waits before sending, identical tracks translate once',
    () async {
      final track = makeTrack();
      final job = CaptionTranslation([track, track], () => 0)..setPaused(true);
      final service = FakeTranslator();
      final pending = job.run(service, 'a', null);
      expect(service.calls, isEmpty);
      job.setPaused(false);
      await pending;
      expect(job.done, 60);
      expect(job.total, 60);
      expect(service.calls, [0, 24, 48]);
    },
  );
  testWidgets(
    'service settings store credentials outside preferences and clear key on host change',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final app = AppState(await SharedPreferences.getInstance());
      addTearDown(app.dispose);
      await tester.pumpWidget(MaterialApp(home: AiSettingsPage(app: app)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('添加服务'));
      await tester.pumpAndSettle();
      final fields = find.byType(TextField);
      await tester.enterText(fields.at(2), 'synthetic');
      await tester.enterText(fields.at(1), 'https://example.invalid/v1');
      expect(tester.widget<TextField>(fields.at(2)).controller!.text, isEmpty);
      await tester.enterText(fields.at(2), 'synthetic');
      for (final i in [0, 1, 2, 3]) {
        expect(tester.widget<TextField>(fields.at(i)).enableSuggestions, i != 2);
      }
      await tester.tap(find.byTooltip('显示或隐藏密钥'));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(fields.at(2)).obscureText, isFalse);
      expect(tester.widget<TextField>(fields.at(2)).enableSuggestions, isFalse);
      await tester.enterText(fields.at(3), 'test-model');
      await tester.ensureVisible(find.text('保存'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect((await AiSettings(app).load()).single.key, 'synthetic');
      expect(app.preferences.getKeys(), isEmpty);
      expect(find.text('test-model'), findsOneWidget);
    },
  );
  for (final apple in [true, false]) {
    testWidgets('TV remote opens and returns to add service apple=$apple', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final app = AppState(await SharedPreferences.getInstance());
      addTearDown(app.dispose);
      await tester.pumpWidget(
        TvMode(
          enabled: true,
          appleTv: apple,
          child: MaterialApp(home: AiSettingsPage(app: app)),
        ),
      );
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(find.text('获取模型列表'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('添加服务'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(find.text('获取模型列表'), findsOneWidget);
    });
  }
}
