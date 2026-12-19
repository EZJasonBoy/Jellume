import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jellume/core/badge_pack.dart';
import 'package:jellume/core/http_transport.dart';
import 'package:jellume/ui/badge_pack_settings.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const storage = FlutterSecureStorage();
  const source = 'https://example.invalid/sets/pack.json';
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test('only enabled known labels are resolved against the JSON URL', () {
    final uri = Uri.parse(source);
    final icons = badgeImages(uri, {
      'filters': [
        {'id': 'nuvio-4k', 'imageURL': '../4k.png'},
        {'name': 'Dolby Vision', 'imageUrl': 'dv.webp'},
        {'id': 'HDR10Plus', 'imageURL': 'plus.webp'},
        {'id': 'HDR', 'isEnabled': false, 'imageURL': 'a'},
        {'id': 'unknown', 'imageURL': 'unused'},
      ],
    });
    expect(icons, {
      '4k': uri.resolve('../4k.png'),
      'dolby-vision': uri.resolve('dv.webp'),
      'hdr10plus': uri.resolve('plus.webp'),
    });
    for (final invalid in [
      'file:///bad',
      'https://name:pass@example.invalid/a',
      'http://example.invalid/b',
      'http://127.0.0.1/a',
    ]) {
      expect(() => badgeImages(uri, {'4k': invalid}), throwsFormatException);
    }
    expect(() => badgeImages(uri, {'filters': []}), throwsFormatException);
  });

  test(
    'offline restart, failed replacement, cancellation, refresh and reset',
    () async {
      final root = await Directory.systemTemp.createTemp('badge-test');
      addTearDown(() => root.delete(recursive: true));
      final bytes = await File('assets/badges/4k.webp').readAsBytes();
      final calls = <Uri>[];
      final waiting = Completer<void>();
      final release = Completer<void>();
      BadgePack create() => BadgePack(
        storage,
        root: () async => root,
        client: () => MockClient((req) async {
          expect(req.headers.containsKey('authorization'), isFalse);
          calls.add(req.url);
          final path = req.url.path;
          if (path.endsWith('.json')) {
            return http.Response(jsonEncode({'4K': '$path.webp'}), 200);
          }
          if (path.contains('bad')) return http.Response('not an image', 200);
          if (path.contains('slow')) {
            waiting.complete();
            await release.future;
          }
          return http.Response.bytes(bytes, 200);
        }),
      );
      final pack = create();
      addTearDown(pack.dispose);
      await pack.apply(source, RequestScope());
      final original = pack.image('4k')!;
      expect(await original.readAsBytes(), bytes);
      final restored = create();
      addTearDown(restored.dispose);
      await restored.restore();
      expect(restored.url, source);
      expect(restored.image('4k')!.path, original.path);
      expect(calls, hasLength(2));
      await expectLater(
        restored.apply('$source/bad.json', RequestScope()),
        throwsA(anything),
      );
      expect(restored.url, source);
      expect(root.listSync(), hasLength(1));
      final scope = RequestScope();
      final pending = restored.apply('$source/slow.json', scope);
      await waiting.future;
      scope.cancel();
      release.complete();
      await expectLater(pending, throwsA(isA<Cancelled>()));
      expect(await original.exists(), isTrue);
      expect(restored.url, source);
      await restored.apply(source, RequestScope());
      expect(restored.image('4k')!.path, isNot(original.path));
      expect(await original.exists(), isFalse);
      await restored.apply(null, RequestScope());
      expect(restored.count, 0);
      expect(root.listSync(), isEmpty);
      final cleared = create();
      await cleared.restore();
      expect(cleared.url, isNull);
      cleared.dispose();
    },
  );

  testWidgets('presets fill the URL, custom entry is editable and validates', (
    tester,
  ) async {
    final pack = BadgePack(storage);
    addTearDown(pack.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: BadgePackSettings(pack)),
        ),
      ),
    );
    final field = find.byType(TextField);
    String url() => tester.widget<TextField>(field).controller!.text;
    expect(tester.widget<TextField>(field).enableSuggestions, isTrue);
    expect(tester.widget<TextField>(field).keyboardType, TextInputType.url);
    expect(url(), badgePresets['Obsidian']);
    await tester.tap(find.text('徽章预设'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Prism'));
    await tester.pumpAndSettle();
    expect(url(), badgePresets['Prism']);
    await tester.enterText(field, 'not a URL');
    await tester.tap(find.text('保存并预载'));
    await tester.pumpAndSettle();
    expect(find.text('徽章地址无效'), findsOneWidget);
    expect(pack.url, isNull);
  });

  for (final apple in [false, true]) {
    testWidgets('TV preset, keyboard and save are focusable (apple=$apple)', (
      tester,
    ) async {
      final pack = BadgePack(storage);
      addTearDown(pack.dispose);
      await tester.pumpWidget(
        TvMode(
          enabled: true,
          appleTv: apple,
          child: MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(child: BadgePackSettings(pack)),
            ),
          ),
        ),
      );
      Future<void> press(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
      }

      await press(LogicalKeyboardKey.tab);
      await press(LogicalKeyboardKey.select);
      expect(find.widgetWithText(ListTile, 'Prism'), findsOneWidget);
      await press(LogicalKeyboardKey.arrowDown);
      await press(LogicalKeyboardKey.select);
      expect(find.text('Prism'), findsOneWidget);
      await press(LogicalKeyboardKey.arrowDown);
      await press(LogicalKeyboardKey.select);
      expect(find.byType(TextField), findsNWidgets(2));
      final editor = tester.widget<TextField>(find.byType(TextField).last);
      expect(editor.enableSuggestions, isTrue);
      expect(editor.keyboardType, TextInputType.url);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await press(LogicalKeyboardKey.arrowDown);
      expect(
        tester
            .widget<FilledButton>(find.byType(FilledButton))
            .focusNode!
            .hasFocus,
        isTrue,
      );
    });
  }
}
