import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/l10n/strings.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/settings.dart';
import 'package:jellume/ui/trakt_settings.dart';
import 'package:material_ui/material_ui.dart';

import 'support/trakt_fixture.dart';

void main() {
  for (final (page, title, message, confirm) in const [
    (SettingsDetail(group: 'general'), '恢复默认设置', '将恢复显示、播放和弹幕等设置。', '确认'),
    (
      TraktSettingsPage(),
      '断开 Trakt 连接',
      '将清除此设备上所有服务器账号的 Trakt 设置和待同步记录。已上传的观看记录会保留。',
      '断开连接',
    ),
  ]) {
    const english = AppStrings(Locale('en'));
    testWidgets('${english.text(title)} follows system language while open', (
      tester,
    ) async {
      final dispatcher = tester.platformDispatcher;
      dispatcher.localesTestValue = [english.locale];
      addTearDown(dispatcher.clearLocalesTestValue);
      final fixture = TraktFixture()..seed();
      final app = await fixture.app();
      addTearDown(app.dispose);
      await app.setSetting('themeMode', 'dark');
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: MaterialApp(
            supportedLocales: appSupportedLocales,
            localizationsDelegates: const [
              AppStrings.delegate,
              ...GlobalMaterialLocalizations.delegates,
            ],
            home: page,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final trigger = find.text(english.text(title));
      await tester.scrollUntilVisible(
        trigger,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(trigger);
      await tester.pumpAndSettle();

      void expectDialog(AppStrings strings) {
        for (final key in [title, message, '取消', confirm]) {
          expect(
            find.widgetWithText(GlassConfirmation, strings.text(key)),
            findsOneWidget,
          );
        }
      }

      expectDialog(english);
      const japanese = AppStrings(Locale('ja'));
      dispatcher.localesTestValue = [japanese.locale];
      await tester.pumpAndSettle();
      expectDialog(japanese);
      await tester.tap(find.text(japanese.text('取消')));
      await tester.pumpAndSettle();
      expect(find.byType(GlassConfirmation), findsNothing);
      expect(app.text('themeMode'), 'dark');
      expect(app.trakt.account, isNotNull);
    });
  }
}
