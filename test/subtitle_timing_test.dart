import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/player/player_page_menu_sheet.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/player/subtitle_timing.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';

class _Session extends ChangeNotifier implements PlaybackSession {
  @override
  List<String> get syncTargets => const [];
  @override
  int subtitleDelayMs = 0;
  @override
  bool get hasSeason => true;
  int? saved;
  @override
  Future<void> saveSeasonDelay() async {
    saved = subtitleDelayMs;
  }

  @override
  Future<void> adjustSubtitleDelay(int? deltaMs) async {
    subtitleDelayMs = deltaMs == null ? 0 : subtitleDelayMs + deltaMs;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  for (final platform in ['phone', 'Android TV', 'Apple TV']) {
    final tv = platform != 'phone';
    final appleTv = platform == 'Apple TV';
    testWidgets('subtitle timing, reset and return, $platform', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = tv
          ? const Size(960, 540)
          : const Size(320, 480);
      addTearDown(tester.view.reset);
      final session = _Session();
      addTearDown(session.dispose);
      await tester.pumpWidget(
        TvMode(
          enabled: tv,
          appleTv: appleTv,
          lightweightRendering: tv && !appleTv,
          child: MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(tv ? 1.1 : 1.65)),
              child: child!,
            ),
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showPlaybackMenuSheet(
                    context,
                    title: 'Subtitles',
                    options: Builder(
                      builder: (trigger) => ListTile(
                        title: const Text('Timing'),
                        onTap: () => showSubtitleTiming(trigger, session),
                      ),
                    ),
                  ),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      final trigger = FocusManager.instance.primaryFocus;
      if (tv) {
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
      } else {
        await tester.tap(find.text('Timing'));
      }
      await tester.pumpAndSettle();
      expect(find.text('Timing'), findsNothing);
      if (tv) {
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
        expect(session.subtitleDelayMs, -100);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
        expect(session.subtitleDelayMs, 0);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
        expect(session.saved, 0);
      }
      await tester.tap(find.text('+5 秒'));
      await tester.pumpAndSettle();
      expect(find.textContaining('延后 5.0 秒'), findsOneWidget);
      await tester.ensureVisible(find.text('应用到本季'));
      await tester.tap(find.text('应用到本季'));
      await tester.pumpAndSettle();
      expect(session.saved, 5000);
      await tester.ensureVisible(find.text('归零'));
      await tester.tap(find.text('归零'));
      await tester.pumpAndSettle();
      expect(session.subtitleDelayMs, 0);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Timing'), findsOneWidget);
      if (tv) expect(FocusManager.instance.primaryFocus, trigger);
      expect(tester.takeException(), isNull);
    });
  }
}
