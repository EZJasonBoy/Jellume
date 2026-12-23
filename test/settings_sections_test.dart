import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/network_proxy.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/l10n/strings.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/settings.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FailingPreferences implements SharedPreferences {
  _FailingPreferences(this.base);
  final SharedPreferences base;
  bool failNextWrite = false;

  @override
  Future<bool> setString(String key, String value) async {
    if (key == 'settings' && failNextWrite) {
      failNextWrite = false;
      return false;
    }
    return base.setString(key, value);
  }

  @override
  Future<void> reload() => base.reload();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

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

  testWidgets('failed reset retains preferences and the saved proxy', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    final prefs = _FailingPreferences(await SharedPreferences.getInstance());
    final app = AppState(prefs, supportsNetworkProxy: true);
    addTearDown(app.dispose);
    addTearDown(() => AppNetwork.configure(NetworkProxy.off));
    await app.setSetting('themeMode', 'dark');
    await app.saveNetworkProxy('https://proxy.invalid:8443', enabled: true);
    final proxy = app.networkProxy;
    await show(tester, app, 'general');
    final reset = find.text('Reset settings');
    await tester.scrollUntilVisible(
      reset,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    Future<void> confirmReset() async {
      await tester.tap(reset);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
    }

    prefs.failNextWrite = true;
    await confirmReset();
    expect(tester.takeException(), isNull);
    expect(app.settingsWriteError, isA<PersistenceError>());
    expect(app.text('themeMode'), 'dark');
    expect(app.networkProxy.matches(proxy), isTrue);
    final restored = AppState(prefs.base, supportsNetworkProxy: true);
    addTearDown(restored.dispose);
    await restored.load();
    expect(restored.text('themeMode'), 'dark');
    expect(restored.networkProxy.matches(proxy), isTrue);

    await confirmReset();
    expect(app.settingsWriteError, isNull);
    expect(app.text('themeMode'), AppState.defaults['themeMode']);
    expect(app.networkProxy.matches(NetworkProxy.off), isTrue);
  });

  testWidgets('a failed field edit can be retried with the same value', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = _FailingPreferences(await SharedPreferences.getInstance());
    final app = AppState(prefs);
    addTearDown(app.dispose);
    await show(tester, app, 'identity');
    final field = find.byType(TextFormField).first;
    Future<void> edit() async {
      await tester.enterText(field, 'Example/1.0');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
    }

    prefs.failNextWrite = true;
    await edit();
    expect(app.settingsWriteError, isA<PersistenceError>());
    expect(tester.widget<TextFormField>(field).controller!.text, isEmpty);
    await edit();
    expect(app.settingsWriteError, isNull);
    expect(app.clientIdentity.userAgent, 'Example/1.0');
  });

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
