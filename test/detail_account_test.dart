import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/player/player_page.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/detail.dart';
import 'package:jellume/ui/page_visibility.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';
import 'support/player_route.dart';
import 'support/trakt_fixture.dart';
import 'support/trakt_widgets.dart';

const _item = '/Users/u/Items/show';
const _seasons = '/Shows/show/Seasons';
const _episodes = '/Shows/show/Episodes';
const _similar = '/Items/show/Similar';
const _series = {'Id': 'show', 'Type': 'Series', 'Name': 'Series'};
final _other = Server.fromJson({
  ...fixtureServer.toJson(),
  'id': 'other',
  'userId': 'other',
});
final _renamed = Server.fromJson({
  ...fixtureServer.toJson(),
  'name': 'New name',
});
final _movie = movie(id: 'show');

class _DetailApp extends AppState {
  final _DetailApi library;
  Server? lastApiServer;
  _DetailApp(super.preferences, this.library, {super.traktApi});

  @override
  MediaApi api(Server server) {
    lastApiServer = server;
    return library;
  }
}

class _DetailApi extends FixtureApi {
  final paths = <String>[];
  late RequestScope work;
  late Completer<Object?> response;
  Completer<void>? saving;

  @override
  Future<Object?> get(
    String path, {
    Json params = const {},
    RequestScope? scope,
  }) {
    paths.add(path);
    work = scope!;
    if (path == _episodes) {
      return Future.value([
        {'Id': 'e1', 'Type': 'Episode', 'Name': 'Pilot'},
      ]);
    }
    response = Completer<Object?>();
    return response.future;
  }

  @override
  Future<void> favorite(String id, bool value, RequestScope scope) async {
    await super.favorite(id, value, scope);
    await saving?.future;
  }

  @override
  Future<void> played(String id, bool value, RequestScope scope) async {
    calls.add((
      kind: 'played',
      params: {'Id': id, 'value': value},
      scope: scope,
    ));
    await saving?.future;
  }
}

void main() {
  late _DetailApi api;
  late _DetailApp app;
  late NavigatorState navigator;

  Future<void> respond(WidgetTester tester, Object? value) async {
    api.response.complete(value);
    await tester.pumpAndSettle();
  }

  Future<void> openMenu(WidgetTester tester) async {
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
  }

  Future<void> open(
    WidgetTester tester,
    String pending, {
    bool tv = false,
    TraktFixture? trakt,
  }) async {
    if (trakt == null) {
      SharedPreferences.setMockInitialValues({});
    } else {
      trakt.seed();
    }
    api = _DetailApi();
    addTearDown(api.close);
    final preferences = await SharedPreferences.getInstance();
    app = _DetailApp(preferences, api, traktApi: trakt?.api())
      ..servers = [fixtureServer, _other]
      ..activeId = fixtureServer.id
      ..settings['showPreviewImage'] = false
      ..settings['language'] = 'zh-Hans';
    addTearDown(app.dispose);
    if (trakt != null) {
      await app.trakt.load();
      await app.trakt.configure(enabled: true);
    }
    final observer = BrowseRouteObserver();
    addTearDown(observer.dispose);
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: NavigationActivity(
          observer: observer,
          child: TvMode(
            enabled: tv,
            child: MaterialApp(
              navigatorObservers: [observer],
              home: DetailPage(
                server: fixtureServer,
                initial: MediaItem(_series),
              ),
            ),
          ),
        ),
      ),
    );
    navigator = observer.navigator!;
    if (pending != _item) await respond(tester, _series);
    if (pending == _similar) await respond(tester, []);
    expect(api.paths.last, pending);
  }

  Future<void> cover(WidgetTester tester) async {
    navigator.push(MaterialPageRoute(builder: (_) => const SizedBox.shrink()));
    await tester.pumpAndSettle();
    expect(api.work.cancelled, isTrue);
  }

  Future<void> loadMovie(WidgetTester tester) async {
    await respond(tester, _movie.data);
    await respond(tester, []);
    await advance(tester, Duration.zero);
  }

  Future<void> tapPlay(WidgetTester tester, String label) async {
    await tester.tap(find.text(label));
    // Flush HTTP streams without pumping the newly pushed player route.
    for (var i = 0; i < 4 && !navigator.canPop(); i++) {
      await tester.runAsync(drain);
      await tester.idle();
    }
    expect(navigator.canPop(), isTrue);
  }

  Future<void> openShelves(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 1400);
    addTearDown(tester.view.reset);
    await open(tester, _item);
    app.settings['smartContinuation'] = false;
    await respond(tester, {
      ..._series,
      'People': [
        {'Id': 'actor', 'Name': 'Actor'},
      ],
    });
    await respond(tester, [
      {'Id': 's1', 'Type': 'Season', 'Name': 'Season one'},
    ]);
    await respond(tester, [media('Related film').data]);
    expect(api.paths, [_item, _seasons, _episodes, _similar]);
  }

  for (final (path, result) in [
    (_item, {..._series, 'Overview': 'Stale detail'}),
    (
      _seasons,
      [
        {'Id': 's1', 'Type': 'Season', 'Name': 'Stale season'},
      ],
    ),
    (_similar, [media('Stale recommendation').data]),
  ]) {
    for (final fail in [false, true]) {
      testWidgets(
        'switching accounts drops a late ${fail ? 'error' : 'result'} and resumes $path',
        (tester) async {
          await open(tester, path);
          final requested = api.paths.toList();
          await app.select(_other);
          if (fail) {
            api.response.completeError(const FormatException('Stale error'));
          } else {
            api.response.complete(result);
          }
          // Resolve before the account change can rebuild the route.
          await tester.idle();
          await tester.pumpAndSettle();
          expect(find.text('Stale detail'), findsNothing);
          expect(find.text('Stale season'), findsNothing);
          expect(find.byType(MediaCard), findsNothing);
          expect(find.byType(InlineStatus), findsNothing);
          await cover(tester);
          navigator.pop();
          await tester.pumpAndSettle();
          expect(api.paths, requested);

          await app.select(fixtureServer);
          await tester.pumpAndSettle();
          if (path != _similar) {
            expect(api.paths, [...requested, _item]);
            await respond(tester, {..._series, 'Overview': 'Fresh detail'});
            expect(find.text('Fresh detail'), findsOneWidget);
            expect(api.paths.last, _seasons);
            await respond(tester, []);
          }
          expect(api.paths, [
            ...requested,
            if (path != _similar) ...[_item, _seasons],
            _similar,
          ]);
          await respond(tester, [media('Fresh recommendation').data]);
          expect(find.text('Fresh recommendation'), findsOneWidget);
          expect(find.byType(InlineStatus), findsNothing);
        },
      );
    }
  }

  testWidgets('a switch back before the next frame resumes a dropped reply', (
    tester,
  ) async {
    await open(tester, _similar);
    await app.select(_other);
    api.response.complete([media('Stale recommendation').data]);
    await tester.idle();
    await app.select(fixtureServer);
    await tester.pumpAndSettle();
    expect(api.paths, [_item, _seasons, _similar, _similar]);
    expect(find.byType(MediaCard), findsNothing);
    await respond(tester, [media('Fresh recommendation').data]);
    expect(find.text('Fresh recommendation'), findsOneWidget);
  });

  testWidgets('a rejected reply stays pending even before cancellation', (
    tester,
  ) async {
    await open(tester, _similar);
    final replacement = Server.fromJson({
      ...fixtureServer.toJson(),
      'token': 'replacement',
    });
    app.servers = [replacement];
    api.response.completeError(const FormatException('Stale error'));
    await tester.idle();
    expect(api.work.cancelled, isFalse);
    await app.select(replacement);
    await tester.pumpAndSettle();
    expect(find.byType(InlineStatus), findsNothing);
    app.servers = [fixtureServer];
    await app.select(fixtureServer);
    await tester.pumpAndSettle();
    expect(api.paths, [_item, _seasons, _similar, _similar]);
    await respond(tester, []);
  });

  testWidgets('account changes cancel visible work before a reply arrives', (
    tester,
  ) async {
    await open(tester, _seasons);
    await app.select(_other);
    await tester.pump();
    expect(api.work.cancelled, isTrue);
    await respond(tester, []);
    expect(api.paths, [_item, _seasons]);
  });

  testWidgets('retry actions cannot request data for the previous account', (
    tester,
  ) async {
    await open(tester, _seasons);
    api.response.completeError(const FormatException('Seasons failed'));
    await tester.pumpAndSettle();
    expect(api.paths.last, _similar);
    api.response.completeError(const FormatException('Similar failed'));
    await tester.pumpAndSettle();
    final errors = tester
        .widgetList<InlineStatus>(find.byType(InlineStatus))
        .toList();
    expect(errors, hasLength(2));
    await app.select(_other);
    for (final error in errors) {
      error.retry!();
    }
    await tester.pumpAndSettle();
    expect(api.paths, [_item, _seasons, _similar]);
  });

  testWidgets('old detail actions cannot open routes and work after return', (
    tester,
  ) async {
    await openShelves(tester);
    final all = find.widgetWithText(TextButton, '查看全部');
    final actions = tester.widgetList<TextButton>(all).toList();
    expect(actions, hasLength(3));
    final cards = tester.widgetList<MediaCard>(find.byType(MediaCard)).toList();
    expect(cards, hasLength(2));
    await app.select(_other);
    await tester.tap(find.byTooltip('更多操作'));
    expect(navigator.canPop(), isFalse);
    for (final action in actions) {
      action.onPressed!();
      expect(navigator.canPop(), isFalse);
    }
    for (final card in cards) {
      card.onTap();
      expect(navigator.canPop(), isFalse);
    }
    await tester.pumpAndSettle();
    expect(api.paths, [_item, _seasons, _episodes, _similar]);
    expect(api.calls, isEmpty);

    await app.select(fixtureServer);
    await tester.pumpAndSettle();
    await tester.tap(all.first);
    await tester.pumpAndSettle();
    expect(api.paths.last, _episodes);
    expect(tester.widget<MediaCard>(find.byType(MediaCard)).item.id, 'e1');
    navigator.pop();
    await tester.pumpAndSettle();
    await tester.tap(all.last);
    await tester.pump();
    expect(api.paths.last, _similar);
    await respond(tester, [media('Full collection').data]);
    expect(find.text('Full collection'), findsOneWidget);
  });

  testWidgets('the full list checks the login again before its first fetch', (
    tester,
  ) async {
    await openShelves(tester);
    await tester.tap(find.widgetWithText(TextButton, '查看全部').last);
    await app.select(_other);
    await tester.pumpAndSettle();
    expect(api.paths, [_item, _seasons, _episodes, _similar]);
    expect(find.text('操作已取消'), findsOneWidget);
    await app.select(fixtureServer);
    await tester.pump();
    expect(api.paths, [_item, _seasons, _episodes, _similar, _similar]);
    await respond(tester, [media('Full collection').data]);
    expect(find.text('Full collection'), findsOneWidget);
  });

  testWidgets('the people sheet drops stale cards and restores the list', (
    tester,
  ) async {
    await openShelves(tester);
    await tester.tap(find.widgetWithText(TextButton, '查看全部').at(1));
    await tester.pumpAndSettle();
    expect(find.text('全部演职人员'), findsOneWidget);
    final stale = tester.widget<PressableCard>(
      find.widgetWithText(PressableCard, 'Actor').last,
    );
    await app.select(_other);
    stale.onTap();
    await tester.pumpAndSettle();
    expect(api.calls, isEmpty);
    expect(find.text('操作已取消'), findsOneWidget);
    await app.select(fixtureServer);
    await tester.pumpAndSettle();
    stale.onTap();
    await tester.pumpAndSettle();
    expect(api.calls, isEmpty);
    await tester.tap(find.text('Actor').last);
    await tester.pumpAndSettle();
    expect(api.calls.single.params['PersonIds'], 'actor');
  });

  for (final (label, action) in [('收藏', 'favorite'), ('标记为已观看', 'played')]) {
    testWidgets('a stale menu cannot send a $action request', (tester) async {
      await open(tester, _similar);
      await respond(tester, []);
      await openMenu(tester);
      final tile = tester.widget<ListTile>(
        find.widgetWithText(ListTile, label),
      );
      await app.select(_other);
      tile.onTap!();
      await tester.pumpAndSettle();
      expect(api.calls, isEmpty);
      expect(navigator.canPop(), isFalse);
      await app.select(fixtureServer);
      await tester.pumpAndSettle();
      tile.onTap!();
      expect(api.calls, isEmpty);
      await openMenu(tester);
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      expect(api.calls.single.kind, action);
      expect(api.calls.single.params['Id'], 'show');
    });
  }

  testWidgets('switching accounts dismisses only the old menu', (tester) async {
    await open(tester, _similar);
    await respond(tester, []);
    await openMenu(tester);
    final restart = tester.widget<ListTile>(
      find.widgetWithText(ListTile, '从头播放'),
    );
    navigator.push(MaterialPageRoute(builder: (_) => const Text('New page')));
    await tester.pumpAndSettle();
    await app.select(_other);
    restart.onTap!();
    await tester.pumpAndSettle();
    expect(find.text('New page'), findsOneWidget);
    navigator.pop();
    await tester.pumpAndSettle();
    expect(navigator.canPop(), isFalse);
    expect(find.byType(SheetHeader), findsNothing);
  });

  testWidgets('a pending Trakt check locks the selected source', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(760, 1200);
    addTearDown(tester.view.reset);
    final remote = TraktFixture();
    await open(tester, _item, trakt: remote);
    await respond(tester, {
      ..._movie.data,
      'MediaSources': [
        {'Id': 'a', 'Name': 'Source A'},
        {'Id': 'b', 'Name': 'Source B'},
      ],
    });
    await respond(tester, []);
    await advance(tester, Duration.zero);
    final reply = Completer<void>();
    remote.intercept = (request) async {
      if (request.url.path == '/sync/playback') await reply.future;
      return null;
    };
    final card = find.widgetWithText(PressableCard, 'Source B');
    expect(card, findsOneWidget);
    await tester.tap(find.text('播放'));
    await advance(tester, Duration.zero);
    expect(find.text('正在核对进度'), findsOneWidget);
    expect(card, findsNothing);
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, '全部'))
          .onPressed,
      isNull,
    );
    reply.complete();
    for (var i = 0; i < 5 && !navigator.canPop(); i++) {
      await tester.runAsync(drain);
      await tester.idle();
    }
    final player = popPlayerRoute(tester.element(find.byType(DetailPage)));
    expect(player.sourceId, 'a');
    await tester.pumpAndSettle();
    expect(card, findsOneWidget);
  });

  for (final loaded in [false, true]) {
    testWidgets(
      'a rename keeps the Trakt preview and playback plan (loaded=$loaded)',
      (tester) async {
        final remote = TraktFixture();
        remote.playback.add(paused(remote.now, 25));
        await open(tester, _item, trakt: remote);
        if (loaded) await loadMovie(tester);
        await app.saveServers([_renamed, _other]);
        if (!loaded) await loadMovie(tester);
        await advance(tester, Duration.zero);
        expect(api.paths, [_item, _similar]);
        expect(
          remote.requests.where((r) => r.url.path == '/sync/playback'),
          hasLength(loaded ? 2 : 1),
        );
        expect(find.textContaining('Trakt · 已匹配续播进度'), findsOneWidget);
        await tapPlay(tester, '继续 15:00');
        final player = popPlayerRoute(tester.element(find.byType(DetailPage)));
        expect(player.server, same(_renamed));
        expect(player.traktPlan?.position, const Duration(minutes: 15));
        expect(app.trakt.isCurrent(player.traktPlan!), isTrue);
        await tester.pumpAndSettle();
      },
    );
  }

  testWidgets(
    'a rename before the first player frame retires the old Trakt plan',
    (tester) async {
      await open(tester, _item, trakt: TraktFixture());
      await loadMovie(tester);
      await tapPlay(tester, '播放');
      await app.saveServers([_renamed, _other]);
      final player = popPlayerRoute(tester.element(find.byType(DetailPage)));
      expect(player.server, same(_renamed));
      expect(player.traktPlan, isNull);
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'replacing the token before the first player frame blocks playback',
    (tester) async {
      await open(tester, _item);
      await loadMovie(tester);
      await tapPlay(tester, '播放');
      final replacement = Server.fromJson({
        ...fixtureServer.toJson(),
        'token': 'replacement',
      });
      app.servers = [replacement];
      await app.select(replacement);
      await tester.pumpAndSettle();
      expect(find.byType(PlayerPage), findsNothing);
      expect(find.text('操作已取消'), findsOneWidget);
      expect(api.calls, isEmpty);
    },
  );

  testWidgets(
    'marking watched in an open menu after a rename still updates Trakt',
    (tester) async {
      final remote = TraktFixture();
      await open(tester, _item, trakt: remote);
      await loadMovie(tester);
      await openMenu(tester);
      await app.saveServers([_renamed, _other]);
      final saving = api.saving = Completer<void>();
      await tester.tap(find.text('标记为已观看'));
      expect(app.lastApiServer, same(_renamed));
      await app.saveServers([fixtureServer, _other]);
      saving.complete();
      await tester.pumpAndSettle();
      expect(api.calls.single.kind, 'played');
      expect(
        app.itemPatch(fixtureServer, _movie)?['LastPlayedDate'],
        remote.now.toIso8601String(),
      );
    },
  );

  for (final tv in [false, true]) {
    testWidgets(
      'rename keeps the login, switching cancels a pending favorite (tv=$tv)',
      (tester) async {
        await open(tester, _similar, tv: tv);
        app.servers = [_renamed, _other];
        await app.select(_renamed);
        await tester.pump();
        expect(api.work.cancelled, isFalse);
        await respond(tester, []);
        if (tv) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
          await tester.pumpAndSettle();
        }

        Future<void> favorite() async {
          if (tv) {
            await tester.sendKeyEvent(LogicalKeyboardKey.select);
          } else {
            await openMenu(tester);
            await tester.tap(find.text('收藏'));
          }
          await tester.pump();
        }

        final stale = api.saving = Completer<void>();
        await favorite();
        await app.select(_other);
        await tester.pumpAndSettle();
        if (tv) await favorite();
        expect(api.calls.single.scope.cancelled, isTrue);
        await app.select(_renamed);
        await tester.pumpAndSettle();
        api.saving = null;
        await favorite();
        await tester.pumpAndSettle();
        expect(api.calls, hasLength(2));
        stale.complete();
        await tester.pumpAndSettle();
        expect(app.favoriteRevision, 1);
      },
    );
  }

  for (final accepted in [false, true]) {
    testWidgets(
      'closing the sheet keeps a confirmed favorite until the reply (accepted=$accepted)',
      (tester) async {
        await open(tester, _similar);
        await respond(tester, []);
        final item = MediaItem(_series);
        await openMenu(tester);
        await tester.tap(find.text('收藏'));
        await tester.pumpAndSettle();
        expect(app.current(fixtureServer, item).favorite, isTrue);
        await openMenu(tester);
        final pending = api.saving = Completer<void>();
        await tester.tap(find.text('取消收藏'));
        navigator.pop();
        await tester.pumpAndSettle();
        expect(app.current(fixtureServer, item).favorite, isTrue);
        if (accepted) {
          pending.complete();
        } else {
          pending.completeError(const ApiException(403));
        }
        await tester.pumpAndSettle();
        expect(app.current(fixtureServer, item).favorite, !accepted);
        expect(navigator.canPop(), isFalse);
      },
    );
  }

  for (final (action, updated) in [('收藏', '取消收藏'), ('标记为已观看', '标记为未观看')]) {
    testWidgets('an open sheet follows a previous $action reply', (
      tester,
    ) async {
      await open(tester, _similar);
      await respond(tester, []);
      await openMenu(tester);
      final reply = api.saving = Completer<void>();
      await tester.tap(find.text(action));
      navigator.pop();
      await tester.pumpAndSettle();
      await openMenu(tester);
      final old = tester.widget<ListTile>(
        find.widgetWithText(ListTile, action),
      );
      final finger = await tester.startGesture(
        tester.getCenter(find.text(action)),
      );
      await tester.pump(const Duration(milliseconds: 120));
      reply.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      expect(find.widgetWithText(ListTile, updated), findsOneWidget);
      await finger.up();
      await tester.pumpAndSettle();
      expect(api.calls, hasLength(1));
      old.onTap!();
      await tester.pumpAndSettle();
      expect(api.calls, hasLength(1));
      expect(navigator.canPop(), isTrue);
      await tester.tap(find.text(updated));
      await tester.pumpAndSettle();
      expect(api.calls.last.params['value'], isFalse);
    });
  }

  testWidgets('updating an open TV action preserves remote focus', (
    tester,
  ) async {
    await open(tester, _similar, tv: true);
    await respond(tester, []);
    await openMenu(tester);
    FocusNode action(String title) =>
        Focus.of(tester.element(find.text(title)));
    void expectHighlight(String title) {
      final highlight = find.ancestor(
        of: find.text(title),
        matching: find.byType(TvFocusHighlight),
      );
      final decoration = tester.widget<DecoratedBox>(
        find
            .descendant(of: highlight, matching: find.byType(DecoratedBox))
            .first,
      );
      expect((decoration.decoration as BoxDecoration).gradient, isNotNull);
    }

    action('标记为已观看').requestFocus();
    await tester.pumpAndSettle();
    expect(action('标记为已观看').hasFocus, isTrue);
    expectHighlight('标记为已观看');
    app.updateUserData(fixtureServer, MediaItem(_series), {'Played': true});
    await tester.pumpAndSettle();
    expect(action('标记为未观看').hasFocus, isTrue);
    expectHighlight('标记为未观看');
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(api.calls.single.params['value'], isFalse);
  });

  testWidgets('a failed retry cannot vouch for an interrupted write', (
    tester,
  ) async {
    await open(tester, _similar);
    await respond(tester, []);
    final item = MediaItem(_series);
    app.updateUserData(fixtureServer, item, {
      'IsFavorite': true,
      'Played': true,
    });
    await tester.pumpAndSettle();
    await openMenu(tester);
    final first = api.saving = Completer<void>();
    await tester.tap(find.text('取消收藏'));
    navigator.pop();
    await tester.pumpAndSettle();
    await openMenu(tester);
    final retry = api.saving = Completer<void>();
    await tester.tap(find.text('取消收藏'));
    await tester.pump();
    retry.completeError(const ApiException(403));
    await tester.pumpAndSettle();
    first.complete();
    await tester.pumpAndSettle();
    final fresh = item.withUserData({'IsFavorite': false});
    expect(app.current(fixtureServer, fresh).favorite, isFalse);
    expect(app.itemPatch(fixtureServer, item), {'Played': true});
  });

  for (final switchAccount in [false, true]) {
    testWidgets(
      'a closed menu cannot overwrite a newer status (switch=$switchAccount)',
      (tester) async {
        await open(tester, _similar);
        await respond(tester, []);
        final item = MediaItem(_series);
        await openMenu(tester);
        final pending = api.saving = Completer<void>();
        await tester.tap(find.text('收藏'));
        navigator.pop();
        await tester.pumpAndSettle();
        if (switchAccount) {
          await app.select(_other);
          expect(api.calls.single.scope.cancelled, isTrue);
          await app.select(fixtureServer);
        }
        app.updateUserData(fixtureServer, item, {'IsFavorite': false});
        final revision = app.favoriteRevision;
        pending.complete();
        await tester.pumpAndSettle();
        expect(app.current(fixtureServer, item).favorite, isFalse);
        expect(app.favoriteRevision, revision);
      },
    );
  }

  testWidgets(
    'a cancelled removal lets fresh favorites through without losing progress',
    (tester) async {
      await open(tester, _similar);
      await respond(tester, []);
      final item = MediaItem(_series);
      app.updateUserData(fixtureServer, item, {
        'IsFavorite': true,
        'Played': true,
      });
      await tester.pumpAndSettle();
      await openMenu(tester);
      final stale = api.saving = Completer<void>();
      await tester.tap(find.text('取消收藏'));
      expect(api.calls.single.params['value'], isFalse);
      app.updateUserData(fixtureServer, item, {
        'PlaybackPositionTicks': 420000000,
      });
      final history = app.historyRevision(fixtureServer);
      final revision = app.favoriteRevision;
      await app.select(_other);
      expect(api.calls.single.scope.cancelled, isTrue);
      app.updateUserData(_other, item, {'IsFavorite': true});
      await app.select(fixtureServer);
      // The server already removed it. A fresh read can beat the old reply.
      await tester.pumpAndSettle();
      expect(app.favoriteRevision, revision + 2);
      expect(app.itemPatch(fixtureServer, item), {
        'Played': true,
        'PlaybackPositionTicks': 420000000,
      });
      expect(app.historyRevision(fixtureServer), history);
      expect(app.current(_other, item).favorite, isTrue);
      final fresh = item.withUserData({'IsFavorite': false});
      expect(app.current(fixtureServer, fresh).favorite, isFalse);
      await openMenu(tester);
      expect(find.text('收藏'), findsOneWidget);
      stale.complete();
      await tester.pumpAndSettle();
      expect(app.favoriteRevision, revision + 2);
    },
  );

  testWidgets(
    'late cancellation keeps even a same-value favorite written since the tap',
    (tester) async {
      await open(tester, _similar, tv: true);
      await respond(tester, []);
      final item = MediaItem(_series);
      app.updateUserData(fixtureServer, item, {'IsFavorite': true});
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      final stale = api.saving = Completer<void>();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      expect(api.calls.single.params['value'], isFalse);
      app.updateUserData(fixtureServer, item, {'IsFavorite': true});
      final revision = app.favoriteRevision;
      await app.select(_other);
      await app.select(fixtureServer);
      stale.completeError(const Cancelled());
      await tester.pumpAndSettle();
      expect(app.current(fixtureServer, item).favorite, isTrue);
      expect(app.favoriteRevision, revision);
    },
  );

  test('a newer status request owns its field until it completes', () async {
    SharedPreferences.setMockInitialValues({});
    final api = _DetailApi();
    final app = FixtureApp(await SharedPreferences.getInstance(), api);
    addTearDown(api.close);
    addTearDown(app.dispose);
    Future<void> toggle(bool favorite) => app.toggleMediaStatus(
      fixtureServer,
      media('film', favorite: favorite),
      RequestScope(),
      favorite: true,
    );
    final first = api.saving = Completer<void>();
    final stale = toggle(false);
    await Future<void>.delayed(Duration.zero);
    final second = api.saving = Completer<void>();
    final latest = toggle(true);
    expect(api.calls.first.scope.cancelled, isTrue);
    expect(api.calls.last.scope.cancelled, isFalse);
    first.complete();
    await stale;
    expect(app.favoriteRevision, 0);
    second.complete();
    await latest;
    expect(app.favoriteRevision, 1);
    expect(app.itemPatch(fixtureServer, media('film')), {'IsFavorite': false});
  });

  test('only an interrupted write invalidates the watched patch', () async {
    SharedPreferences.setMockInitialValues({});
    final api = _DetailApi();
    final app = FixtureApp(await SharedPreferences.getInstance(), api);
    addTearDown(api.close);
    addTearDown(app.dispose);
    final item = media('film');
    app.updateUserData(fixtureServer, item, {'Played': true});
    final revision = app.historyRevision(fixtureServer);
    Future<void> unwatch(RequestScope scope) =>
        app.toggleMediaStatus(fixtureServer, item, scope, favorite: false);

    await expectLater(
      unwatch(RequestScope()..cancel()),
      throwsA(isA<Cancelled>()),
    );
    expect(api.calls, isEmpty);
    final rejected = api.saving = Completer<void>();
    final failed = unwatch(RequestScope());
    rejected.completeError(const ApiException(403));
    await expectLater(failed, throwsA(isA<ApiException>()));
    expect(app.itemPatch(fixtureServer, item), {'Played': true});
    expect(app.historyRevision(fixtureServer), revision);

    final pending = api.saving = Completer<void>();
    final scope = RequestScope();
    final retry = unwatch(scope);
    scope.cancel();
    await expectLater(retry, throwsA(isA<Cancelled>()));
    expect(app.itemPatch(fixtureServer, item), isNull);
    expect(app.historyRevision(fixtureServer), revision + 1);
    expect(app.favoriteRevision, 0);
    pending.completeError(const Cancelled());
  });

  testWidgets(
    'replacing the account under the same server ID while covered blocks resume',
    (tester) async {
      await open(tester, _similar);
      final stale = api.response;
      await cover(tester);
      app.servers = [
        Server.fromJson({...fixtureServer.toJson(), 'userId': 'replacement'}),
      ];
      navigator.pop();
      await tester.pumpAndSettle();
      stale.completeError(const FormatException('Late error'));
      await tester.pumpAndSettle();
      expect(api.paths, [_item, _seasons, _similar]);
      expect(find.byType(InlineStatus), findsNothing);
    },
  );

  testWidgets(
    'same account resumes the interrupted stage and ignores old work',
    (tester) async {
      await open(tester, _seasons);
      final stale = api.response;
      await cover(tester);
      stale.completeError(const FormatException('Cancelled'));
      await tester.idle();
      navigator.pop();
      await tester.pumpAndSettle();
      expect(api.paths, [_item, _seasons, _item]);
      expect(find.byType(InlineStatus), findsNothing);
      await respond(tester, _series);
      await respond(tester, []);
      final interrupted = api.response;
      await cover(tester);
      navigator.pop();
      await tester.pumpAndSettle();
      expect(api.paths, [_item, _seasons, _item, _seasons, _similar, _similar]);
      interrupted.complete([media('Stale recommendation').data]);
      await tester.pumpAndSettle();
      expect(find.byType(MediaCard), findsNothing);
      await respond(tester, [media('Fresh recommendation').data]);
      expect(find.byType(MediaCard), findsOneWidget);
    },
  );
}
