import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/core/distribution.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/settings.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('only Android Direct can request a release', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final app = AppState(await SharedPreferences.getInstance());
    addTearDown(app.dispose);
    final messenger = tester.binding.defaultBinaryMessenger;
    const device = MethodChannel('app.altriayu.jellume/device');
    const updates = MethodChannel('app.altriayu.jellume/direct');
    messenger.setMockMethodCallHandler(
      device,
      (call) async => {'version': '1.0.0', 'build': '1'},
    );
    final calls = <String>[];
    messenger.setMockMethodCallHandler(updates, (call) async {
      calls.add(call.method);
      if (call.method == 'openRelease') return true;
      throw MissingPluginException();
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(device, null);
      messenger.setMockMethodCallHandler(updates, null);
    });
    for (final (platform, flavor) in [
      (TargetPlatform.android, 'play'),
      (TargetPlatform.iOS, 'direct'),
      (TargetPlatform.android, null),
      (TargetPlatform.android, 'direct'),
    ]) {
      final policy = DistributionPolicy.resolve(
        platform: platform,
        flavor: flavor,
        release: true,
      );
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: MaterialApp(
            home: SettingsDetail(group: 'about', distribution: policy),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('查看仓库'), findsOneWidget);
      expect(
        find.text('检查更新'),
        platform == TargetPlatform.android && flavor == 'direct'
            ? findsOneWidget
            : findsNothing,
      );
      expect(calls, isEmpty);
    }
    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();
    expect(find.text('无法检查更新'), findsOneWidget);
    await tester.tap(find.text('前往 GitHub 下载'));
    await tester.pumpAndSettle();
    expect(calls, ['abis', 'openRelease']);
  });

  for (final tv in [false, true]) {
    testWidgets('About shows installed version and opens discussion (TV $tv)', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final app = AppState(await SharedPreferences.getInstance());
      addTearDown(app.dispose);
      const device = MethodChannel('app.altriayu.jellume/device');
      final messenger = tester.binding.defaultBinaryMessenger;
      var launches = 0, repositories = 0;
      messenger.setMockMethodCallHandler(device, (call) async {
        if (call.method == 'appInfo') {
          return {'version': '9.8.7', 'build': '765'};
        }
        if (call.method == 'openRepository') {
          repositories++;
          return !tv;
        }
        if (call.method == 'openDiscussion') {
          launches++;
          return !tv;
        }
        throw MissingPluginException();
      });
      addTearDown(() => messenger.setMockMethodCallHandler(device, null));

      await tester.pumpWidget(
        AppScope(
          state: app,
          child: TvMode(
            enabled: tv,
            child: MaterialApp(
              home: Scaffold(
                body: tv
                    ? const SettingsDetail(group: 'about')
                    : const SettingsPage(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      if (!tv) {
        await tester.ensureVisible(find.text('关于'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('关于'));
        await tester.pumpAndSettle();
      }
      expect(find.text('9.8.7'), findsOneWidget);
      expect(find.text('765'), findsOneWidget);
      expect(find.text('开发者'), findsOneWidget);
      expect(find.text('Altria Yu'), findsOneWidget);
      expect(find.text('检查更新'), findsNothing);
      expect(
        tester.getTopLeft(find.text('查看仓库')).dy,
        lessThan(tester.getTopLeft(find.text('加入讨论组')).dy),
      );
      if (tv) {
        final repository = FocusManager.instance.primaryFocus;
        await tester.sendKeyEvent(
          LogicalKeyboardKey.select,
          platform: 'android',
        );
        await tester.pumpAndSettle();
        expect(
          find.text('https://github.com/eater-altria/Jellume'),
          findsOneWidget,
        );
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(FocusManager.instance.primaryFocus, repository);
        await tester.sendKeyEvent(
          LogicalKeyboardKey.arrowDown,
          platform: 'android',
        );
        await tester.pumpAndSettle();
      } else {
        await tester.tap(find.text('查看仓库'));
        await tester.pumpAndSettle();
      }
      expect(repositories, 1);
      final action = FocusManager.instance.primaryFocus;
      if (tv) {
        await tester.sendKeyEvent(
          LogicalKeyboardKey.select,
          platform: 'android',
        );
      } else {
        await tester.tap(find.text('加入讨论组'));
      }
      await tester.pumpAndSettle();
      expect(launches, 1);
      expect(find.byType(AlertDialog), tv ? findsOneWidget : findsNothing);
      if (tv) {
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(FocusManager.instance.primaryFocus, action);
      }
    });
  }
}
