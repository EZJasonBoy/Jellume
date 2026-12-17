import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/main.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/servers.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  for (final appleTv in [false, true]) {
    testWidgets('Disconnected TV tabs and remote actions (appleTv=$appleTv)', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 720);
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final app = AppState(await SharedPreferences.getInstance())
        ..settings = {...AppState.defaults, 'language': 'zh-Hans'};
      addTearDown(app.dispose);
      await tester.pumpWidget(
        JellumeApp(app: app, television: !appleTv, appleTv: appleTv),
      );
      await tester.pumpAndSettle();

      Future<void> press(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
      }

      bool focused(Finder control) => find
          .descendant(
            of: control,
            matching: find.byElementPredicate(
              (element) =>
                  element == FocusManager.instance.primaryFocus?.context,
            ),
          )
          .evaluate()
          .isNotEmpty;

      final add = find.widgetWithText(FilledButton, '添加服务器');
      expect(focused(find.widgetWithText(TextButton, '服务器')), isTrue);
      final remote = find.widgetWithText(OutlinedButton, '使用手机配置');
      expect(remote, findsOneWidget);
      await press(LogicalKeyboardKey.arrowDown);
      expect(focused(add), isTrue);
      await press(LogicalKeyboardKey.arrowRight);
      expect(focused(remote), isTrue);
      await press(LogicalKeyboardKey.arrowUp);
      expect(focused(find.widgetWithText(TextButton, '服务器')), isTrue);
      await press(LogicalKeyboardKey.arrowLeft);
      Rect? firstPanel;
      for (final title in ['故事，从连接开始', '连接你的媒体世界', '还没有连接服务器']) {
        await press(LogicalKeyboardKey.select);
        final heading = find.text(title);
        final panel = tester.getRect(
          find.ancestor(of: heading, matching: find.byType(Glass)),
        );
        firstPanel ??= panel;
        expect(panel, firstPanel);
        expect(panel.width, greaterThan(700));
        expect(tester.getTopLeft(heading).dx, tester.getTopLeft(add).dx);
        if (title != '还没有连接服务器') {
          expect(find.byType(TvKeyboardTarget), findsNothing);
          expect(remote, title == '连接你的媒体世界' ? findsOneWidget : findsNothing);
          await press(LogicalKeyboardKey.arrowRight);
        }
      }

      await press(LogicalKeyboardKey.arrowDown);
      final field = find.byType(TvKeyboardTarget);
      expect(focused(field), isTrue);
      expect(tester.testTextInput.isVisible, isFalse);
      await press(LogicalKeyboardKey.select);
      final dialog = find.byType(AlertDialog);
      await tester.enterText(
        find.descendant(of: dialog, matching: find.byType(TextField)),
        'TV fixture',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.text('TV fixture'), findsOneWidget);
      expect(focused(field), isTrue);

      await press(LogicalKeyboardKey.arrowDown);
      expect(focused(add), isTrue);
      await press(LogicalKeyboardKey.select);
      expect(find.byType(ServerForm), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(focused(add), isTrue);
      await press(LogicalKeyboardKey.arrowUp);
      expect(focused(field), isTrue);
      await press(LogicalKeyboardKey.arrowUp);
      expect(focused(find.widgetWithText(TextButton, '搜索')), isTrue);
    });
  }
}
