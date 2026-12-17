import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/player/media_relay.dart';

void main() {
  late HttpServer server;
  late MediaRelay relay;
  late Uri url;
  final ranges = <String?>[];

  setUp(() async {
    ranges.clear();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final address = 'http://127.0.0.1:${server.port}';
    final api = MediaApi(
      Server(
        id: 'fixture',
        name: 'fixture',
        address: address,
        protocol: 'emby',
        userId: 'u',
        userName: 'user',
        deviceId: 'device',
        token: 'test-token',
      ),
    );
    relay = MediaRelay.local(api, Uri.parse('$address/stream'), {
      'Container': 'mkv',
    }, rangeIdleTimeout: const Duration(milliseconds: 150));
    url = await relay.open();
  });
  tearDown(() async {
    relay.close();
    await server.close(force: true);
  });

  test(
    'refreshes the redirect and resumes exactly after delivered bytes',
    () async {
      final bytes = Uint8List.fromList(List.generate(524310, (i) => i % 251));
      final locations = <String>[];
      server.listen((req) async {
        final out = req.response;
        if (req.uri.path == '/stream') {
          ranges.add(req.headers.value('range'));
          await out.redirect(Uri.parse('/cdn/${ranges.length}'));
          return;
        }
        locations.add(req.uri.path);
        final (start, end) = switch (locations.length) {
          1 => (10, bytes.length - 1),
          2 => (14, 524301),
          _ => (524302, bytes.length - 1),
        };
        out.statusCode = 206;
        out.headers.set('content-range', 'bytes $start-$end/${bytes.length}');
        out.contentLength = end - start + 1;
        if (locations.length == 1) {
          out.bufferOutput = false;
          out.add(bytes.sublist(10, 14));
          await out.flush();
          return;
        }
        out.add(bytes.sublist(start, end + 1));
        await out.close();
      });
      final result = await http.get(url, headers: {'range': 'bytes=10-'});
      expect(ranges, ['bytes=10-', 'bytes=14-524301', 'bytes=524302-524309']);
      expect(locations, ['/cdn/1', '/cdn/2', '/cdn/3']);
      expect(result.headers['content-range'], 'bytes 10-524309/524310');
      expect(result.bodyBytes, bytes.sublist(10));
    },
  );

  test(
    'a live player resumes a range after the upstream socket closes',
    () async {
      server.listen((req) async {
        ranges.add(req.headers.value('range'));
        final out = req.response;
        out.statusCode = 206;
        if (ranges.length == 1) {
          out.headers.set('content-range', 'bytes 0-5/8');
          out.contentLength = 6;
          final socket = await out.detachSocket();
          socket.add([1, 2]);
          await socket.flush();
          socket.destroy();
          return;
        }
        out.headers.set('content-range', 'bytes 2-5/8');
        out.contentLength = 4;
        out.add([3, 4, 5, 6]);
        await out.close();
      });
      final result = await http.get(url, headers: {'Range': 'bytes=0-5'});
      expect(ranges, ['bytes=0-5', 'bytes=2-5']);
      expect(result.statusCode, 206);
      expect(result.headers['content-range'], 'bytes 0-5/8');
      expect(result.bodyBytes, [1, 2, 3, 4, 5, 6]);
    },
  );

  test('a seek cancels a range without retrying its closed connection', () async {
    final more = Completer<void>();
    final done = Completer<void>();
    server.listen((req) async {
      final range = req.headers.value('range');
      ranges.add(range);
      final out = req.response;
      out.statusCode = 206;
      if (range == 'bytes=0-') {
        out.headers.set('content-range', 'bytes 0-1048575/1048576');
        out.contentLength = 1048576;
        final socket = await out.detachSocket();
        try {
          socket.add(Uint8List(32768));
          await socket.flush();
          await more.future;
          // Force the relay to notice the player abandoned this range.
          for (var i = 0; i < 12; i++) {
            socket.add(Uint8List(32768));
            await socket.flush();
          }
        } on SocketException {
          // The consumer discarded this range.
        } finally {
          socket.destroy();
          if (!done.isCompleted) done.complete();
        }
        return;
      }
      out.headers.set('content-range', 'bytes 800000-800002/1048576');
      out.contentLength = 3;
      out.add([1, 2, 3]);
      await out.close();
    });
    final downstream = await Socket.connect(url.host, url.port);
    downstream.write(
      'GET ${url.path} HTTP/1.1\r\nHost: ${url.authority}\r\nRange: bytes=0-\r\n\r\n',
    );
    await downstream.flush();
    await downstream.first.timeout(const Duration(seconds: 2));
    downstream.destroy();
    more.complete();
    await done.future.timeout(const Duration(seconds: 2));
    final next = await http.get(url, headers: {'Range': 'bytes=800000-800002'});
    expect(next.bodyBytes, [1, 2, 3]);
    await Future<void>.delayed(const Duration(milliseconds: 230));
    expect(ranges, ['bytes=0-', 'bytes=800000-800002']);
  });

  for (final mode in ['wrong range', 'stalled', 'closed']) {
    test('stops recovery when $mode', () async {
      final started = Completer<void>();
      server.listen((req) async {
        ranges.add(req.headers.value('range'));
        final out = req.response;
        out.statusCode = 206;
        out.contentLength = 4;
        out.headers.set('content-range', 'bytes 0-3/8');
        if (ranges.length > 1 && mode == 'wrong range') {
          out.headers.set('content-range', 'bytes 4-7/8');
          out.add([5, 6, 7, 8]);
          await out.close();
          return;
        }
        final socket = await out.detachSocket();
        addTearDown(socket.destroy);
        await socket.flush();
        if (!started.isCompleted) started.complete();
      });
      final result = http
          .get(url, headers: {'range': 'bytes=0-3'})
          .then((r) => r.statusCode, onError: (Object _) => -1);
      await started.future;
      if (mode == 'closed') relay.close();
      expect(await result.timeout(const Duration(seconds: 4)), isNot(206));
      expect(
        ranges.length,
        mode == 'closed'
            ? 1
            : mode == 'stalled'
            ? 3
            : 2,
      );
    });
  }
}
