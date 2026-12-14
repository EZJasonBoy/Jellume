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
