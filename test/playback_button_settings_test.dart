import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/player/playback_window.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/settings.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  for (final (platform, tv, pip) in [
    (TargetPlatform.android, false, true),
    (TargetPlatform.android, false, false),
    (TargetPlatform.iOS, false, false),
    (TargetPlatform.android, true, false),
    (TargetPlatform.iOS, true, false),
  ]) {
    testWidgets('playback button settings on $platform TV=$tv PiP=$pip', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = tv
          ? const Size(960, 540)
          : const Size(360, 760);
      addTearDown(tester.view.reset);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(PlaybackWindow.channel, (call) async {
        expect(tv, isFalse);
        expect(platform, TargetPlatform.android);
        expect(call.method, 'state');
        return {'supported': pip};
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(PlaybackWindow.channel, null),
      );
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final app = AppState(prefs);
      addTearDown(app.dispose);
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: TvMode(
            enabled: tv,
            appleTv: tv && platform == TargetPlatform.iOS,
            lightweightRendering: tv && platform == TargetPlatform.android,
            child: MaterialApp(
              scrollBehavior: tv ? const TvScrollBehavior() : null,
              builder: (context, child) => tv
                  ? FocusTraversalGroup(
                      policy: ReadingOrderTraversalPolicy(
                        requestFocusCallback: tvRequestFocus,
                      ),
                      child: child!,
                    )
                  : child!,
              home: const SettingsDetail(group: 'interface'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final entries = {
        '字幕': 'subtitlesInMenu',
        '弹幕': 'danmakuInMenu',
        if (pip) '小窗播放': 'pipInMenu',
      };
      for (final key in entries.values) {
        expect(app.flag(key), isFalse);
      }
      if (tv) {
        for (var i = 0; i < 8 && !app.flag('danmakuInMenu'); i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
          await tester.pumpAndSettle();
          for (final title in entries.keys) {
            final label = find.text(title);
            if (label.evaluate().isNotEmpty &&
                Focus.of(tester.element(label)).hasFocus) {
              expect(label.hitTestable(), findsOneWidget);
              await tester.sendKeyEvent(
                platform == TargetPlatform.iOS
                    ? LogicalKeyboardKey.enter
                    : LogicalKeyboardKey.select,
              );
              await tester.pumpAndSettle();
            }
          }
        }
      } else {
        for (final entry in entries.entries) {
          final label = find.text(entry.key);
          await tester.ensureVisible(label);
          await tester.pumpAndSettle();
          await tester.tap(label);
          await tester.pumpAndSettle();
          expect(app.flag(entry.value), isTrue);
        }
      }
      if (!pip) expect(find.text('小窗播放'), findsNothing);
      expect(find.text('DLNA 投屏'), findsNothing);
      final restored = AppState(prefs);
      addTearDown(restored.dispose);
      await restored.load();
      for (final key in entries.values) {
        expect(restored.flag(key), isTrue, reason: key);
      }
      await restored.resetSettings();
      for (final key in entries.values) {
        expect(restored.flag(key), isFalse);
      }
      expect(tester.takeException(), isNull);
    });
  }
}
