import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/library_poster_export.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/export/poster_renderer.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/library_poster_export_page.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

class _FixtureRenderer extends PosterRenderer {
  final PosterExportResult result;
  _FixtureRenderer(super.strings, this.result);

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
    expect(format, PosterExportFormat.png);
    return result;
  }
}

bool focused(Finder button) {
  final node = FocusManager.instance.primaryFocus;
  return find
      .ancestor(
        of: find.byElementPredicate((e) => e == node?.context),
        matching: button,
      )
      .evaluate()
      .isNotEmpty;
}

void main() {
  testWidgets('Android TV remote configures, exports, saves and returns', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(960, 540);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final app = FixtureApp(await SharedPreferences.getInstance(), FixtureApi());
    addTearDown(app.dispose);
    final dir = Directory.systemTemp.createTempSync('tv-export-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final file = File('${dir.path}/fixture.png')
      ..writeAsBytesSync(
        base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNgYGAAAAAEAAH2FzhVAAAAAElFTkSuQmCC',
        ),
      );
    final result = PosterExportResult(
      dir,
      [
        PosterExportFile(
          file,
          2160,
          1536,
          1,
          2,
          previews: [PosterExportPreview(file, 72, 48)],
        ),
      ],
      2,
      0,
    );
    const channel = MethodChannel('app.altriayu.jellume/poster_export');
    final save = Completer<bool>();
    MethodCall? saveCall;
    final messenger = tester.binding.defaultBinaryMessenger;
    const share = MethodChannel('dev.fluttercommunity.plus/share');
    final shareResponse = Completer<String>();
    MethodCall? shareCall;
    messenger.setMockMethodCallHandler(share, (call) {
      shareCall = call;
      return shareResponse.future;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(share, null));
    messenger.setMockMethodCallHandler(channel, (call) async {
      saveCall = call;
      return save.future;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await tester.pumpWidget(
      AppScope(
        state: app,
        child: TvMode(
          enabled: true,
          child: MaterialApp(
            theme: tvTheme(ThemeData()),
            scrollBehavior: const TvScrollBehavior(),
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  autofocus: true,
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => LibraryPosterExportPage(
                        server: fixtureServer,
                        library: library,
                        createRenderer: (strings) =>
                            _FixtureRenderer(strings, result),
                      ),
                    ),
                  ),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key, platform: 'android');
      await tester.pumpAndSettle();
    }

    final down = LogicalKeyboardKey.arrowDown,
        select = LogicalKeyboardKey.select;
    Finder row(String label) => find.widgetWithText(TextButton, label);
    await tester.pumpAndSettle();
    await press(select);
    expect(focused(row('导出内容')), isTrue);
    expect(
      tester.getTopRight(find.text('导出海报长图')).dx,
      lessThan(tester.getTopLeft(row('导出内容')).dx),
    );
    await press(down);
    expect(focused(row('图片格式')), isTrue);
    await press(select);
    await press(down);
    await press(LogicalKeyboardKey.arrowRight);
    expect(focused(row('PNG（较大）')), isTrue);
    await press(select);
    expect(find.text('PNG'), findsOneWidget);
    await press(down);
    expect(focused(row('拆分方式')), isTrue);
    await press(select);
    final keyboard = tester.widget<TvKeyboardTarget>(
      find.byType(TvKeyboardTarget),
    );
    await press(select);
    await press(down);
    await press(down);
    expect(focused(find.widgetWithText(FilledButton, '开始导出')), isTrue);
    await press(select);
    final shareAll = find.widgetWithText(OutlinedButton, '分享全部');
    expect(focused(shareAll), isTrue);
    expect(find.byType(Image), findsOneWidget);
    await press(select);
    expect(shareCall?.method, 'share');
    expect(shareCall?.arguments['paths'], [file.path]);
    expect(tester.widget<TextButton>(row('保存图片')).onPressed, isNull);
    shareResponse.completeError(PlatformException(code: 'share_failed'));
    await tester.pumpAndSettle();
    expect(focused(shareAll), isTrue);
    expect(find.text('无法打开分享，请尝试保存图片'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await press(down);
    if (focused(row('分享'))) await press(LogicalKeyboardKey.arrowRight);
    expect(focused(row('保存图片')), isTrue);
    await tester.sendKeyEvent(select, platform: 'android');
    keyboard.controller.text = '99';
    keyboard.onSubmitted!('99');
    await tester.pumpAndSettle();
    expect(saveCall?.method, 'save');
    expect(saveCall?.arguments['path'], file.path);
    expect(keyboard.controller.text, '18');
    save.complete(true);
    await tester.pumpAndSettle();
    expect(focused(row('保存图片')), isTrue);
    expect(find.text('图片已保存'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(focused(row('Open')), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Apple TV cannot start an export or query the library on this route',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final api = FixtureApi();
      final app = FixtureApp(await SharedPreferences.getInstance(), api);
      addTearDown(app.dispose);
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: TvMode(
            enabled: true,
            appleTv: true,
            child: MaterialApp(
              home: LibraryPosterExportPage(
                server: fixtureServer,
                library: library,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('开始导出'), findsNothing);
      expect(api.calls, isEmpty);
    },
  );
}
