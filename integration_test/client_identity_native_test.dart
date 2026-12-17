import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/client_identity.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/l10n/strings.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/settings.dart';
import 'package:jellume/ui/theme.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('native Jellume identity and independent manual overrides', (
    tester,
  ) async {
    await Glass.initialize();
    final prefs = await SharedPreferences.getInstance();
    final app = AppState(prefs);
    // Run only on the dedicated test simulator. Restore exact stored values.
    final originalServers = await app.secure.read(key: 'servers');
    final originalSettings = prefs.getString('settings');
    final originalActive = prefs.getString('activeServer');
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      if (originalServers == null) {
        await app.secure.delete(key: 'servers');
      } else {
        await app.secure.write(key: 'servers', value: originalServers);
      }
      for (final entry in {
        'settings': originalSettings,
        'activeServer': originalActive,
      }.entries) {
        if (entry.value == null) {
          await prefs.remove(entry.key);
        } else {
          await prefs.setString(entry.key, entry.value!);
        }
      }
      app.dispose();
    });
    app.settings.addAll({
      'deviceName': 'Legacy phone',
      'deviceNames': {'jellyfin': 'Old Jellyfin', 'emby': 'Old Emby'},
    });
    final base = Uri.parse('http://127.0.0.1:5277');
    final info = await const MethodChannel('app.altriayu.jellume/device')
        .invokeMapMethod<String, String>('appInfo');
    expect(ClientIdentity.defaultUserAgent, 'Jellume/${info!['version']}');
    Future<List<dynamic>> events() async =>
        jsonDecode((await http.get(base.resolve('/fixture/events'))).body)
            as List;
    for (final protocol in ['jellyfin', 'emby']) {
      final before = (await events()).length;
      final server = await app.connect(
        name: '合成连接',
        address: '$base/proxy',
        protocol: protocol,
        username: 'fixture',
        password: 'fixture',
        scope: RequestScope(),
      );
      await app.api(server).views(RequestScope());
      final requests = (await events())
          .skip(before)
          .where((e) => e['kind'] == 'api')
          .toList();
      expect(requests.map((e) => e['path']), [
        '/Users/AuthenticateByName',
        '/System/Info/Public',
        '/Users/fixture-user/Views',
      ]);
      for (final request in requests) {
        expect(request['ua'], ClientIdentity.defaultUserAgent);
        expect(request['auth'], true);
        expect(request['standardAuth'], protocol == 'jellyfin');
      }
      final auth = app.api(server).headers['X-Emby-Authorization']!;
      expect(
        auth,
        startsWith(
          'MediaBrowser UserId="fixture-user", Client="Jellume", Device="Jellume", ',
        ),
      );
      expect(auth, contains('Token="synthetic-token"'));
      expect(auth, contains('Version="${ClientIdentity.buildVersion}"'));
    }
    if (Platform.isAndroid) await binding.convertFlutterSurfaceToImage();
    final cached = app.servers.map(app.api).toList();
    for (final scale in [1.0, 1.5]) {
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: MaterialApp(
            locale: appLocale('zh-Hans'),
            supportedLocales: appSupportedLocales,
            localizationsDelegates: const [
              AppStrings.delegate,
              ...GlobalMaterialLocalizations.delegates,
            ],
            theme: createAppTheme(Colors.white, Brightness.light),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: const SettingsDetail(group: 'general'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final entry = find.text('客户端标识');
      await tester.scrollUntilVisible(
        entry,
        150,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(entry);
      await tester.pumpAndSettle();
      final fields = find.byType(TextFormField);
      expect(find.text('自定义 UA'), findsOneWidget);
      expect(find.text(ClientIdentity.defaultUserAgent), findsOneWidget);
      expect(fields, findsNWidgets(4));
      expect(find.textContaining('Legacy phone'), findsNothing);
      expect(tester.takeException(), isNull);
      await binding.takeScreenshot(
        'jellume-identity-${Platform.operatingSystem}-${scale == 1 ? 'normal' : 'large'}',
      );
      for (final overrides in const [
        {
          customUserAgentSetting: 'Demo/2 (Mobile)',
          customClientSetting: 'Demo Client',
          customDeviceSetting: '客厅 TV',
          customVersionSetting: '9.8',
        },
        <String, String>{},
      ]) {
        for (final (index, setting) in IdentityField.values.indexed) {
          final field = fields.at(index);
          final value = overrides[setting.key] ?? '';
          await tester.ensureVisible(field);
          await tester.pumpAndSettle();
          await tester.tap(field);
          await tester.pumpAndSettle();
          await tester.enterText(field, value);
          expect(tester.widget<TextFormField>(field).controller!.text, value);
          await tester.testTextInput.receiveAction(TextInputAction.done);
          // Native preference writes can outlive the last scheduled frame.
          for (var i = 0; i < 50 && app.text(setting.key) != value; i++) {
            await tester.pump(const Duration(milliseconds: 50));
          }
          await tester.pumpAndSettle();
          expect(app.text(setting.key), value);
          expect(jsonDecode(prefs.getString('settings')!)[setting.key], value);
        }
        for (final api in cached) {
          await api.views(RequestScope());
          expect(
            (await events()).last['ua'],
            overrides[customUserAgentSetting] ??
                ClientIdentity.defaultUserAgent,
          );
          expect(
            api.authFields['Client'],
            overrides[customClientSetting] ?? 'Jellume',
          );
          expect(
            api.authFields['Device'],
            overrides[customDeviceSetting] ?? 'Jellume',
          );
          expect(
            api.authFields['Version'],
            overrides[customVersionSetting] ?? ClientIdentity.buildVersion,
          );
          expect(api.authFields['DeviceId'], api.server.deviceId);
          expect(api.authFields['Token'], 'synthetic-token');
        }
      }
      await tester.tap(find.byType(GlassBackButton));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
  });
}
