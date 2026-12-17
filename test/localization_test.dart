import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/l10n/catalog.dart';
import 'package:jellume/l10n/strings.dart';
import 'package:jellume/main.dart';
import 'package:jellume/player/transport_controls.dart';
import 'package:jellume/ui/settings_material.dart';
import 'package:jellume/ui/settings.dart';
import 'package:jellume/ui/browse.dart';

import 'support/fixture_api.dart';

import 'package:jellume/ui/servers.dart';
import 'package:jellume/ui/sync_page.dart';

void main() {
  test('system matching honors scripts, regions, preference order and English fallback', () {
    final cases = <List<Locale>, String>{
      [const Locale('zh', 'CN')]: 'zh-Hans',
      [const Locale('zh', 'SG')]: 'zh-Hans',
      [const Locale('zh')]: 'zh-Hans',
      [const Locale('zh', 'TW')]: 'zh-Hant',
      [const Locale('zh', 'HK')]: 'zh-Hant',
      [const Locale('zh', 'MO')]: 'zh-Hant',
      [
        const Locale.fromSubtags(
          languageCode: 'zh',
          scriptCode: 'Hans',
          countryCode: 'TW',
        ),
      ]: 'zh-Hans',
      [
        const Locale.fromSubtags(
          languageCode: 'zh',
          scriptCode: 'Hant',
          countryCode: 'CN',
        ),
      ]: 'zh-Hant',
      [const Locale('ja', 'JP')]: 'ja',
      [const Locale('en', 'GB')]: 'en',
      [const Locale('fr'), const Locale('ja')]: 'ja',
      [const Locale('fr'), const Locale('de')]: 'en',
      []: 'en',
    };
    for (final entry in cases.entries) {
      expect(
        resolveAppLocale(entry.key, appSupportedLocales).toLanguageTag(),
        entry.value,
      );
    }
    expect(resolveAppLocale(null, appSupportedLocales), const Locale('en'));
    expect(appLocale('unknown'), isNull);
  });

  test('every catalog translation is complete and preserves placeholder identities', () {
    final pattern = RegExp(r'\{\d+\}');
    Set<String> parameters(String value) =>
        pattern.allMatches(value).map((m) => m[0]!).toSet();
    expect(messageCatalog.length, greaterThan(350));
    for (final entry in messageCatalog.entries) {
      expect(entry.value, hasLength(3), reason: entry.key);
      for (final translation in entry.value) {
        expect(translation.trim(), isNotEmpty, reason: entry.key);
        expect(
          parameters(translation),
          parameters(entry.key),
          reason: entry.key,
        );
      }
    }
    const en = AppStrings(Locale('en'));
    expect(
      en.text('将使用本机 {0} 个连接覆盖云端 {1} 个连接。', ['{1}', 3]),
      'Replace 3 cloud connections with {1} local connections.',
    );
    expect(
      readableError(const ApiException(401), en),
      contains('Sign in again (HTTP 401)'),
    );
    expect(
      readableError(const FormatException('云端配置已改变，请重新预览后再同步'), en),
      'Cloud configuration changed. Preview again before syncing',
    );
    final media = MediaItem({
      'Name': '原文の名前 {0}',
      'Type': 'Episode',
      'IndexNumber': 0,
      'RunTimeTicks': 600000000,
    });
    expect(media.localizedName(en), '原文の名前 {0}');
    expect(media.localizedEpisodeSummary(en), 'Episode 0');
    expect(media.localizedSubtitle(en), 'Episode 0 · 1 min');
  });

  testWidgets(
    'language selection updates the current route, persists, follows system and resets',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final app = AppState(prefs);
      addTearDown(app.dispose);
      final dispatcher = tester.binding.platformDispatcher;
      dispatcher.localesTestValue = const [Locale('fr', 'FR')];
      addTearDown(dispatcher.clearLocalesTestValue);
      await tester.pumpWidget(JellumeApp(app: app));
      await tester.pumpAndSettle();
      expect(find.text('Connect your media world'), findsOneWidget);
      expect(app.text('language'), 'system');
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(
            builder: (_) => const SettingsDetail(group: 'general'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final dropdown = find.byKey(const ValueKey('setting/language'));
      for (final (value, label, title) in [
        ('zh-Hant', '繁體中文', '一般'),
        ('ja', '日本語', '一般'),
        ('zh-Hans', '简体中文', '通用'),
        ('en', 'English', 'General'),
      ]) {
        await tester.tap(dropdown);
        await tester.pumpAndSettle();
        await tester.tap(find.text(label).last);
        await tester.pumpAndSettle();
        expect(find.text(title), findsOneWidget);
        expect(app.text('language'), value);
        expect(jsonDecode(prefs.getString('settings')!)['language'], value);
        expect(
          tester.state<NavigatorState>(find.byType(Navigator)),
          same(navigator),
        );
        dispatcher.localesTestValue = const [Locale('ja')];
        await tester.pumpAndSettle();
        expect(
          Localizations.localeOf(tester.element(dropdown)),
          appLocale(value),
        );
      }
      final restored = AppState(prefs);
      await restored.load();
      expect(restored.text('language'), 'en');
      // Existing playback preference values remain compatible in every UI locale.
      expect(restored.text('preferredAudioLanguage'), 'auto');
      expect(restored.text('preferredSubtitleLanguage'), 'auto');
      restored.dispose();
      await tester.tap(dropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Follow system').last);
      await tester.pumpAndSettle();
      expect(find.text('言語'), findsOneWidget);
      dispatcher.localesTestValue = const [Locale('zh', 'HK')];
      await tester.pumpAndSettle();
      expect(find.text('語言'), findsOneWidget);
      await app.setSetting('language', 'en');
      await tester.pumpAndSettle();
      await app.resetSettings();
      await tester.pumpAndSettle();
      expect(app.text('language'), 'system');
      expect(find.text('語言'), findsOneWidget);
      dispatcher.localesTestValue = const [Locale('de')];
      await tester.pumpAndSettle();
      expect(find.text('Language'), findsOneWidget);
      final scrollable = find.descendant(
        of: find.byType(SettingsDetail),
        matching: find.byType(Scrollable),
      );
      await tester.drag(scrollable, const Offset(0, -1000));
      await tester.pumpAndSettle();
      expect(find.text('Reset settings'), findsOneWidget);
      expect(find.text('About and updates'), findsNothing);
      expect(find.text('Check reference project updates'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets(
    'browse keeps server text and query values while an open sheet changes language',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final api = FixtureApi();
      final app = FixtureApp(await SharedPreferences.getInstance(), api);
      app.settings['language'] = 'en';
      addTearDown(app.dispose);
      await tester.pumpWidget(JellumeApp(app: app));
      await tester.pumpAndSettle();
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(
            builder: (_) => BrowsePage(
              server: fixtureServer,
              title: library.name,
              container: library,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('电影'), findsOneWidget); // Server-supplied library title.
      expect(find.text('↑ Name'), findsOneWidget);
      expect(find.text('2 items'), findsOneWidget);
      await tester.tap(find.text('↑ Name'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Date added'));
      await app.setSetting('language', 'ja');
      await tester.pumpAndSettle();
      expect(find.text('並べ替え'), findsOneWidget);
      final date = tester.widget<RadioListTile<String>>(
        find.ancestor(
          of: find.text('追加日'),
          matching: find.byType(RadioListTile<String>),
        ),
      );
      expect(date.value, 'DateCreated');
      await tester.ensureVisible(find.text('降順'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('降順'));
      await tester.ensureVisible(find.text('完了'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('完了'));
      await tester.pumpAndSettle();
      final query = api.calls.where((call) => call.kind == 'query').last.params;
      expect(query['SortBy'], 'DateCreated');
      expect(query['SortOrder'], 'Descending');
      expect(find.text('↓ 追加日'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  registerLocalizedLayoutTests();
}

void registerLocalizedLayoutTests({Future<void> Function(String)? capture}) {
  for (final language in ['zh-Hans', 'zh-Hant', 'ja', 'en']) {
    for (final width in [390.0, 900.0]) {
      testWidgets('$language layouts at $width with large text', (
        tester,
      ) async {
        SharedPreferences.setMockInitialValues({});
        final app = AppState(await SharedPreferences.getInstance());
        app.settings['language'] = language;
        addTearDown(app.dispose);
        await tester.binding.setSurfaceSize(Size(width, 1000));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final strings = AppStrings(appLocale(language)!);
        await tester.pumpWidget(JellumeApp(app: app));
        await tester.pumpAndSettle();
        expect(find.text(strings.text('连接你的媒体世界')), findsOneWidget);
        final navigator = tester.state<NavigatorState>(find.byType(Navigator));
        Future<void> show(Widget page) async {
          unawaited(
            navigator.push(
              MaterialPageRoute<void>(
                builder: (context) => MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(textScaler: const TextScaler.linear(1.5)),
                  child: page,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        }

        for (final group in settingGroups.keys) {
          await show(SettingsDetail(group: group));
          expect(
            find.descendant(
              of: find.byType(SettingsDetail),
              matching: find.byType(SettingsGroup),
            ),
            findsWidgets,
          );
          expect(
            find.text(strings.text(settingGroups[group]!.$1)),
            findsWidgets,
          );
          if (capture != null && (group == 'general' || group == 'gesture')) {
            await tester.runAsync(
              () => capture('$language-$group-${width.toInt()}'),
            );
          }
          // Exercise the full scroll extent, including long help text.
          final list = find.byType(CustomScrollView).last;
          await tester.drag(list, const Offset(0, -1600));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          navigator.pop();
          await tester.pumpAndSettle();
        }
        await show(
          const Scaffold(body: SingleChildScrollView(child: ServerForm())),
        );
        expect(find.text(strings.text('用户名')), findsOneWidget);
        navigator.pop();
        await tester.pumpAndSettle();
        await show(const SyncPage());
        // Invalid input must produce a localized error, not a network request.
        await tester.scrollUntilVisible(
          find.text(strings.text('预览并上传')),
          200,
          scrollable: find.descendant(
            of: find.byType(SyncPage),
            matching: find.byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            ),
          ).first,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text(strings.text('预览并上传')));
        await tester.pumpAndSettle();
        expect(
          find.text(
            readableError(
              const FormatException('加密口令至少 10 个字符'),
              strings,
            ),
          ),
          findsOneWidget,
        );
        if (capture != null) {
          await tester.runAsync(
            () => capture('$language-sync-${width.toInt()}'),
          );
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }
  testWidgets('player control semantics use the selected UI language', (
    tester,
  ) async {
    for (final locale in appSupportedLocales) {
      final strings = AppStrings(locale);
      await tester.pumpWidget(
        MaterialApp(
          locale: locale,
          supportedLocales: appSupportedLocales,
          localizationsDelegates: const [
            AppStrings.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          home: Scaffold(
            body: PlaybackTransportControls(
              playing: false,
              showSwitch: true,
              rewindSeconds: 10,
              forwardSeconds: 30,
              onRewind: () {},
              onForward: () {},
              onPlayPause: () {},
              onPrevious: () {},
              onNext: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip(strings.text('上一个视频')), findsOneWidget);
      expect(find.byTooltip(strings.text('播放')), findsOneWidget);
      expect(find.byTooltip(strings.text('下一个视频')), findsOneWidget);
      expect(find.byTooltip(strings.text('快退 {0} 秒', [10])), findsOneWidget);
      expect(find.byTooltip(strings.text('快进 {0} 秒', [30])), findsOneWidget);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
