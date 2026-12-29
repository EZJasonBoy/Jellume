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
import 'support/player_route.dart';

class _LongSeries extends FixtureApi {
  final series = MediaItem({'Id': 'show', 'Type': 'Series', 'Name': 'Series'});
  final paths = <String>[];
  final requests = <Json>[];
  final pages = <int>[];
  final indexPages = <int>[];
  bool fail = false;
  Completer<Object?>? pending;
  RequestScope? lastScope;
  Completer<void>? holdIndex;
  List<Json>? index;

  void finishIndexAt(int season, int episode) {
    index = [
      {
        'Id': 's$season-$episode',
        'SeriesId': 'show',
        'Type': 'Episode',
        'ParentIndexNumber': season,
        'IndexNumber': episode,
      },
    ];
    holdIndex!.complete();
  }

  @override
  Future<Object?> get(
    String path, {
    Json params = const {},
    RequestScope? scope,
  }) async {
    paths.add(path);
    if (path.endsWith('/s1-24')) {
      return {'Id': 's1-24', 'Name': 'Episode 24', 'Type': 'Episode'};
    }
    if (path.endsWith('/show')) return series.data;
    if (path.endsWith('/Similar')) return [];
    if (path.endsWith('/Seasons')) {
      return [
        for (final i in [1, 2])
          {
            'Id': 's$i',
            'Name': 'Season $i',
            'Type': 'Season',
            'IndexNumber': i,
          },
      ];
    }
    final offset = params['StartIndex'] as int;
    final limit = params['Limit'] as int;
    final season = params['SeasonId'];
    if (season == null) {
      indexPages.add(offset);
      await holdIndex?.future;
      if (index != null) return index;
    } else {
      pages.add(offset);
      requests.add(params);
      lastScope = scope;
      if (offset > 0 && fail) throw TimeoutException('synthetic');
      if (offset > 0 && pending != null) return pending!.future;
    }
    return {
      'TotalRecordCount': 800,
      'Items': [
        for (var i = offset + 1; i <= offset + limit && i <= 800; i++)
          {
            'Id': '${season ?? 's1'}-$i',
            'Type': 'Episode',
            'Name': 'Episode $i',
            'SeriesId': 'show',
            'SeasonId': season ?? 's1',
            'ParentIndexNumber': 1,
            'IndexNumber': i,
            if (i == 600)
              'UserData': {
                'PlaybackPositionTicks': 100000000,
                'LastPlayedDate': '2026-01-01',
              },
          },
      ],
    };
  }
}

Future<_LongSeries> _open(
  WidgetTester tester, {
  bool tv = false,
  bool apple = false,
  bool hold = false,
}) async {
  SharedPreferences.setMockInitialValues({});
  final api = _LongSeries();
  if (hold) api.holdIndex = Completer<void>();
  final app = FixtureApp(await SharedPreferences.getInstance(), api);
  addTearDown(app.dispose);
  final observer = BrowseRouteObserver();
  addTearDown(observer.dispose);
  await tester.pumpWidget(
    AppScope(
      state: app,
      child: TvMode(
        enabled: tv,
        appleTv: apple,
        child: NavigationActivity(
          observer: observer,
          child: MaterialApp(
            navigatorObservers: [observer],
            theme: tv ? tvTheme(ThemeData.dark()) : null,
            home: DetailPage(server: fixtureServer, initial: api.series),
          ),
        ),
      ),
    ),
  );
  for (var i = 0; i < 80 && shelf().evaluate().isEmpty; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  await tester.pumpAndSettle();
  return api;
}

Finder shelf() => find.byWidgetPredicate(
  (w) => w is ListView && w.scrollDirection == Axis.horizontal,
);
Future<void> end(WidgetTester tester) async {
  final scroll = tester.widget<ListView>(shelf()).controller!;
  scroll.jumpTo(scroll.position.maxScrollExtent);
  await tester.pumpAndSettle();
}

void remotePaging(bool apple) {
  testWidgets('remote crosses page boundary (apple=$apple)', (tester) async {
    final api = await _open(tester, tv: true, apple: apple);
    expect(api.pages, [0], reason: api.paths.toString());
    expect(api.paths, contains('/Shows/show/Episodes'));
    expect(api.requests.single['Limit'], 24);
    expect(api.requests.single['Fields'], isNot(contains('MediaStreams')));
    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle();
    }

    await press(LogicalKeyboardKey.arrowDown);
    await press(LogicalKeyboardKey.arrowDown);
    String? focused() => FocusManager.instance.primaryFocus?.context
        ?.findAncestorWidgetOfExactType<MediaCard>()
        ?.item
        .id;
    expect(focused(), 's1-1');
    for (var i = 0; i < 24; i++) {
      await press(LogicalKeyboardKey.arrowRight);
    }
    expect(focused(), 's1-25');
    expect(api.pages, [0, 24]);
    await press(LogicalKeyboardKey.arrowLeft);
    expect(focused(), 's1-24');
    await press(apple ? LogicalKeyboardKey.enter : LogicalKeyboardKey.select);
    expect(shelf(), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(focused(), 's1-24');
  });
}

void main() {
  for (final apple in [false, true]) {
    remotePaging(apple);
  }
  testWidgets('full season fetches its own pages on scroll', (tester) async {
    final api = await _open(tester);
    final all = find.text('查看全部');
    await tester.ensureVisible(all);
    await tester.tap(all);
    await tester.pumpAndSettle();
    expect(api.pages, [0, 0]);
    final scroll = tester.state<ScrollableState>(find.byType(Scrollable).first);
    scroll.position.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(api.pages, [0, 0, 24]);
  });
  testWidgets('show all uses the season still on screen before a rebuild', (
    tester,
  ) async {
    final api = await _open(tester, hold: true);
    final all = find.widgetWithText(TextButton, '查看全部');
    await tester.ensureVisible(all);
    await tester.pumpAndSettle();
    api.finishIndexAt(2, 5);
    await tester.idle();
    expect(api.requests.last['SeasonId'], 's2');
    final picker = tester.widget<GlassPicker<String>>(
      find.byType(GlassPicker<String>),
    );
    expect(picker.value, 's1');
    await tester.tap(all);
    await tester.pumpAndSettle();
    expect(api.requests.map((r) => r['SeasonId']), ['s1', 's2', 's1']);
    expect(find.text('Series · Season 1'), findsOneWidget);
  });
  testWidgets('slow index does not block browsing or change shelf offset', (
    tester,
  ) async {
    final api = await _open(tester, hold: true);
    expect(api.pages, [0]);
    final play = find.widgetWithText(GlassActionButton, '播放');
    final headerAction = tester.widget<GlassActionButton>(play);
    await end(tester);
    expect(api.pages, [0, 24]);
    expect(tester.widget<GlassActionButton>(play), same(headerAction));
    final scroll = tester.widget<ListView>(shelf()).controller!;
    final position = scroll.offset;
    api.holdIndex!.complete();
    await tester.pumpAndSettle();
    expect(scroll.offset, position);
    expect(find.text('S01E600 · 00:10'), findsOneWidget);
    expect(api.indexPages, List.generate(8, (i) => 100 * i));
  });
  testWidgets('a covered shelf keeps its pages while only the index restarts', (
    tester,
  ) async {
    final api = await _open(tester, hold: true);
    await end(tester);
    final scroll = tester.widget<ListView>(shelf()).controller!;
    final offset = scroll.offset;
    final navigator = Navigator.of(tester.element(shelf()));
    navigator.push(MaterialPageRoute(builder: (_) => const SizedBox.shrink()));
    await tester.pumpAndSettle();
    final stale = api.holdIndex!;
    api.holdIndex = Completer<void>();
    navigator.pop();
    await tester.pumpAndSettle();
    stale.complete();
    await tester.pumpAndSettle();
    expect(find.text('S01E600 · 00:10'), findsNothing);
    api.holdIndex!.complete();
    await tester.pumpAndSettle();
    expect(find.text('S01E600 · 00:10'), findsOneWidget);
    expect(api.pages, [0, 24]);
    expect(tester.widget<ListView>(shelf()).controller, same(scroll));
    expect(scroll.offset, offset);
  });
  testWidgets('disposing detail cancels both the index and an append', (
    tester,
  ) async {
    final api = await _open(tester, hold: true);
    api.pending = Completer<Object?>();
    await end(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(api.lastScope!.cancelled, isTrue);
    api.pending!.completeError(TimeoutException('late page'));
    api.holdIndex!.complete();
    await tester.pumpAndSettle();
    expect(api.indexPages, [0]);
    expect(api.pages, [0, 24]);
    expect(tester.takeException(), isNull);
  });
  testWidgets('a late match scrolls the untouched strip to its episode', (
    tester,
  ) async {
    final api = await _open(tester, hold: true);
    final scroll = tester.widget<ListView>(shelf()).controller!;
    expect(scroll.offset, 0);
    api.finishIndexAt(1, 6);
    await tester.pumpAndSettle();
    expect(scroll.offset, 5 * (235 + 12));
    expect(find.text('播放 S01E06'), findsOneWidget);
    expect(api.pages, [0]);
  });
  testWidgets(
    'TV focus locks the shelf while a different season becomes playable',
    (tester) async {
      final api = await _open(tester, tv: true, hold: true);
      for (var i = 0; i < 2; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
      }
      final focus = FocusManager.instance.primaryFocus!;
      expect(
        focus.context!.findAncestorWidgetOfExactType<MediaCard>()!.item.id,
        's1-1',
      );
      api.finishIndexAt(2, 5);
      await tester.pumpAndSettle();
      expect(focus.hasPrimaryFocus, isTrue);
      expect(api.pages, [0]);
      final play = find.widgetWithText(GlassActionButton, '播放 S02E05');
      for (var i = 0; i < 2; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pumpAndSettle();
      }
      expect(
        tester.widget<GlassActionButton>(play).focusNode!.hasFocus,
        isTrue,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      final player = popPlayerRoute(tester.element(play));
      expect(player.item.id, 's2-5');
      expect(player.queue.single.id, 's2-5');
      await tester.pumpAndSettle();
    },
  );
  for (final move in [false, true]) {
    testWidgets(
      'restart restores focus after a slow refresh unless moved (move=$move)',
      (tester) async {
        final api = await _open(tester, tv: true);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        final restart = find.widgetWithText(GlassActionButton, '从头观看');
        final trigger = tester.element(restart);
        final app = AppScope.read(trigger);
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        api.holdIndex = Completer<void>();
        app.updateUserData(fixtureServer, MediaItem({'Id': 's1-600'}), {
          'PlaybackPositionTicks': 200000000,
        });
        expect(popPlayerRoute(trigger).restart, isTrue);
        await tester.pumpAndSettle();
        expect(restart, findsNothing);
        if (move) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
          await tester.pumpAndSettle();
        }
        api.holdIndex!.complete();
        await tester.pumpAndSettle();
        expect(restart, findsOneWidget);
        if (move) {
          final focus = FocusManager.instance.primaryFocus!;
          expect(
            focus.context!.findAncestorWidgetOfExactType<GlassPicker<String>>(),
            isNotNull,
          );
        } else {
          expect(
            tester.widget<GlassActionButton>(restart).focusNode!.hasFocus,
            isTrue,
          );
        }
      },
    );
  }
  testWidgets('retry preserves shelf, season change discards late page', (
    tester,
  ) async {
    final api = await _open(tester);
    api.fail = true;
    await end(tester);
    expect(api.pages, [0, 24]);
    expect(shelf(), findsOneWidget);
    api.fail = false;
    tester.widget<InlineStatus>(find.byType(InlineStatus)).retry!();
    await tester.pumpAndSettle();
    expect(api.pages, [0, 24, 24]);
    api.pending = Completer<Object?>();
    await end(tester);
    final old = api.lastScope!;
    tester
        .widget<GlassPicker<String>>(find.byType(GlassPicker<String>))
        .onChanged('s2');
    expect(old.cancelled, true);
    api.pending!.complete([
      {'Id': 'stale', 'Type': 'Episode'},
    ]);
    await tester.pumpAndSettle();
    expect(api.pages, [0, 24, 24, 48, 0]);
    expect(tester.widget<ListView>(shelf()).semanticChildCount, 24);
    expect(
      find.byWidgetPredicate((w) => w is MediaCard && w.item.id == 's2-1'),
      findsOneWidget,
    );
  });
}
