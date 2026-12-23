import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'package:jellume/core/api.dart';
import 'package:jellume/core/client_identity.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/network_proxy.dart';
import 'package:jellume/player/media_relay.dart';

void main() {
  test(
    'subtitle inspection follows GET offsets without changing the response',
    () async {
      final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => origin.close(force: true));
      const data = [1, 2, 3, 4, 5, 6];
      final requests = <String>[];
      origin.listen((request) async {
        final range = request.headers.value('range');
        requests.add('${request.method} ${range ?? "full"}');
        final response = request.response;
        if (range != null) {
          response.statusCode = HttpStatus.partialContent;
          response.headers.set('content-range', 'bytes 2-5/6');
        }
        final bytes = range == null ? data : data.sublist(2);
        response.contentLength = bytes.length;
        if (request.method == 'GET') response.add(bytes);
        await response.close();
      });
      final url = 'http://127.0.0.1:${origin.port}';
      final api = MediaApi(Server.fromJson({'id': 'lab', 'address': url}));
      addTearDown(api.close);
      final inspected = <int, List<int>>{};
      final relay = MediaRelay.local(
        api,
        Uri.parse('$url/test.mkv'),
        {'Container': 'mkv'},
        inspectRange: (offset) {
          final received = inspected[offset] = <int>[];
          return received.addAll;
        },
      );
      addTearDown(relay.close);
      final local = await relay.open();
      await http.head(local);
      expect(inspected, isEmpty);
      expect((await http.get(local)).bodyBytes, data);
      final partial = await http.get(local, headers: {'range': 'bytes=2-'});
      expect(partial.bodyBytes, data.sublist(2));
      expect(inspected, {0: data, 2: data.sublist(2)});
      expect(requests, ['HEAD full', 'GET full', 'GET bytes=2-']);
    },
  );

  test('local media rejection keeps only the upstream status', () async {
    final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => origin.close(force: true));
    origin.listen((req) {
      req.response.statusCode = HttpStatus.forbidden;
      req.response.close();
    });
    final url = 'http://127.0.0.1:${origin.port}';
    final api = MediaApi(Server.fromJson({'id': 'lab', 'address': url}));
    addTearDown(api.close);
    final relay = MediaRelay.local(
      api,
      Uri.parse('$url/video?api_key=secret'),
      {'Container': 'mkv'},
    );
    addTearDown(relay.close);
    final response = await http.get(await relay.open());
    expect(response.statusCode, 403);
    expect((relay.upstreamFailure as ApiException).status, 403);
    expect(relay.upstreamStatus, 'HTTP-403');
    expect(relay.diagnostic, isNot(contains('secret')));
  });

  test(
    'local relay follows cross-origin 302 redirects without leaking credentials',
    () async {
      final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final cdn = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        await origin.close(force: true);
        await cdn.close(force: true);
      });

      final originHeaders = <String, String?>{};
      final cdnHeaders = <String, String?>{};

      String? cdnQuery;
      origin.listen((req) async {
        originHeaders['user-agent'] = req.headers.value('user-agent');
        originHeaders['x-emby-token'] = req.headers.value('x-emby-token');
        originHeaders['authorization'] = req.headers.value('authorization');
        originHeaders['range'] = req.headers.value('range');
        req.response.statusCode = HttpStatus.movedTemporarily;
        req.response.headers.set(
          HttpHeaders.locationHeader,
          'http://127.0.0.1:${cdn.port}/direct/video.mkv?sign=a%2Fb+c&tag=1&${req.uri.query}&tag=2&api_key=cdn',
        );
        await req.response.close();
      });

      cdn.listen((req) async {
        cdnQuery = req.uri.query;
        cdnHeaders['x-emby-token'] = req.headers.value('x-emby-token');
        cdnHeaders['x-emby-authorization'] = req.headers.value(
          'x-emby-authorization',
        );
        cdnHeaders['authorization'] = req.headers.value('authorization');
        cdnHeaders['user-agent'] = req.headers.value('user-agent');
        cdnHeaders['range'] = req.headers.value('range');
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set('content-type', 'video/x-matroska');
        req.response.headers.set('content-range', 'bytes 0-3/10');
        req.response.contentLength = 4;
        if (req.method == 'GET') req.response.add([10, 20, 30, 40]);
        await req.response.close();
      });

      final api = MediaApi(
        Server(
          id: 'test',
          name: 'fixture',
          protocol: 'emby',
          userId: 'u',
          userName: 'fixture',
          token: 'secret-token',
          deviceId: 'dev-1',
          address: 'http://127.0.0.1:${origin.port}/emby',
        ),
        identity: ClientIdentity(
          (key) => key == customUserAgentSetting ? 'Custom/2.0 (Mobile)' : null,
        ),
      );
      final relay = MediaRelay.local(
        api,
        Uri.parse('http://127.0.0.1:${origin.port}/emby/Videos/1/stream?api_key=secret-token&ApiKey=secret%2Dtoken'),
        {'Container': 'mkv'},
      );
      addTearDown(relay.close);

      final url = await relay.open();
      final res = await http.get(url, headers: {'Range': 'bytes=0-3'});
      expect(res.statusCode, HttpStatus.partialContent);
      expect(relay.upstreamStatus, 'HTTP-206');
      expect(relay.upstreamFailure, isNull);
      expect(res.bodyBytes, [10, 20, 30, 40]);
      expect(res.headers['content-range'], 'bytes 0-3/10');

      expect(originHeaders['x-emby-token'], 'secret-token');
      expect(originHeaders['user-agent'], 'Custom/2.0 (Mobile)');
      expect(originHeaders['range'], 'bytes=0-3');

      expect(cdnQuery, 'sign=a%2Fb+c&tag=1&tag=2&api_key=cdn');
      expect(cdnHeaders['x-emby-token'], isNull);
      expect(cdnHeaders['x-emby-authorization'], isNull);
      expect(cdnHeaders['authorization'], isNull);
      expect(cdnHeaders['user-agent'], 'Custom/2.0 (Mobile)');
      expect(cdnHeaders['range'], 'bytes=0-3');
    },
  );

  test(
    'local relay preserves credentials on same-origin redirects and rejects loops or unsafe targets',
    () async {
      final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => origin.close(force: true));

      String? targetToken;
      origin.listen((req) async {
        switch (req.uri.path) {
          case '/same-start':
            req.response.statusCode = HttpStatus.temporaryRedirect;
            req.response.headers.set(HttpHeaders.locationHeader, '/same-final');
          case '/same-final':
            targetToken = req.headers.value('x-emby-token');
            req.response.statusCode = HttpStatus.ok;
            req.response.contentLength = 2;
            req.response.add([7, 8]);
          case '/loop':
            req.response.statusCode = HttpStatus.found;
            req.response.headers.set(HttpHeaders.locationHeader, '/loop');
          case '/bad-scheme':
            req.response.statusCode = HttpStatus.found;
            req.response.headers.set(
              HttpHeaders.locationHeader,
              'file:///etc/passwd',
            );
          case '/bad-userinfo':
            req.response.statusCode = HttpStatus.found;
            req.response.headers.set(
              HttpHeaders.locationHeader,
              'http://user:pass@127.0.0.1:${origin.port}/same-final',
            );
          case '/playlist':
            req.response.statusCode = HttpStatus.found;
            req.response.headers.set(HttpHeaders.locationHeader, '/master.m3u8');
          case '/master.m3u8':
            req.response.statusCode = HttpStatus.ok;
            req.response.headers.set(
              'content-type',
              'application/vnd.apple.mpegurl',
            );
            req.response.write('#EXTM3U\n');
        }
        await req.response.close();
      });

      final api = MediaApi(
        Server(
          id: 'test',
          name: 'fixture',
          protocol: 'jellyfin',
          userId: 'u',
          userName: 'fixture',
          token: 'same-origin-secret',
          deviceId: 'dev-1',
          address: 'http://127.0.0.1:${origin.port}',
        ),
      );

      Future<http.Response> fetchPath(String path) async {
        final relay = MediaRelay.local(
          api,
          Uri.parse('http://127.0.0.1:${origin.port}$path'),
          {'Container': 'mp4'},
        );
        addTearDown(relay.close);
        final url = await relay.open();
        return http.get(url);
      }

      final same = await fetchPath('/same-start');
      expect(same.statusCode, HttpStatus.ok);
      expect(same.bodyBytes, [7, 8]);
      expect(targetToken, 'same-origin-secret');

      expect((await fetchPath('/loop')).statusCode, HttpStatus.badGateway);
      expect(
        (await fetchPath('/bad-scheme')).statusCode,
        HttpStatus.badGateway,
      );
      expect(
        (await fetchPath('/bad-userinfo')).statusCode,
        HttpStatus.badGateway,
      );
      expect((await fetchPath('/playlist')).statusCode, HttpStatus.badGateway);
    },
  );

  test(
    'server route follows cross-origin public HTTP 302 for original media without credentials',
    () async {
      final proxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        AppNetwork.configure(NetworkProxy.off);
        await proxy.close(force: true);
      });
      AppNetwork.configure(
        NetworkProxy.tryParse('http://127.0.0.1:${proxy.port}', enabled: true)!,
      );
      String? cdnToken;
      String? cdnHost;
      proxy.listen((req) async {
        if (req.uri.path == '/emby/Videos/1/stream') {
          req.response.statusCode = HttpStatus.found;
          req.response.headers.set(
            HttpHeaders.locationHeader,
            'http://cdn.example.org:8080/direct/video.mp4?api_key=secret-token&k=v',
          );
        } else {
          cdnHost = req.headers.value(HttpHeaders.hostHeader);
          cdnToken = req.headers.value('x-emby-token');
          req.response.statusCode = HttpStatus.partialContent;
          req.response.headers.set('content-type', 'video/mp4');
          req.response.headers.set('content-range', 'bytes 0-3/4');
          req.response.contentLength = 4;
          req.response.add([1, 2, 3, 4]);
        }
        await req.response.close();
      });
      final api = MediaApi(
        Server.fromJson({
          'id': 'test',
          'address': 'http://192.168.1.27/emby',
          'protocol': 'emby',
          'token': 'secret-token',
        }),
      );
      addTearDown(api.close);
      final relay = MediaRelay.local(
        api,
        api.url('/Videos/1/stream', {'Static': true, 'api_key': 'secret-token'}),
        {'Container': 'mp4'},
      );
      addTearDown(relay.close);
      final response = await http.get(
        await relay.open(),
        headers: {'Range': 'bytes=0-3'},
      );
      expect(response.statusCode, HttpStatus.partialContent);
      expect(response.bodyBytes, [1, 2, 3, 4]);
      expect(cdnHost, 'cdn.example.org:8080');
      expect(cdnToken, isNull);
    },
  );
}
