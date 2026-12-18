import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jellume/core/error_reports.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/l10n/strings.dart';
import 'package:jellume/main.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/report_dialog.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late Directory directory;
  late ErrorReports reports;
  late int sent;

  setUp(() {
    sent = 0;
    directory = Directory.systemTemp.createTempSync('jellume-dialog-');
    ErrorReports launch() => ErrorReports(
      cache: directory,
      device: 'android',
      dsn: 'https://public@errors.invalid/1',
      client: () => MockClient((request) async {
        sent++;
        return http.Response('', 403);
      }),
    );
    launch().recordDart(
      StateError('private'),
      StackTrace.current,
      framework: false,
    );
    reports = launch();
  });
  tearDown(() => directory.deleteSync(recursive: true));

  testWidgets('TV restores the preview trigger and Back never submits', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(960, 540);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final app = AppState(
      await SharedPreferences.getInstance(),
      reports: reports,
    )..settings = {...AppState.defaults, 'language': 'zh-Hans'};
    addTearDown(app.dispose);
    await tester.pumpWidget(JellumeApp(app: app, television: true));
    await tester.pumpAndSettle();
    Future<void> key(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key, platform: 'android');
      await tester.pumpAndSettle();
    }

    bool focused(String label) =>
        Focus.of(tester.element(find.text(label))).hasFocus;

    expect(focused('不发送'), isTrue);
    await key(LogicalKeyboardKey.arrowRight);
    expect(focused('查看报告'), isTrue);
    await key(LogicalKeyboardKey.select);
    expect(focused('关闭'), isTrue);
    final preview = find.textContaining('"event_id"');
    expect(tester.widget<Text>(preview).data, isNot(contains('private')));
    final previous = tester.getTopLeft(preview);
    await key(LogicalKeyboardKey.arrowDown);
    expect(tester.getTopLeft(preview).dy, lessThan(previous.dy));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(focused('查看报告'), isTrue);
    await key(LogicalKeyboardKey.arrowRight);
    expect(focused('发送报告'), isTrue);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(reports.previous, isNull);
    expect(find.byType(GlassConfirmation), findsNothing);
    expect(sent, 0);
    expect(directory.listSync(recursive: true).whereType<File>(), isEmpty);
  });

  for (final english in [true, false]) {
    for (final size in [const Size(320, 568), const Size(568, 320)]) {
      testWidgets(
        'consent and preview fit at $size (English=$english) with enlarged text',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = size;
          addTearDown(tester.view.reset);
          await tester.pumpWidget(
            MaterialApp(
              localizationsDelegates: english
                  ? const [AppStrings.delegate]
                  : null,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(1.7)),
                child: child!,
              ),
              home: Scaffold(
                body: Builder(
                  builder: (context) => TextButton(
                    onPressed: () =>
                        requestReport(context, reports, reports.previous!),
                    child: const Text('open'),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.text('open'));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          await tester.ensureVisible(
            find.text(english ? 'View report' : '查看报告'),
          );
          await tester.tap(find.text(english ? 'View report' : '查看报告'));
          await tester.pumpAndSettle();
          expect(
            find.text(english ? 'Diagnostic report' : '诊断报告'),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);
          await tester.tap(find.text(english ? 'Close' : '关闭'));
          await tester.pumpAndSettle();
          await tester.ensureVisible(find.text(english ? 'Don’t send' : '不发送'));
          await tester.tap(find.text(english ? 'Don’t send' : '不发送'));
          await tester.pumpAndSettle();
          expect(reports.previous, isNull);
          expect(sent, 0);
        },
      );
    }
  }
  testWidgets('lost ownership during a dialog cannot authorize sending', (
    tester,
  ) async {
    bool valid = true;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => requestReport(
                context,
                reports,
                reports.previous!,
                isValid: () => valid,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    valid = false;
    await tester.tap(find.text('发送报告'));
    await tester.pumpAndSettle();
    expect(sent, 0);
  });
}
