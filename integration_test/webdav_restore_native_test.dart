import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/sync/cloud_backup.dart';
import 'package:jellume/sync/server_sync.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/sync_page.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'expired WebDAV session is repaired once and survives a second restore',
    (tester) async {
      final fixture = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => fixture.close(force: true));
      final address = 'http://127.0.0.1:${fixture.port}';
      const passphrase = 'synthetic-passphrase';
      final cloud = Server(
        id: 'entry',
        name: 'Fixture',
        address: address,
        protocol: 'jellyfin',
        userId: 'tester',
        userName: 'tester',
        token: 'expired',
        deviceId: 'source-device',
      );
      final snapshot = await encryptSnapshot([cloud], passphrase);
      final probes = <String?>[];
      final logins = <String>[];
      fixture.listen((request) async {
        final path = request.uri.path;
        request.response.headers.contentType = ContentType.json;
        if (path.endsWith('/myjellyfinclient-servers-v1.json')) {
          request.response.write(snapshot);
        } else if (path == '/Users/tester/Views') {
          final token = request.headers.value('X-Emby-Token');
          probes.add(token);
          if (token == 'fresh') {
            request.response.write('{"Items":[]}');
          } else {
            request.response.statusCode = 401;
          }
        } else if (path == '/Users/AuthenticateByName') {
          logins.add(request.headers.value('Authorization')!);
          await request.drain<void>();
          request.response.write(
            jsonEncode({
              'User': {'Id': 'tester', 'Name': 'tester'},
              'AccessToken': 'fresh',
            }),
          );
        } else if (path == '/System/Info/Public') {
          request.response.write('{}');
        } else {
          request.response.statusCode = 404;
        }
        await request.response.close();
      });
      SharedPreferences.setMockInitialValues({'webdav/directory': address});
      FlutterSecureStorage.setMockInitialValues({});
      final app = AppState(await SharedPreferences.getInstance());
      addTearDown(app.dispose);
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: const MaterialApp(home: SyncPage()),
        ),
      );
      Future<void> reveal(Finder target) async {
        if (target.evaluate().isEmpty) {
          await tester.scrollUntilVisible(
            target,
            120,
            scrollable: find
                .descendant(
                  of: find.byType(SyncPage),
                  matching: find.byType(Scrollable),
                )
                .first,
          );
        }
        await Scrollable.ensureVisible(tester.element(target), alignment: .5);
        await tester.pumpAndSettle();
      }

      Future<void> tapText(String text) async {
        final target = find.text(text);
        await reveal(target);
        await tester.tap(target.hitTestable());
        await tester.pump();
      }

      Future<void> waitFor(Finder target) async {
        final deadline = DateTime.now().add(const Duration(seconds: 45));
        while (target.evaluate().isEmpty && DateTime.now().isBefore(deadline)) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(target, findsOneWidget);
      }

      Future<void> restore() async {
        await tapText('预览并恢复');
        await waitFor(find.text('确认恢复？'));
        expect(find.text('继续使用 HTTP'), findsNothing);
        expect(find.widgetWithText(GlassActionButton, '确认'), findsOneWidget);
        await tapText('确认');
        await waitFor(find.text('服务器连接已恢复'));
        expect(find.text('继续使用 HTTP'), findsNothing);
      }

      expect(find.text('Google Drive'), findsOneWidget);
      if (Platform.isIOS) {
        expect(await iosDriveConfigured(), isTrue);
        expect(
          tester
              .widget<GlassActionButton>(
                find.widgetWithText(GlassActionButton, 'iCloud'),
              )
              .icon,
          isNotNull,
        );
        await tapText('Google Drive');
        expect(
          app.preferences.backupLocation(BackupProvider.values).provider,
          BackupProvider.googleDrive,
        );
        await tapText('iCloud');
        expect(
          app.preferences.backupLocation(BackupProvider.values).provider,
          BackupProvider.iCloud,
        );
      }
      await tapText('WebDAV');
      expect(
        app.preferences.backupLocation(BackupProvider.values).provider,
        BackupProvider.webDav,
      );
      final upload = find.widgetWithText(GlassActionButton, '预览并上传');
      await reveal(upload);
      expect(upload.hitTestable(), findsOneWidget);
      await tester.enterText(find.byType(TextField).at(3), passphrase);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await restore();
      expect(probes, ['expired']);
      expect(logins, isEmpty);
      await tapText('登录为本机设备');
      await waitFor(find.text('本次登录将为此设备创建独立会话。'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextFormField).last,
        'fixture-password',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await waitFor(find.text('预览并恢复').hitTestable());
      expect(find.text('继续使用 HTTP'), findsNothing);
      await tester.pumpAndSettle();
      expect(app.servers.single.id, cloud.id);
      expect(app.servers.single.token, 'fresh');
      final device = app.servers.single.deviceId;
      expect(device, isNot(cloud.deviceId));
      expect(logins.single, contains('DeviceId="$device"'));
      await restore();
      expect(probes, ['expired', 'fresh']);
      expect(logins, hasLength(1));
      expect(app.servers.single.deviceId, device);
      expect(find.text('登录为本机设备'), findsNothing);
    },
  );
}
