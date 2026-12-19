import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/badge_pack.dart';
import 'package:jellume/core/http_transport.dart';
import 'package:jellume/ui/badge_pack_settings.dart';
import 'package:jellume/ui/source_badge.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const storage = FlutterSecureStorage();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  testWidgets(
    'preload from a URL, restart offline and restore built-in badges',
    (tester) async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final image = await rootBundle.load('assets/badges/hdr10.webp');
      final requests = <String>[];
      server.listen((req) async {
        requests.add(req.uri.path);
        if (req.uri.path == '/pack.json') {
          req.response.write(
            jsonEncode({
              'filters': [
                {'id': '4k', 'imageURL': 'icon.webp'},
              ],
            }),
          );
        } else {
          req.response.add(image.buffer.asUint8List());
        }
        await req.response.close();
      });
      addTearDown(() => server.close(force: true));
      final pack = BadgePack(storage);
      addTearDown(pack.dispose);
      Widget screen(BadgePack pack) => MaterialApp(
        home: Scaffold(
          body: SafeArea(
            child: SingleChildScrollView(child: BadgePackSettings(pack)),
          ),
        ),
      );
      await tester.pumpWidget(screen(pack));
      await tester.pumpAndSettle();
      final url = 'http://127.0.0.1:${server.port}/pack.json';
      await tester.enterText(find.byType(TextField), url);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      for (var i = 0; i < 100 && pack.count == 0; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pumpAndSettle();
      expect(pack.count, 1);
      expect(requests, ['/pack.json', '/icon.webp']);
      await server.close(force: true);
      await tester.pumpWidget(const SizedBox());
      final restored = BadgePack(storage);
      addTearDown(restored.dispose);
      await restored.restore();
      expect(restored.url, url);
      await tester.pumpWidget(screen(restored));
      await tester.pumpAndSettle();
      final badges = find.descendant(
        of: find.byType(SourceBadge),
        matching: find.byType(Image),
      );
      expect(tester.widget<Image>(badges.first).image, isA<FileImage>());
      expect(tester.widget<Image>(badges.last).image, isA<AssetImage>());
      await tester.ensureVisible(find.text('恢复内置徽章'));
      await tester.tap(find.text('恢复内置徽章'));
      await tester.pumpAndSettle();
      expect(restored.url, isNull);
      expect(tester.widget<Image>(badges.first).image, isA<AssetImage>());
    },
  );

  if (const bool.fromEnvironment('LIVE_BADGE_PRESETS')) {
    testWidgets('all published presets preload the supported badge set', (
      tester,
    ) async {
      final pack = BadgePack(storage);
      addTearDown(pack.dispose);
      for (final entry in badgePresets.entries) {
        await pack.apply(entry.value, RequestScope());
        expect(pack.count, badgeFiles.length, reason: entry.key);
        debugPrint('${entry.key} ${pack.count}');
      }
      await pack.apply(null, RequestScope());
    });
  }
}
