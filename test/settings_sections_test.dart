import 'dart:async';
import 'dart:convert';
import 'dart:io' show SocketException;

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/models.dart' show customUserAgentSetting;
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
  Future<void>? writeGate;

  @override
  Future<bool> setString(String key, String value) async {
    if (key == 'settings' && failNextWrite) {
      failNextWrite = false;
      return false;
    }
    if (writeGate != null) await writeGate;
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
    final page = MaterialApp(
      localizationsDelegates: const [AppStrings.delegate],
      locale: const Locale('en'),
      home: SettingsDetail(group: group),
    );
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: tv ? TvMode(enabled: true, child: page) : page,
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

  void selectProxyType(WidgetTester tester, ProxyType type) {
    tester.widget<GlassPicker<ProxyType>>(picker('proxyType')).onChanged(type);
  }

  const down = LogicalKeyboardKey.arrowDown;
  const select = LogicalKeyboardKey.select;
  Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await tester.pumpAndSettle();
  }

  Future<void> chooseFocusedProxyType(
    WidgetTester tester,
    ProxyType type,
  ) async {
    final trigger = FocusManager.instance.primaryFocus;
    await press(tester, select);
    for (var i = 0; i < type.index; i++) {
      await press(tester, down);
    }
    expect(
      Focus.of(tester.element(find.text(type.label).last)).hasFocus,
      isTrue,
    );
    await press(tester, select);
    expect(FocusManager.instance.primaryFocus, same(trigger));
  }

  final proxyEditor = find.descendant(
    of: find.byType(AlertDialog),
    matching: find.byType(TextField),
  );
  Future<void> confirmProxyInput(WidgetTester tester, String input) async {
    await tester.enterText(proxyEditor, input);
    await press(tester, down);
    await press(tester, select);
  }

  testWidgets('reselecting HTTPS overrides a pending HTTP write', (
    tester,
  ) async {
    final (app, storage) = await showProxy(tester);
    await press(tester, down);
    await chooseFocusedProxyType(tester, ProxyType.https);
    const https = 'https://a.invalid:8000';
    expect(app.networkProxy.url, https);

    final first = storage.holdWrite();
    final last = storage.holdWrite();
    await chooseFocusedProxyType(tester, ProxyType.http);
    expect(find.text('HTTPS'), findsOneWidget);
    await chooseFocusedProxyType(tester, ProxyType.https);
    first.complete();
    await tester.pumpAndSettle();
    expect(app.networkProxy.url, proxyA);
    last.complete();
    await tester.pumpAndSettle();
    expect(app.networkProxy.url, https);
    expect(find.text(https), findsOneWidget);
  });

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
    selectProxyType(tester, ProxyType.socks5);
    await tester.tap(find.text('Use proxy'));
    write.complete();
    await tester.pumpAndSettle();
    expect(app.networkProxy.url, 'socks5://b.invalid');
    expect(app.networkProxy.enabled, isTrue);
  });

  testWidgets('a later proxy type replaces a failed type selection', (
    tester,
  ) async {
    final (app, storage) = await showProxy(tester);
    await app.setNetworkProxyEnabled(true);
    await tester.pumpAndSettle();
    final https = storage.holdWrite();
    final socks = storage.holdWrite();
    selectProxyType(tester, ProxyType.https);
    selectProxyType(tester, ProxyType.socks5);
    await tester.pump();
    https.completeError(StateError('failed'));
    await tester.pumpAndSettle();
    expect(app.networkProxy.url, proxyA);
    expect(app.settingsWriteError, isA<PersistenceError>());
    socks.complete();
    await tester.pumpAndSettle();
    expect(app.networkProxy.url, 'socks5://a.invalid:8000');
    expect(app.networkProxy.enabled, isTrue);
    expect(find.text(app.networkProxy.url), findsOneWidget);
    expect(app.settingsWriteError, isNull);
  });

  testWidgets('a failed address invalidates queued type changes and enable', (
    tester,
  ) async {
    final (app, storage) = await showProxy(tester);
    final revision = app.settingsRevision;
    final address = storage.holdWrite();
    final retry = storage.holdWrite();
    submitProxy(tester, proxyB);
    selectProxyType(tester, ProxyType.https);
    selectProxyType(tester, ProxyType.socks5);
    // An intervening disable must not let the next enable reuse proxy A.
    final disable = app.setNetworkProxyEnabled(false);
    await tester.tap(find.text('Use proxy'));
    submitProxy(tester, proxyB);
    selectProxyType(tester, ProxyType.socks5);
    address.completeError(StateError('failed'));
    await tester.pumpAndSettle();
    expect(app.settingsRevision, revision);
    expect(app.networkProxy.url, proxyA);
    expect(app.networkProxy.enabled, isFalse);
    expect(app.settingsWriteError, isA<PersistenceError>());

    retry.complete();
    await tester.pumpAndSettle();
    await disable;
    expect(app.networkProxy.url, 'socks5://b.invalid');
    expect(app.networkProxy.enabled, isFalse);
    expect(app.settingsRevision, revision + 2); // Only the retry and its type.
    expect(app.settingsWriteError, isNull);
  });

  for (final (input, expected) in [
    ('B.invalid:8443', 'https://b.invalid:8443'),
    ('HTTP://B.invalid:8443/', 'http://b.invalid:8443'),
    (proxyA, proxyA),
  ]) {
    testWidgets('submitting $input after selecting HTTPS saves $expected', (
      tester,
    ) async {
      final (app, storage) = await showProxy(tester);
      final type = storage.holdWrite();
      selectProxyType(tester, ProxyType.https);
      submitProxy(tester, input);
      await tester.pump();
      expect(app.networkProxy.url, proxyA);
      type.complete();
      await tester.pumpAndSettle();
      expect(app.networkProxy.url, expected);
      expect(find.text(expected), findsOneWidget);
    });
  }

  testWidgets('TV rejects invalid input and restores the saved proxy URL', (
    tester,
  ) async {
    final (app, _) = await showProxy(tester);
    await press(tester, down);
    await press(tester, down);
    final trigger = FocusManager.instance.primaryFocus;
    await press(tester, select);

    await confirmProxyInput(tester, 'https://b.invalid/path');
    expect(
      find.text(
        'Enter a valid proxy URL without credentials, a path or parameters.',
      ),
      findsOneWidget,
    );
    expect(tester.widget<TextField>(proxyEditor).focusNode!.hasFocus, isTrue);
    expect(app.networkProxy.url, proxyA);
    await confirmProxyInput(tester, ' a.invalid:8000 ');
    expect(find.byType(AlertDialog), findsNothing);
    expect(FocusManager.instance.primaryFocus, same(trigger));
    expect(app.networkProxy.url, proxyA);
    expect(find.text(proxyA), findsOneWidget);
  });

  testWidgets(
    'a failed type change leaves the last confirmed type for a bare address',
    (tester) async {
      final (app, storage) = await showProxy(tester);
      final type = storage.holdWrite();
      final address = storage.holdWrite();
      selectProxyType(tester, ProxyType.https);
      submitProxy(tester, 'b.invalid:8443');
      await tester.pump();
      type.completeError(StateError('failed'));
      await tester.pumpAndSettle();
      expect(app.settingsWriteError?.message, '设置保存失败');
      expect(app.networkProxy.url, proxyA);
      address.complete();
      await tester.pumpAndSettle();
      expect(app.networkProxy.url, 'http://b.invalid:8443');
      expect(app.settingsWriteError, isNull);
    },
  );

  testWidgets('failed or cleared edits cancel queued enable', (tester) async {
    final (app, storage) = await showProxy(tester);
    for (final edit in [
      () => submitProxy(tester, proxyB),
      () => selectProxyType(tester, ProxyType.https),
    ]) {
      final write = storage.holdWrite();
      edit();
      await tester.tap(find.text('Use proxy'));
      write.completeError(StateError('private storage error'));
      await tester.pumpAndSettle();
      expect(app.settingsWriteError?.message, '设置保存失败');
      expect(app.networkProxy.url, proxyA);
      expect(app.networkProxy.enabled, isFalse);
      expect(find.text(proxyA), findsOneWidget);
    }

    final clear = storage.holdWrite();
    submitProxy(tester, '');
    await tester.tap(find.text('Use proxy'));
    clear.complete();
    await tester.pumpAndSettle();
    expect(app.networkProxy.matches(NetworkProxy.off), isTrue);
    expect(app.settingsWriteError, isNull);
  });

  Future<AppState> showUnreadableProxy(WidgetTester tester) async {
    FlutterSecureStorage.setMockInitialValues({'network.proxy.v1': 'invalid'});
    addTearDown(() => FlutterSecureStorage.setMockInitialValues({}));
    SharedPreferences.setMockInitialValues({});
    final app = AppState(
      await SharedPreferences.getInstance(),
      supportsNetworkProxy: true,
    );
    addTearDown(app.dispose);
    addTearDown(() => AppNetwork.configure(NetworkProxy.off));
    await app.load();
    await show(tester, app, 'network', tv: true);
    expect(app.networkProxy.blocked, isTrue);
    return app;
  }

  testWidgets('an unreadable proxy needs a valid URL or explicit clearing', (
    tester,
  ) async {
    final app = await showUnreadableProxy(tester);
    submitProxy(tester, ' ');
    await tester.pumpAndSettle();
    expect(app.networkProxy.blocked, isTrue);
    expect(app.settingsWriteError, isA<PersistenceError>());
    submitProxy(tester, proxyB);
    await tester.pumpAndSettle();
    expect(app.networkProxy.blocked, isFalse);
    expect(app.networkProxy.url, proxyB);
    expect(app.settingsWriteError, isNull);
  });

  for (final (type, input, expected) in [
    (ProxyType.https, 'B.invalid:8443', 'https://b.invalid:8443'),
    (ProxyType.socks5, 'b.invalid:1080', 'socks5://b.invalid:1080'),
    (ProxyType.socks5, 'HTTPS://B.invalid/', proxyB),
  ]) {
    testWidgets('repairing a blocked proxy with ${type.label} and $input', (
      tester,
    ) async {
      final app = await showUnreadableProxy(tester);
      await press(tester, down);
      await chooseFocusedProxyType(tester, type);
      await press(tester, down);
      final trigger = FocusManager.instance.primaryFocus;
      await press(tester, select);
      await confirmProxyInput(tester, input);
      expect(FocusManager.instance.primaryFocus, same(trigger));
      expect(app.networkProxy.url, expected);
      expect(app.networkProxy.blocked, isFalse);
      expect(app.networkProxy.enabled, isFalse);
      expect(app.settingsWriteError, isNull);
      final stored = await app.secure.read(key: 'network.proxy.v1');
      expect(NetworkProxy.restore(stored).matches(app.networkProxy), isTrue);
    });
  }

  testWidgets('a type change cannot clear an unreadable proxy', (tester) async {
    final app = await showUnreadableProxy(tester);
    final revision = app.settingsRevision;
    await press(tester, down);
    await chooseFocusedProxyType(tester, ProxyType.https);
    await press(tester, down);
    await press(tester, select);
    await confirmProxyInput(tester, ' ');
    expect(find.text('HTTPS'), findsOneWidget);
    expect(app.networkProxy.blocked, isTrue);
    expect(AppNetwork.mediaClient, throwsA(isA<SocketException>()));
    expect(app.settingsWriteError, isA<PersistenceError>());
    expect(app.settingsRevision, revision);
    expect(await app.secure.read(key: 'network.proxy.v1'), 'invalid');
    await press(tester, down);
    expect(Focus.of(tester.element(find.text('Clear'))).hasFocus, isTrue);
    await press(tester, select);
    expect(app.networkProxy.matches(NetworkProxy.off), isTrue);
    expect(await app.secure.read(key: 'network.proxy.v1'), isNull);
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

  Future<(AppState, _FailingPreferences)> showIdentity(
    WidgetTester tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = _FailingPreferences(await SharedPreferences.getInstance());
    final app = AppState(prefs);
    addTearDown(app.dispose);
    await show(tester, app, 'identity');
    return (app, prefs);
  }

  final userAgent = find.byType(TextFormField).first;
  Future<void> submitUserAgent(WidgetTester tester, String value) async {
    await tester.enterText(userAgent, value);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
  }

  testWidgets('a failed field edit can be retried with the same value', (
    tester,
  ) async {
    final (app, prefs) = await showIdentity(tester);
    prefs.failNextWrite = true;
    await submitUserAgent(tester, 'Example/1.0');
    expect(app.settingsWriteError, isA<PersistenceError>());
    expect(tester.widget<TextFormField>(userAgent).controller!.text, isEmpty);
    await submitUserAgent(tester, 'Example/1.0');
    expect(app.settingsWriteError, isNull);
    expect(app.clientIdentity.userAgent, 'Example/1.0');
  });

  testWidgets('a focused edit can undo a save after a same-frame failure', (
    tester,
  ) async {
    final (app, prefs) = await showIdentity(tester);
    await submitUserAgent(tester, 'A');
    final first = Completer<void>();
    prefs.writeGate = first.future;
    await submitUserAgent(tester, 'B');
    prefs.failNextWrite = true;
    await submitUserAgent(tester, 'C');
    await tester.showKeyboard(userAgent);
    expect(app.clientIdentity.userAgent, 'A');

    // Finish both writes and submit the original value before another frame.
    first.complete();
    await tester.idle();
    expect(app.clientIdentity.userAgent, 'B');
    expect(app.settingsWriteError, isA<PersistenceError>());
    final input = tester.widget<TextField>(find.byType(TextField).first);
    expect(input.focusNode!.hasFocus, isTrue);
    expect(input.controller!.text, 'C');
    tester.testTextInput.enterText('A');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(app.clientIdentity.userAgent, 'A');
    expect(app.settingsWriteError, isNull);
  });

  for (final prefilled in [true, false]) {
    final source = prefilled ? 'preloaded' : 'submitted';
    testWidgets('external reset clears a focused field with a $source value', (
      tester,
    ) async {
      final app = await createApp();
      const value = 'Example/1.0';
      if (prefilled) await app.setSetting(customUserAgentSetting, value);
      await show(tester, app, 'identity');
      if (!prefilled) await submitUserAgent(tester, value);
      await tester.showKeyboard(userAgent);
      final field = tester.widget<TextFormField>(userAgent).controller!;
      expect(field.text, value);
      await app.resetSettings();
      await tester.pumpAndSettle();
      final revision = app.settingsRevision;
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(field.text, isEmpty);
      expect(app.clientIdentity.userAgent, isNot(value));
      expect(app.settingsRevision, revision);
    });
  }

  Future<void> choose(WidgetTester tester, String key, String label) async {
    await tester.ensureVisible(picker(key));
    await tester.tap(picker(key));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, label));
    await tester.pumpAndSettle();
  }

  testWidgets('translated choices persist their original IDs and types', (
    tester,
  ) async {
    final app = await createApp();
    await show(tester, app, 'general');
    final languages = tester.widget<GlassPicker<Object>>(picker('language'));
    expect(languages.options['system'], 'Follow system');
    expect(languages.options['zh-Hans'], '简体中文');
    await choose(tester, 'defaultModule', 'Search');
    await show(tester, app, 'subtitle');
    await choose(tester, 'preferredSubtitleLanguage', 'Simplified Chinese');
    await choose(tester, 'externalSubtitleRule', 'Same folder');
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
      await choose(tester, key, rate.options[rate.value]!);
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
