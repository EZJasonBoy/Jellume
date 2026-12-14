import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/ui/browse.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/detail.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

class _SeriesDetailFixtureApi extends FixtureApi {
  _SeriesDetailFixtureApi(this.series, this.seasonList, this.episodeList);
  final MediaItem series;
  final List<MediaItem> seasonList;
  final List<MediaItem> episodeList;

  @override
  Future<MediaItem> item(String id, RequestScope scope) async => series;

  @override
  Future<MediaPage> seasons(String id, RequestScope scope) async =>
      MediaPage(seasonList, seasonList.length);

  @override
  Future<MediaPage> queueEpisodes(
    String id,
    int offset,
    RequestScope scope,
  ) async {
    scope.check();
    final items = episodeList.where((item) => item.seriesId == id);
    return MediaPage(items.skip(offset).take(100).toList(), items.length);
  }

  @override
  Future<MediaPage> episodes(
    String id,
    String? season,
    int offset,
    RequestScope scope,
  ) async => MediaPage(episodeList, episodeList.length);
}

void main() {
  testWidgets(
    'narrow library keeps selected filters reachable after scrolling',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 720);
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      SharedPreferences.setMockInitialValues({});
      final api = FixtureApi()
        ..onQuery = (_, _) async =>
            MediaPage(List.generate(60, (i) => media('Movie $i')), 60);
      final app = FixtureApp(await SharedPreferences.getInstance(), api);
      addTearDown(app.dispose);
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: MaterialApp(
            home: BrowsePage(
              server: fixtureServer,
              title: 'Library',
              container: library,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('筛选'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('科幻'));
      await tester.tap(find.text('应用筛选'));
      await tester.pumpAndSettle();
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -280));
      await tester.pumpAndSettle();
      expect(find.text('Library').hitTestable(), findsNothing);
      expect(find.text('科幻').hitTestable(), findsOneWidget);
      await tester.tap(find.byTooltip('清除筛选'));
      await tester.pumpAndSettle();
      expect(api.calls.last.params.containsKey('Genres'), isFalse);
      expect(find.text('筛选').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testCollapsingHeader('电影', libraryPage: true);
  testCollapsingHeader('最新电影', latest: true);
  testCollapsingHeader('类似作品', itemCount: 18);
  testCollapsingHeader('继续观看', itemCount: 4);

  for (final useContainer in [false, true]) {
    testWidgets(
      'mobile season episode browse uses single-column landscape rows (container=$useContainer)',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.reset);
        SharedPreferences.setMockInitialValues({});
        final episodes = List.generate(
          6,
          (i) => MediaItem({
            'Id': 'ep-$i',
            'Name': '第 ${i + 1} 集标题',
            'Type': 'Episode',
            'SeriesId': 'series-1',
            'SeriesName': '合成剧集',
            'ParentIndexNumber': 1,
            'IndexNumber': i + 1,
            'RunTimeTicks': 23 * 60 * 10000000,
            'ImageTags': {'Primary': 'still-$i'},
            'ParentBackdropItemId': 'series-1',
            'UserData': {'Played': i == 0},
          }),
        );
        final api = FixtureApi()
          ..onQuery = (_, _) async => MediaPage(episodes, episodes.length);
        final app = FixtureApp(await SharedPreferences.getInstance(), api);
        addTearDown(app.dispose);
        final season = MediaItem({
          'Id': 'season-1',
          'Name': '第 1 季',
          'Type': 'Season',
        });
        await tester.pumpWidget(
          AppScope(
            state: app,
            child: MaterialApp(
              home: BrowsePage(
                server: fixtureServer,
                title: '合成剧集 · 第 1 季',
                container: useContainer ? season : null,
                fetch: useContainer ? null : (_, scope) => api.query({}, scope),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final cards = find.byType(MediaCard);
        expect(cards, findsAtLeastNWidgets(2));
        final first = tester.widget<MediaCard>(cards.at(0));
        final second = tester.widget<MediaCard>(cards.at(1));
        expect(first.horizontal, isTrue);
        expect(first.landscape, isTrue);
        expect(first.showEpisodeSeason, isTrue);
        expect(second.horizontal, isTrue);
        expect(second.landscape, isTrue);
        expect(second.showEpisodeSeason, isTrue);

        final firstRect = tester.getRect(cards.at(0));
        final secondRect = tester.getRect(cards.at(1));
        expect(secondRect.left, closeTo(firstRect.left, .01));
        expect(secondRect.right, closeTo(firstRect.right, .01));
        expect(secondRect.top, greaterThan(firstRect.bottom));
        expect(firstRect.width, closeTo(390 - 36, .01));

        final aspect = tester.widget<AspectRatio>(
          find.descendant(of: cards.at(0), matching: find.byType(AspectRatio)),
        );
        expect(aspect.aspectRatio, closeTo(16 / 9, .001));
        expect(find.text('第 1 集标题'), findsOneWidget);
        expect(find.text('合成剧集 · 第1季第1集 · 23 分钟'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'series detail and full season list use the same episode still cover',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final series = MediaItem({
        'Id': 'series-1',
        'Name': '合成剧集',
        'Type': 'Series',
        'BackdropImageTags': ['series-backdrop'],
      });
      final seasons = [
        MediaItem({'Id': 'season-1', 'Name': '第 1 季', 'Type': 'Season'}),
      ];
      final episodes = [
        MediaItem({
          'Id': 'ep-1',
          'Name': '第一集',
          'Type': 'Episode',
          'SeriesId': 'series-1',
          'SeriesName': '合成剧集',
          'ParentIndexNumber': 1,
          'IndexNumber': 1,
          'ImageTags': {'Primary': 'still-1'},
          'ParentBackdropItemId': 'series-1',
        }),
        MediaItem({
          'Id': 'ep-2',
          'Name': '第二集',
          'Type': 'Episode',
          'SeriesId': 'series-1',
          'SeriesName': '合成剧集',
          'ParentIndexNumber': 1,
          'IndexNumber': 2,
          'ImageTags': {'Primary': 'still-2'},
          'ParentBackdropItemId': 'series-1',
        }),
      ];
      final api = _SeriesDetailFixtureApi(series, seasons, episodes);
      final app = FixtureApp(await SharedPreferences.getInstance(), api)
        ..settings['showPreviewImage'] = true;
      addTearDown(app.dispose);
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: MaterialApp(
            home: DetailPage(server: fixtureServer, initial: series),
          ),
        ),
      );
      await tester.pumpAndSettle();

      String? cardArtworkUrl(String episodeId) {
        final card = find.byWidgetPredicate(
          (w) => w is MediaCard && w.item.id == episodeId,
        );
        final art = tester.widget<Artwork>(
          find.descendant(of: card, matching: find.byType(Artwork)).first,
        );
        return art.url;
      }

      final outerEp1 = cardArtworkUrl('ep-1');
      final outerEp2 = cardArtworkUrl('ep-2');
      expect(outerEp1, api.image('ep-1', 'Primary', tag: 'still-1'));
      expect(outerEp2, api.image('ep-2', 'Primary', tag: 'still-2'));

      await tester.tap(find.text('查看全部'));
      await tester.pumpAndSettle();

      expect(cardArtworkUrl('ep-1'), outerEp1);
      expect(cardArtworkUrl('ep-2'), outerEp2);
      expect(tester.takeException(), isNull);
    },
  );
}

void testCollapsingHeader(
  String title, {
  bool libraryPage = false,
  bool latest = false,
  int itemCount = 100,
}) {
  testWidgets('$title header fades and buttons stay pinned', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(375, 810);
    tester.view.padding = const FakeViewPadding(top: 24);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final api = FixtureApi()
      ..onQuery = (_, _) async => MediaPage(
        List.generate(itemCount, (i) => media('Movie $i')),
        itemCount,
      );
    final app = FixtureApp(await SharedPreferences.getInstance(), api);
    addTearDown(app.dispose);
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => BrowsePage(
                    server: fixtureServer,
                    title: title,
                    container: libraryPage ? library : null,
                    libraryRoot: libraryPage,
                    isLatest: latest,
                    fetch: libraryPage
                        ? null
                        : (_, scope) => api.query({}, scope),
                  ),
                ),
              ),
              child: const Text('Open library'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open library'));
    await tester.pumpAndSettle();

    final grid = find.byType(CustomScrollView);
    final back = find.byType(GlassBackButton);
    final position = tester.getTopLeft(back);
    final refresh = find.byTooltip('刷新');
    final refreshPosition = tester.getTopLeft(refresh);
    final viewport = tester.getRect(grid);
    final controller = tester.widget<CustomScrollView>(grid).controller!;
    final heading = find.byType(GlassHeaderTitle);
    final count = find.text('$itemCount 项').hitTestable();
    final firstCard = find.byType(MediaCard).first;
    final headingTop = tester.getTopLeft(heading).dy;
    final cardTop = tester.getTopLeft(firstCard).dy;
    expect(tester.getSize(refresh), tester.getSize(back));
    expect(
      find.byType(GlassNavigationButton),
      findsNWidgets(libraryPage ? 3 : 2),
    );
    expect(viewport.top, latest ? 0 : 24);
    expect(count, findsOneWidget);

    // Holding the drag halfway must hold the fade there too. The first card
    // moves exactly the scroll distance and the title stays at its origin.
    final drag = await tester.startGesture(tester.getCenter(grid));
    await drag.moveBy(const Offset(0, -24));
    await drag.moveBy(const Offset(0, -24));
    await tester.pump();
    final partial = controller.offset;
    expect(partial, inExclusiveRange(0, 60));
    expect(tester.getTopLeft(heading).dy, closeTo(headingTop, .01));
    expect(tester.getTopLeft(firstCard).dy, closeTo(cardTop - partial, .01));
    final mask = tester.widget<ShaderMask>(
      find.ancestor(of: heading, matching: find.byType(ShaderMask)).first,
    );
    expect(mask.blendMode, BlendMode.dstIn);
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.getTopLeft(firstCard).dy, closeTo(cardTop - partial, .01));
    await drag.up();
    await tester.pumpAndSettle();
    expect(find.text(title).hitTestable(), findsOneWidget);

    await tester.drag(grid, const Offset(0, -280));
    await tester.pumpAndSettle();
    expect(find.text(title).hitTestable(), findsNothing);
    expect(count, findsNothing);
    expect(tester.getRect(grid), viewport);
    expect(tester.getTopLeft(back), position);
    expect(tester.getTopLeft(refresh), refreshPosition);
    expect(viewport.contains(tester.getCenter(back)), isTrue);
    expect(viewport.contains(tester.getCenter(refresh)), isTrue);

    // Reverse in the space between the buttons. Changing direction alone
    // should not pop the header back into view deep in a collection.
    final gap = Offset(viewport.center.dx, tester.getCenter(back).dy);
    final offset = controller.offset;
    final reverse = await tester.startGesture(gap);
    await reverse.moveBy(const Offset(0, 24));
    await reverse.moveBy(const Offset(0, 16));
    await tester.pump();
    expect(controller.offset, lessThan(offset));
    if (itemCount > 4) expect(find.text(title).hitTestable(), findsNothing);
    await reverse.moveBy(Offset(0, controller.offset));
    await reverse.up();
    await tester.pumpAndSettle();
    expect(find.text(title).hitTestable(), findsOneWidget);
    expect(count, findsOneWidget);
    expect(tester.getTopLeft(firstCard).dy, closeTo(cardTop, .01));

    await tester.drag(grid, const Offset(0, -160));
    await tester.pumpAndSettle();
    final queries = api.calls.where((c) => c.kind == 'query').length;
    await tester.tap(refresh);
    await tester.pumpAndSettle();
    expect(api.calls.where((c) => c.kind == 'query').length, queries + 1);
    expect(find.text(title).hitTestable(), findsNothing);
    await tester.tap(back);
    await tester.pumpAndSettle();
    expect(find.text('Open library'), findsOneWidget);
  });
}
