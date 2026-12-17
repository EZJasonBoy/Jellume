import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/ai_service.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/player/caption_panel.dart';
import 'package:jellume/player/player_page_menu_sheet.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

void main() {
  for (final apple in [false, true]) {
    testWidgets(
      'season translation requires explicit remote activation, Apple TV=$apple',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        FlutterSecureStorage.setMockInitialValues({});
        final app = FixtureApp(
          await SharedPreferences.getInstance(),
          FixtureApi(),
        );
        addTearDown(app.dispose);
        await AiSettings(app).save(const [
          AiService('One', 'https://one.invalid', 'synthetic', 'model'),
          AiService('Two', 'https://two.invalid', 'synthetic', 'model'),
        ]);
        final session =
            PlaybackSession(
                app: app,
                server: fixtureServer,
                item: MediaItem({
                  'Type': 'Episode',
                  'Id': 'episode',
                  'SeriesId': 'series',
                  'ParentIndexNumber': 1,
                }),
                appleTv: true,
              )
              ..source = {
                'Id': 'disc',
                'MediaStreams': [
                  {
                    'Index': 2,
                    'Type': 'Subtitle',
                    'Language': 'eng',
                    'IsExternal': true,
                    'Codec': 'srt',
                  },
                ],
              };
        final launcher = FocusNode();
        addTearDown(launcher.dispose);
        await tester.pumpWidget(
          TvMode(
            enabled: true,
            appleTv: apple,
            child: MaterialApp(
              theme: tvTheme(ThemeData.dark(), lightweightRendering: !apple),
              home: Scaffold(
                body: Builder(
                  builder: (context) => TextButton(
                    focusNode: launcher,
                    autofocus: true,
                    onPressed: () => showPlaybackMenuSheet(
                      context,
                      title: 'Captions',
                      options: SingleChildScrollView(
                        child: CaptionPanel(session: session),
                      ),
                    ),
                    child: const Text('Open'),
                  ),
                ),
              ),
            ),
          ),
        );
        Future<void> key(LogicalKeyboardKey k) async {
          await tester.sendKeyEvent(k);
          await tester.pumpAndSettle();
        }

        await tester.pumpAndSettle();
        await key(LogicalKeyboardKey.select);
        final toggle = find.widgetWithText(SwitchListTile, '允许本季自动翻译');
        expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
        for (var i = 0; i < 12; i++) {
          if (Focus.of(tester.element(find.text('允许本季自动翻译'))).hasFocus) break;
          await key(LogicalKeyboardKey.arrowDown);
        }
        await key(LogicalKeyboardKey.select);
        expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
        await key(LogicalKeyboardKey.arrowDown);
        await key(LogicalKeyboardKey.select);
        expect(find.textContaining('https://one.invalid'), findsOneWidget);
        expect(Focus.of(tester.element(find.text('取消'))).hasFocus, isTrue);
        await key(LogicalKeyboardKey.arrowRight);
        expect(Focus.of(tester.element(find.text('允许'))).hasFocus, isTrue);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(app.aiConsent, isNull);
        expect(Focus.of(tester.element(find.text('应用'))).hasFocus, isTrue);
        await key(LogicalKeyboardKey.select);
        expect(Focus.of(tester.element(find.text('取消'))).hasFocus, isTrue);
        await key(LogicalKeyboardKey.select);
        expect(app.aiConsent, isNull);
        expect(Focus.of(tester.element(find.text('应用'))).hasFocus, isTrue);
        await key(LogicalKeyboardKey.select);
        expect(find.textContaining('https://one.invalid'), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(app.aiConsent, isNull);
        expect(Focus.of(tester.element(find.text('应用'))).hasFocus, isTrue);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(launcher.hasFocus, isTrue);
        expect(session.savedCaptions, isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        session.dispose();
        await tester.pumpAndSettle();
      },
    );
  }
}
