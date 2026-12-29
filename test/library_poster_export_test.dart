import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart'
    show MethodCall, MethodChannel, PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/library_poster_export.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/poster_image_writer.dart';
import 'package:jellume/l10n/strings.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/browse.dart';
import 'package:jellume/ui/home.dart';
import 'package:jellume/ui/library_poster_export_page.dart';
import 'package:jellume/export/poster_renderer.dart';

import 'support/fixture_api.dart';

class PosterFixtureApi extends FixtureApi {
  Uint8List? bytes;
  bool corrupt = false;
  final errors = <String, int>{};
  int downloads = 0;
  @override
  Future<Uint8List?> posterBytes(MediaItem item, RequestScope scope) async {
    downloads++;
    if (errors[item.id] case final status?) throw ApiException(status);
    return corrupt ? Uint8List.fromList([1, 2, 3]) : bytes;
  }
}

class _CompletedRenderer extends PosterRenderer {
  final PosterExportResult result;
  final Future<void>? finish;
  _CompletedRenderer(super.strings, this.result, this.finish);
  @override
  Future<PosterExportResult> export({
    required MediaApi api,
    required String title,
    required List<MediaItem> items,
    required RequestScope scope,
    required void Function(int, int) onProgress,
    int itemsPerFile = PosterRenderer.defaultItemsPerFile,
    PosterExportFormat format = PosterExportFormat.jpeg,
    Directory? temporaryDirectory,
  }) async {
    await finish;
    onProgress(result.count, result.missing);
    return result;
  }
}

Future<(FixtureApp, PosterExportResult)> _pumpExportPage(
  WidgetTester tester, {
  Future<void>? finish,
}) async {
  SharedPreferences.setMockInitialValues({});
  FlutterSecureStorage.setMockInitialValues({});
  final api = FixtureApi()
    ..onQuery = (_, _) async => MediaPage([media('one')], 1);
  final app = FixtureApp(await SharedPreferences.getInstance(), api);
  addTearDown(app.dispose);
  final temp = Directory.systemTemp.createTempSync('jellume-result-test-');
  addTearDown(() {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });
  final file = File('${temp.path}/one.png')..createSync();
  final result = PosterExportResult(
    temp,
    [PosterExportFile(file, 2160, 1536, 1, 1)],
    1,
    0,
  );
  await tester.pumpWidget(
    AppScope(
      state: app,
      child: MaterialApp(
        home: LibraryPosterExportPage(
          server: fixtureServer,
          library: library,
          createRenderer: (strings) =>
              _CompletedRenderer(strings, result, finish),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (app, result);
}

Future<void> _waitForFiles(WidgetTester tester, bool Function() ready) async {
  final elapsed = Stopwatch()..start();
  while (!ready() && elapsed.elapsed < const Duration(seconds: 5)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  expect(ready(), isTrue);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final type in ['CollectionFolder', 'Folder', 'UserView', '']) {
    testWidgets('home library export does not depend on server Type: $type', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final root = MediaItem({
        'Id': 'root',
        'Name': '合成影视库',
        if (type.isNotEmpty) 'Type': type,
      });
      final api = FixtureApi();
      api.onViews = (_) async => MediaPage([root], 1);
      api.onQuery = (_, _) async => MediaPage([], 0);
      final app = FixtureApp(await SharedPreferences.getInstance(), api);
      addTearDown(app.dispose);
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: MaterialApp(
            home: Scaffold(
              body: HomePage(server: fixtureServer, search: () {}),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byType(LibraryTile));
      await tester.pumpAndSettle();
      expect(find.byType(BrowsePage), findsOneWidget);
      await tester.tap(find.byTooltip('更多操作'));
      await tester.pumpAndSettle();
      expect(find.text('导出海报长图'), findsOneWidget);
      await tester.tap(find.text('导出海报长图'));
      await tester.pumpAndSettle();
      expect(find.byType(LibraryPosterExportPage), findsOneWidget);
      expect(find.text('影视库总部数：0 部'), findsOneWidget);
      expect(api.calls.last.params['ParentId'], 'root');
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets(
    'music library and ordinary nested folders do not gain a whole-library entry',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final app = FixtureApp(
        await SharedPreferences.getInstance(),
        FixtureApi(),
      );
      addTearDown(app.dispose);
      for (final (root, collection) in [(true, 'music'), (false, '')]) {
        await tester.pumpWidget(
          AppScope(
            state: app,
            child: MaterialApp(
              home: BrowsePage(
                key: ValueKey(collection),
                server: fixtureServer,
                title: '合成目录',
                libraryRoot: root,
                container: MediaItem({
                  'Id': 'folder',
                  'Type': 'Folder',
                  'CollectionType': collection,
                }),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byTooltip('更多操作'), findsNothing);
      }
    },
  );
  test(
    'full library uses raw offsets, deduplicates, exhausts capped unknown totals',
    () async {
      final api = FixtureApi();
      api.onQuery = (query, scope) async => switch (query['StartIndex']) {
        0 => MediaPage([media('a'), media('b')], null, rawCount: 3),
        3 => MediaPage([media('b'), media('c')], null),
        _ => MediaPage([], null),
      };
      final result = await loadLibraryPosters(api, library, RequestScope());
      expect(result.map((i) => i.id), ['a', 'b', 'c']);
      expect(api.calls.map((c) => c.params['StartIndex']), [0, 3, 5]);
      for (final call in api.calls) {
        expect(call.params['ParentId'], library.id);
        expect(call.params['IncludeItemTypes'], 'Movie');
        expect(call.params['Recursive'], true);
        expect(call.params.containsKey('Filters'), false);
      }
    },
  );

  test(
    'TV library exports series, repeated pages and premature ends fail',
    () async {
      final api = FixtureApi();
      final tv = MediaItem({'Id': 'tv', 'CollectionType': 'tvshows'});
      api.onQuery = (_, _) async => MediaPage([media('same')], 100);
      await expectLater(
        loadLibraryPosters(api, tv, RequestScope()),
        throwsFormatException,
      );
      expect(api.calls.first.params['IncludeItemTypes'], 'Series');
      api.onQuery = (_, _) async => MediaPage([], 100);
      await expectLater(
        loadLibraryPosters(api, tv, RequestScope()),
        throwsFormatException,
      );
    },
  );

  test(
    'cancellation discards late pages; failed request can be retried',
    () async {
      final api = FixtureApi(), scope = RequestScope();
      final response = Completer<MediaPage>();
      api.onQuery = (_, _) => response.future;
      var progress = 0;
      final job = loadLibraryPosters(
        api,
        library,
        scope,
        onProgress: (_) => progress++,
      );
      final check = expectLater(job, throwsA(isA<Cancelled>()));
      scope.cancel();
      response.complete(MediaPage([media('late')], 1));
      await check;
      expect(progress, 0);
      api.onQuery = (_, _) async => throw const ApiException(500);
      await expectLater(
        loadLibraryPosters(api, library, RequestScope()),
        throwsA(isA<ApiException>()),
      );
      api.onQuery = (_, _) async => MediaPage([media('retry')], 1);
      expect(
        (await loadLibraryPosters(api, library, RequestScope())).single.id,
        'retry',
      );
    },
  );

  test(
    'PNG strips decode with exact pixels, dimensions and ordering',
    () async {
      final directory = await Directory.systemTemp.createTemp('poster-test-');
      try {
        final path = '${directory.path}/tiny.png';
        final writer = await PosterImageWriter.open(path, 2, 2);
        await writer.add(Uint8List.fromList([255, 0, 0, 255, 0, 255, 0, 255]));
        await writer.add(
          Uint8List.fromList([0, 0, 255, 255, 255, 255, 255, 255]),
        );
        await writer.finish();
        final codec = await ui.instantiateImageCodec(
          await File(path).readAsBytes(),
        );
        final frame = await codec.getNextFrame();
        expect(frame.image.width, 2);
        expect(frame.image.height, 2);
        expect((await frame.image.toByteData())!.buffer.asUint8List(), [
          255,
          0,
          0,
          255,
          0,
          255,
          0,
          255,
          0,
          0,
          255,
          255,
          255,
          255,
          255,
          255,
        ]);
        frame.image.dispose();
        codec.dispose();
      } finally {
        await directory.delete(recursive: true);
      }
    },
  );

  test('incomplete PNG cannot be reported as complete', () async {
    final directory = await Directory.systemTemp.createTemp('poster-test-');
    try {
      final writer = await PosterImageWriter.open(
        '${directory.path}/bad.png',
        2,
        2,
      );
      await expectLater(writer.finish(), throwsFormatException);
    } finally {
      await directory.delete(recursive: true);
    }
  });

  testWidgets(
    'corrupt covers produce explicit placeholders; cancellation removes partial output',
    (tester) async {
      await tester.runAsync(() async {
        final directory = await Directory.systemTemp.createTemp('poster-test-');
        final api = PosterFixtureApi()..corrupt = true;
        try {
          final result = await const PosterRenderer(AppStrings.source).export(
            api: api,
            title: 'Synthetic library',
            items: [media('one')],
            itemsPerFile: 10000,
            scope: RequestScope(),
            onProgress: (_, _) {},
            temporaryDirectory: directory,
          );
          expect(result.count, 1);
          expect(result.missing, 1);
          expect(result.files.single.width, 2160);
          final codec = await ui.instantiateImageCodec(
            await result.files.single.file.readAsBytes(),
            targetWidth: 216,
          );
          final image = (await codec.getNextFrame()).image;
          expect(image.width, 216);
          expect(image.height, greaterThan(100));
          image.dispose();
          codec.dispose();
          await result.delete();
          final scope = RequestScope();
          await expectLater(
            const PosterRenderer(AppStrings.source).export(
              api: api,
              title: 'Cancelled',
              items: [media('one'), media('two')],
              scope: scope,
              onProgress: (_, _) => scope.cancel(),
              temporaryDirectory: directory,
            ),
            throwsA(isA<Cancelled>()),
          );
          expect(await directory.list().toList(), isEmpty);
        } finally {
          await directory.delete(recursive: true);
        }
      });
    },
  );

  testWidgets(
    'split sheets preserve row positions, previews and progress across files',
    (tester) async {
      await tester.runAsync(() async {
        final directory = await Directory.systemTemp.createTemp('poster-test-');
        final api = PosterFixtureApi()
          ..bytes = img.encodePng(
            img.Image(width: 2, height: 3)..clear(img.ColorRgb8(60, 90, 120)),
          )
          ..errors['1'] = 500;
        final progress = <(int, int)>[];
        try {
          final result = await const PosterRenderer(AppStrings.source).export(
            api: api,
            title: 'Synthetic library',
            items: List.generate(5, (i) => media('$i')),
            itemsPerFile: 4,
            format: PosterExportFormat.png,
            scope: RequestScope(),
            onProgress: (done, missing) => progress.add((done, missing)),
            temporaryDirectory: directory,
          );
          expect(progress.map((p) => p.$1), [1, 2, 3, 4, 5]);
          expect(progress.last, (5, 1));
          expect(result.missing, 1);
          expect(result.files.map((f) => (f.first, f.last, f.height)), [
            (1, 4, 2696),
            (5, 5, 1536),
          ]);
          expect(result.files.map((f) => f.file.uri.pathSegments.last), [
            'posters-001.png',
            'posters-002.png',
          ]);
          for (final file in result.files) {
            expect(file.format, PosterExportFormat.png);
            expect(file.bytes, await file.file.length());
            expect(file.previews.map((p) => p.height), [
              94,
              387,
              if (file.first == 1) 387,
              32,
            ]);
            for (final preview in file.previews) {
              final info = img.PngDecoder().startDecode(
                await preview.file.readAsBytes(),
              )!;
              expect((info.width, info.height), (720, preview.height));
            }
          }
          final sheet = img.decodePng(
            await result.files.first.file.readAsBytes(),
          )!;
          expect((sheet.width, sheet.height), (2160, 2696));
          int red(int x, int y) => sheet.getPixel(x, y).r.toInt();
          expect(red(100, 330), 60);
          expect(red(800, 330), 0x24); // Missing second cover.
          expect(red(1500, 330), 60);
          expect(red(100, 1490), 60);
          expect(red(800, 1490), 0x11); // Unused column in the last row.
          expect(await result.directory.list().length, 9);
        } finally {
          await directory.delete(recursive: true);
        }
      });
    },
  );

  test(
    'cleanup uses the share timestamp and leaves unrelated files alone',
    () async {
      final root = await Directory.systemTemp.createTemp('poster-test-');
      try {
        final expired = await root.createTemp('library-poster-');
        final recent = await root.createTemp('library-poster-');
        final unrelated = await root.createTemp('other-cache-');
        for (final folder in [expired, recent, unrelated]) {
          final marker = await File('${folder.path}/.shared').create();
          if (folder != recent) {
            await marker.setLastModified(
              DateTime.now().subtract(const Duration(days: 2)),
            );
          }
        }
        await const PosterRenderer(AppStrings.source).export(
          api: PosterFixtureApi(),
          title: 'Synthetic library',
          items: const [],
          scope: RequestScope(),
          onProgress: (_, _) {},
          temporaryDirectory: root,
        );
        expect(await expired.exists(), isFalse);
        expect(await recent.exists(), isTrue);
        expect(await unrelated.exists(), isTrue);
      } finally {
        await root.delete(recursive: true);
      }
    },
  );

  testWidgets(
    'authorization failure discards finished sheets and all decoded covers',
    (tester) async {
      await tester.runAsync(() async {
        final directory = await Directory.systemTemp.createTemp('poster-test-');
        final api = PosterFixtureApi()
          ..bytes = img.encodePng(img.Image(width: 2, height: 3))
          ..errors['denied'] = 403;
        final created = ui.Image.onCreate;
        final disposed = ui.Image.onDispose;
        final live = <ui.Image>{};
        ui.Image.onCreate = live.add;
        ui.Image.onDispose = live.remove;
        try {
          await expectLater(
            const PosterRenderer(AppStrings.source).export(
              api: api,
              title: 'Synthetic library',
              items: [media('a'), media('b'), media('denied'), media('late')],
              itemsPerFile: 2,
              format: PosterExportFormat.png,
              scope: RequestScope(),
              onProgress: (_, _) {},
              temporaryDirectory: directory,
            ),
            throwsA(isA<ApiException>().having((e) => e.status, 'status', 403)),
          );
          expect(api.downloads, 4);
          expect(live, isEmpty);
          expect(await directory.list().toList(), isEmpty);
        } finally {
          ui.Image.onCreate = created;
          ui.Image.onDispose = disposed;
          await directory.delete(recursive: true);
        }
      });
    },
  );

  testWidgets(
    'total count, arbitrary titles per image and whole-library sizing are available before export',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final api = FixtureApi()
        ..onQuery = (_, _) async =>
            MediaPage(List.generate(500, (i) => media('$i')), 500);
      final app = FixtureApp(await SharedPreferences.getInstance(), api);
      addTearDown(app.dispose);
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: MaterialApp(
            home: LibraryPosterExportPage(
              server: fixtureServer,
              library: library,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('影视库总部数：500 部'), findsOneWidget);
      expect(find.text('开始导出').hitTestable(), findsOneWidget);
      expect(find.text('预计生成 28 张长图'), findsOneWidget);
      expect(find.textContaining('2160 ×'), findsNothing);
      await tester.scrollUntilVisible(
        find.text('导出说明'),
        240,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('导出说明'));
      await tester.pumpAndSettle();
      expect(find.text('预计生成 28 张长图 · 最大 2160 × 7336 像素'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('poster-count')), '200');
      await tester.pump();
      expect(find.text('预计生成 3 张长图 · 最大 2160 × 78096 像素'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('poster-count')), '0');
      await tester.pump();
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      await tester.ensureVisible(find.text('整库一张'));
      await tester.tap(find.text('整库一张'));
      await tester.pump();
      expect(find.text('预计生成 1 张长图 · 最大 2160 × 194096 像素'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'finishing an export returns from the settings to the result and file actions',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 540);
      tester.view.padding = const FakeViewPadding(top: 16, bottom: 12);
      tester.view.viewPadding = const FakeViewPadding(top: 16, bottom: 12);
      await tester.binding.setSurfaceSize(const Size(360, 540));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      addTearDown(tester.view.reset);
      await _pumpExportPage(tester);
      final scroll = tester
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .controller!;
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(scroll.offset, greaterThan(0));
      await tester.tap(find.text('开始导出'));
      await tester.pumpAndSettle();
      expect(scroll.offset, 0);
      expect(find.text('导出结果').hitTestable(), findsOneWidget);
      expect(find.text('分享全部').hitTestable(), findsOneWidget);
      await tester.ensureVisible(find.text('保存图片'));
      await tester.pumpAndSettle();
      expect(find.text('保存图片').hitTestable(), findsOneWidget);
      expect(find.text('重新生成').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('cancel discards an export returned by a late renderer', (
    tester,
  ) async {
    final finish = Completer<void>();
    final (_, result) = await _pumpExportPage(tester, finish: finish.future);
    await tester.tap(find.text('开始导出'));
    await tester.pump();
    expect(find.text('正在生成长图 · 0/1 部'), findsOneWidget);
    await tester.tap(find.text('取消'));
    finish.complete();
    await tester.pump();
    final cancelled = find.text('导出已取消，可重新开始');
    await _waitForFiles(tester, () => cancelled.evaluate().isNotEmpty);
    await tester.pumpAndSettle();
    expect(result.directory.existsSync(), isFalse);
    expect(cancelled, findsOneWidget);
    expect(find.text('分享全部'), findsNothing);
    expect(find.text('开始导出'), findsOneWidget);
  });

  const share = MethodChannel('dev.fluttercommunity.plus/share');
  const save = MethodChannel('app.altriayu.jellume/poster_export');
  for (final (label, method, failure) in [
    ('分享全部', 'share', '无法打开分享，请尝试保存图片'),
    ('保存图片', 'save', '保存失败，请检查剩余存储空间后重试'),
  ]) {
    testWidgets('stale edits cannot unlock a pending $method before rebuild', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(800, 1200);
      addTearDown(tester.view.reset);
      final (app, result) = await _pumpExportPage(tester);
      final response = Completer<Object?>();
      final calls = <String>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      for (final channel in [share, save]) {
        messenger.setMockMethodCallHandler(channel, (call) {
          calls.add(call.method);
          return response.future;
        });
      }
      final count = find.byKey(const ValueKey('poster-count'));
      await tester.enterText(count, '60');
      await tester.pump();
      await tester.tap(find.text('开始导出'));
      await tester.pumpAndSettle();
      GlassOptionButton option(String text) => tester.widget<GlassOptionButton>(
        find.widgetWithText(GlassOptionButton, text),
      );
      final png = option('PNG（较大）').onPressed!;
      final preset = option('30 部').onPressed!;
      final whole = option('整库一张').onPressed!;
      final field = tester.widget<TextField>(count);
      final regenerate = tester
          .widget<FilledButton>(find.byType(FilledButton))
          .onPressed!;
      final queries = app.fixture.calls.length;

      await tester.tap(find.text(label));
      // The enabled callbacks still belong to the previous frame.
      png();
      preset();
      whole();
      field.controller!.text = '99';
      field.onChanged!('99');
      regenerate();
      await tester.tap(find.text(method == 'share' ? '保存图片' : '分享全部'));
      await tester.pump();
      expect(calls, [method]);
      expect(app.fixture.calls, hasLength(queries));
      expect(field.controller!.text, '60');
      expect(option('JPEG（推荐）').selected, isTrue);
      expect(option('60 部').selected, isTrue);
      expect(option('30 部').onPressed, isNull);
      expect(find.text('导出结果'), findsOneWidget);
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );

      response.completeError(PlatformException(code: 'failed'));
      await tester.pumpAndSettle();
      expect(find.text(failure), findsOneWidget);
      expect(find.text('重新生成'), findsOneWidget);
      expect(result.files.single.file.existsSync(), isTrue);
      expect(tester.widget<TextField>(count).enabled, isTrue);
      expect(option('30 部').onPressed, isNotNull);
      await tester.tap(find.text('30 部'));
      await tester.pumpAndSettle();
      expect(field.controller!.text, '30');
      expect(find.text('导出结果'), findsNothing);
      await _waitForFiles(tester, () => !result.directory.existsSync());
    });
  }

  for (final dismissed in [true, false]) {
    testWidgets(
      'closing during share ${dismissed ? 'deletes dismissed' : 'retains handed-off'} files',
      (tester) async {
        final (_, result) = await _pumpExportPage(tester);
        final response = Completer<String>();
        MethodCall? request;
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(share, (call) {
          request = call;
          return response.future;
        });
        await tester.tap(find.text('开始导出'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('分享'));
        await tester.pump();
        final file = result.files.single.file;
        expect(request?.arguments['paths'], [file.path]);
        expect(request?.arguments['mimeTypes'], ['image/png']);
        expect(request?.arguments['originWidth'], greaterThan(0));
        expect(
          tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
          isNull,
        );
        await tester.pumpWidget(const SizedBox.shrink());
        expect(file.existsSync(), isTrue);
        response.complete(dismissed ? '' : 'recipient');
        await tester.pump();
        final marker = File('${result.directory.path}/.shared');
        await _waitForFiles(
          tester,
          () =>
              dismissed ? !result.directory.existsSync() : marker.existsSync(),
        );
        expect(file.existsSync(), !dismissed);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final shared in [false, true]) {
    testWidgets(
      'account change waits for save and ${shared ? 'keeps shared' : 'deletes unshared'} files',
      (tester) async {
        final (app, result) = await _pumpExportPage(tester);
        final response = Completer<bool>();
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(share, (_) async => null);
        messenger.setMockMethodCallHandler(save, (_) => response.future);
        await tester.tap(find.text('开始导出'));
        await tester.pumpAndSettle();
        final shareAll = find.widgetWithText(OutlinedButton, '分享全部');
        if (shared) {
          // A platform without a share result may already have handed off files.
          await tester.tap(shareAll);
          await tester.pump();
          await _waitForFiles(
            tester,
            () => tester.widget<OutlinedButton>(shareAll).onPressed != null,
          );
          expect(File('${result.directory.path}/.shared').existsSync(), isTrue);
        }
        await tester.tap(find.text('保存图片'));
        await tester.pump();
        expect(tester.widget<OutlinedButton>(shareAll).onPressed, isNull);
        await app.saveServers([]);
        await tester.pumpAndSettle();
        expect(find.text('账号已改变，请返回影视库重新导出'), findsOneWidget);
        expect(result.files.single.file.existsSync(), isTrue);
        response.complete(true);
        await tester.pumpAndSettle();
        if (!shared) {
          await _waitForFiles(tester, () => !result.directory.existsSync());
        }
        expect(result.files.single.file.existsSync(), shared);
        expect(find.text('图片已保存'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'export screen cancels on background and ignores response after account change',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final api = FixtureApi();
      final app = FixtureApp(await SharedPreferences.getInstance(), api);
      addTearDown(app.dispose);
      var response = Completer<MediaPage>();
      api.onQuery = (_, _) => response.future;
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: MaterialApp(
            home: LibraryPosterExportPage(
              server: fixtureServer,
              library: library,
            ),
          ),
        ),
      );
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      expect(api.calls.last.scope.cancelled, true);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      response.complete(MediaPage([media('late')], 1));
      await tester.pumpAndSettle();
      expect(find.text('导出已取消，可重新开始'), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      response = Completer<MediaPage>();
      await tester.tap(find.text('重新读取'));
      await tester.pump();
      await app.saveServers([]);
      response.complete(MediaPage([media('wrong-account')], 1));
      await tester.pumpAndSettle();
      expect(find.text('账号已改变，请返回影视库重新导出'), findsOneWidget);
      expect(find.text('分享全部'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
