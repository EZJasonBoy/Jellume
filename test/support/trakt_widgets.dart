import 'package:flutter_test/flutter_test.dart';

Future<void> advance(WidgetTester tester, Duration duration) async {
  await tester.pump(duration);
  // Stream cancellation from http crosses into the root zone.
  for (var i = 0; i < 4; i++) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
  }
}
