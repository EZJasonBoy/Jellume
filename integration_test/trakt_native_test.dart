import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/apple_tv.dart';
import 'package:jellume/sync/trakt_progress.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/settings.dart';
import 'package:jellume/ui/trakt_resume.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';

import '../test/support/fixture_api.dart';
import '../test/support/trakt_fixture.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Trakt device linking and conflict resolution', (tester) async {
    await exerciseTrakt(tester);
  }, semanticsEnabled: false);
}

/// An external driver can supply Android key events or the tvOS system remote.
/// The simulated Trakt transport never talks to a personal account.
Future<void> exerciseTrakt(
  WidgetTester tester, {
  void Function(String)? sendRemote,
}) async {
  final tv = isAppleTv || await TvMode.detectAndroidTv();
  final fixture = TraktFixture()..seed(linked: false);
  var approve = false;
  fixture.intercept = (request) async =>
      !approve && request.url.path == '/oauth/device/token'
      ? response({}, 400)
      : null;
  final app = await fixture.app();
  addTearDown(app.dispose);
  if (!isAppleTv) {
    const device = MethodChannel('app.altriayu.jellume/device');
    expect(
      await device.invokeMethod<bool>(
        'openTraktActivation',
        'https://trakt.tv.example.invalid/activate',
      ),
      isFalse,
    );
  }
  Finder control(String name) => find.byKey(ValueKey('trakt-$name'));
  bool exists(Finder f) => f.evaluate().isNotEmpty;
  bool focused(Finder f) => exists(
    find.ancestor(
      of: find.byElementPredicate(
        (e) => e == FocusManager.instance.primaryFocus?.context,
      ),
      matching: f,
    ),
  );
  var presses = 0;
  Future<void> wait(String step, bool Function() ready) async {
    final deadline = DateTime.now().add(
      Duration(
        seconds: sendRemote != null && isAppleTv && presses == 1 ? 100 : 18,
      ),
    );
    while (!ready() && DateTime.now().isBefore(deadline)) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    if (!ready()) {
      debugDumpFocusTree();
      fail('Trakt step $presses failed at $step');
    }
    await tester.pump(const Duration(milliseconds: 380));
    expect(ready(), isTrue, reason: step);
  }

  Future<void> press(String key, String step, bool Function() ready) async {
    presses++;
    if (sendRemote != null) {
      sendRemote(key);
    } else if (key == 'back') {
      await tester.binding.handlePopRoute();
    } else {
      await tester.sendKeyEvent(switch (key) {
        'up' => LogicalKeyboardKey.arrowUp,
        'down' => LogicalKeyboardKey.arrowDown,
        'right' => LogicalKeyboardKey.arrowRight,
        _ => isAppleTv ? LogicalKeyboardKey.enter : LogicalKeyboardKey.select,
      });
    }
    await wait(step, ready);
  }

  Future<void> tap(Finder target) async {
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pump(const Duration(milliseconds: 380));
  }

  Widget shell(Widget home) {
    final theme = ThemeData.dark().copyWith(
      platform: isAppleTv ? TargetPlatform.iOS : null,
    );
    return AppScope(
      state: app,
      child: TvMode(
        enabled: tv,
        appleTv: isAppleTv,
        lightweightRendering: tv && !isAppleTv,
        child: MaterialApp(
          theme: tv ? tvTheme(theme) : theme,
          scrollBehavior: const TvScrollBehavior(),
          builder: (_, child) => MediaQuery.withClampedTextScaling(
            minScaleFactor: isAppleTv ? 1.42 : 1.12,
            child: child!,
          ),
          home: home,
        ),
      ),
    );
  }

  await tester.pumpWidget(shell(const SettingsDetail(group: 'general')));
  await tester.pumpAndSettle();
  final entry = find.widgetWithText(ListTile, 'Trakt');
  if (tv) {
    for (var i = 0; i < 10 && !focused(entry); i++) {
      final previous = FocusManager.instance.primaryFocus;
      await press(
        'down',
        'navigate General settings',
        () => previous != FocusManager.instance.primaryFocus,
      );
    }
    expect(focused(entry), isTrue);
    await press('select', 'focus Connect', () => focused(control('connect')));
    await press(
      'select',
      'display QR and short code',
      () => exists(control('qr')) && focused(control('cancel')),
    );
    expect(control('open'), findsNothing);
    expect(find.text('ABCD1234'), findsOneWidget);
    debugPrintSynchronously('TRAKT_ACTIVATION_READY');
    await press(
      'select',
      'cancel and restore Connect',
      () => focused(control('connect')),
    );
    await press('select', 'request a new code', () => exists(control('qr')));
  } else {
    await tester.scrollUntilVisible(entry, 200);
    await tap(entry);
    await tap(control('connect'));
    await wait('display user code', () => exists(control('open')));
    expect(control('qr'), findsNothing);
    expect(find.text('ABCD1234'), findsOneWidget);
    await tap(control('cancel'));
    await wait('cancel authorization', () => exists(control('connect')));
    await tap(control('connect'));
  }
  approve = true;
  await wait('authorize', () => app.trakt.enabled && exists(control('record')));
  expect(app.trakt.account?.username, 'Test account');
  expect(app.trakt.record && app.trakt.resume, isTrue);
  debugPrintSynchronously('TRAKT_ACCOUNT_READY');

  if (tv) {
    expect(focused(control('profile')), isTrue);
    await press('select', 'disable profile', () => !app.trakt.enabled);
    await press('select', 'enable profile', () => app.trakt.enabled);
    await press('down', 'record focus', () => focused(control('record')));
    await press('select', 'record off', () => !app.trakt.record);
    await press('down', 'resume focus', () => focused(control('resume')));
    await press('select', 'resume off', () => !app.trakt.resume);
    await press('select', 'resume on', () => app.trakt.resume);
    await press('down', 'sync focus', () => focused(control('sync')));
    await press('select', 'sync', () => app.trakt.lastSync != null);
    await press('down', 'unlink focus', () => focused(control('disconnect')));
    await press(
      'select',
      'confirm dialog',
      () => exists(find.byType(GlassConfirmation)),
    );
    await press(
      'back',
      'unlink cancelled',
      () => focused(control('disconnect')),
    );
    await press('back', 'back to General', () => focused(entry));
  } else {
    await tap(control('record'));
    expect(app.trakt.record, isFalse);
    await tap(control('sync'));
    await wait('sync', () => app.trakt.lastSync != null);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  }

  fixture.playback.add(paused(fixture.now, 70));
  TraktStart? choice;
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpWidget(
    shell(
      Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            autofocus: tv,
            onPressed: () async {
              choice = await resolveTraktStart(
                context,
                app,
                fixtureServer,
                movie(seconds: 900, at: fixture.now, minutes: 0),
                RequestScope(),
              );
            },
            child: const Text('Play'),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  if (tv) {
    final trigger = find.widgetWithText(TextButton, 'Play');
    await press(
      'select',
      'conflict focus',
      () => focused(control('conflict-server')),
    );
    expect(find.textContaining('15:00'), findsOneWidget);
    expect(find.textContaining('42:00'), findsOneWidget);
    debugPrintSynchronously('TRAKT_CONFLICT_READY');
    await press(
      'down',
      'Trakt choice',
      () => focused(control('conflict-trakt')),
    );
    await press(
      'down',
      'restart choice',
      () => focused(control('conflict-restart')),
    );
    await press('back', 'restore play', () => focused(trigger));
    expect(choice, isNull);
    await press(
      'select',
      'show conflict',
      () => focused(control('conflict-server')),
    );
    await press(
      'down',
      'choose Trakt',
      () => focused(control('conflict-trakt')),
    );
    await press('select', 'apply Trakt', () => choice != null);
  } else {
    await tap(find.text('Play'));
    await wait('conflict', () => exists(control('conflict-trakt')));
    expect(find.textContaining('15:00'), findsOneWidget);
    expect(find.textContaining('42:00'), findsOneWidget);
    await tap(control('conflict-trakt'));
    await wait('apply Trakt', () => choice != null);
  }
  expect(choice!.plan!.source, TraktSource.trakt);
  expect(choice!.plan!.position, const Duration(minutes: 42));
  expect(fixture.scrobbles, isEmpty);
  expect(await app.trakt.disconnect(), isTrue);
  await tester.pumpWidget(const SizedBox.shrink());
  debugPrintSynchronously('TRAKT_NATIVE_OK $presses');
}
