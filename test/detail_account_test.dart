import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/detail.dart';
import 'package:jellume/ui/page_visibility.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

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

class _DetailApi extends FixtureApi {
  final paths = <String>[];
  late RequestScope work;
  late Completer<Object?> response;
  Completer<void>? savingFavorite;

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
    await savingFavorite?.future;
  }

  @override
  Future<void> played(String id, bool value, RequestScope scope) async {
    calls.add((
      kind: 'played',
      params: {'Id': id, 'value': value},
      scope: scope,
    ));
  }
}

void main() {
  late _DetailApi api;
  late FixtureApp app;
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
  }) async {
    SharedPreferences.setMockInitialValues({});
    api = _DetailApi();
    app = FixtureApp(await SharedPreferences.getInstance(), api)
      ..servers = [fixtureServer, _other];
    addTearDown(app.dispose);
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

  for (final tv in [false, true]) {
    testWidgets(
      'rename keeps the login, switching cancels a pending favorite (tv=$tv)',
      (tester) async {
        await open(tester, _similar, tv: tv);
        final renamed = Server.fromJson({
          ...fixtureServer.toJson(),
          'name': 'New name',
        });
        app.servers = [renamed, _other];
        await app.select(renamed);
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

        final stale = api.savingFavorite = Completer<void>();
        await favorite();
        await app.select(_other);
        await tester.pumpAndSettle();
        if (tv) await favorite();
        expect(api.calls.single.scope.cancelled, isTrue);
        await app.select(renamed);
        await tester.pumpAndSettle();
        api.savingFavorite = null;
        await favorite();
        await tester.pumpAndSettle();
        expect(api.calls, hasLength(2));
        stale.complete();
        await tester.pumpAndSettle();
        expect(app.favoriteRevision, 1);
      },
    );
  }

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
