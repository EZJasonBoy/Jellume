import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/ai_service.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/sync/cloud_backup.dart';
import 'package:jellume/sync/server_sync.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/sync_page.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

bool hasFocus(Finder target) => find
    .ancestor(
      of: find.byElementPredicate(
        (e) => e == FocusManager.instance.primaryFocus?.context,
      ),
      matching: target,
    )
    .evaluate()
    .isNotEmpty;

Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

Future<AppState> openBackup(WidgetTester tester, {required bool apple}) async {
  debugDefaultTargetPlatformOverride = apple
      ? TargetPlatform.iOS
      : TargetPlatform.android;
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1280, 720);
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  FlutterSecureStorage.setMockInitialValues({});
  final app = AppState(await SharedPreferences.getInstance());
  addTearDown(app.dispose);
  await tester.pumpWidget(
    AppScope(
      state: app,
      child: TvMode(
        enabled: true,
        appleTv: apple,
        child: MaterialApp(
          theme: tvTheme(ThemeData.dark()),
          scrollBehavior: const TvScrollBehavior(),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                autofocus: true,
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(builder: (_) => const SyncPage()),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await press(
    tester,
    apple ? LogicalKeyboardKey.enter : LogicalKeyboardKey.select,
  );
  expect(find.byType(SyncPage), findsOneWidget);
  return app;
}

void main() {
  testWidgets(
    'Android TV changes backup location and returns to the preview trigger on error',
    (tester) async {
      final app = await openBackup(tester, apple: false);
      expect(
        hasFocus(find.widgetWithText(GlassActionButton, 'Google Drive')),
        isTrue,
      );
      expect(find.text('iCloud'), findsNothing);
      await press(tester, LogicalKeyboardKey.arrowRight);
      expect(
        hasFocus(find.widgetWithText(GlassActionButton, 'WebDAV')),
        isTrue,
      );
      await press(tester, LogicalKeyboardKey.select);
      expect(
        app.preferences.backupLocation(BackupProvider.values).provider,
        BackupProvider.webDav,
      );
      final controls = find.byType(TvKeyboardTarget);
      expect(controls, findsNWidgets(4));
      final upload = find.widgetWithText(GlassActionButton, '预览并上传');
      final restore = find.widgetWithText(GlassActionButton, '预览并恢复');
      expect(
        tester.getTopRight(find.text('备份位置')).dx,
        lessThan(tester.getTopLeft(controls.first).dx),
      );
      expect(
        tester.getTopLeft(restore).dy,
        greaterThan(tester.getBottomLeft(upload).dy),
      );
      await press(tester, LogicalKeyboardKey.arrowRight);
      for (var i = 0; i < 5 && !hasFocus(upload); i++) {
        await press(tester, LogicalKeyboardKey.arrowDown);
      }
      expect(hasFocus(upload), isTrue);
      await press(tester, LogicalKeyboardKey.arrowDown);
      expect(hasFocus(restore), isTrue);
      await press(tester, LogicalKeyboardKey.select);
      expect(find.text('加密口令至少 10 个字符'), findsOneWidget);
      expect(hasFocus(restore), isTrue);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(hasFocus(find.widgetWithText(TextButton, 'Open')), isTrue);
    },
  );

  testWidgets(
    'Apple TV previews a settings restore and returns focus after confirmation',
    (tester) async {
      final app = await openBackup(tester, apple: true);
      expect(find.text('Google Drive'), findsNothing);
      expect(
        hasFocus(find.widgetWithText(GlassActionButton, 'iCloud')),
        isTrue,
      );
      const secret = 'synthetic-passphrase';
      final encrypted = await tester.runAsync(
        () => encryptSnapshot(
          [],
          secret,
          ai: AiBackup(const [
            AiService('Test', 'https://example.test/v1', 'test-key', 'model'),
          ], 'English'),
          settings: {...exportSettings(app.settings), 'playerCacheSizeMB': 512},
        ),
      );
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(ICloudBackup.channel, (call) async {
        expect(call.method, 'read');
        return {'account': 'test', 'body': encrypted};
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(ICloudBackup.channel, null),
      );

      final field = find.byType(TvKeyboardTarget);
      await press(tester, LogicalKeyboardKey.arrowRight);
      await press(tester, LogicalKeyboardKey.arrowRight);
      // The first cross-column move can land on an action aligned with the chips.
      for (var i = 0; i < 3 && !hasFocus(field); i++) {
        await press(tester, LogicalKeyboardKey.arrowUp);
      }
      expect(hasFocus(field), isTrue);
      await press(tester, LogicalKeyboardKey.enter);
      final editor = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      expect(hasFocus(editor), isTrue);
      await press(tester, LogicalKeyboardKey.escape);
      expect(editor, findsNothing);
      expect(hasFocus(field), isTrue);

      await press(tester, LogicalKeyboardKey.enter);
      expect(hasFocus(editor), isTrue);
      await tester.enterText(editor, secret);
      await press(tester, LogicalKeyboardKey.arrowDown);
      expect(hasFocus(find.widgetWithText(FilledButton, '确认')), isTrue);
      await press(tester, LogicalKeyboardKey.enter);
      expect(editor, findsNothing);
      expect(hasFocus(field), isTrue);
      expect(tester.widget<TvKeyboardTarget>(field).controller.text, secret);
      await press(tester, LogicalKeyboardKey.arrowDown);
      await press(tester, LogicalKeyboardKey.arrowDown);
      final restore = find.widgetWithText(GlassActionButton, '预览并恢复');
      expect(hasFocus(restore), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      final preview = find.byType(GlassConfirmation);
      for (var i = 0; i < 240 && preview.evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(find.text('确认恢复？'), findsOneWidget);
      expect(find.textContaining('1 个 AI 服务'), findsOneWidget);
      expect(find.textContaining('test-key'), findsNothing);
      expect(AiSettings(app).target, isNot('English'));
      expect(app.value('playerCacheSizeMB'), isNot(512));
      expect(
        hasFocus(
          find.descendant(
            of: preview,
            matching: find.widgetWithText(GlassActionButton, '取消'),
          ),
        ),
        isTrue,
      );
      await press(tester, LogicalKeyboardKey.arrowRight);
      expect(hasFocus(find.widgetWithText(GlassActionButton, '确认')), isTrue);
      await press(tester, LogicalKeyboardKey.enter);
      expect(preview, findsNothing);
      expect(find.text('服务器连接和设置已恢复'), findsOneWidget);
      expect(AiSettings(app).target, 'English');
      expect((await AiSettings(app).load()).single.key, 'test-key');
      expect(app.value('playerCacheSizeMB'), 512);
      expect(hasFocus(restore), isTrue);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(hasFocus(find.widgetWithText(TextButton, 'Open')), isTrue);
    },
  );
}
