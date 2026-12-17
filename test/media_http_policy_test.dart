import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/direct_update.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/playback_quality.dart';
import 'package:jellume/player/danmaku.dart';
import 'package:jellume/player/dlna.dart';
import 'package:jellume/player/hls_routes.dart';
import 'package:jellume/player/media_relay.dart';

void main() {
  test(
    'a mislabeled HLS playlist cannot pass as a static file or segment',
    () async {
      final source = Stream<List<int>>.fromIterable([
        utf8.encode('#EXT'),
        utf8.encode('M3U\nhttp://203.0.113.1/index.m3u8'),
      ]);
      await expectLater(
        rejectNestedPlaylist(source),
        emitsError(isA<FormatException>()),
      );
    },
  );

  const public = 'http://203.0.113.5/file';
  MediaApi media(String address) {
    final api = MediaApi(
      Server.fromJson({'id': 'test', 'address': address, 'token': 'secret'}),
    );
    addTearDown(api.close);
    return api;
  }

  test(
    'blocked resources never reach the HTTP client or native playback',
    () async {
      final api = media('https://server.invalid/proxy');
      final blocked = media(public);
      final target = Uri.parse(public);
      expect(() => api.resolveMedia(public), throwsFormatException);
      expect(
        () => originalPlaybackUri(blocked, 'video', {'Id': 'a'}, 'session'),
        throwsFormatException,
      );
      expect(api.resolveMedia('http://192.168.1.1/video').hasQuery, false);
      expect(api.resolveMedia('https://cdn.invalid/video').hasQuery, false);
      expect(api.resolveMedia('/video').path, '/proxy/video');
      await expectLater(
        api.subtitleBytes(target, RequestScope()),
        throwsFormatException,
      );
      expect(
        api
            .serverSubtitles('test', {
              'MediaStreams': [
                for (final url in [public, '/ok'])
                  {'Type': 'Subtitle', 'DeliveryUrl': url},
              ],
            })
            .single
            .uri
            .path,
        '/proxy/ok',
      );
      final service = DanmakuService();
      addTearDown(service.close);
      await expectLater(service.request(target), throwsFormatException);
      final tv = DlnaRenderer(
        'test',
        'tv',
        'service',
        target,
        InternetAddress.loopbackIPv4,
      );
      final client = MockClient(
        (request) async => fail('unexpected network request'),
      );
      addTearDown(client.close);
      await expectLater(tv.action(client, 'Play'), throwsFormatException);
      for (final relay in [
        MediaRelay.local(api, target, {}),
        MediaRelay.sampling(api, target, {}),
      ]) {
        addTearDown(relay.close);
        await expectLater(relay.open(), throwsFormatException);
      }
    },
  );

  test('GitHub follows HTTPS release assets only and rejects a later downgrade', () async {
    for (final location in [
      'http://github.com/file',
      'https://other.invalid/file',
      'http://127.0.0.1/file',
    ]) {
      final sent = <String>[];
      final update = DirectUpdate(
        client: MockClient((request) async {
          sent.add(request.url.host);
          return http.Response(
            '',
            302,
            headers: {
              'location': sent.length == 1
                  ? 'https://release-assets.githubusercontent.com/file?sig=xyz'
                  : location,
            },
          );
        }),
      );
      addTearDown(update.close);
      await expectLater(update.latest(0, ['arm64-v8a']), throwsFormatException);
      expect(sent, ['api.github.com', 'release-assets.githubusercontent.com']);
    }
  });

  Future<HttpServer> server(void Function(HttpRequest) handler) async {
    final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => origin.close(force: true));
    origin.listen((req) {
      handler(req);
      req.response.close();
    });
    return origin;
  }

  test('nested HLS resolves against final redirect and keeps credentials off CDN', () async {
    final cdn = await server((req) {
      expect(req.headers.value('x-emby-token'), isNull);
      expect(req.headers.value('authorization'), isNull);
      expect(req.uri.query, 'sig=a%2Fb+c');
      req.response.write('media');
    });
    final origin = await server((req) {
      switch (req.uri.path) {
        case '/master':
          req.response.statusCode = 302;
          req.response.headers.set('location', '/hls/master.m3u8');
        case '/hls/master.m3u8':
          req.response.write(
            '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=999\nchild?api_key=secret',
          );
        case '/hls/child':
          req.response.write(
            '#EXTM3U\n#EXT-X-MAP:URI="init.mp4"\n#EXTINF:5,\nhttp://127.0.0.1:${cdn.port}/file.ts?sig=a%2Fb+c&api_key=secret',
          );
        case '/hls/init.mp4':
          req.response.write('init');
        default:
          fail(req.uri.path);
      }
    });
    final api = media('http://127.0.0.1:${origin.port}');
    final relay = MediaRelay.local(
      api,
      api.resolveMedia('/master'),
      {},
      hls: true,
    );
    addTearDown(relay.close);
    final local = await relay.open();
    final master = await http.read(local);
    expect(master, isNot(contains('secret')));
    final child = await http.read(
      local.resolve(master.trim().split('\n').last),
    );
    expect(child, isNot(contains('secret')));
    final init = RegExp('URI="([^"]+)"').firstMatch(child)![1]!;
    expect(await http.read(local.resolve(init)), 'init');
    expect(
      await http.read(local.resolve(child.trim().split('\n').last)),
      'media',
    );
  });

  test(
    'HLS denies unsafe playlists, attributes, segments and redirect hops',
    () async {
      var content = '';
      final origin = await server((req) {
        if (req.uri.path == '/master') {
          req.response.write('#EXTM3U\n$content');
        } else {
          req.response.statusCode = 302;
          req.response.headers.set('location', public);
        }
      });
      final api = media('http://127.0.0.1:${origin.port}');
      final relay = MediaRelay.local(api, api.url('/master'), {}, hls: true);
      addTearDown(relay.close);
      final local = await relay.open();
      for (final line in [
        public,
        '#EXT-X-STREAM-INF:BANDWIDTH=999\n$public',
        '#EXT-X-KEY:METHOD=AES-128,URI="$public"',
        '#EXT-X-MEDIA:TYPE=AUDIO,URI="$public"',
        '#EXT-X-MAP:URI="file:///bad"',
      ]) {
        content = line;
        expect((await http.get(local)).statusCode, 502);
      }
      content = 'file.ts';
      final path = (await http.read(local)).trim().split('\n').last;
      expect((await http.get(local.resolve(path))).statusCode, 502);
      expect(relay.upstreamStatus, 'stream-error');
    },
  );
}
