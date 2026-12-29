import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/player/danmaku.dart';
import 'package:jellume/player/danmaku_menu.dart';
import 'package:jellume/player/dlna.dart';
import 'package:jellume/player/dlna_widgets.dart';
import 'package:jellume/player/playback_danmaku.dart';
import 'package:jellume/player/player_page.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/trakt_resume.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';
import 'support/trakt_fixture.dart';
import 'support/trakt_widgets.dart';

const _xml = '<i><d p="1,1,24,16777215">server</d></i>';
const _localJson = '[{"p":"1,1,1","m":"local"}]';
const _episode = '{"episodeId":7,"episodeTitle":"Pilot"}';
const _match = '{"isMatched":true,"matches":[$_episode]}';
const _search = '{"animes":[{"animeTitle":"Series","episodes":[$_episode]}]}';
const _httpSettings = {
  'danmakuSource': 'api',
  'danmakuApiUrl': 'http://127.0.0.1/proxy',
  networkSetting: true,
};

class _Api extends FixtureApi {
  late (String, bool, int) options;
  late final nextItem = Completer<MediaItem>();
  final requests =
      <({String path, RequestScope scope, Completer<String> reply})>[];

  @override
  Future<MediaItem> item(String id, RequestScope scope) =>
      id == 'two' ? nextItem.future : super.item(id, scope);

  @override
  Future<String> request(
    String method,
    String path, {
    Json params = const {},
    Object? body,
    RequestScope? scope,
    bool redirects = true,
    int maxBytes = 32 * 1024 * 1024,
  }) async {
    if (!path.startsWith('/api/danmu/')) return '{}';
    options = (method, redirects, maxBytes);
    final reply = Completer<String>();
    requests.add((path: path, scope: scope!, reply: reply));
    return reply.future;
  }
}

class _Source extends DanmakuService {
  _Source(this.respond);
  final Future<String> Function(Uri) respond;

  @override
  Future<String> request(Uri uri, {Json? body}) => respond(uri);
}

class _DelayedApp extends FixtureApp {
  _DelayedApp(super.preferences, super.fixture);

  final save = Completer<void>();

  @override
  Future<void> setSetting(String key, Object value) async {
    if (key == 'danmakuEnabled') await save.future;
    await super.setSetting(key, value);
  }
}

class _Discovery extends DlnaDiscovery {
  @override
  Future<void> search(void Function(DlnaRenderer) found) async {
    // The relay rejects non-LAN addresses before binding a socket.
    found(
      DlnaRenderer(
        'Fixture TV',
        'test',
        'AVTransport',
        Uri.parse('https://renderer.invalid/control'),
        InternetAddress.loopbackIPv4,
      ),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Api api;
  late FixtureApp app;
  late PlaybackDanmaku controller;
  late Future<bool> Function(String, bool Function()) approve;
  late Future<String> Function(Uri) respond;
  late bool canStart;
  late int trackChanges;
  final calls = <Uri>[];
  final clients = <_Source>[];

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    api = _Api();
    app = FixtureApp(await SharedPreferences.getInstance(), api);
    app.settings['danmakuApiUrl'] = 'https://example.invalid/base';
    canStart = true;
    trackChanges = 0;
    calls.clear();
    clients.clear();
    approve = (_, _) async => fail('unexpected HTTP warning');
    respond = (uri) async => switch (uri.pathSegments.last) {
      'match' => _match,
      'episodes' => _search,
      '7' => _xml,
      _ => fail('unexpected request'),
    };
    controller = PlaybackDanmaku(
      app,
      fixtureServer,
      media('film/A B'),
      canStart: () => canStart,
      onTrackChanged: () => trackChanges++,
      confirmHttp: (origin, current) => approve(origin, current),
      createService: () {
        final source = _Source((uri) {
          calls.add(uri);
          return respond(uri);
        });
        clients.add(source);
        return source;
      },
    );
  });
  tearDown(() {
    controller.dispose();
    app.dispose();
  });

  Future<void> importFromMenu(Future<Uint8List?> Function() pick) =>
      controller.importFile(pick, menuCurrent: () => true);

  test('enable loads once and reuses the last successful track', () async {
    await controller.loadIfEnabled();
    expect(api.requests, isEmpty);
    final enabling = controller.setEnabled(true);
    await drain();
    final request = api.requests.single;
    expect(request.path, '/api/danmu/film%2FA%20B/raw');
    expect(api.options, ('GET', false, 16 * 1024 * 1024));
    expect(controller.loading, isTrue);
    await controller.loadIfEnabled();
    expect(request.scope.cancelled, isFalse);
    request.reply.complete(_xml);
    await enabling;
    expect(controller.comments.single.text, 'server');
    await controller.setEnabled(false);
    expect(app.flag('danmakuEnabled'), isFalse);
    await controller.setEnabled(true);
    expect(app.flag('danmakuEnabled'), isTrue);
    expect(api.requests, hasLength(1));
    expect(clients, isEmpty);
  });

  test(
    'failed settings writes never start a load or escape an import',
    () async {
      // Simulate a settings snapshot that cannot be persisted as JSON.
      app.settings['unserializable'] = Object();
      await expectLater(
        controller.setEnabled(true),
        throwsA(isA<PersistenceError>()),
      );
      expect(api.requests, isEmpty);
      await importFromMenu(() async => utf8.encode(_xml));
      expect(controller.error, isA<PersistenceError>());
      expect(app.flag('danmakuEnabled'), isFalse);
      expect(controller.comments.single.text, 'server');
    },
  );

  test(
    'selection alone cannot start a load before the new player is ready',
    () async {
      final enabling = controller.setEnabled(true);
      controller.select(media('next'));
      await enabling;
      expect(app.flag('danmakuEnabled'), isTrue);
      expect(api.requests, isEmpty);
      final loading = controller.loadIfEnabled();
      expect(api.requests.single.path, '/api/danmu/next/raw');
      controller.stop();
      expect(api.requests.single.scope.cancelled, isTrue);
      api.requests.single.reply.complete(_xml);
      await loading;
      expect(controller.comments, isEmpty);
    },
  );

  test('a queued disable suppresses a transient enable', () async {
    final saving = Future.wait([
      controller.setEnabled(true),
      controller.setEnabled(false),
    ]);
    await drain();
    expect(api.requests, isEmpty);
    await saving;
    expect(app.flag('danmakuEnabled'), isFalse);
  });

  for (final stop in [false, true]) {
    final action = stop ? 'stopping playback' : 'a manual search';
    test('$action supersedes a new item waiting for a setting', () async {
      final enabling = controller.setEnabled(true);
      controller.select(media('next'));
      final checking = controller.loadIfEnabled();
      if (stop) {
        controller.stop();
      } else {
        await controller.load(search: true);
        expect(controller.choices.single['id'], '7');
      }
      await Future.wait([checking, enabling]);
      expect(app.flag('danmakuEnabled'), isTrue);
      expect(api.requests, isEmpty);
    });
  }

  test(
    'a pending switch blocks new work without dropping the current track',
    () async {
      final enabling = controller.setEnabled(true);
      canStart = false;
      await enabling;
      expect(api.requests, isEmpty);
      expect(app.flag('danmakuEnabled'), isTrue);
      canStart = true;
      final first = controller.resumeDeferredLoad();
      canStart = false;
      await controller.load(search: true);
      expect(clients, isEmpty);
      api.requests.single.reply.complete(_xml);
      await first;
      canStart = true;
      await controller.loadIfEnabled();
      expect(controller.comments.single.text, 'server');
      expect(api.requests, hasLength(1));
    },
  );

  test('disabling or changing items discards a deferred enable', () async {
    canStart = false;
    await controller.setEnabled(true);
    await controller.setEnabled(false);
    canStart = true;
    await controller.resumeDeferredLoad();
    expect(api.requests, isEmpty);

    canStart = false;
    await controller.setEnabled(true);
    controller.select(media('next'));
    canStart = true;
    await controller.resumeDeferredLoad();
    expect(api.requests, isEmpty);
  });

  test(
    'search bypasses server and preserves the track until a choice succeeds',
    () async {
      final first = controller.load();
      final search = controller.load(search: true);
      expect(api.requests.single.scope.cancelled, isTrue);
      await search;
      expect(calls.single.queryParameters['anime'], 'film/A B');
      expect(trackChanges, 0);
      final choice = controller.choices.single;
      await controller.load(choice: choice);
      expect(clients, hasLength(1));
      expect(trackChanges, 1);
      expect(calls.last.path, '/base/api/v2/comment/7');
      expect(controller.selectedChoice, same(choice));
      expect(controller.comments.single.text, 'server');
      api.requests.single.reply.completeError(const ApiException(404));
      await first;
      expect(controller.error, isNull);

      final reload = controller.load();
      api.requests.last.reply.completeError(const ApiException(404));
      await reload;
      expect(controller.error, isA<ApiException>());
      expect(trackChanges, 1);
      expect(controller.selectedChoice, same(choice));
      expect(controller.comments, hasLength(1));
      final retry = controller.load();
      expect(controller.error, isNull);
      api.requests.last.reply.complete(_xml);
      await retry;
      expect(controller.selectedChoice, isNull);
      expect(trackChanges, 2);
      expect(controller.choices.single, same(choice));
    },
  );

  test(
    'a superseded match cannot start a download or end a newer search',
    () async {
      app.settings['danmakuSource'] = 'api';
      final matching = Completer<String>();
      final searching = Completer<String>();
      respond = (uri) =>
          uri.path.endsWith('/match') ? matching.future : searching.future;
      final old = controller.load();
      final latest = controller.load(search: true);
      expect(clients.first.closed, isTrue);
      matching.complete(_match);
      await old;
      expect(calls, hasLength(2));
      expect(controller.loading, isTrue);
      searching.complete(_search);
      await latest;
      expect(controller.choices.single['episode'], 'Pilot');
      expect(controller.loading, isFalse);
    },
  );

  test(
    'source edits discard automatic results but keep explicit searches',
    () async {
      final raw = controller.load();
      app.settings['danmakuSource'] = 'api';
      api.requests.single.reply.complete(_xml);
      await raw;
      expect(controller.comments, isEmpty);
      final manual = controller.load(search: true);
      app.settings['danmakuSource'] = 'server';
      await manual;
      expect(controller.choices.single['id'], '7');
    },
  );

  test(
    'an unmatched episode searches by series and switching cancels its choice',
    () async {
      app.settings['danmakuSource'] = 'api';
      controller.select(
        MediaItem({
          'Id': 'one',
          'Type': 'Episode',
          'Name': 'Pilot',
          'SeriesName': 'Series',
        }),
      );
      await controller.load();
      expect(calls.single.queryParameters['anime'], 'Series');
      final response = Completer<String>();
      respond = (_) => response.future;
      final pending = controller.load(choice: controller.choices.single);
      controller.select(media('two'));
      expect(clients.last.closed, isTrue);
      expect(controller.choices, isEmpty);
      expect(controller.loading, isFalse);
      response.complete(_xml);
      await pending;
      expect(controller.selectedChoice, isNull);
      expect(controller.comments, isEmpty);
      expect(controller.error, isNull);
    },
  );

  test('HTTP consent follows the full address across episodes', () async {
    app.settings.addAll(_httpSettings);
    var prompts = 0;
    approve = (origin, current) async {
      expect(origin, 'http://127.0.0.1');
      expect(current(), isTrue);
      return ++prompts > 1;
    };
    await controller.load();
    expect(calls, isEmpty);
    expect(controller.error, isA<Cancelled>());
    await controller.load();
    expect(controller.selectedChoice?['id'], '7');
    expect(controller.comments.single.text, 'server');
    controller.select(media('next'));
    await controller.load(search: true);
    expect(prompts, 2);
    app.settings['danmakuApiUrl'] = 'http://127.0.0.1/other';
    await controller.load(search: true);
    expect(prompts, 3);
    expect(calls.last.path, '/other/api/v2/search/episodes');
  });

  test(
    'an address or account change invalidates pending confirmation and match',
    () async {
      app.settings.addAll(_httpSettings);
      final consent = Completer<bool>();
      approve = (_, _) => consent.future;
      final waiting = controller.load();
      app.settings['danmakuApiUrl'] = 'https://example.invalid';
      consent.complete(true);
      await waiting;
      expect(calls, isEmpty);
      expect(controller.error, isNull);
      final match = Completer<String>();
      respond = (_) => match.future;
      final loading = controller.load();
      app.servers = [];
      match.complete(_match);
      await loading;
      expect(calls, hasLength(1));
      expect(controller.loading, isFalse);
      expect(controller.comments, isEmpty);
    },
  );

  test(
    'exit while confirming HTTP cannot approve or send a stale request',
    () async {
      app.settings.addAll(_httpSettings);
      final answer = Completer<bool>();
      late bool Function() current;
      approve = (_, valid) {
        current = valid;
        return answer.future;
      };
      final pending = controller.load();
      expect(current(), isTrue);
      controller.stop();
      expect(current(), isFalse);
      answer.complete(true);
      await pending;
      expect(calls, isEmpty);
      expect(controller.error, isNull);
      expect(controller.loading, isFalse);
    },
  );

  test(
    'a replaced login cannot accept old comments or toggle danmaku',
    () async {
      final pending = controller.load();
      app.servers = [
        Server.fromJson({...fixtureServer.toJson(), 'token': 'replacement'}),
      ];
      api.requests.single.reply.complete(_xml);
      await pending;
      await controller.setEnabled(true);
      expect(controller.comments, isEmpty);
      expect(app.flag('danmakuEnabled'), isFalse);
      expect(api.requests, hasLength(1));
    },
  );

  test(
    'only a successful current import replaces the track and enables it',
    () async {
      final pending = controller.load();
      await importFromMenu(() async => null);
      expect(api.requests.single.scope.cancelled, isFalse);
      await importFromMenu(() async => utf8.encode('{}'));
      expect(api.requests.single.scope.cancelled, isFalse);
      await importFromMenu(() async => utf8.encode(_localJson));
      expect(app.flag('danmakuEnabled'), isTrue);
      expect(api.requests.single.scope.cancelled, isTrue);
      api.requests.single.reply.complete(_xml);
      await pending;
      expect(controller.comments.single.text, 'local');
      expect(controller.selectedChoice, isNull);

      await importFromMenu(() async => utf8.encode('{}'));
      expect(controller.error, isA<FormatException>());
      expect(controller.comments.single.text, 'local');
      await controller.setEnabled(false);
      final picking = importFromMenu(() async => utf8.encode(_xml));
      controller.select(media('other'));
      await picking;
      await controller.importFile(
        () async => utf8.encode(_xml),
        menuCurrent: () => false,
      );
      expect(controller.comments, isEmpty);
      expect(app.flag('danmakuEnabled'), isFalse);
    },
  );

  test('a late automatic load cannot supersede an open picker', () async {
    final enabling = controller.setEnabled(true);
    final picker = Completer<Uint8List?>();
    final importing = importFromMenu(() => picker.future);
    await drain();
    final request = api.requests.single;
    expect(request.scope.cancelled, isFalse);
    picker.complete(utf8.encode(_localJson));
    await importing;
    expect(request.scope.cancelled, isTrue);
    request.reply.complete(_xml);
    await enabling;
    expect(controller.comments.single.text, 'local');
    expect(trackChanges, 1);
  });

  test('a manual reload supersedes an open picker', () async {
    final picker = Completer<Uint8List?>();
    final importing = importFromMenu(() => picker.future);
    final reload = controller.load();
    picker.complete(utf8.encode(_localJson));
    await importing;
    final request = api.requests.single;
    expect(request.scope.cancelled, isFalse);
    expect(app.flag('danmakuEnabled'), isFalse);
    request.reply.complete(_xml);
    await reload;
    expect(controller.comments.single.text, 'server');
  });

  test('the next episode waits for an import to enable danmaku', () async {
    final imported = Completer<String>();
    void switchOnImport() {
      controller.removeListener(switchOnImport);
      imported.complete(controller.comments.single.text);
      controller.select(media('next'));
      unawaited(controller.loadIfEnabled());
    }

    controller.addListener(switchOnImport);
    final importing = importFromMenu(() async => utf8.encode(_localJson));
    expect(await imported.future, 'local');
    expect(app.flag('danmakuEnabled'), isFalse);
    await drain();
    expect(app.flag('danmakuEnabled'), isTrue);
    expect(api.requests.map((request) => request.path), [
      '/api/danmu/next/raw',
    ]);
    api.requests.single.reply.complete(_xml);
    await importing;
    expect(controller.comments.single.text, 'server');
  });

  test('an empty import enables danmaku without a network load', () async {
    await importFromMenu(() async => utf8.encode('<i/>'));
    await controller.resumeDeferredLoad();
    expect(app.flag('danmakuEnabled'), isTrue);
    expect(controller.comments, isEmpty);
    expect(controller.error, isNull);
    expect(api.requests, isEmpty);
  });

  test('a second picker survives the first file finishing its parse', () async {
    final first = importFromMenu(() async => utf8.encode(_xml));
    // Let the first picker return and begin parsing in its isolate.
    await Future<void>.value();
    final picker = Completer<Uint8List?>();
    final second = importFromMenu(() => picker.future);
    await first;
    expect(controller.comments.single.text, 'server');
    picker.complete(utf8.encode('[{"p":"1,1,1","m":"second"}]'));
    await second;
    expect(controller.comments.single.text, 'second');
    expect(controller.error, isNull);
  });

  test('back-to-back selections commit only the newer parse', () async {
    Future<void> pick(String text) => importFromMenu(
      () async => utf8.encode(_xml.replaceFirst('server', text)),
    );
    await Future.wait([pick('first'), pick('second')]);
    expect(controller.comments.single.text, 'second');
    expect(trackChanges, 1);
  });

  String? focusedTitle() {
    final title = FocusManager.instance.primaryFocus?.context
        ?.findAncestorWidgetOfExactType<ListTile>()
        ?.title;
    return title is Text ? title.data : null;
  }

  void expectVisibleFocus(WidgetTester tester, String title) {
    expect(focusedTitle(), title);
    final viewport = tester.getRect(find.byType(DanmakuMenu));
    final row = FocusManager.instance.primaryFocus!.rect;
    expect(row.top, greaterThanOrEqualTo(viewport.top));
    expect(row.bottom, lessThanOrEqualTo(viewport.bottom));
  }

  for (final appleTv in [false, true]) {
    Future<(FocusNode, Future<void> Function(LogicalKeyboardKey))> openMenu(
      WidgetTester tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(960, 540);
      addTearDown(tester.view.reset);
      final launcher = FocusNode();
      addTearDown(launcher.dispose);
      await tester.pumpWidget(
        TvMode(
          enabled: true,
          appleTv: appleTv,
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  autofocus: true,
                  focusNode: launcher,
                  onPressed: () => showPlaybackMenuSheet(
                    context,
                    title: '弹幕来源',
                    options: DanmakuMenu(
                      controller: controller,
                      appleTv: appleTv,
                    ),
                  ),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );
      Future<void> press(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key, platform: appleTv ? 'ios' : 'android');
        await tester.pump();
      }

      await tester.pumpAndSettle();
      await press(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      return (launcher, press);
    }

    testWidgets('live source menu keeps remote focus (Apple TV $appleTv)', (
      tester,
    ) async {
      final (launcher, press) = await openMenu(tester);
      expect(focusedTitle(), '重新获取弹幕');
      expect(find.text('导入 XML 文件'), appleTv ? findsNothing : findsOneWidget);
      await press(LogicalKeyboardKey.select);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      api.requests.single.reply.completeError(const ApiException(404));
      await tester.pumpAndSettle();
      expect(find.textContaining('服务器未提供此视频的弹幕'), findsOneWidget);
      expect(focusedTitle(), '重新获取弹幕');
      await press(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(focusedTitle(), '搜索自定义 API 来源');
      final reply = Completer<String>();
      respond = (_) => reply.future;
      await press(LogicalKeyboardKey.select);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.textContaining('服务器未提供此视频的弹幕'), findsNothing);
      reply.complete(_search);
      await tester.pumpAndSettle();
      expect(focusedTitle(), '搜索自定义 API 来源');
      final refresh = Completer<String>();
      respond = (_) => refresh.future;
      await press(LogicalKeyboardKey.select);
      if (!appleTv) await press(LogicalKeyboardKey.arrowDown);
      await press(LogicalKeyboardKey.arrowDown);
      await tester.pump(const Duration(milliseconds: 300));
      expect(focusedTitle(), 'Pilot');
      final focus = FocusManager.instance.primaryFocus!;
      final extra = List.generate(
        16,
        (i) => '{"episodeId":${i + 8},"episodeTitle":"Extra $i"}',
      ).join(',');
      refresh.complete(
        _search.replaceFirst(_episode, '$extra,$_episode,$_episode'),
      );
      await tester.pumpAndSettle();
      expect(find.text('Pilot'), findsNWidgets(2));
      expect(FocusManager.instance.primaryFocus, same(focus));
      expectVisibleFocus(tester, 'Pilot');
      final download = Completer<String>();
      respond = (_) => download.future;
      await press(LogicalKeyboardKey.select);
      expect(calls.last.path, '/base/api/v2/comment/7');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(launcher.hasPrimaryFocus, isTrue);
      download.completeError(const ApiException(404));
      await tester.pump();
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'removed source focuses a visible neighbour or search (Apple TV $appleTv)',
      (tester) async {
        String results(int start, int count) => _search.replaceFirst(
          _episode,
          List.generate(
            count,
            (i) =>
                '{"episodeId":${start + i},"episodeTitle":"Row ${start + i}"}',
          ).join(','),
        );
        respond = (_) async => results(0, 12);
        await controller.load(search: true);
        final (launcher, press) = await openMenu(tester);
        await press(LogicalKeyboardKey.arrowDown);
        final refresh = Completer<String>();
        respond = (_) => refresh.future;
        await press(LogicalKeyboardKey.select);
        if (!appleTv) await press(LogicalKeyboardKey.arrowDown);
        for (var i = 0; i <= 7; i++) {
          await press(LogicalKeyboardKey.arrowDown);
        }
        await tester.pump(const Duration(milliseconds: 300));
        expectVisibleFocus(tester, 'Row 7');
        refresh.complete(results(20, 10));
        await tester.pumpAndSettle();
        expectVisibleFocus(tester, 'Row 27');

        respond = (_) async => results(30, 3);
        await controller.load(search: true);
        await tester.pumpAndSettle();
        expectVisibleFocus(tester, 'Row 32');

        respond = (_) async => results(0, 0);
        await controller.load(search: true);
        await tester.pumpAndSettle();
        expectVisibleFocus(tester, '搜索自定义 API 来源');
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(launcher.hasPrimaryFocus, isTrue);
      },
    );

    testWidgets(
      'late search does not take focus back from a button (Apple TV $appleTv)',
      (tester) async {
        await controller.load(search: true);
        final (_, press) = await openMenu(tester);
        await press(LogicalKeyboardKey.arrowDown);
        if (!appleTv) await press(LogicalKeyboardKey.arrowDown);
        await press(LogicalKeyboardKey.arrowDown);
        expect(focusedTitle(), 'Pilot');
        final refresh = Completer<String>();
        respond = (_) => refresh.future;
        final loading = controller.load(search: true);
        await tester.pump();
        if (!appleTv) await press(LogicalKeyboardKey.arrowUp);
        await press(LogicalKeyboardKey.arrowUp);
        await press(LogicalKeyboardKey.arrowUp);
        expect(focusedTitle(), '重新获取弹幕');
        refresh.complete('{"animes":[]}');
        await loading;
        await tester.pumpAndSettle();
        expectVisibleFocus(tester, '重新获取弹幕');
      },
    );
  }

  Future<State<PlayerPage>> openPlayer(
    WidgetTester tester,
    AppState state,
    MediaItem second, {
    bool tv = true,
  }) async {
    final first = media('one');
    await tester.pumpWidget(
      AppScope(
        state: state,
        child: TvMode(
          enabled: tv,
          appleTv: true,
          child: MaterialApp(
            home: const SizedBox.shrink(),
            initialRoute: '/player',
            routes: {
              '/player': (_) => PlayerPage(
                server: fixtureServer,
                item: first,
                queue: [first, second],
                discoverRenderers: _Discovery.new,
              ),
            },
          ),
        ),
      ),
    );
    await tester.pump();
    return tester.state(find.byType(PlayerPage));
  }

  void toggleDanmaku(WidgetTester tester) {
    final toggle = find.ancestor(
      of: find.byTooltip('弹幕'),
      matching: find.byType(IconButton),
    );
    tester.widget<IconButton>(toggle).onPressed!();
  }

  Future<void> finish(WidgetTester tester, Future<void> action) async {
    var done = false;
    action.then((_) => done = true);
    for (var i = 0; i < 12 && !done; i++) {
      await tester.runAsync(drain);
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(done, isTrue);
  }

  testWidgets('a renamed server keeps the live danmaku toggle usable', (
    tester,
  ) async {
    final state = FixtureApp(app.preferences, api);
    addTearDown(state.dispose);
    await openPlayer(tester, state, media('two'), tv: false);
    final renamed = Server.fromJson({
      ...fixtureServer.toJson(),
      'name': 'Renamed',
    });
    state.servers = [renamed];
    await state.select(renamed);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byTooltip('弹幕'));
    await tester.pump();
    expect(state.flag('danmakuEnabled'), isTrue);
    expect(api.requests.single.path, '/api/danmu/one/raw');
    api.requests.single.reply.completeError(const ApiException(404));
    await tester.pump();
    await tester.tap(find.byTooltip('弹幕'));
    await tester.pump();
    expect(state.flag('danmakuEnabled'), isFalse);
    expect(api.requests, hasLength(1));
  });

  testWidgets(
    'a late enable after a successful switch loads only the new item',
    (tester) async {
      final state = _DelayedApp(app.preferences, api);
      addTearDown(state.dispose);
      final dynamic page = await openPlayer(tester, state, media('two'));
      page.activity();
      await tester.pump();
      toggleDanmaku(tester);
      await finish(tester, page.adjacent(1));
      expect(page.item.id, 'two');
      expect(page.switching, isFalse);
      expect(state.flag('danmakuEnabled'), isFalse);
      expect(api.requests, isEmpty);
      state.save.complete();
      await tester.pump();
      expect(state.flag('danmakuEnabled'), isTrue);
      expect(api.requests.map((r) => r.path), ['/api/danmu/two/raw']);
      api.requests.single.reply.completeError(const ApiException(404));
      await tester.pump();
      expect(api.requests, hasLength(1));
    },
  );

  testWidgets('return from casting resumes only the deferred danmaku load', (
    tester,
  ) async {
    final state = _DelayedApp(app.preferences, api);
    addTearDown(state.dispose);
    state.settings['autoHideControlsSeconds'] = 0;
    final dynamic page = await openPlayer(
      tester,
      state,
      media('two'),
      tv: false,
    );
    page.session
      ..ready = true
      ..loading = false
      ..error = null
      ..source = {'Id': 'source'};
    page.activity();
    await tester.pumpAndSettle();
    toggleDanmaku(tester);

    Future<void> cast() async {
      await tester.tap(find.byTooltip('DLNA 投屏'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Fixture TV'));
      await tester.pumpAndSettle();
      expect(find.byType(DlnaPlayback), findsOneWidget);
    }

    await cast();
    state.save.complete();
    await tester.pump();
    expect(state.flag('danmakuEnabled'), isTrue);
    expect(api.requests, isEmpty);
    await tester.tap(find.text('返回播放器'));
    await tester.pumpAndSettle();
    expect(find.byType(DlnaPlayback), findsNothing);
    expect(api.requests.map((r) => r.path), ['/api/danmu/one/raw']);
    api.requests.single.reply.completeError(const ApiException(404));
    await tester.pump();
    await cast();
    await tester.tap(find.text('返回播放器'));
    await tester.pumpAndSettle();
    expect(api.requests, hasLength(1));
  });

  for (final cancelTrakt in [false, true]) {
    final outcome = cancelTrakt ? 'Trakt cancellation' : 'switch failure';
    testWidgets(
      'a delayed enable loads the original item once after $outcome',
      (tester) async {
        final fixture = TraktFixture()..seed();
        fixture.playback.add(paused(fixture.now, 70));
        final state = await fixture.app(library: api, enabled: cancelTrakt);
        addTearDown(state.dispose);
        final dynamic page = await openPlayer(
          tester,
          state,
          MediaItem({'Id': 'two'}),
        );
        page.activity();
        await tester.pump();
        // Start the switch before the queued preference write can complete.
        toggleDanmaku(tester);
        final switching = page.adjacent(1) as Future<void>;
        await tester.pump();
        expect(page.switching, isTrue);
        expect(state.flag('danmakuEnabled'), isTrue);
        expect(api.requests, isEmpty);
        if (cancelTrakt) {
          // A display-name edit while the next episode loads replaces the
          // Server object used by Trakt without changing the login.
          final renamed = Server.fromJson({
            ...fixtureServer.toJson(),
            'name': 'Renamed',
          });
          await state.saveServers([renamed]);
          expect(state.trakt.appliesTo(renamed), isTrue);
          api.nextItem.complete(
            movie(id: 'two', seconds: 900, at: fixture.now),
          );
          await advance(tester, Duration.zero);
          expect(find.byType(TraktConflictSheet), findsOneWidget);
          await tester.binding.handlePopRoute();
        } else {
          api.nextItem.completeError(const ApiException(404));
        }
        await tester.pump();
        await switching;
        expect(page.switching, isFalse);
        expect(api.requests.map((r) => r.path), ['/api/danmu/one/raw']);
        api.requests.single.reply.completeError(const ApiException(404));
        await tester.pump();
        if (!cancelTrakt) {
          await page.adjacent(1);
          expect(api.requests, hasLength(1));
        }
      },
    );
  }

  testWidgets(
    'the page retains track injection, clears it on switch and cancels on exit',
    (tester) async {
      app.settings['danmakuEnabled'] = true;
      final dynamic page = await openPlayer(tester, app, media('two'));
      const track = [DanmakuComment(0, 1, 0xffffff, 'injected')];
      page.setState(() => page.comments = track);
      await tester.pump();
      expect(
        tester.widget<DanmakuLayer>(find.byType(DanmakuLayer)).comments,
        same(track),
      );
      final old = api.requests.single;
      await finish(tester, page.adjacent(1));
      expect(old.scope.cancelled, isTrue);
      expect(api.requests.last.path, '/api/danmu/two/raw');
      expect(find.byType(DanmakuLayer), findsNothing);
      old.reply.complete(_xml);
      final leaving = page.exit();
      expect(api.requests.last.scope.cancelled, isTrue);
      api.requests.last.reply.completeError(const ApiException(404));
      await finish(tester, leaving);
      await tester.pumpAndSettle();
      expect(find.byType(PlayerPage), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
