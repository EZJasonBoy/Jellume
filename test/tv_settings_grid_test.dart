import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/main.dart';
import 'package:jellume/ui/settings.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

void main() {
  for (final appleTv in [false, true]) {
    testWidgets('TV settings grid navigation (Apple TV: $appleTv)', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 720);
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final app = FixtureApp(
        await SharedPreferences.getInstance(),
        FixtureApi(),
      );
      addTearDown(app.dispose);
      app.settings['defaultModule'] = 4;
      await tester.pumpWidget(
        JellumeApp(app: app, appleTv: appleTv, television: !appleTv),
      );
      await tester.pumpAndSettle();
      final tab = tester
          .widget<TextButton>(find.widgetWithText(TextButton, '设置'))
          .focusNode!;
      expect(tab.hasPrimaryFocus, isTrue);
      expect(find.byType(TvAction), findsNWidgets(appleTv ? 10 : 11));
      expect(find.text('远程配置'), findsOneWidget);
      expect(find.text('手势'), findsNothing);
      expect(find.text('视频'), appleTv ? findsNothing : findsOneWidget);

      Future<void> press(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
      }

      void expectFocus(String label) {
        expect(
          Focus.of(tester.element(find.text(label))).hasPrimaryFocus,
          isTrue,
          reason: label,
        );
      }

      await press(LogicalKeyboardKey.arrowDown);
      expectFocus('通用');
      await press(LogicalKeyboardKey.arrowRight);
      expectFocus('列表');
      await press(LogicalKeyboardKey.arrowDown);
      expectFocus(appleTv ? '音频' : '视频');
      await press(LogicalKeyboardKey.select);
      expect(
        tester.widget<SettingsDetail>(find.byType(SettingsDetail)).group,
        appleTv ? 'audio' : 'video',
      );
      expect(find.widgetWithText(TextButton, '设置'), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expectFocus(appleTv ? '音频' : '视频');
      await press(LogicalKeyboardKey.arrowUp);
      await press(LogicalKeyboardKey.arrowLeft);
      expectFocus('通用');
      await press(LogicalKeyboardKey.arrowUp);
      expect(tab.hasPrimaryFocus, isTrue);
      await press(LogicalKeyboardKey.arrowDown);
      expectFocus('通用');
    });
  }
}
