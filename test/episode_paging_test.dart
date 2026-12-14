import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/detail.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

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
  await tester.pumpWidget(
    AppScope(
      state: app,
      child: TvMode(
        enabled: tv,
        appleTv: apple,
        child: MaterialApp(
          theme: tv ? tvTheme(ThemeData.dark()) : null,
          home: DetailPage(server: fixtureServer, initial: api.series),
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
  testWidgets('slow index does not block browsing or change shelf offset', (
    tester,
  ) async {
    final api = await _open(tester, hold: true);
    expect(api.pages, [0]);
    await end(tester);
    expect(api.pages, [0, 24]);
    final scroll = tester.widget<ListView>(shelf()).controller!;
    final position = scroll.offset;
    api.holdIndex!.complete();
    await tester.pumpAndSettle();
    expect(scroll.offset, position);
    expect(find.text('S01E600 · 00:10'), findsOneWidget);
    expect(api.indexPages, List.generate(8, (i) => 100 * i));
  });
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
