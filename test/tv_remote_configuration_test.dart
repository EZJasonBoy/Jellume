import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/remote/host.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/main.dart';
import 'package:jellume/ui/link_qr.dart';
import 'package:jellume/ui/remote_configuration.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Host extends Fake implements RemoteHost {
  _Host(
    InternetAddress local,
    this.handle,
    this.approve,
    this.onConnected,
    this.onClosed,
  ) : address = Uri(scheme: 'http', host: local.address, port: 5277);
  @override
  final Uri address;
  @override
  Uri get link => address.replace(fragment: 'synthetic');
  @override
  final RemoteHandler handle;
  @override
  final Future<bool> Function(String) approve;
  @override
  final VoidCallback onConnected, onClosed;
  @override
  bool connected = false;
  @override
  bool closed = false;

  @override
  void close() {
    if (closed) return;
    closed = true;
    onClosed();
  }
}

Future<AppState> _showTv(WidgetTester tester, {required bool apple}) async {
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  FlutterSecureStorage.setMockInitialValues({});
  final app = AppState(await SharedPreferences.getInstance());
  addTearDown(app.dispose);
  app.settings['language'] = 'zh-Hans';
  await tester.pumpWidget(
    JellumeApp(app: app, television: !apple, appleTv: apple),
  );
  await tester.pumpAndSettle();
  return app;
}

Future<void> _open(WidgetTester tester, RemoteConfigurationPage page) async {
  final trigger = find.widgetWithText(OutlinedButton, '使用手机配置');
  unawaited(
    Navigator.of(tester.element(trigger))
        .push<void>(MaterialPageRoute(builder: (_) => page)),
  );
  await tester.pumpAndSettle();
}

String? get _focused => FocusManager.instance.primaryFocus?.debugLabel;

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('Apple TV remote setup stays readable at 1080p and 4K', (
    tester,
  ) async {
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.padding = const FakeViewPadding(
      left: 90,
      right: 90,
      top: 60,
      bottom: 60,
    );
    await _showTv(tester, apple: true);
    await _open(tester, RemoteConfigurationPage(addresses: () async => []));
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
    await _press(tester, LogicalKeyboardKey.arrowRight);
    expect(_focused, '结束远程配置');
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
        await _showTv(tester, apple: apple);

        await _press(tester, LogicalKeyboardKey.arrowDown);
        await _press(tester, LogicalKeyboardKey.arrowRight);
        final focus = FocusManager.instance.primaryFocus;
        var calls = 0;
        final pending = Completer<List<InternetAddress>>();
        await _open(
          tester,
          RemoteConfigurationPage(
            addresses: () async =>
                ++calls == 1 ? <InternetAddress>[] : pending.future,
          ),
        );
        expect(find.text('无法连接局域网'), findsOneWidget);
        expect(_focused, '重新连接');
        await _press(tester, LogicalKeyboardKey.arrowRight);
        expect(_focused, '结束远程配置');
        await _press(tester, LogicalKeyboardKey.arrowLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pump();
        expect(calls, 2);
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(find.text('正在启动…'), findsOneWidget);
        expect(find.text('重新连接'), findsNothing);
        expect(find.text('请检查电视的 Wi-Fi 或网线连接，然后重试。'), findsNothing);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        pending.complete([InternetAddress.loopbackIPv4]);
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(find.text('远程配置已结束'), findsOneWidget);
        expect(find.text('需要继续配置时，请重新生成二维码。'), findsOneWidget);
        expect(_focused, '重新连接');
        expect(find.text('用手机扫码配置'), findsNothing);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(FocusManager.instance.primaryFocus, same(focus));
      },
    );

    testWidgets(
      'Remote prompts override QR and connected actions (Apple TV $apple)',
      (tester) async {
        const device = MethodChannel('app.altriayu.jellume/device');
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(device, (_) async => null);
        addTearDown(() => messenger.setMockMethodCallHandler(device, null));
        final app = await _showTv(tester, apple: apple);
        late _Host host;
        await _open(
          tester,
          RemoteConfigurationPage.withHost(
            (
              address, {
              required handle,
              required approve,
              required onConnected,
              required onClosed,
            }) async =>
                host = _Host(address, handle, approve, onConnected, onClosed),
            addresses: () async => [
              InternetAddress.loopbackIPv4,
              InternetAddress.loopbackIPv6,
            ],
          ),
        );
        final qr = find.byWidgetPredicate(
          (w) => w is CustomPaint && w.painter is LinkQr,
        );

        expect(qr, findsOneWidget);
        expect(find.text(host.address.authority), findsOneWidget);
        expect(_focused, '刷新二维码');
        final first = host;
        await _press(tester, LogicalKeyboardKey.arrowRight);
        expect(_focused, '切换网络地址');
        await _press(tester, LogicalKeyboardKey.select);
        expect(first.closed, isTrue);
        expect(find.text('[::1]:5277'), findsOneWidget);
        expect(_focused, '刷新二维码');

        final expired = host;
        final unanswered = expired.approve('123456');
        await tester.pumpAndSettle();
        expect(find.text('123 456'), findsOneWidget);
        expect(qr, findsNothing);
        expect(find.text('切换网络地址'), findsNothing);
        expect(find.text('结束远程配置'), findsNothing);
        expect(_focused, '拒绝');
        final oldAllow = tester
            .widget<FilledButton>(find.byKey(const ValueKey('允许')))
            .onPressed!;
        expired.close();
        await tester.pumpAndSettle();
        expect(await unanswered, isFalse);
        expect(find.text('123 456'), findsNothing);
        expect(find.text('远程配置已结束'), findsOneWidget);
        expect(_focused, '重新连接');

        await _press(tester, LogicalKeyboardKey.select);
        expect(qr, findsOneWidget);
        expect(await expired.approve('123456'), isFalse);
        final approval = host.approve('012345');
        oldAllow();
        await tester.pumpAndSettle();
        expect(find.text('012 345'), findsOneWidget);
        expect(await host.approve('999999'), isFalse);
        await app.setSetting('language', 'en');
        await tester.pumpAndSettle();
        expect(find.text('Check the code on your phone'), findsOneWidget);
        expect(find.text('012 345'), findsOneWidget);
        expect(find.text('Allow only if the codes match.'), findsOneWidget);
        expect(find.text(host.address.authority), findsNothing);
        expect(_focused, '拒绝');
        await _press(tester, LogicalKeyboardKey.arrowRight);
        expect(_focused, '允许');
        await _press(tester, LogicalKeyboardKey.select);
        expect(await approval, isTrue);
        host.connected = true;
        host.onConnected();
        await tester.pumpAndSettle();
        expect(find.text('Phone connected'), findsOneWidget);
        expect(find.byIcon(Icons.phone_android), findsOneWidget);
        expect(find.text('Change network address'), findsNothing);
        expect(_focused, '结束远程配置');

        final state = await host.handle('read', {});
        final denied = expectLater(
          host.handle('reset', {'revision': state['revision']}),
          throwsA(isA<Cancelled>()),
        );
        await tester.pumpAndSettle();
        expect(find.text('Reset settings'), findsOneWidget);
        expect(find.text('Requested by the paired phone.'), findsOneWidget);
        expect(find.byIcon(Icons.verified_user_outlined), findsOneWidget);
        expect(find.text('012 345'), findsNothing);
        expect(_focused, '拒绝');
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        await denied;
        expect(find.text('Phone connected'), findsOneWidget);
        expect(_focused, '结束远程配置');
        await _press(tester, LogicalKeyboardKey.select);
        expect(host.closed, isTrue);
        expect(find.byType(RemoteConfigurationPage), findsNothing);
      },
    );
  }
}
