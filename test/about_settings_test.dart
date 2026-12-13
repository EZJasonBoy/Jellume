import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/settings.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  for (final tv in [false, true]) {
    testWidgets('About shows installed version and opens discussion (TV $tv)', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final app = AppState(await SharedPreferences.getInstance());
      addTearDown(app.dispose);
      const device = MethodChannel('app.altriayu.jellume/device');
      final messenger = tester.binding.defaultBinaryMessenger;
      var launches = 0;
      messenger.setMockMethodCallHandler(device, (call) async {
        if (call.method == 'appInfo') {
          return {'version': '9.8.7', 'build': '765'};
        }
        if (call.method == 'openDiscussion') {
          launches++;
          return !tv;
        }
        throw MissingPluginException();
      });
      addTearDown(() => messenger.setMockMethodCallHandler(device, null));

      await tester.pumpWidget(
        AppScope(
          state: app,
          child: TvMode(
            enabled: tv,
            child: MaterialApp(
              home: Scaffold(
                body: tv
                    ? const SettingsDetail(group: 'about')
                    : const SettingsPage(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      if (!tv) {
        await tester.ensureVisible(find.text('关于'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('关于'));
        await tester.pumpAndSettle();
      }
      expect(find.text('9.8.7'), findsOneWidget);
      expect(find.text('765'), findsOneWidget);
      expect(find.text('开发者'), findsOneWidget);
      expect(find.text('Altria Yu'), findsOneWidget);
      final action = FocusManager.instance.primaryFocus;
      if (tv) {
        await tester.sendKeyEvent(
          LogicalKeyboardKey.select,
          platform: 'android',
        );
      } else {
        await tester.tap(find.text('加入讨论组'));
      }
      await tester.pumpAndSettle();
      expect(launches, 1);
      expect(find.byType(AlertDialog), tv ? findsOneWidget : findsNothing);
      if (tv) {
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(FocusManager.instance.primaryFocus, action);
      }
    });
  }
}
