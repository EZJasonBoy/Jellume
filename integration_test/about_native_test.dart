import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/apple_tv.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/settings.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('About reads the installed package and restores remote focus', (
    tester,
  ) async {
    final app = AppState(await SharedPreferences.getInstance());
    addTearDown(app.dispose);
    final tv = isAppleTv || await TvMode.detectAndroidTv();
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: TvMode(
          enabled: tv,
          appleTv: isAppleTv,
          child: const MaterialApp(home: Scaffold(body: SettingsPage())),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final about = find.text('关于');
    await tester.ensureVisible(about);
    await tester.pumpAndSettle();
    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }

    if (tv) {
      Focus.of(tester.element(about)).requestFocus();
      await tester.pumpAndSettle();
      await press(LogicalKeyboardKey.arrowUp);
      expect(Focus.of(tester.element(about)).hasFocus, isFalse);
      await press(LogicalKeyboardKey.arrowDown);
      expect(Focus.of(tester.element(about)).hasFocus, isTrue);
      await press(
        isAppleTv ? LogicalKeyboardKey.enter : LogicalKeyboardKey.select,
      );
    } else {
      await tester.tap(about);
    }
    await tester.pumpAndSettle();
    expect(find.text('Altria Yu'), findsOneWidget);
    final info = await const MethodChannel('app.altriayu.jellume/device')
        .invokeMapMethod<String, String>('appInfo');
    for (final key in ['version', 'build']) {
      expect(info![key], matches(RegExp(r'^\d')));
      expect(find.text(info[key]!), findsOneWidget);
    }
    if (tv) {
      final join = find.text('加入讨论组');
      expect(Focus.of(tester.element(join)).hasFocus, isTrue);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(Focus.of(tester.element(about)).hasFocus, isTrue);
    }
  });
}
