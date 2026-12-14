import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jellume/core/artwork_cache.dart';
import 'package:jellume/ui/artwork_cache_settings.dart';
import 'package:jellume/ui/artwork_image.dart';

void main() {
  test(
    'equivalent image providers reuse resolution across widget rebuilds',
    () {
      final cache = ArtworkCache();
      final first = CachedArtworkImage(
        'https://a.invalid/image',
        account: 'a',
        cache: cache,
      );
      expect(
        first,
        CachedArtworkImage(
          'https://a.invalid/image',
          account: 'a',
          cache: cache,
        ),
      );
      expect(
        first,
        isNot(
          CachedArtworkImage(
            'https://a.invalid/image',
            account: 'b',
            cache: cache,
          ),
        ),
      );
      expect(
        ArtworkImage(first, width: 20, height: 30, fit: BoxFit.cover),
        ArtworkImage(
          CachedArtworkImage(
            'https://a.invalid/image',
            account: 'a',
            cache: cache,
          ),
          width: 20,
          height: 30,
          fit: BoxFit.cover,
        ),
      );
    },
  );
  registerArtworkImageTests();
}

void registerArtworkImageTests({Future<void> Function(String)? capture}) {
  testWidgets(
    'image bytes persist across decode sizes, accounts and offline restart',
    (tester) async {
      await tester.runAsync(() async {
        final previousOverrides = HttpOverrides.current;
        HttpOverrides.global = null;
        final root = await Directory.systemTemp.createTemp('artwork-image-');
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        var requests = 0;
        var invalid = false;
        final recorder = ui.PictureRecorder();
        Canvas(recorder).drawPaint(Paint()..color = Colors.blue);
        final picture = recorder.endRecording();
        final original = await picture.toImage(120, 80);
        final data = (await original.toByteData(
          format: ui.ImageByteFormat.png,
        ))!;
        final png = data.buffer.asUint8List();
        original.dispose();
        picture.dispose();
        server.listen((r) async {
          requests++;
          r.response.add(invalid ? [1, 2, 3] : png);
          await r.response.close();
        });
        final cache = ArtworkCache(directory: () async => root);
        final url = 'http://127.0.0.1:${server.port}/poster';
        Future<Size> decode(
          ArtworkCache store,
          String account,
          int width,
        ) async {
          final provider = ArtworkImage(
            CachedArtworkImage(url, account: account, cache: store),
            width: width,
            height: width,
            fit: BoxFit.cover,
          );
          final stream = provider.resolve(ImageConfiguration.empty);
          final done = Completer<Size>();
          final listener = ImageStreamListener((info, _) {
            done.complete(
              Size(info.image.width.toDouble(), info.image.height.toDouble()),
            );
            info.dispose();
          }, onError: done.completeError);
          stream.addListener(listener);
          try {
            return await done.future;
          } finally {
            stream.removeListener(listener);
          }
        }

        ArtworkCache? restarted;
        try {
          expect(await decode(cache, 'a', 40), const Size(60, 40));
          expect(await decode(cache, 'a', 20), const Size(30, 20));
          expect(requests, 1);
          // Another account gets its own decoded and on-disk entries.
          expect(await decode(cache, 'b', 20), const Size(30, 20));
          expect(requests, 2);
          invalid = true;
          await expectLater(decode(cache, 'broken', 40), throwsA(anything));
          invalid = false;
          await Future<void>.delayed(Duration.zero);
          expect(await decode(cache, 'broken', 40), const Size(60, 40));
          expect(requests, 4);
          await cache.flush();
          await server.close(force: true);
          PaintingBinding.instance.imageCache.clear();
          restarted = ArtworkCache(directory: () async => root);
          expect(await decode(restarted, 'a', 40), const Size(60, 40));
          expect(requests, 4);
        } finally {
          await cache.flush();
          await restarted?.flush();
          await server.close(force: true);
          PaintingBinding.instance.imageCache.clear();
          await root.delete(recursive: true);
          HttpOverrides.global = previousOverrides;
        }
      });
    },
  );

  testWidgets(
    'cached posters and cache controls fit phone/tablet and large text',
    (tester) async {
      Future<void> waitForCacheCount(int count) async {
        final label = find.text('已缓存 $count 张图片 · 0.0 MB');
        final posters = find.byWidgetPredicate(
          (widget) => widget is RawImage && widget.image != null,
        );
        // Finish decoding all three posters before capturing or clearing.
        bool ready() =>
            label.evaluate().isNotEmpty &&
            (count == 0 || posters.evaluate().length == 3);
        final elapsed = Stopwatch()..start();
        // Disk I/O runs in real time even when no frames are scheduled.
        while (!ready() && elapsed.elapsed < const Duration(seconds: 5)) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();
        expect(label, findsOneWidget);
        if (count != 0) expect(posters, findsNWidgets(3));
      }

      late Directory root;
      late ArtworkCache cache;
      late Uint8List png;
      await tester.runAsync(() async {
        root = await Directory.systemTemp.createTemp('artwork-controls-');
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        canvas.drawPaint(Paint()..color = const Color(0xff244974));
        canvas.drawCircle(
          const Offset(60, 60),
          35,
          Paint()..color = const Color(0xff8fadd5),
        );
        final picture = recorder.endRecording();
        final image = await picture.toImage(120, 180);
        png = (await image.toByteData(
          format: ui.ImageByteFormat.png,
        ))!.buffer.asUint8List();
        image.dispose();
        picture.dispose();
        cache = ArtworkCache(
          directory: () async => root,
          clientFactory: () =>
              MockClient((_) async => http.Response.bytes(png, 200)),
        );
        await cache.stats();
      });
      try {
        for (final width in [390.0, 900.0]) {
          await tester.runAsync(() async {
            cache = ArtworkCache(
              directory: () async => root,
              clientFactory: () =>
                  MockClient((_) async => http.Response.bytes(png, 200)),
            );
            await cache.load(
              'https://fixture.invalid/poster',
              await cache.keyFor('https://fixture.invalid/poster', ''),
            );
          });
          await tester.binding.setSurfaceSize(Size(width, 844));
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SafeArea(
                  child: MediaQuery(
                    data: MediaQueryData(textScaler: TextScaler.linear(1.5)),
                    child: ListView(
                      children: [
                        const Padding(
                          padding: EdgeInsets.all(16),
                          child: Text('图片缓存', style: TextStyle(fontSize: 24)),
                        ),
                        SizedBox(
                          height: 180,
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                            children: List.generate(
                              3,
                              (_) => Image(
                                image: ArtworkImage(
                                  CachedArtworkImage(
                                    'https://fixture.invalid/poster',
                                    cache: cache,
                                  ),
                                  width: 100,
                                  height: 180,
                                  fit: BoxFit.cover,
                                ),
                                width: 100,
                                fit: BoxFit.cover,
                              ),
                            ),
                          ),
                        ),
                        ArtworkCacheSettings(cache: cache),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
          await waitForCacheCount(1);
          expect(tester.takeException(), isNull);
          if (capture != null) {
            await tester.runAsync(
              () => capture('image-cache-${width.toInt()}'),
            );
          }
          await tester.tap(find.text('清空图片缓存'));
          await waitForCacheCount(0);
          await tester.pumpWidget(const SizedBox.shrink());
        }
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.binding.setSurfaceSize(null);
        await tester.runAsync(() async {
          await root.delete(recursive: true);
        });
      }
    },
  );
}
