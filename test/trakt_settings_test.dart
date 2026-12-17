import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/l10n/strings.dart';
import 'package:jellume/sync/trakt_progress.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/trakt_resume.dart';
import 'package:jellume/ui/trakt_settings.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fixture_api.dart';
import 'support/trakt_fixture.dart';
import 'support/trakt_widgets.dart';

Finder control(String value) => find.byKey(ValueKey('trakt-$value'));

bool focused(Finder target) => find
    .ancestor(
      of: find.byElementPredicate(
        (e) => e == FocusManager.instance.primaryFocus?.context,
      ),
      matching: target,
    )
    .evaluate()
    .isNotEmpty;

Future<void> settle(WidgetTester tester) async {
  await advance(tester, Duration.zero);
  await tester.pumpAndSettle();
}

Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await settle(tester);
}

Future<AppState> open(
  WidgetTester tester,
  TraktFixture fixture, {
  bool tv = false,
  bool apple = false,
  bool large = false,
  void Function(TraktStart?)? onChoice,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = tv ? const Size(1280, 720) : const Size(320, 568);
  addTearDown(tester.view.reset);
  final app = await fixture.app();
  addTearDown(app.dispose);
  final platform = apple ? TargetPlatform.iOS : TargetPlatform.android;
  final theme = ThemeData.dark().copyWith(platform: platform);
  await tester.pumpWidget(
    AppScope(
      state: app,
      child: TvMode(
        enabled: tv,
        appleTv: apple,
        child: MaterialApp(
          theme: tv ? tvTheme(theme) : theme,
          scrollBehavior: const TvScrollBehavior(),
          localizationsDelegates: large ? const [AppStrings.delegate] : null,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(large ? 1.7 : 1)),
            child: child!,
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                autofocus: tv,
                onPressed: () async {
                  if (onChoice == null) {
                    await Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => const TraktSettingsPage(),
                      ),
                    );
                  } else {
                    final result = await resolveTraktStart(
                      context,
                      app,
                      fixtureServer,
                      movie(seconds: 900, at: fixture.now),
                      RequestScope(),
                    );
                    onChoice(result);
                  }
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  if (tv) {
    await press(
      tester,
      apple ? LogicalKeyboardKey.enter : LogicalKeyboardKey.select,
    );
  } else {
    await tester.tap(find.text('Open'));
    await settle(tester);
  }
  return app;
}

void main() {
  testWidgets(
    'phone displays only the short code, copies it and opens the validated URL at large text',
    (tester) async {
      final fixture = TraktFixture()..seed(linked: false);
      final app = await open(tester, fixture, large: true);
      expect(find.textContaining('Trakt username and account ID'), findsOneWidget);
      expect(find.textContaining('public IDs, progress and viewing times'), findsOneWidget);
      expect(find.textContaining('progress and recent history'), findsOneWidget);
      expect(find.textContaining('Sync will start for'), findsOneWidget);
      expect(find.textContaining('separately for other server accounts'), findsOneWidget);
      final messenger = tester.binding.defaultBinaryMessenger;
      const device = MethodChannel('app.altriayu.jellume/device');
      MethodCall? activation;
      String? clipboard;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard = call.arguments['text'] as String;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      messenger.setMockMethodCallHandler(device, (call) async {
        activation = call;
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(device, null));
      final connect = control('connect');
      await tester.ensureVisible(connect);
      await tester.pumpAndSettle();
      await tester.tap(connect);
      await settle(tester);
      expect(find.text('ABCD1234'), findsOneWidget);
      expect(find.textContaining('private-device-token'), findsNothing);
      expect(control('qr'), findsNothing);
      await tester.ensureVisible(control('open'));
      await tester.pumpAndSettle();
      await tester.tap(control('open'));
      await settle(tester);
      expect(activation?.method, 'openTraktActivation');
      expect(activation?.arguments, 'https://trakt.tv/activate');
      expect(clipboard, 'ABCD1234');
      await advance(tester, const Duration(seconds: 1));
      await advance(tester, const Duration(seconds: 1));
      await settle(tester);
      expect(app.trakt.account?.username, 'Test account');
      expect(app.trakt.enabled && app.trakt.record && app.trakt.resume, isTrue);
      expect(
        find.text(
          'Jellume uses Trakt but is not endorsed or certified by Trakt.',
        ),
        findsOneWidget,
      );
      expect(control('sync'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'back cancels the device flow and cannot link after leaving settings',
    (tester) async {
      final fixture = TraktFixture()..seed(linked: false);
      final app = await open(tester, fixture);
      await tester.tap(control('connect'));
      await settle(tester);
      expect(control('cancel'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await settle(tester);
      await advance(tester, const Duration(seconds: 8));
      expect(find.text('Open'), findsOneWidget);
      expect(app.trakt.account, isNull);
      expect(fixture.polls, 0);
    },
  );

  for (final apple in [false, true]) {
    final select = apple ? LogicalKeyboardKey.enter : LogicalKeyboardKey.select;
    const down = LogicalKeyboardKey.arrowDown;
    testWidgets(
      'TV activation, cancellation, settings and disconnect restore focus (apple $apple)',
      (tester) async {
        final fixture = TraktFixture()..seed(linked: false);
        final app = await open(tester, fixture, tv: true, apple: apple);
        expect(focused(control('connect')), isTrue);
        await press(tester, select);
        expect(control('open'), findsNothing);
        expect(control('qr'), findsOneWidget);
        expect(focused(control('cancel')), isTrue);
        await press(tester, select);
        expect(focused(control('connect')), isTrue);
        expect(app.trakt.account, isNull);
        await press(tester, select);
        await advance(tester, const Duration(seconds: 1));
        await advance(tester, const Duration(seconds: 1));
        await settle(tester);
        expect(app.trakt.enabled, isTrue);
        expect(focused(control('profile')), isTrue);
        await press(tester, select);
        expect(app.trakt.enabled, isFalse);
        expect(focused(control('profile')), isTrue);
        await press(tester, select);
        await press(tester, down);
        expect(focused(control('record')), isTrue);
        await press(tester, select);
        expect(app.trakt.record, isFalse);
        await press(tester, down);
        expect(focused(control('resume')), isTrue);
        await press(tester, down);
        expect(focused(control('sync')), isTrue);
        await press(tester, select);
        expect(app.trakt.lastSync, isNotNull);
        await press(tester, down);
        expect(focused(control('disconnect')), isTrue);
        await press(tester, select);
        expect(focused(find.widgetWithText(TextButton, '取消')), isTrue);
        await tester.binding.handlePopRoute();
        await settle(tester);
        expect(focused(control('disconnect')), isTrue);
        await press(tester, select);
        await press(tester, LogicalKeyboardKey.arrowRight);
        await press(tester, select);
        expect(app.trakt.account, isNull);
        expect(focused(control('connect')), isTrue);
        await tester.binding.handlePopRoute();
        await settle(tester);
        expect(focused(find.widgetWithText(TextButton, 'Open')), isTrue);
      },
    );

    testWidgets(
      'TV resume conflict shows both values, focus follows back and restart (apple $apple)',
      (tester) async {
        final fixture = TraktFixture()..seed();
        fixture.playback.add(paused(fixture.now, 70));
        TraktStart? choice;
        await open(
          tester,
          fixture,
          tv: true,
          apple: apple,
          onChoice: (value) => choice = value,
        );
        expect(find.byType(TraktConflictSheet), findsOneWidget);
        expect(focused(control('conflict-server')), isTrue);
        expect(find.textContaining('15:00'), findsOneWidget);
        expect(find.textContaining('42:00'), findsOneWidget);
        await press(tester, down);
        expect(focused(control('conflict-trakt')), isTrue);
        await tester.binding.handlePopRoute();
        await settle(tester);
        expect(choice, isNull);
        expect(focused(find.widgetWithText(TextButton, 'Open')), isTrue);
        await press(tester, select);
        await press(tester, down);
        await press(tester, select);
        expect(choice!.plan!.source, TraktSource.trakt);
        expect(choice!.plan!.position, const Duration(minutes: 42));
        expect(choice!.restart, isFalse);
        await press(tester, select);
        await press(tester, down);
        await press(tester, down);
        expect(focused(control('conflict-restart')), isTrue);
        await press(tester, select);
        expect(choice!.restart, isTrue);
        expect(fixture.scrobbles, isEmpty);
      },
    );
  }
}
