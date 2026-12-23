import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/l10n/strings.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/settings.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  Future<AppState> createApp() async {
    SharedPreferences.setMockInitialValues({});
    final app = AppState(await SharedPreferences.getInstance());
    addTearDown(app.dispose);
    return app;
  }

  Future<void> show(WidgetTester tester, AppState app, String group) async {
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: MaterialApp(
          localizationsDelegates: const [AppStrings.delegate],
          locale: const Locale('en'),
          home: SettingsDetail(group: group),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder picker(String key) => find.byKey(ValueKey('setting/$key'));

  testWidgets('translated choices persist their original IDs and types', (
    tester,
  ) async {
    Future<void> choose(String key, String label) async {
      await tester.tap(picker(key));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label).last);
      await tester.pumpAndSettle();
    }

    final app = await createApp();
    await show(tester, app, 'general');
    final languages = tester.widget<GlassPicker<Object>>(picker('language'));
    expect(languages.options['system'], 'Follow system');
    expect(languages.options['zh-Hans'], '简体中文');
    await choose('defaultModule', 'Search');
    await show(tester, app, 'subtitle');
    await choose('preferredSubtitleLanguage', 'Simplified Chinese');
    await choose('externalSubtitleRule', 'Same folder');
    final saved = jsonDecode(app.preferences.getString('settings')!);
    expect(saved['defaultModule'], isA<int>());
    expect(saved['defaultModule'], 2);
    expect(saved['preferredSubtitleLanguage'], 'zh-Hans');
    expect(saved['externalSubtitleRule'], 'sameFolder');
  });

  testWidgets('invalid rates fall back to defaults without rewriting them', (
    tester,
  ) async {
    final app = await createApp();
    app.settings['longPressLeftRate'] = -1;
    app.settings['longPressRightRate'] = 11;
    await show(tester, app, 'gesture');
    for (final side in ['Left', 'Right']) {
      final key = 'longPress${side}Rate';
      final rate = tester.widget<GlassPicker<Object>>(picker(key));
      expect(rate.value, AppState.defaults[key]);
      expect(rate.options.keys.first, side == 'Left' ? .25 : .5);
      expect(rate.options.keys, isNot(contains(app.settings[key])));
    }
    expect(app.preferences.containsKey('settings'), isFalse);
  });

  testWidgets(
    'danmaku sliders preview scaled labels and save raw values on release',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(800, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final app = await createApp();
      await show(tester, app, 'danmaku');
      for (final (index, key, value, label) in [
        (0, 'danmakuOpacity', .55, '55%'),
        (3, 'danmakuDuration', 7.0, '10.0 s'),
      ]) {
        final slider = find.byType(Slider).at(index);
        tester.widget<Slider>(slider).onChanged!(value);
        await tester.pump();
        expect(find.text(label), findsOneWidget);
        expect(app.settings[key], AppState.defaults[key]);
        tester.widget<Slider>(slider).onChangeEnd!(value);
        await tester.pumpAndSettle();
        expect(app.value(key), value);
        expect(find.text(label), findsOneWidget);
      }
    },
  );
}
