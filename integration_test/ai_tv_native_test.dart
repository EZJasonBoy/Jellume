import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/apple_tv.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/ui/ai_settings.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('AI settings remote focus and keyboard return', (tester) async {
    final app = AppState(await SharedPreferences.getInstance());
    addTearDown(app.dispose);
    await tester.pumpWidget(
      TvMode(
        enabled: true,
        appleTv: isAppleTv,
        child: MaterialApp(
          scrollBehavior: const TvScrollBehavior(),
          home: AiSettingsPage(app: app),
        ),
      ),
    );
    const external = bool.fromEnvironment('AI_EXTERNAL_REMOTE');
    final activate = isAppleTv
        ? LogicalKeyboardKey.enter
        : LogicalKeyboardKey.select;
    Future<void> waitFor(bool Function() ready) async {
      for (int i = 0; i < (external ? 900 : 150) && !ready(); i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(ready(), isTrue);
      await tester.pump(const Duration(milliseconds: 500));
    }

    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pump(const Duration(milliseconds: 400));
    }

    Future<void> back() async {
      await tester.binding.handlePopRoute();
      await tester.pump(const Duration(milliseconds: 500));
    }

    await waitFor(() => find.text('添加服务').evaluate().isNotEmpty);
    if (external) {
      // Send Select, Down and Back/Menu through the simulator remote.
      final initial = FocusManager.instance.primaryFocus;
      debugPrint('AI_REMOTE_READY');
      await waitFor(() => find.text('获取模型列表').evaluate().isNotEmpty);
      final first = FocusManager.instance.primaryFocus;
      await waitFor(
        () =>
            FocusManager.instance.primaryFocus != first &&
            find.text('获取模型列表').evaluate().isNotEmpty,
      );
      await waitFor(
        () =>
            find.text('添加服务').evaluate().isNotEmpty &&
            FocusManager.instance.primaryFocus == initial,
      );
    }
    await press(activate);
    await waitFor(() => find.text('获取模型列表').evaluate().isNotEmpty);
    await press(LogicalKeyboardKey.arrowUp);
    final model = FocusManager.instance.primaryFocus;
    await press(activate);
    await waitFor(() => find.byType(TextField).evaluate().length == 5);
    await back();
    await waitFor(() => find.byType(TextField).evaluate().length == 4);
    expect(FocusManager.instance.primaryFocus, model);
    await back();
    await waitFor(() => find.text('添加服务').evaluate().isNotEmpty);
    await press(activate);
    await waitFor(() => find.text('获取模型列表').evaluate().isNotEmpty);
    expect(tester.takeException(), isNull);
  });
}
