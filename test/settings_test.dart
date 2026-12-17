import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/sync/server_sync.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/settings.dart';

import 'support/fixture_api.dart';

void main() {
  testWidgets('settings title fades and returns while back stays pinned', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(375, 540);
    tester.view.padding = const FakeViewPadding(top: 24);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final app = FixtureApp(await SharedPreferences.getInstance(), FixtureApi());
    addTearDown(app.dispose);
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: const MaterialApp(home: Scaffold(body: SettingsPage())),
      ),
    );
    await tester.tap(find.text('播放'));
    await tester.pumpAndSettle();
    final back = find.byType(GlassBackButton);
    final position = tester.getTopLeft(back);
    final heading = find.byType(GlassHeaderTitle);
    final top = tester.getTopLeft(heading);
    final scroll = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    scroll.jumpTo(24);
    await tester.pump();
    expect(tester.getTopLeft(heading), top);
    expect(
      find.ancestor(of: heading, matching: find.byType(ShaderMask)),
      findsOneWidget,
    );
    scroll.jumpTo(140);
    await tester.pump();
    expect(heading.hitTestable(), findsNothing);
    expect(tester.getTopLeft(back), position);
    scroll.jumpTo(0);
    await tester.pumpAndSettle();
    expect(heading.hitTestable(), findsOneWidget);
    expect(tester.getTopLeft(back), position);
    await tester.tap(back);
    await tester.pumpAndSettle();
    expect(find.byType(SettingsDetail), findsNothing);
  });

  test('legacy cache budgets migrate once locally and on restore', () async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({
      'settings': jsonEncode({'playerCacheSizeMB': 4096}),
    });
    final app = FixtureApp(await SharedPreferences.getInstance(), FixtureApi());
    addTearDown(app.dispose);
    await app.load();
    expect(app.value(forwardCacheSetting), 3584);
    expect(app.value(backCacheSetting), 512);
    await app.setSetting(backCacheSetting, 700);
    await app.load();
    expect(app.value(backCacheSetting), 700);
    final legacy = planSettingsImport(app.settings, {'playerCacheSizeMB': 500});
    expect(legacy.settings[forwardCacheSetting], 375);
    expect(legacy.settings[backCacheSetting], 125);
    final restored = planSettingsImport({}, exportSettings(app.settings));
    expect(restored.settings[backCacheSetting], 700);
    for (final key in [forwardCacheSetting, backCacheSetting]) {
      for (final invalid in [0, 8193, 1.5]) {
        expect(() => validateSettings({key: invalid}), throwsFormatException);
      }
    }
  });

  testWidgets('restored custom gesture rates stay selected', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({
      'settings': jsonEncode({
        'longPressLeftRate': 1.25,
        'longPressRightRate': 4,
      }),
    });
    final app = FixtureApp(await SharedPreferences.getInstance(), FixtureApi());
    addTearDown(app.dispose);
    await app.load();
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: const MaterialApp(home: SettingsDetail(group: 'gesture')),
      ),
    );
    await tester.pumpAndSettle();
    for (final (key, label) in [
      ('longPressLeftRate', '1.25×'),
      ('longPressRightRate', '4×'),
    ]) {
      final picker = tester.widget<GlassPicker<Object>>(
        find.byKey(ValueKey('setting/$key')),
      );
      expect(picker.value, app.value(key));
      expect(picker.options[picker.value], label);
      expect(picker.options[1.5], '1.5×');
    }
  });

  testWidgets(
    'damaged preferences recover independently of the connection list',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({'servers': '{broken'});
      SharedPreferences.setMockInitialValues({
        'settings': '{broken',
        'library/${fixtureServer.id}/${fixtureServer.userId}/view': '[broken',
      });
      final app = FixtureApp(
        await SharedPreferences.getInstance(),
        FixtureApi(),
      );
      addTearDown(app.dispose);
      await app.load();
      expect(app.text('themeMode'), 'system');
      expect(app.libraryPreference(fixtureServer, 'view'), isEmpty);
      await app.setSetting('preferredSubtitleLanguage', 'unrecognized');
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: const MaterialApp(home: SettingsDetail(group: 'subtitle')),
        ),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('legacy audio boost is removed from persistence and settings', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({
      'settings': jsonEncode({'audioBoost': true, 'language': 'en'}),
    });
    final app = FixtureApp(await SharedPreferences.getInstance(), FixtureApi());
    await app.load();
    expect(app.settings.containsKey('audioBoost'), false);
    expect(
      jsonDecode(app.preferences.getString('settings')!)
          .containsKey('audioBoost'),
      false,
    );
    expect(app.text('language'), 'en');
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: const MaterialApp(home: SettingsDetail(group: 'audio')),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('允许音量增益'), findsNothing);
    expect(find.textContaining('150%'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    app.dispose();
  });
  testWidgets(
    'general settings show a fixed identity without editable device fields',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final app = FixtureApp(
        await SharedPreferences.getInstance(),
        FixtureApi(),
      );
      app.settings.addAll({
        'deviceName': 'Legacy phone',
        'deviceNames': {'jellyfin': 'Old Jellyfin', 'emby': 'Old Emby'},
      });
      for (final width in [390.0, 820.0]) {
        await tester.binding.setSurfaceSize(Size(width, 844));
        await tester.pumpWidget(
          AppScope(
            state: app,
            child: MaterialApp(
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(width == 390 ? 1.5 : 1),
                ),
                child: child!,
              ),
              home: const SettingsDetail(group: 'general'),
            ),
          ),
        );
        final identity = find.text('SenPlayer / 6.2.2 · 设备名称：SenPlayer（固定）');
        await tester.scrollUntilVisible(identity, 200);
        expect(identity, findsOneWidget);
        expect(find.byType(TextFormField), findsNothing);
        expect(find.textContaining('Legacy phone'), findsNothing);
        expect(find.text('Jellyfin 设备名称'), findsNothing);
        expect(find.text('Emby 设备名称'), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      }
      await tester.binding.setSurfaceSize(null);
      app.dispose();
    },
  );
  testWidgets(
    'cache input clamps on blur and saves a final edit when navigating away',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final app = FixtureApp(
        await SharedPreferences.getInstance(),
        FixtureApi(),
      );
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: const MaterialApp(home: SettingsDetail(group: 'playback')),
        ),
      );
      final field = find.byType(TextFormField).first;
      await tester.scrollUntilVisible(
        find.text('缓存'),
        250,
        scrollable: find
            .descendant(
              of: find.byType(CustomScrollView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.ensureVisible(field);
      await tester.enterText(field, '9000');
      FocusManager.instance.primaryFocus!.unfocus();
      await tester.pumpAndSettle();
      expect(app.value(forwardCacheSetting), 8192);
      expect(tester.widget<TextFormField>(field).controller!.text, '8192');
      final back = find.byType(TextFormField).at(1);
      await tester.ensureVisible(back);
      await tester.enterText(back, '93');
      await tester.enterText(field, '256');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      final saved = jsonDecode(app.preferences.getString('settings')!);
      expect(saved[forwardCacheSetting], 256);
      expect(saved[backCacheSetting], 93);
      expect(tester.takeException(), isNull);
      app.dispose();
    },
  );
}
