import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/ai_service.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/network_proxy.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/ui/ai_settings.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import 'support/fixture_api.dart';

// Match SharedPreferences' optimistic cache even when the platform rejects a write.
class _Preferences extends Fake implements SharedPreferences {
  _Preferences([Map<String, String>? disk]) : saved = disk ?? {};
  final Map<String, String> saved;
  final _cache = <String, String>{};
  FutureOr<bool> Function(String key)? accept;
  bool failReload = false;
  int reloads = 0;

  @override
  Object? get(String key) => _cache[key];

  @override
  Future<bool> setString(String key, String value) => _write(key, value);

  @override
  Future<bool> remove(String key) => _write(key, null);

  Future<bool> _write(String key, String? value) async {
    void update(Map<String, String> target) {
      if (value == null) {
        target.remove(key);
      } else {
        target[key] = value;
      }
    }

    update(_cache);
    if (await accept?.call(key) == false) return false;
    update(saved);
    return true;
  }

  @override
  Future<void> reload() async {
    reloads++;
    if (failReload) throw StateError('private platform error');
    _cache
      ..clear()
      ..addAll(saved);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final other = Server.fromJson({
    ...fixtureServer.toJson(),
    'id': 'other',
    'protocol': 'emby',
  });
  late _Preferences prefs;
  late Map<String, String> secure;
  late AppState app;

  AppState create(_Preferences values) {
    final state = AppState(values, supportsNetworkProxy: true);
    addTearDown(state.dispose);
    return state;
  }

  setUp(() {
    prefs = _Preferences();
    secure = {};
    FlutterSecureStorage.setMockInitialValues(secure);
    app = create(prefs);
    addTearDown(() => AppNetwork.configure(NetworkProxy.off));
  });

  Future<AppState> restart() async {
    final fresh = _Preferences(prefs.saved);
    await fresh.reload();
    final restarted = create(fresh);
    await restarted.load();
    return restarted;
  }

  test(
    'startup normalizes legacy settings once without publishing edits',
    () async {
      await prefs.setString(
        'settings',
        jsonEncode({
          'playerCacheSizeMB': 400,
          'audioBoost': 10,
          'accentColor': 0xffff9f0a,
          'preferredAudioLanguage': '默认',
          'preferredSubtitleLanguage': '关闭',
          customClientSetting: '  Fixture  ',
          customUserAgentSetting: 'invalid\nheader',
        }),
      );
      final writes = <String>[];
      prefs.accept = (key) {
        writes.add(key);
        return true;
      };
      await app.load();
      await app.load();
      expect(writes, ['settings']);
      expect(app.settings, {
        ...AppState.defaults,
        'playerCacheSizeMB': 400,
        forwardCacheSetting: 300,
        backCacheSetting: 100,
        'preferredSubtitleLanguage': 'off',
        customClientSetting: 'Fixture',
      });
      expect(jsonDecode(prefs.saved['settings']!), app.settings);
      expect((app.settingsRevision, app.cardSettingsRevision), (0, 0));
    },
  );

  test('library preferences stay scoped to connection and user', () async {
    final user = Server.fromJson({...other.toJson(), 'userId': 'second'});
    await app.saveLibraryPreference(other, 'films', {'sort': 'name'});
    expect(prefs.saved['library/other/u/films'], '{"sort":"name"}');
    expect(app.libraryPreference(other, 'films'), {'sort': 'name'});
    expect(app.libraryPreference(fixtureServer, 'films'), isEmpty);
    expect(app.libraryPreference(user, 'films'), isEmpty);
    await prefs.setString('library/other/u/films', '{');
    expect(app.libraryPreference(other, 'films'), isEmpty);
  });

  test('a rejected selection is reloaded before the queued retry', () async {
    await app.saveServers([fixtureServer, other]);
    final events = <(String?, Object?, String?)>[];
    app.addListener(() {
      events.add((
        app.activeId,
        prefs.get('activeServer'),
        app.settingsWriteError?.message,
      ));
    });
    prefs.accept = (_) {
      prefs.accept = null;
      throw StateError('private platform error');
    };
    final failed = expectLater(
      app.select(other),
      throwsA(isA<PersistenceError>()),
    );
    final retry = app.select(other);
    await Future.wait([failed, retry]);
    expect(prefs.reloads, 1);
    expect(prefs.saved['activeServer'], other.id);
    expect(events, [(null, null, '设置保存失败'), (other.id, other.id, '设置保存失败')]);
    expect(app.revision, 1);
    expect(app.settingsRevision, 0);
  });

  test('cancelled Emby setup stores only the installation namespace', () async {
    const key = 'emby.device.namespace.v1';
    final scope = RequestScope();
    void cancel(String? _) => scope.cancel();
    app.secure.registerListener(key: key, listener: cancel);
    addTearDown(
      () => app.secure.unregisterListener(key: key, listener: cancel),
    );
    await expectLater(
      app.connect(
        name: 'fixture',
        address: other.address,
        protocol: 'emby',
        username: 'test-user',
        password: 'test-input',
        scope: scope,
      ),
      throwsA(isA<Cancelled>()),
    );
    expect(secure.keys, [key]);
    expect(Uuid.isValidUUID(fromString: secure[key]!), isTrue);
    expect(prefs.saved, isEmpty);
    expect(app.servers, isEmpty);
    expect(app.revision, 0);
  });

  test(
    'failed settings reloads stay private and later edits start from memory',
    () async {
      final events = <(int, int, String?)>[];
      app.addListener(() {
        events.add((
          app.settingsRevision,
          app.cardSettingsRevision,
          app.settingsWriteError?.message,
        ));
      });
      prefs.accept = (_) => false;
      prefs.failReload = true;
      await expectLater(
        app.setSetting('showResolution', true),
        throwsA(isA<PersistenceError>()),
      );
      prefs.accept = null;
      prefs.failReload = false;
      await app.setSetting('themeMode', 'dark');
      expect(events, [(0, 0, '设置保存失败，无法重新读取本机设置'), (1, 0, null)]);
      expect(jsonDecode(prefs.saved['settings']!)['showResolution'], isFalse);
    },
  );

  test(
    'failed AI edits invalidate old grants and only advance on success',
    () async {
      await app.changeAiConsent(app.aiScope, 'fixture');
      final consent = app.aiConsent;
      final scope = app.aiScope;
      var notifications = 0;
      app.addListener(() => notifications++);
      prefs.accept = (_) => false;
      await expectLater(
        app.changeAiConsent(scope, null),
        throwsA(isA<PersistenceError>()),
      );
      expect(scope.cancelled, isTrue);
      expect(app.aiConsent, isNull);
      expect(prefs.get('subtitle.ai.consent.v1'), consent);
      expect(await app.saveAiTarget('English'), isFalse);
      expect(app.aiTarget, isNull);
      expect(prefs.reloads, 2);
      final reopened = create(prefs);
      expect(reopened.aiConsent, isNull);
      expect(reopened.revocableAiConsent, consent);
      expect(app.settingsRevision, 0);
      prefs.accept = null;
      await app.changeAiConsent(app.aiScope, null);
      expect(prefs.saved, isNot(contains('subtitle.ai.consent.v1')));
      expect(await app.saveAiTarget('English'), isTrue);
      expect(prefs.saved['subtitle.ai.target'], 'English');
      expect(app.settingsRevision, 1);
      expect(notifications, 2);
    },
  );

  testWidgets('failed AI target edits keep the picker and backup unchanged', (
    tester,
  ) async {
    final state = create(prefs);
    await tester.pumpWidget(MaterialApp(home: AiSettingsPage(app: state)));
    await tester.pumpAndSettle();
    prefs.accept = (_) => false;
    prefs.failReload = true;
    var notifications = 0;
    state.addListener(() => notifications++);
    await tester.tap(find.text('默认目标语言'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('English'));
    await tester.pumpAndSettle();
    expect(find.text('保存失败'), findsOneWidget);
    expect(find.text(translationLanguages.first), findsOneWidget);
    expect(state.aiTarget, isNull);
    final backup = await AiSettings(state).snapshot();
    expect(backup.target, translationLanguages.first);
    expect(state.settingsWriteError, isNull);
    expect(state.settingsRevision, 0);
    expect(notifications, 0);
  });

  for (final apple in [false, true]) {
    testWidgets('TV retries a failed revocation (apple=$apple)', (
      tester,
    ) async {
      const service = AiService('Example', 'example.invalid/v1', '', 'demo');
      final store = AiSettings(create(prefs));
      await store.save([service]);
      await store.authorize(service, () async => true);
      final scope = store.app.aiScope;
      final select = apple
          ? LogicalKeyboardKey.enter
          : LogicalKeyboardKey.select;
      await tester.pumpWidget(
        TvMode(
          enabled: true,
          appleTv: apple,
          child: MaterialApp(home: AiSettingsPage(app: store.app)),
        ),
      );
      await tester.pumpAndSettle();
      for (var i = 0; i < 2; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
      }
      final removal = Completer<bool>();
      prefs.accept = (_) => removal.future;
      prefs.failReload = true;
      await tester.sendKeyEvent(select);
      await tester.pump();
      expect(scope.cancelled, isTrue);
      expect(store.authorized(service), isNull);
      removal.complete(false);
      await tester.pumpAndSettle();
      expect(find.text('撤销 AI 翻译授权'), findsOneWidget);
      expect(store.authorized(service), isNull);
      expect(prefs.saved, contains('subtitle.ai.consent.v1'));

      prefs.accept = null;
      await tester.sendKeyEvent(select);
      await tester.pumpAndSettle();
      expect(find.text('撤销 AI 翻译授权'), findsNothing);
      expect(prefs.saved, isNot(contains('subtitle.ai.consent.v1')));
      expect(Focus.of(tester.element(find.text('添加服务'))).hasFocus, isTrue);
    });
  }

  test('a failed grant cannot authorize a new state from cache', () async {
    prefs.accept = (_) => false;
    prefs.failReload = true;
    await expectLater(
      app.changeAiConsent(app.aiScope, 'fixture'),
      throwsStateError,
    );
    expect(prefs.get('subtitle.ai.consent.v1'), isNotNull);
    expect(prefs.saved, isEmpty);
    final reopened = create(prefs);
    expect(reopened.aiConsent, isNull);
    expect(reopened.revocableAiConsent, isNull);
  });

  for (final replaceServices in [false, true]) {
    test(
      'retry failed consent removal (replace services=$replaceServices)',
      () async {
        const key = 'subtitle.ai.consent.v1';
        await app.changeAiConsent(app.aiScope, 'fixture');
        final grant = app.aiConsent!;
        prefs.accept = (_) => false;
        prefs.failReload = true;
        await expectLater(
          app.changeAiConsent(app.aiScope, null),
          throwsStateError,
        );
        expect(prefs.get(key), isNull);
        expect(prefs.saved[key], grant);

        prefs.accept = null;
        if (replaceServices) {
          await create(prefs).saveAiServices('[]');
        } else {
          await app.changeAiConsent(app.aiScope, null);
        }
        expect(prefs.saved, isNot(contains(key)));
        expect((await restart()).aiConsent, isNull);
      },
    );
  }

  test(
    'selection and target retries each reach disk after failed reloads',
    () async {
      await app.saveServers([fixtureServer, other]);
      prefs.accept = (_) => false;
      prefs.failReload = true;
      await expectLater(app.select(other), throwsA(isA<PersistenceError>()));
      expect(await app.saveAiTarget('English'), isFalse);
      expect(prefs.saved, isEmpty);

      prefs.accept = null;
      await app.select(other);
      expect(await app.saveAiTarget('English'), isTrue);
      expect(prefs.saved, {
        'activeServer': other.id,
        'subtitle.ai.target': 'English',
      });
      // Acknowledged values should once again take the no-write path.
      prefs.accept = (_) => false;
      await app.select(other);
      expect(await app.saveAiTarget('English'), isTrue);
    },
  );

  test('AI reads, backups and rollback use the confirmed target', () async {
    await app.saveAiTarget('English');
    final duringWrites = <String?>[];
    prefs.accept = (_) {
      duringWrites.add(app.aiTarget);
      return false;
    };
    prefs.failReload = true;
    expect(await app.saveAiTarget('Deutsch'), isFalse);
    expect(app.aiTarget, 'English');
    expect(await app.saveAiTarget('Français'), isFalse);
    expect(duringWrites, ['English', 'English']);
    final reopened = AiSettings(create(prefs));
    expect(reopened.target, 'English');
    expect((await reopened.snapshot()).target, 'English');
    const next = (services: '[]', target: '日本語');
    await expectLater(
      app.restoreBackup([], nextAi: next),
      throwsA(isA<PersistenceError>()),
    );
    expect(secure, isEmpty);
    final scope = RequestScope();
    prefs.failReload = false;
    prefs.accept = (key) {
      if (key == 'subtitle.ai.target') scope.cancel();
      return true;
    };
    await expectLater(
      app.restoreBackup([], nextAi: next, scope: scope),
      throwsA(isA<Cancelled>()),
    );
    expect(prefs.saved['subtitle.ai.target'], 'English');
  });

  for (final cancel in [true, false]) {
    test(
      'AI target is visible only after the entire backup commits (cancel=$cancel)',
      () async {
        await app.saveAiTarget('English');
        final writing = Completer<void>();
        final finish = Completer<bool>();
        prefs.accept = (key) {
          if (key != 'settings' || writing.isCompleted) return true;
          writing.complete();
          return finish.future;
        };
        final scope = RequestScope();
        final operation = app.restoreBackup(
          [],
          nextSettings: {'showResolution': true},
          nextAi: (services: '[]', target: 'Deutsch'),
          scope: scope,
        );
        await writing.future;
        if (cancel) scope.cancel();
        final visible = app.aiTarget;
        final reopened = create(prefs);
        final shared = reopened.aiTarget;
        final stored = prefs.saved['subtitle.ai.target'];
        finish.complete(true);
        if (cancel) {
          await expectLater(operation, throwsA(isA<Cancelled>()));
        } else {
          await operation;
        }
        expect(stored, 'Deutsch');
        expect(visible, 'English');
        expect(shared, 'English');
        expect(app.aiTarget, cancel ? 'English' : 'Deutsch');
        expect(reopened.aiTarget, app.aiTarget);
      },
    );
  }

  for (final (key, target) in const [
    ('activeServer', 'Deutsch'),
    ('subtitle.ai.target', null),
    ('subtitle.ai.target', 'Deutsch'),
  ]) {
    for (final restartPending in [false, true]) {
      test(
        'retry $key rollback (target=$target, restartPending=$restartPending)',
        () async {
          final selection = key == 'activeServer';
          await app.saveServers([fixtureServer, other]);
          if (selection) await app.select(fixtureServer);
          if (target != null) await app.saveAiTarget(target);
          final previous = prefs.saved[key];
          final scope = RequestScope();
          final duringRollback = <String?>[];
          prefs.failReload = true;
          prefs.accept = (name) {
            if (name != key) return true;
            if (scope.cancelled) {
              duringRollback.add(app.aiTarget);
              return false;
            }
            scope.cancel();
            return true;
          };
          final failed = throwsA(isA<PersistenceError>());
          await expectLater(
            app.restoreBackup(
              app.servers,
              selection: selection
                  ? (previous: fixtureServer.id, next: other.id)
                  : null,
              nextAi: selection ? null : (services: '[]', target: 'English'),
              scope: scope,
            ),
            failed,
          );
          expect(prefs.get(key), previous);
          expect(prefs.saved[key], selection ? other.id : 'English');
          expect(duringRollback, [target]);
          expect(app.aiTarget, target);
          await expectLater(app.readAiServices(), failed);
          final reopened = create(prefs);
          expect(reopened.aiTarget, target);
          await reopened.load();
          expect(reopened.aiTarget, target);
          expect(secure, contains('backupRollback'));

          if (restartPending) {
            // Reloading can still return the cancelled import from disk.
            prefs.failReload = false;
            await expectLater(reopened.readAiServices(), failed);
            expect(prefs.get(key), prefs.saved[key]);
            expect(reopened.aiTarget, target);
          } else {
            prefs.accept = null;
            await reopened.readAiServices();
            expect(prefs.saved[key], previous);
            expect(secure, isNot(contains('backupRollback')));
          }
          final restarted = await restart();
          expect(prefs.saved[key], previous);
          expect(restarted.preferences.get(key), previous);
          expect(restarted.aiTarget, target);
          expect(secure, isNot(contains('backupRollback')));
        },
      );
    }
  }

  test('only cancellable or multi-store saves need an undo record', () async {
    final pending = <bool>[];
    void record(String? value) => pending.add(value != null);
    app.secure.registerListener(key: 'backupRollback', listener: record);
    addTearDown(
      () => app.secure.unregisterListener(
        key: 'backupRollback',
        listener: record,
      ),
    );
    await app.saveServers([fixtureServer, other]);
    await app.setStrmPlaybackMode(other, StrmPlaybackMode.directOnly);
    await app.restoreBackup([
      other,
      fixtureServer,
    ], expectedSettingsRevision: 0);
    expect(pending, isEmpty);
    await app.restoreBackup([other, fixtureServer], scope: RequestScope());
    expect(pending, [true, false]);
    await app.saveServers([fixtureServer]);
    expect(pending, [true, false, true, false]);
    expect(
      jsonDecode(prefs.saved['settings']!),
      isNot(contains('embyStrmPlayback')),
    );
    expect((app.revision, app.settingsRevision), (4, 2));
  });

  test(
    'queued edits retry an interrupted STRM cleanup rollback first',
    () async {
      await app.saveServers([fixtureServer, other]);
      await app.setStrmPlaybackMode(other, StrmPlaybackMode.directOnly);
      final original = secure['servers'];
      var attempts = 0;
      prefs.accept = (key) => key != 'settings' || ++attempts > 2;
      final failed = expectLater(
        app.saveServers([fixtureServer]),
        throwsA(
          isA<PersistenceError>().having(
            (e) => e.message,
            'message',
            contains('回滚'),
          ),
        ),
      );
      final edit = app.setSetting('showResolution', true);
      await Future.wait([failed, edit]);
      expect(attempts, 4);
      expect(secure['servers'], original);
      expect(secure, isNot(contains('backupRollback')));
      expect(app.settingsWriteError, isNull);
      expect(app.servers, [fixtureServer, other]);
      expect(app.strmPlaybackMode(other), StrmPlaybackMode.directOnly);
      expect(jsonDecode(prefs.saved['settings']!), app.settings);
      expect(
        (app.revision, app.settingsRevision, app.cardSettingsRevision),
        (1, 2, 1),
      );
    },
  );

  test('selection and settings publish together only after commit', () async {
    await app.saveServers([fixtureServer, other]);
    await app.setStrmPlaybackMode(other, StrmPlaybackMode.serverOnly);
    final selection = (previous: fixtureServer.id, next: other.id);
    final events = <(int, int, int, String?, bool)>[];
    app.addListener(() {
      events.add((
        app.revision,
        app.settingsRevision,
        app.cardSettingsRevision,
        app.activeId,
        secure.containsKey('backupRollback'),
      ));
    });
    await expectLater(
      app.restoreBackup(
        app.servers,
        selection: selection,
        expectedSettingsRevision: 0,
      ),
      throwsFormatException,
    );
    await app.restoreBackup(
      app.servers,
      selection: selection,
      nextSettings: {
        'showResolution': true,
        'embyStrmPlayback': {other.id: 'directOnly'},
      },
      nextAi: (services: '[]', target: 'English'),
      nextProxy: NetworkProxy.tryParse('https://proxy.invalid', enabled: true),
    );
    expect(events, [(2, 2, 1, other.id, false)]);
    expect(app.strmPlaybackMode(other), StrmPlaybackMode.serverOnly);
    expect(app.aiTarget, 'English');
    expect(await app.readAiServices(), '[]');
    expect(app.networkProxy.enabled, isTrue);
    expect(prefs.saved['activeServer'], other.id);
    expect(jsonEncode(prefs.saved), isNot(contains('proxy.invalid')));
    await app.resetSettings();
    expect(events.last, (2, 3, 2, other.id, false));
    expect(events, hasLength(2));
    expect(app.networkProxy, NetworkProxy.off);
    expect(secure, isNot(contains('network.proxy.v1')));
  });

  test(
    'late cancellation restores absent values without reviving AI consent',
    () async {
      await app.saveServers([fixtureServer]);
      await app.changeAiConsent(app.aiScope, 'fixture');
      final consentScope = app.aiScope;
      final scope = RequestScope();
      var notifications = 0;
      app.addListener(() => notifications++);
      String? undo;
      prefs.accept = (key) {
        if (key == 'activeServer') {
          prefs.accept = null;
          undo = secure['backupRollback'];
          scope.cancel();
        }
        return true;
      };
      await expectLater(
        app.restoreBackup(
          [other],
          nextSettings: {'showResolution': true},
          nextProxy: NetworkProxy.tryParse(
            'https://proxy.invalid',
            enabled: true,
          ),
          nextAi: (services: 'fixture-services', target: 'English'),
          selection: (previous: fixtureServer.id, next: other.id),
          scope: scope,
        ),
        throwsA(isA<Cancelled>()),
      );
      expect(jsonDecode(undo!), {
        'servers': jsonEncode([fixtureServer.toStorageJson()]),
        'settings': AppState.defaults,
        'networkProxy': null,
        'aiServices': null,
        'aiTarget': null,
        'activeServer': null,
      });
      expect(secure, {
        'servers': jsonEncode([fixtureServer.toStorageJson()]),
      });
      expect(prefs.saved.keys, ['settings']);
      expect(jsonDecode(prefs.saved['settings']!), AppState.defaults);
      expect(consentScope.cancelled, isTrue);
      expect(app.aiConsent, isNull);
      expect(app.activeId, isNull);
      expect(app.active, same(fixtureServer));
      expect(app.networkProxy, NetworkProxy.off);
      expect(app.settingsWriteError, isNull);
      expect(
        (app.revision, app.settingsRevision, app.cardSettingsRevision),
        (1, 0, 0),
      );
      expect(notifications, 0);
    },
  );

  test(
    'older rollback records preserve local selection and retry before edits',
    () async {
      await prefs.setString('activeServer', other.id);
      await prefs.setString('subtitle.ai.target', 'English');
      secure['backupRollback'] = jsonEncode({
        'servers': jsonEncode([
          fixtureServer.toStorageJson(),
          other.toStorageJson(),
        ]),
        'settings': {'preferredAudioLanguage': '默认', 'themeMode': 'dark'},
      });
      prefs.accept = (_) => false;
      await app.load();
      expect(app.active?.id, other.id);
      expect(app.text('themeMode'), 'dark');
      expect(app.text('preferredAudioLanguage'), 'auto');
      expect(app.settingsWriteError?.message, contains('回滚'));
      expect(prefs.reloads, 1);
      expect(secure, contains('backupRollback'));
      prefs.accept = null;
      await app.readAiServices();
      expect(app.settingsWriteError, isNull);
      expect(secure, isNot(contains('backupRollback')));
      expect(prefs.saved['activeServer'], other.id);
      expect(app.aiTarget, 'English');
      await app.setSetting('showResolution', true);
      expect(jsonDecode(prefs.saved['settings']!), app.settings);
      expect(
        (app.revision, app.settingsRevision, app.cardSettingsRevision),
        (0, 1, 1),
      );
    },
  );
}
