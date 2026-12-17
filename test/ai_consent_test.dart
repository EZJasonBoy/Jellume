import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jellume/core/ai_service.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/player/translated_subtitles.dart';
import 'package:jellume/ui/ai_settings.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const service = AiService(
    'Example',
    'example.invalid/v1',
    'synthetic',
    'demo',
  );
  late AppState app;
  late AiSettings store;
  Future<void> initialize() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    app = AppState(await SharedPreferences.getInstance());
    addTearDown(app.dispose);
    store = AiSettings(app);
    await store.save([service]);
  }

  test('denial blocks every request and explicit HTTP needs a local keyless service', () async {
    await initialize();
    expect(
      service.endpoint('models').toString(),
      'https://example.invalid/v1/models',
    );
    expect(
      () => const AiService(
        'x',
        'http://example.invalid',
        '',
        'x',
      ).endpoint('models'),
      throwsFormatException,
    );
    final denied = isA<Cancelled>();
    await http.runWithClient(() async {
      expect(await store.authorize(service, () async => false), isNull);
      await expectLater(
        service.translate({0: 'Hi'}, 'English', RequestScope()),
        throwsA(denied),
      );
      await expectLater(
        service.testConnection(RequestScope(), (msg, args) async {
          expect(msg, contains('Hello'));
          expect(args.single, 'https://example.invalid/v1/chat/completions');
          return false;
        }),
        throwsA(denied),
      );
      await expectLater(
        service.models(RequestScope(), (_, _) async => false),
        throwsA(denied),
      );
      const local = AiService('Local', 'http://127.0.0.1', '', 'demo');
      await expectLater(
        local.models(RequestScope(), (message, _) async {
          expect(message, aiHttpWarning);
          return false;
        }),
        throwsA(denied),
      );
    }, () => MockClient((_) async => fail('No network before consent')));
    expect(app.aiConsent, isNull);
  });

  test('permission stays local, revocation blocks queued batches, retries and old handles', () async {
    await initialize();
    final allowed = (await store.authorize(service, () async => true))!;
    final second = AppState(app.preferences);
    addTearDown(second.dispose);
    expect(
      AiSettings(second).authorized(service)?.consentId,
      allowed.consentId,
    );
    expect(
      jsonEncode(await store.snapshot()),
      isNot(contains(allowed.consentId!)),
    );
    expect(app.aiConsent, isNot(contains('synthetic')));
    for (final changed in [
      const AiService('Example', 'example.invalid/v2', 'synthetic', 'demo'),
      const AiService('Example', 'example.invalid/v1', 'changed', 'demo'),
      const AiService('Example', 'example.invalid/v1', 'synthetic', 'changed'),
      const AiService('Changed', 'example.invalid/v1', 'synthetic', 'demo'),
    ]) {
      expect(store.authorized(changed), isNull);
    }
    final job = CaptionTranslation([
      CaptionTrack(
        List.generate(30, (i) => CaptionLine(i, i + 1, 'Line $i')),
        'English',
      ),
    ], () => 0);
    addTearDown(job.dispose);
    var calls = 0;
    await http.runWithClient(
      () async {
        await job.run(allowed, 'fixture', null);
        expect(job.failed, isTrue);
        expect(job.done, 0);
        final newGrant = await store.authorize(service, () async => true);
        expect(newGrant!.consentId, isNot(allowed.consentId));
        await job.run(allowed, 'fixture', null);
        expect(calls, 1);
        await app.restoreBackup(
          [],
          nextAi: (services: jsonEncode([service]), target: 'English'),
        );
        expect(store.authorized(service), isNull);
        await expectLater(
          newGrant.translate({0: 'Hi'}, 'English', RequestScope()),
          throwsA(isA<Cancelled>()),
        );
        final approved = await store.authorize(service, () async => true);
        await store.save([]);
        await store.save([service]);
        expect(store.authorized(service), isNull);
        await expectLater(
          approved!.translate({0: 'Hi'}, 'English', RequestScope()),
          throwsA(isA<Cancelled>()),
        );
        expect(calls, 1);
      },
      () => MockClient((request) async {
        calls++;
        await store.revoke();
        final lines = jsonDecode(
          jsonDecode(request.body)['messages'][1]['content'],
        )['lines'];
        return http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {'content': jsonEncode(lines)},
              },
            ],
          }),
          200,
        );
      }),
    );
  });

  test('late approval cannot override a service edit', () async {
    await initialize();
    await expectLater(
      store.authorize(service, () async {
        await store.save([service]);
        return true;
      }),
      throwsA(isA<Cancelled>()),
    );
    expect(store.authorized(service), isNull);
  });

  testWidgets(
    'dialog identifies actual host and data, cancellation and revocation work',
    (tester) async {
      await initialize();
      await tester.pumpWidget(MaterialApp(home: AiSettingsPage(app: app)));
      await tester.pumpAndSettle();
      final context = tester.element(find.byType(AiSettingsPage));
      final result = store.authorize(
        service,
        () => confirmAiTranslation(context, service),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('https://example.invalid/v1'), findsOneWidget);
      expect(find.textContaining('相邻原文'), findsOneWidget);
      expect(find.textContaining('synthetic'), findsNothing);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(await result, isNull);
      final approved = store.authorize(
        service,
        () => confirmAiTranslation(context, service),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('允许'));
      await tester.pumpAndSettle();
      expect(await approved, isNotNull);
      await tester.pumpWidget(
        MaterialApp(
          home: AiSettingsPage(key: UniqueKey(), app: app),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('撤销 AI 翻译授权'));
      await tester.pumpAndSettle();
      expect(store.authorized(service), isNull);
      expect(find.text('撤销 AI 翻译授权'), findsNothing);
    },
  );
}
