import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/player/media_relay.dart';
import 'package:jellume/player/relay_metrics.dart';
import 'package:jellume/player/player_cache.dart';
import 'package:jellume/player/tv_disk_cache.dart';
import 'package:jellume/sync/server_sync.dart';

void main() {
  const mib = 1024 * 1024;
  late Directory root;
  late PlayerCacheStorage storage;
  var free = 0;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('tv-cache-test');
    free = 20 * 1024 * mib;
    storage = PlayerCacheStorage(
      rootDirectory: () async => root,
      availableBytes: (_) async => free,
    );
  });
  tearDown(() => root.delete(recursive: true));

  test('backup validates both windows and preserves old defaults', () {
    final imported = planSettingsImport({}, {'playerCacheSizeMB': 500});
    expect(imported.settings[tvForwardCacheSetting], 128);
    expect(imported.settings[tvBackCacheSetting], 32);
    for (final key in [tvForwardCacheSetting, tvBackCacheSetting]) {
      expect(validateSettings({key: 8192})[key], 8192);
      for (final bad in [0, 8193, 2.5]) {
        expect(() => validateSettings({key: bad}), throwsFormatException);
      }
    }
  });

  test('RAM thresholds, independent maxima, reserve and release', () async {
    expect(await TvDiskCache.prepare(192, 64, store: storage), isNull);
    final large = (await TvDiskCache.prepare(8192, 8192, store: storage))!;
    expect(large.forwardBytes, (8192 - 192) * mib);
    expect(large.backBytes, (8192 + 192) * mib);
    await large.close();
    free = 1027 * mib;
    final reduced = (await TvDiskCache.prepare(192, 8192, store: storage))!;
    expect(reduced.forwardBytes, 0);
    expect(reduced.backBytes, 3 * mib);
    await reduced.close();
    free = 1024 * mib;
    expect(await TvDiskCache.prepare(8192, 8192, store: storage), isNull);
    expect(root.listSync(), isEmpty);
  });

  test(
    'relay falls back when a server ignores ranges or a disk file disappears',
    () async {
      final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => origin.close(force: true));
      final address = 'http://127.0.0.1:${origin.port}';
      final api = MediaApi(
        Server.fromJson({
          'address': address,
          'userId': 'fixture',
          'id': 'fixture',
        }),
      );
      origin.listen((req) async {
        if (req.uri.path == '/ranges' && req.headers.value('range') != null) {
          req.response.statusCode = 206;
          req.response.headers.set('content-range', 'bytes 0-2/3');
        }
        req.response.contentLength = 3;
        req.response.add([3, 2, 1]);
        await req.response.close();
      });
      for (final support in [false, true]) {
        final cache = (await TvDiskCache.prepare(512, 64, store: storage))!;
        final relay = MediaRelay.local(
          api,
          Uri.parse('$address/${support ? "ranges" : "whole"}'),
          {'Container': 'mkv'},
          cache: cache,
        );
        addTearDown(relay.close);
        final url = await relay.open();
        expect((await http.get(url)).bodyBytes, [3, 2, 1]);
        expect(cache.storedBytes, support ? 3 : 0);
        if (support) {
          await root
              .listSync(recursive: true)
              .whereType<File>()
              .single
              .delete();
        }
        expect((await http.get(url)).bodyBytes, [3, 2, 1]);
        await cache.close();
      }
    },
  );

  test(
    'relay prefetches, wraps, reuses history and handles an uncached seek',
    () async {
      final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => origin.close(force: true));
      final bytes = Uint8List.fromList(List.generate(5 * mib, (i) => i % 251));
      final starts = <int>[];
      origin.listen((req) async {
        final range = req.headers.value('range')!;
        final start = int.parse(range.substring(6).split('-').first);
        starts.add(start);
        req.response.statusCode = 206;
        req.response.headers.set(
          'content-range',
          'bytes $start-${bytes.length - 1}/${bytes.length}',
        );
        req.response.contentLength = bytes.length - start;
        req.response.add(Uint8List.sublistView(bytes, start));
        try {
          await req.response.close();
        } on SocketException {
          /* seek */
        }
      });
      final address = 'http://127.0.0.1:${origin.port}';
      final api = MediaApi(
        Server.fromJson({
          'address': address,
          'userId': 'fixture',
          'id': 'fixture',
        }),
      );
      free = 1026 * mib;
      final cache = (await TvDiskCache.prepare(193, 100, store: storage))!;
      final metrics = RelayMetrics(() => 100);
      final relay = MediaRelay.local(
        api,
        Uri.parse('$address/film'),
        {'Container': 'mkv'},
        cache: cache,
        metrics: metrics,
      );
      addTearDown(relay.close);
      final url = await relay.open();
      Future<void> check(int start, int stop) async {
        final result = await http.get(
          url,
          headers: {'Range': 'bytes=$start-${stop - 1}'},
        );
        expect(result.statusCode, 206);
        expect(
          result.headers['content-range'],
          'bytes $start-${stop - 1}/${bytes.length}',
        );
        expect(result.bodyBytes, Uint8List.sublistView(bytes, start, stop));
      }

      await check(0, 100);
      final file = root.listSync(recursive: true).whereType<File>().single;
      for (var i = 0; i < 100 && cache.storedBytes < cache.forwardBytes; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(file.lengthSync(), greaterThanOrEqualTo(512 * 1024));
      expect(cache.storedBytes, mib);
      // Both a hit and a GET at the write cursor reuse the paused prefetch.
      await check(50, 100);
      expect(metrics.bytes.output, 150);
      expect(metrics.snapshot()['first_media_output_ms'], 100);
      expect(metrics.snapshot(), isNot(contains('last_issue')));
      await check(mib, mib + 10);
      expect(starts, [0]);
      await check(100, 3 * mib + 10);
      await check(3 * mib - 1000, 3 * mib);
      expect(starts, [0]);
      expect(file.lengthSync(), lessThanOrEqualTo(2 * mib));
      await check(11, 300);
      expect(starts, [0, 11]);
      await cache.close();
      expect(root.listSync(), isEmpty);
    },
  );
}
