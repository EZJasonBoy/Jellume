import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/network_proxy.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/l10n/strings.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/settings.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _ProxyStorage implements FlutterSecureStorage {
  final _writes = <Completer<void>>[];

  Completer<void> holdWrite() {
    final write = Completer<void>();
    _writes.add(write);
    return write;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName != #write) return super.noSuchMethod(invocation);
    return _writes.isEmpty ? Future<void>.value() : _writes.removeAt(0).future;
  }
}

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

  Future<void> show(
    WidgetTester tester,
    AppState app,
    String group, {
    bool tv = false,
  }) async {
    final page = SettingsDetail(group: group);
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: MaterialApp(
          localizationsDelegates: const [AppStrings.delegate],
          locale: const Locale('en'),
          home: tv ? TvMode(enabled: true, child: page) : page,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder picker(String key) => find.byKey(ValueKey('setting/$key'));

  const proxyA = 'http://a.invalid:8000';
  const proxyB = 'https://b.invalid';

  Future<(AppState, _ProxyStorage)> showProxy(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final storage = _ProxyStorage();
    final app = AppState(
      await SharedPreferences.getInstance(),
      secure: storage,
      supportsNetworkProxy: true,
    );
    addTearDown(app.dispose);
    addTearDown(() => AppNetwork.configure(NetworkProxy.off));
    await app.saveNetworkProxy(proxyA);
    await show(tester, app, 'network', tv: true);
    return (app, storage);
  }

  void submitProxy(WidgetTester tester, String url) {
    final field = tester.widget<TvKeyboardTarget>(
      find.byType(TvKeyboardTarget),
    );
    field.controller.text = url;
    field.onSubmitted!(url);
  }

  testWidgets('a late failure preserves the final B in B-C-B', (tester) async {
    final (app, storage) = await showProxy(tester);
    final first = storage.holdWrite();
    final middle = storage.holdWrite();
    final last = storage.holdWrite();
    const proxyC = 'https://c.invalid';
    submitProxy(tester, proxyB);
    submitProxy(tester, proxyC);
    submitProxy(tester, proxyB);
    await tester.pump();
    first.completeError(StateError('failed'));
    await tester.pumpAndSettle();
    expect(find.text(proxyB), findsOneWidget);
    middle.complete();
    await tester.pumpAndSettle();
    expect(app.networkProxy.url, proxyC);
    expect(find.text(proxyB), findsOneWidget);
    await tester.tap(find.text('Use proxy'));
    last.complete();
    await tester.pumpAndSettle();
    expect(app.networkProxy.url, proxyB);
    expect(app.networkProxy.enabled, isTrue);
  });

  testWidgets('proxy type and switch follow the new address', (tester) async {
    final (app, storage) = await showProxy(tester);
    final write = storage.holdWrite();
    submitProxy(tester, proxyB);
    tester
        .widget<GlassPicker<ProxyType>>(picker('proxyType'))
        .onChanged(ProxyType.socks5);
    await tester.tap(find.text('Use proxy'));
    write.complete();
    await tester.pumpAndSettle();
    expect(app.networkProxy.url, 'socks5://b.invalid');
    expect(app.networkProxy.enabled, isTrue);
  });

  testWidgets('failed or cleared edits cancel queued enable', (tester) async {
    final (app, storage) = await showProxy(tester);
    final write = storage.holdWrite();
    submitProxy(tester, proxyB);
    await tester.tap(find.text('Use proxy'));
    write.completeError(StateError('private storage error'));
    await tester.pumpAndSettle();
    expect(app.settingsWriteError?.message, '设置保存失败');
    expect(app.networkProxy.url, proxyA);
    expect(app.networkProxy.enabled, isFalse);
    expect(find.text(proxyA), findsOneWidget);

    final clear = storage.holdWrite();
    submitProxy(tester, '');
    await tester.tap(find.text('Use proxy'));
    clear.complete();
    await tester.pumpAndSettle();
    expect(app.networkProxy.matches(NetworkProxy.off), isTrue);
    expect(app.settingsWriteError, isNull);
  });

  testWidgets('TV reset starts on cancel and returns to the trigger', (
    tester,
  ) async {
    final app = await createApp();
    await app.setSetting('themeMode', 'dark');
    await show(tester, app, 'general', tv: true);
    final reset = find.text('Reset settings');
    await tester.scrollUntilVisible(
      reset,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    final trigger = Focus.of(tester.element(reset));
    trigger.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    final cancel = find.widgetWithText(TextButton, 'Cancel');
    expect(cancel, findsOneWidget);
    expect(Focus.of(tester.element(find.text('Cancel'))).hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byType(GlassConfirmation), findsNothing);
    expect(trigger.hasFocus, isTrue);
    expect(app.text('themeMode'), 'dark');
  });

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
