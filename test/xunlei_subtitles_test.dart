import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jellume/core/http_transport.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/xunlei_subtitles.dart';
import 'package:jellume/player/subtitle_search.dart';

void main() {
  test('prefills only title and episode metadata', () {
    expect(
      subtitleQuery(
        MediaItem({
          'OriginalTitle': 'Demo',
          'Name': '本片',
          'Path': '/private/video',
        }),
      ),
      '本片',
    );
    expect(
      subtitleQuery(
        MediaItem({
          'Type': 'Episode',
          'SeriesName': 'A Show',
          'IndexNumber': 3,
          'ParentIndexNumber': 1,
          'Name': 'Pilot',
        }),
      ),
      'A Show.S01E03',
    );
  });

  test('Chinese and English names pass through unchanged and only trusted downloads survive', () async {
    const url = 'https://subtitle.v.geilijiasu.com/AB/demo.ass';
    const ass =
        '[Script Info]\n[Events]\nDialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,示例\n';
    final queries = <String>[];
    final service = XunleiSubtitles(
      client: MockClient((req) async {
        expect(req.headers.containsKey('authorization'), isFalse);
        expect(req.headers.containsKey('x-emby-token'), isFalse);
        if (req.url.toString() == url) {
          return http.Response.bytes(utf8.encode(ass), 200);
        }
        expect(req.url.origin, 'https://api-shoulei-ssl.xunlei.com');
        expect(req.url.path, '/oracle/subtitle');
        expect(req.url.queryParameters.keys, ['name']);
        queries.add(req.url.queryParameters['name']!);
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'code': 0,
              'data': [
                {
                  'name': 'Demo.ass',
                  'duration': 123456,
                  'languages': ['简体', '英文'],
                  'url': url,
                },
                {'url': url},
                {'url': 'https://other.invalid/demo.ass'},
                {'url': 'http://subtitle.v.geilijiasu.com/demo.ass'},
                {'url': 'https://subtitle.v.geilijiasu.com/demo.zip'},
              ],
            }),
          ),
          200,
        );
      }),
    );
    addTearDown(service.close);
    final scope = RequestScope();
    for (final query in ['示例 第1集', 'Demo & Test.S01E01']) {
      final result = (await service.search(query, scope)).single;
      expect(result.languages, ['简体', '英文']);
      expect(result.duration.inMilliseconds, 123456);
      expect(result.format, 'ASS');
      final bytes = await service.download(result, scope);
      expect(
        utf8.decode(prepareOnlineSubtitle((bytes: bytes, appleTv: false))),
        ass,
      );
      expect(
        utf8.decode(prepareOnlineSubtitle((bytes: bytes, appleTv: true))),
        startsWith('1\n00:00:01,000 --> 00:00:02,000\n示例'),
      );
    }
    expect(queries, ['示例 第1集', 'Demo & Test.S01E01']);
    expect(
      () => prepareOnlineSubtitle((
        bytes: utf8.encode('<html>blocked</html>'),
        appleTv: false,
      )),
      throwsFormatException,
    );
  });

  test(
    'normalizes legacy GBK and Big5 before playback and translation',
    () async {
      for (final entry in {
        '简体': [214, 208, 206, 196, 215, 214, 196, 187],
        '繁体': [164, 164, 164, 229, 166, 114, 185, 245],
      }.entries) {
        final service = XunleiSubtitles(
          client: MockClient(
            (_) async => http.Response.bytes(entry.value, 200),
          ),
        );
        addTearDown(service.close);
        final bytes = await service.download((
          uri: Uri.parse('https://subtitle.v.geilijiasu.com/demo.srt'),
          languages: [entry.key],
          format: 'SRT',
          title: 'Demo',
          duration: Duration.zero,
        ), RequestScope());
        expect(utf8.decode(bytes), '中文字幕');
      }
    },
  );

  test(
    'late result cancelled, failed query retried, empty page distinguished',
    () async {
      final pending = Completer<http.Response>();
      var count = 0;
      final service = XunleiSubtitles(
        client: MockClient(
          (req) async => switch (count++) {
            0 => pending.future,
            1 => http.Response('blocked', 403),
            2 => http.Response('unknown page', 200),
            _ => http.Response('{"code":0,"data":[]}', 200),
          },
        ),
      );
      addTearDown(service.close);
      final old = RequestScope();
      final request = service.search('old', old);
      await Future<void>.delayed(Duration.zero);
      old.cancel();
      pending.complete(http.Response('late', 200));
      await expectLater(request, throwsA(isA<Cancelled>()));
      await expectLater(
        service.search('new', RequestScope()),
        throwsA(isA<ApiException>()),
      );
      await expectLater(
        service.search('new', RequestScope()),
        throwsFormatException,
      );
      expect(await service.search('new', RequestScope()), isEmpty);
    },
  );
}
