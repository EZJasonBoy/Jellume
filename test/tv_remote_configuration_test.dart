import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/main.dart';
import 'package:jellume/ui/remote_configuration.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('Apple TV remote setup stays readable at 1080p and 4K', (
    tester,
  ) async {
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.padding = const FakeViewPadding(
      left: 90,
      right: 90,
      top: 60,
      bottom: 60,
    );
    SharedPreferences.setMockInitialValues({});
    final app = AppState(await SharedPreferences.getInstance());
    addTearDown(app.dispose);
    app.settings['language'] = 'zh-Hans';
    await tester.pumpWidget(JellumeApp(app: app, appleTv: true));
    await tester.pumpAndSettle();
    unawaited(
      Navigator.of(tester.element(find.text('使用手机配置'))).push<void>(
        MaterialPageRoute(
          builder: (_) => RemoteConfigurationPage(addresses: () async => []),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final title = find.text('远程配置');
    final hint = find.text('请检查电视的 Wi-Fi 或网线连接，然后重试。');
    final retry = find.byKey(const ValueKey('重新连接'));
    final end = find.byKey(const ValueKey('结束远程配置'));
    expect(
      tester.widget<Text>(title).style!.fontSize,
      greaterThanOrEqualTo(40),
    );
    expect(tester.widget<Text>(hint).style!.fontSize, greaterThanOrEqualTo(20));
    expect(tester.getSize(retry).height, greaterThanOrEqualTo(70));
    expect(tester.getTopLeft(title).dx, inInclusiveRange(90, 260));
    final headingHeight = tester.getSize(title).height;
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(3840, 2160);
    tester.view.padding = const FakeViewPadding(
      left: 180,
      right: 180,
      top: 120,
      bottom: 120,
    );
    await tester.pumpAndSettle();
    expect(tester.getSize(title).height, headingHeight);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    await tester.pumpAndSettle();
    expect(tester.getSize(title).height, greaterThan(headingHeight));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus?.debugLabel, '结束远程配置');
    expect(tester.getBottomRight(end).dy, lessThanOrEqualTo(1020));
    expect(tester.takeException(), isNull);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  });

  for (final apple in [false, true]) {
    testWidgets(
      'TV remote setup retries, cancels late discovery and restores focus (Apple TV $apple)',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(960, 540);
        addTearDown(tester.view.reset);
        SharedPreferences.setMockInitialValues({});
        final app = AppState(await SharedPreferences.getInstance());
        addTearDown(app.dispose);
        app.settings['language'] = 'zh-Hans';
        await tester.pumpWidget(
          JellumeApp(app: app, television: !apple, appleTv: apple),
        );
        await tester.pumpAndSettle();
        final trigger = find.widgetWithText(OutlinedButton, '使用手机配置');
        Future<void> press(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key);
          await tester.pumpAndSettle();
        }

        await press(LogicalKeyboardKey.arrowDown);
        await press(LogicalKeyboardKey.arrowRight);
        final focus = FocusManager.instance.primaryFocus;
        var calls = 0;
        final pending = Completer<List<InternetAddress>>();
        unawaited(
          Navigator.of(tester.element(trigger)).push<void>(
            MaterialPageRoute(
              builder: (_) => RemoteConfigurationPage(
                addresses: () async =>
                    ++calls == 1 ? <InternetAddress>[] : pending.future,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('无法连接局域网'), findsOneWidget);
        expect(FocusManager.instance.primaryFocus?.debugLabel, '重新连接');
        await press(LogicalKeyboardKey.arrowRight);
        expect(FocusManager.instance.primaryFocus?.debugLabel, '结束远程配置');
        await press(LogicalKeyboardKey.arrowLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pump();
        expect(calls, 2);
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        pending.complete([InternetAddress.loopbackIPv4]);
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(find.text('远程配置已结束'), findsOneWidget);
        expect(find.text('用手机扫码配置'), findsNothing);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(FocusManager.instance.primaryFocus, same(focus));
      },
    );
  }
}
