import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/network_proxy.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/settings.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

class _ProxyStorage implements FlutterSecureStorage {
  bool writable = true;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName != #write) return super.noSuchMethod(invocation);
    if (!writable) throw StateError('Synthetic storage failure');
    return Future<void>.value();
  }
}

Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

bool hasFocus(Finder widget) => find
    .ancestor(
      of: find.byElementPredicate(
        (e) => e == FocusManager.instance.primaryFocus?.context,
      ),
      matching: widget,
    )
    .evaluate()
    .isNotEmpty;

void main() {
  for (final appleTv in [false, true]) {
    final platform = appleTv ? 'Apple TV' : 'Android TV';
    testWidgets(
      '$platform remote controls HTTP warnings and the proxy independently',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = appleTv
            ? const Size(1920, 1080)
            : const Size(960, 540);
        addTearDown(tester.view.reset);
        SharedPreferences.setMockInitialValues({});
        final storage = _ProxyStorage();
        final app = AppState(
          await SharedPreferences.getInstance(),
          secure: storage,
          supportsNetworkProxy: true,
        );
        addTearDown(app.dispose);
        addTearDown(() => AppNetwork.configure(NetworkProxy.off));
        await tester.pumpWidget(
          AppScope(
            state: app,
            child: TvMode(
              enabled: true,
              appleTv: appleTv,
              lightweightRendering: !appleTv,
              child: const MaterialApp(
                scrollBehavior: TvScrollBehavior(),
                home: SettingsDetail(group: 'network'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final warning = find.widgetWithText(ListTile, 'HTTP 连接提醒');
        final picker = find.byKey(const ValueKey('setting/proxyType'));
        final input = find.byType(TvKeyboardTarget);
        final toggle = find.ancestor(
          of: find.text('开启代理'),
          matching: find.byType(ListTile),
        );
        const select = LogicalKeyboardKey.select;
        const down = LogicalKeyboardKey.arrowDown;
        expect(hasFocus(warning), isTrue);
        expect(app.flag(networkSetting), isFalse);
        await press(tester, select);
        expect(app.flag(networkSetting), isTrue);
        expect(app.networkProxy.matches(NetworkProxy.off), isTrue);
        await press(tester, down);
        expect(hasFocus(picker), isTrue);
        expect(tester.widget<ListTile>(toggle).enabled, isFalse);
        await press(tester, select);
        await press(tester, down);
        await press(tester, down);
        if (!appleTv) {
          final focused = find.ancestor(
            of: find.text('SOCKS5'),
            matching: find.byType(TvFocusHighlight),
          );
          expect(Focus.of(tester.element(focused)).hasFocus, isTrue);
        }
        await press(tester, select);
        expect(app.networkProxy.type, ProxyType.socks5);
        expect(hasFocus(picker), isTrue);
        await press(tester, down);
        expect(hasFocus(input), isTrue);
        await press(tester, select);
        await tester.enterText(
          find.byType(TextField).last,
          'http://name@127.0.0.1',
        );
        await press(tester, down);
        await press(tester, select);
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(find.text(NetworkProxy.invalidMessage), findsOneWidget);
        expect(
          tester
              .widget<TextField>(find.byType(TextField).last)
              .focusNode!
              .hasFocus,
          isTrue,
        );
        expect(app.networkProxy.url, isEmpty);
        await tester.enterText(find.byType(TextField).last, '127.0.0.1:7890');
        await press(tester, down);
        await press(tester, select);
        expect(hasFocus(input), isTrue);
        expect(app.networkProxy.url, 'socks5://127.0.0.1:7890');
        expect(app.networkProxy.enabled, isFalse);
        expect(tester.widget<ListTile>(toggle).enabled, isTrue);
        await press(tester, down);
        await press(tester, select);
        expect(app.networkProxy.enabled, isTrue);
        expect(app.flag(networkSetting), isTrue);
        await press(tester, select);
        expect(app.networkProxy.enabled, isFalse);
        await press(tester, LogicalKeyboardKey.arrowUp);
        expect(hasFocus(input), isTrue);
        await press(tester, select);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(hasFocus(input), isTrue);
        expect(app.networkProxy.url, 'socks5://127.0.0.1:7890');

        storage.writable = false;
        await press(tester, select);
        await tester.enterText(
          find.byType(TextField).last,
          'https://proxy.invalid:8443',
        );
        await press(tester, down);
        await press(tester, select);
        expect(hasFocus(input), isTrue);
        expect(app.settingsWriteError, isA<PersistenceError>());
        expect(app.networkProxy.url, 'socks5://127.0.0.1:7890');
        expect(
          tester.widget<TvKeyboardTarget>(input).controller.text,
          app.networkProxy.url,
        );
        storage.writable = true;
        await press(tester, select);
        await tester.enterText(
          find.byType(TextField).last,
          'https://proxy.invalid:8443',
        );
        await press(tester, down);
        await press(tester, select);
        expect(app.networkProxy.type, ProxyType.https);
        expect(app.settingsWriteError, isNull);
        await press(tester, down);
        await press(tester, select);
        expect(app.networkProxy.enabled, isTrue);
        await press(tester, LogicalKeyboardKey.arrowUp);
        await press(tester, select);
        await tester.enterText(find.byType(TextField).last, '   ');
        await press(tester, down);
        await press(tester, select);
        expect(hasFocus(input), isTrue);
        expect(app.networkProxy.enabled, isFalse);
        expect(app.networkProxy.url, isEmpty);
        expect(tester.widget<ListTile>(toggle).enabled, isFalse);
        await press(tester, LogicalKeyboardKey.arrowUp);
        expect(hasFocus(picker), isTrue);
        await press(tester, LogicalKeyboardKey.arrowUp);
        expect(hasFocus(warning), isTrue);
        expect(warning.hitTestable(), findsOneWidget);
        await press(tester, select);
        expect(app.flag(networkSetting), isFalse);
        expect(app.networkProxy.type, ProxyType.https);
      },
    );

    testWidgets('$platform confirms a reset before clearing a saved proxy', (
      tester,
    ) async {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({});
      final app = AppState(
        await SharedPreferences.getInstance(),
        supportsNetworkProxy: true,
      );
      addTearDown(app.dispose);
      addTearDown(() => AppNetwork.configure(NetworkProxy.off));
      await app.setSetting('themeMode', 'dark');
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: TvMode(
            enabled: true,
            appleTv: appleTv,
            lightweightRendering: !appleTv,
            child: const MaterialApp(
              scrollBehavior: TvScrollBehavior(),
              home: SettingsDetail(group: 'general'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      const address = 'https://proxy.invalid:8443';
      await app.saveNetworkProxy(address);
      final reset = find.widgetWithText(ListTile, '恢复默认设置');
      const down = LogicalKeyboardKey.arrowDown;
      const select = LogicalKeyboardKey.select;
      for (var i = 0; i < 12 && !hasFocus(reset); i++) {
        await press(tester, down);
      }
      expect(hasFocus(reset), isTrue);
      await press(tester, select);
      expect(find.text('恢复默认设置并清除代理？'), findsOneWidget);
      await press(tester, down);
      expect(hasFocus(find.widgetWithText(TextButton, '取消')), isTrue);
      await press(tester, select);
      expect(app.networkProxy.url, address);
      expect(app.text('themeMode'), 'dark');
      expect(hasFocus(reset), isTrue);

      await press(tester, select);
      await press(tester, down);
      await press(tester, LogicalKeyboardKey.arrowRight);
      expect(hasFocus(find.widgetWithText(FilledButton, '确认')), isTrue);
      await press(tester, select);
      expect(app.networkProxy.matches(NetworkProxy.off), isTrue);
      expect(app.text('themeMode'), AppState.defaults['themeMode']);
      expect(hasFocus(reset), isTrue);
    });

    testWidgets('$platform exposes only usable playback controls', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final app = FixtureApp(
        await SharedPreferences.getInstance(),
        FixtureApi(),
      );
      addTearDown(app.dispose);
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: TvMode(
            enabled: true,
            appleTv: appleTv,
            child: const MaterialApp(home: SettingsDetail(group: 'interface')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('自动隐藏控件'), findsNothing);
      expect(find.text('开始播放时横屏'), findsNothing);
      expect(find.text('开始播放时全屏'), findsNothing);
      expect(find.text('显示快进快退按钮'), findsOneWidget);
      expect(find.text('显示上一个 / 下一个视频按钮'), findsOneWidget);
      expect(find.text('显示截图入口'), appleTv ? findsNothing : findsOneWidget);
    });

    testWidgets('$platform lifts only the focused accent color', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = appleTv
          ? const Size(1920, 1080)
          : const Size(960, 540);
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final app = FixtureApp(
        await SharedPreferences.getInstance(),
        FixtureApi(),
      );
      addTearDown(app.dispose);
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: TvMode(
            enabled: true,
            appleTv: appleTv,
            child: const MaterialApp(
              scrollBehavior: TvScrollBehavior(),
              home: SettingsDetail(group: 'general'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      Finder color(int index) => find.bySemanticsLabel(
        '强调色 ${accentPresets[index].toRadixString(16)}',
      );
      Finder lift(int index) => find.descendant(
        of: color(index),
        matching: find.byType(AnimatedScale),
      );

      await press(tester, LogicalKeyboardKey.arrowDown);
      await press(tester, LogicalKeyboardKey.arrowDown);
      for (var i = 0; i < accentPresets.length && !hasFocus(color(0)); i++) {
        await press(tester, LogicalKeyboardKey.arrowLeft);
      }
      expect(hasFocus(color(0)), isTrue);
      expect(tester.widget<AnimatedScale>(lift(0)).scale, greaterThan(1));
      expect(tester.widget<AnimatedScale>(lift(1)).scale, 1);

      await press(tester, LogicalKeyboardKey.arrowRight);
      expect(hasFocus(color(1)), isTrue);
      expect(tester.widget<AnimatedScale>(lift(0)).scale, 1);
      expect(tester.widget<AnimatedScale>(lift(1)).scale, greaterThan(1));
      final shadow = find.descendant(
        of: lift(1),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is DecoratedBox &&
              widget.decoration is BoxDecoration &&
              (widget.decoration as BoxDecoration).boxShadow != null,
        ),
      );
      final shadowCenter = tester.getCenter(shadow);
      final swatchCenter = tester.getCenter(lift(1));
      expect(shadowCenter.dx, closeTo(swatchCenter.dx, .01));
      expect(shadowCenter.dy, closeTo(swatchCenter.dy, .01));
      expect(
        find.ancestor(of: color(1), matching: find.byType(TvFocusHighlight)),
        findsNothing,
      );
      expect(app.settings['accentColor'], accentPresets[0]);
      await press(tester, LogicalKeyboardKey.select);
      expect(app.settings['accentColor'], accentPresets[1]);
      expect(hasFocus(color(1)), isTrue);
      await press(tester, LogicalKeyboardKey.arrowDown);
      expect(
        hasFocus(find.byKey(const ValueKey('setting/defaultModule'))),
        isTrue,
      );
      expect(tester.widget<AnimatedScale>(lift(1)).scale, 1);
    });

    testWidgets(
      '$platform settings detail opens on the first control and restores focus on return',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = appleTv
            ? const Size(1920, 1080)
            : const Size(960, 540);
        addTearDown(tester.view.reset);
        SharedPreferences.setMockInitialValues({});
        final app = FixtureApp(
          await SharedPreferences.getInstance(),
          FixtureApi(),
        );
        addTearDown(app.dispose);
        await tester.pumpWidget(
          AppScope(
            state: app,
            child: TvMode(
              enabled: true,
              appleTv: appleTv,
              lightweightRendering: !appleTv,
              child: MaterialApp(
                scrollBehavior: const TvScrollBehavior(),
                builder: (_, child) => MediaQuery.withClampedTextScaling(
                  minScaleFactor: appleTv ? 1.42 : 1.12,
                  child: child!,
                ),
                home: Scaffold(
                  body: Builder(
                    builder: (context) => FilledButton(
                      autofocus: true,
                      child: const Text('设置'),
                      onPressed: () => Navigator.push(
                        context,
                        MaterialPageRoute<void>(
                          builder: (_) => const SettingsDetail(group: 'audio'),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await press(tester, LogicalKeyboardKey.select);

        final title = find.text('音频');
        final first = find.ancestor(
          of: find.text('记住选择的音轨'),
          matching: find.byType(SettingsDetail),
        );
        final toggle = find
            .byWidgetPredicate(
              (widget) =>
                  widget is SwitchListTile ||
                  widget is ListTile &&
                      widget.title is Text &&
                      (widget.title as Text).data == '记住选择的音轨',
            )
            .first;
        final picker = find.byKey(
          const ValueKey('setting/preferredAudioLanguage'),
        );
        expect(first, findsOneWidget);
        expect(
          tester.getRect(title).right,
          lessThan(tester.getRect(picker).left),
        );
        expect(tester.getSize(picker).width, lessThan(700));
        expect(hasFocus(toggle), isTrue);
        final previous = app.flag('rememberAudioTrack');
        await press(tester, LogicalKeyboardKey.select);
        expect(app.flag('rememberAudioTrack'), !previous);
        await press(tester, LogicalKeyboardKey.arrowDown);
        expect(hasFocus(picker), isTrue);
        await press(tester, LogicalKeyboardKey.select);
        expect(find.text('日语'), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(hasFocus(picker), isTrue);
        await press(tester, LogicalKeyboardKey.arrowUp);
        expect(hasFocus(toggle), isTrue);
        expect(find.byType(GlassBackButton), findsNothing);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byType(SettingsDetail), findsNothing);
        expect(hasFocus(find.byType(FilledButton)), isTrue);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
