import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/error_reports.dart';
import 'package:jellume/core/remote/preferences.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/sync/server_sync.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/settings.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const key = AppState.stutterSetting;
  late SharedPreferences prefs;
  late Directory cache;
  late AppState app;
  late ErrorReports reports;

  Future<void> initialize() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    cache = Directory.systemTemp.createTempSync('tv-settings-');
    reports = ErrorReports(
      cache: cache,
      device: 'Android TV',
      dsn: 'https://public@errors.invalid/42',
    )..setForeground(true);
    app = AppState(prefs, reports: reports);
    await app.load();
    addTearDown(() {
      app.dispose();
      cache.deleteSync(recursive: true);
    });
  }

  test(
    'local opt-in survives a restart and cannot be imported or paired',
    () async {
      await initialize();
      expect(app.flag(key), isFalse);
      expect(reports.sampling.value, isFalse);
      final remote = TvPreferences(appleTv: false, directMediaCodec: true);
      expect(remote.read(app.settings), isNot(contains(key)));
      expect(
        () => remote.apply(app.settings, {key: true}),
        throwsFormatException,
      );
      await app.restoreBackup([], nextSettings: {key: true});
      expect(reports.sampling.value, isFalse);

      await app.setSetting(key, true);
      expect(reports.sampling.value, isTrue);
      expect(exportSettings(app.settings), isNot(contains(key)));
      await app.restoreBackup([], nextSettings: {key: false});
      expect(reports.sampling.value, isTrue);
      reports.setForeground(false);
      expect(reports.sampling.value, isFalse);
      reports.setForeground(true);
      expect(reports.sampling.value, isTrue);
      app.dispose();
      expect(reports.sampling.value, isFalse);
      app = AppState(prefs, reports: reports);
      await app.load();
      expect(app.flag(key), isTrue);
      expect(reports.sampling.value, isTrue);
      await app.resetSettings();
      expect(app.flag(key), isFalse);
      expect(reports.sampling.value, isFalse);
    },
  );

  testWidgets('Android TV can reach the switch with the D-pad and leave it', (
    tester,
  ) async {
    await initialize();
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(960, 540);
    addTearDown(tester.view.reset);
    final option = find.text('自动上报播放卡顿');
    Future<void> show(
      AppState state, {
      bool tv = true,
      bool apple = false,
    }) async {
      await tester.pumpWidget(
        AppScope(
          state: state,
          child: TvMode(
            enabled: tv,
            appleTv: apple,
            lightweightRendering: tv && !apple,
            child: MaterialApp(
              key: ValueKey((tv, apple, state)),
              theme: tvTheme(ThemeData.dark()),
              scrollBehavior: const TvScrollBehavior(),
              home: const SettingsDetail(group: 'playback'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key, platform: 'android');
      await tester.pumpAndSettle();
    }

    await show(app);
    bool focused(String label) {
      final focus = FocusManager.instance.primaryFocus?.context;
      return find
          .ancestor(
            of: find.byElementPredicate((element) => identical(element, focus)),
            matching: find.widgetWithText(SwitchListTile, label),
          )
          .evaluate()
          .isNotEmpty;
    }

    expect(focused('从上次位置继续播放'), isTrue);
    for (var i = 0; i < 10 && !focused('自动上报播放卡顿'); i++) {
      await press(LogicalKeyboardKey.arrowDown);
    }
    expect(focused('自动上报播放卡顿'), isTrue);
    expect(option.hitTestable(), findsOneWidget);
    final target = FocusManager.instance.primaryFocus;
    await press(LogicalKeyboardKey.select);
    expect(app.flag(key), isTrue);
    expect(reports.sampling.value, isTrue);
    expect(find.byType(AlertDialog), findsNothing);
    await press(LogicalKeyboardKey.arrowUp);
    expect(FocusManager.instance.primaryFocus, isNot(target));
    await press(LogicalKeyboardKey.arrowDown);
    expect(FocusManager.instance.primaryFocus, target);
    await press(LogicalKeyboardKey.select);
    expect(reports.sampling.value, isFalse);
    expect(find.byType(AlertDialog), findsNothing);

    await show(app, apple: true);
    expect(option, findsNothing);
    await show(app, tv: false);
    expect(option, findsNothing);
    final noReporting = AppState(prefs);
    addTearDown(noReporting.dispose);
    await show(noReporting);
    expect(option, findsNothing);
  });
}
