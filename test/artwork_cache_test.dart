import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jellume/core/artwork_cache.dart';

void main() {
  late Directory root;
  late DateTime time;
  late int requests;
  late Future<http.Response> Function(http.Request) respond;
  final caches = <ArtworkCache>[];
  setUp(() async {
    root = await Directory.systemTemp.createTemp('artwork-cache-test-');
    time = DateTime(2026, 10, 21);
    requests = 0;
    respond = (_) async => http.Response.bytes(List.filled(10, 42), 200);
  });
  ArtworkCache create({
    int maxBytes = 512,
    int maxEntries = 100,
    Future<Directory> Function()? directory,
  }) {
    final cache = ArtworkCache(
      directory: directory ?? () async => root,
      clientFactory: () => MockClient((r) {
        requests++;
        return respond(r);
      }),
      now: () => time,
      maxBytes: maxBytes,
      maxEntries: maxEntries,
      maxImageBytes: 30,
    );
    caches.add(cache);
    return cache;
  }

  Future<Uint8List> load(
    ArtworkCache cache,
    String url, [
    String account = 'account',
  ]) async => cache.load(url, await cache.keyFor(url, account));
  test('artwork and Top Shelf reject public HTTP before sending headers', () async {
    await expectLater(load(create(), 'http://203.0.113.2/image'), throwsFormatException);
    expect(requests, 0);
  });

  test(
    'size accounting survives restart, repair, eviction and clear',
    () async {
      const a = 'https://a.invalid/a', b = 'https://a.invalid/b';
      final first = create();
      await load(first, a);
      await load(first, b);
      await first.flush();
      final key = await first.keyFor(a, 'account');
      await File('${root.path}/$key.img').writeAsBytes([1]);
      final restarted = create(maxBytes: 30);
      respond = (_) async => http.Response.bytes(List.filled(12, 7), 200);
      expect(await load(restarted, a), List.filled(12, 7));
      expect(await restarted.stats(), (bytes: 22, count: 2));
      await restarted.invalidate(key);
      await restarted.invalidate(key);
      expect(await restarted.stats(), (bytes: 10, count: 1));
      await load(restarted, a);
      await load(restarted, 'https://a.invalid/c');
      final files = root.listSync().whereType<File>().where(
        (file) => file.path.endsWith('.img'),
      );
      final total = files.fold<int>(0, (sum, file) => sum + file.lengthSync());
      expect(total, lessThanOrEqualTo(24));
      expect(await restarted.stats(), (bytes: total, count: files.length));
      await restarted.clear();
      expect(await restarted.stats(), (bytes: 0, count: 0));
    },
  );

  test('client factory failures release all four download slots', () async {
    var failures = 0;
    final cache = ArtworkCache(directory: () async => root, clientFactory: () {
      if (failures++ < 4) throw StateError('factory');
      return MockClient((_) async => http.Response.bytes([1],200));
    });
    caches.add(cache);
    for (var i=0;i<4;i++) {
      await expectLater(load(cache,'https://a.invalid/$i'),throwsFormatException);
    }
    expect(await load(cache,'https://a.invalid/ok').timeout(const Duration(seconds:2)),[1]);
  });
  tearDown(() async {
    for (final cache in caches) {
      try {
        await cache.flush();
      } catch (_) {}
    }
    caches.clear();
    await root.delete(recursive: true);
  });

  test(
    'coalesces requests, survives restart/offline, and never stores credentials',
    () async {
      final cache = create();
      const url =
          'https://media.invalid/proxy/Images/Primary?api_key=secret-token&tag=v1';
      final gate = Completer<http.Response>();
      final requestStarted = Completer<void>();
      respond = (_) {
        if (!requestStarted.isCompleted) requestStarted.complete();
        return gate.future;
      };
      final first = load(cache, url);
      final second = load(cache, url);
      await requestStarted.future;
      expect(requests, 1);
      gate.complete(http.Response.bytes([1, 2, 3], 200));
      expect(await first, [1, 2, 3]);
      expect(await second, [1, 2, 3]);
      await cache.flush();
      final index = await File('${root.path}/index.json').readAsString();
      expect(index, isNot(contains('secret-token')));
      expect(index, isNot(contains('media.invalid')));
      expect(index, isNot(contains('account')));
      respond = (_) async => throw const SocketException('offline');
      expect(await load(create(), url), [1, 2, 3]);
      expect(requests, 1);
      expect(await root.list().length, 2);
    },
  );

  test(
    'account, token, image tag, and requested width isolate resources',
    () async {
      final cache = create();
      for (final (url, account) in [
        ('https://a.invalid/image?tag=a&width=200&api_key=one', 'a'),
        ('https://a.invalid/image?tag=b&width=200&api_key=one', 'a'),
        ('https://a.invalid/image?tag=a&width=400&api_key=one', 'a'),
        ('https://a.invalid/image?tag=a&width=200&api_key=two', 'a'),
        ('https://a.invalid/image?tag=a&width=200&api_key=one', 'b'),
      ]) {
        await load(cache, url, account);
      }
      expect(requests, 5);
      expect((await cache.stats()).count, 5);
    },
  );

  test(
    'frequency and recency protect hot images; untouched entries expire',
    () async {
      final cache = create(maxBytes: 35);
      final hot = await cache.keyFor('https://a.invalid/hot', 'account');
      await load(cache, 'https://a.invalid/hot');
      for (var i = 0; i < 20; i++) {
        time = time.add(const Duration(minutes: 15));
        await cache.touch(hot);
      }
      await load(cache, 'https://a.invalid/cold');
      time = time.add(const Duration(days: 2));
      await load(cache, 'https://a.invalid/new');
      await load(cache, 'https://a.invalid/newer');
      // Over 35 bytes prunes to <=28; frequently used hot survives despite age.
      expect((await cache.stats()).bytes, lessThanOrEqualTo(28));
      final before = requests;
      await load(cache, 'https://a.invalid/hot');
      expect(requests, before);
      await load(cache, 'https://a.invalid/cold');
      expect(requests, before + 1);
      time = time.add(const Duration(days: 31));
      expect((await cache.stats()).count, 0);
    },
  );

  test('old images do not displace recently viewed ones forever', () async {
    final cache = create(maxEntries: 2);
    await load(cache, 'https://a.invalid/old');
    time = time.add(const Duration(days: 20));
    await load(cache, 'https://a.invalid/new');
    await load(cache, 'https://a.invalid/newest');
    final before = requests;
    await load(cache, 'https://a.invalid/newest');
    expect(requests, before);
    expect((await cache.stats()).count, 1);
  });

  test(
    'stale image returns immediately offline and refresh is throttled',
    () async {
      final cache = create();
      const url = 'https://a.invalid/image';
      await load(cache, url);
      time = time.add(const Duration(days: 8));
      final gate = Completer<http.Response>();
      respond = (_) => gate.future;
      expect(
        await load(cache, url).timeout(const Duration(seconds: 1)),
        List.filled(10, 42),
      );
      await load(cache, url);
      gate.completeError(const SocketException('offline'));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await load(cache, url);
      expect(requests, 2);
      expect((await cache.stats()).count, 1);
    },
  );

  test(
    'clear prevents late downloads from repopulating disk and permits a new request',
    () async {
      final cache = create();
      final gate = Completer<http.Response>();
      respond = (_) => gate.future;
      final pending = load(cache, 'https://a.invalid/image');
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await cache.clear();
      gate.complete(http.Response.bytes([1], 200));
      await expectLater(pending, throwsFormatException);
      expect((await cache.stats()).count, 0);
      respond = (_) async => http.Response.bytes([2], 200);
      expect(await load(cache, 'https://a.invalid/image'), [2]);
      expect(requests, 2);
    },
  );

  test(
    'clear removes persisted bytes and changes the cache generation',
    () async {
      final cache = create();
      await load(cache, 'https://a.invalid/image');
      await cache.flush();
      expect((await cache.stats()).count, 1);
      final generation = cache.generation;
      await cache.clear();
      expect(cache.generation, generation + 1);
      expect((await cache.stats()).bytes, 0);
      expect((await root.list().toList()).map((e) => e.uri.pathSegments.last), [
        'index.json',
      ]);
      await load(cache, 'https://a.invalid/image');
      expect(requests, 2);
    },
  );

  test(
    'a provider created before clear cannot start a late cache write',
    () async {
      final cache = create();
      final oldGeneration = cache.generation;
      await cache.clear();
      final key = await cache.keyFor('https://a.invalid/late', 'account');
      await expectLater(
        cache.load('https://a.invalid/late', key, generation: oldGeneration),
        throwsFormatException,
      );
      expect(requests, 0);
      expect((await cache.stats()).count, 0);
    },
  );

  test(
    'failed/oversized/empty responses retry and never enter the cache',
    () async {
      final cache = create();
      for (final response in [
        http.Response('', 500),
        http.Response('', 200),
        http.Response.bytes(List.filled(31, 1), 200),
      ]) {
        respond = (_) async => response;
        await expectLater(
          load(cache, 'https://a.invalid/image'),
          throwsFormatException,
        );
        expect((await cache.stats()).count, 0);
      }
      respond = (_) async => http.Response.bytes([1], 200);
      expect(await load(cache, 'https://a.invalid/image'), [1]);
      expect(requests, 4);
    },
  );

  test(
    'same-origin redirects preserve proxy path; cross-origin redirects are blocked',
    () async {
      final cache = create();
      final paths = <String>[];
      respond = (r) async {
        paths.add(r.url.path);
        expect(r.headers.containsKey('authorization'), false);
        if (r.url.path.endsWith('/one')) {
          return http.Response('', 302, headers: {'location': 'two'});
        }
        return http.Response.bytes([1], 200);
      };
      await load(cache, 'https://a.invalid/proxy/one?api_key=secret');
      expect(paths, ['/proxy/one', '/proxy/two']);
      respond = (_) async => http.Response(
        '',
        302,
        headers: {'location': 'https://other.invalid/image?api_key=secret'},
      );
      final before = requests;
      await expectLater(
        load(cache, 'https://a.invalid/unsafe'),
        throwsFormatException,
      );
      expect(requests, before + 1);
    },
  );

  test(
    'missing files, invalid index paths and corrupt index recover safely',
    () async {
      final cache = create();
      const url = 'https://a.invalid/image';
      await load(cache, url);
      await cache.flush();
      final key = await cache.keyFor(url, 'account');
      await File('${root.path}/$key.img').delete();
      final restarted = create();
      await load(restarted, url);
      expect(requests, 2);
      await restarted.flush();
      await File('${root.path}/index.json').writeAsString(
        jsonEncode({
          'version': 1,
          'entries': {'../../escape': {}},
        }),
      );
      await File('${root.path}/orphan.part').writeAsString('partial');
      expect((await create().stats()).count, 0);
      expect(await File('${root.path}/orphan.part').exists(), false);
      await File('${root.path}/index.json').writeAsString('broken');
      expect((await create().stats()).count, 0);
    },
  );

  test(
    'disk failure falls back to network and bounds parallel downloads to four',
    () async {
      final cache = create(
        directory: () async => throw const FileSystemException('unavailable'),
      );
      final gates = List.generate(7, (_) => Completer<http.Response>());
      var received = 0;
      respond = (_) => gates[received++].future;
      final loads = List.generate(
        7,
        (i) => load(cache, 'https://a.invalid/$i'),
      );
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(received, 4);
      for (var i = 0; i < gates.length; i++) {
        gates[i].complete(http.Response.bytes([1], 200));
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await Future.wait(loads);
      expect(received, 7);
    },
  );
}
