import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/player/episode_list.dart';
import 'package:jellume/player/player_page_menu_sheet.dart';
import 'package:jellume/player/queue.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

MediaItem _episode(int i, {int? season = 2, Json data = const {}}) =>
    MediaItem({
      'Type': 'Episode',
      'Id': 'ep-$i',
      'SeriesId': 'show',
      'Name': 'A very long episode title $i that should remain readable',
      'IndexNumber': i,
      'ParentIndexNumber': ?season,
      'RunTimeTicks': 1230000000,
      ...data,
    });

class _Api extends FixtureApi {
  final pending = Completer<MediaPage>();
  int attempts = 0;

  @override
  Future<MediaPage> queueEpisodes(
    String id,
    int offset,
    RequestScope scope,
  ) async {
    if (++attempts == 1) throw const FormatException('offline');
    return pending.future;
  }
}

Finder _row(int index) => find.byKey(ValueKey('playback-episode-ep-$index'));

bool _focused(Finder row) => find
    .ancestor(
      of: find.byElementPredicate(
        (e) => identical(e, FocusManager.instance.primaryFocus?.context),
      ),
      matching: row,
    )
    .evaluate()
    .isNotEmpty;

Future<void> _show(
  WidgetTester tester,
  PlaybackQueue queue, {
  required ValueChanged<MediaItem> select,
  bool tv = false,
  bool apple = false,
  bool covers = true,
  double textScale = 1,
}) async {
  SharedPreferences.setMockInitialValues({});
  final app = FixtureApp(
    await SharedPreferences.getInstance(),
    queue.api as FixtureApi,
  );
  app.settings['showPreviewImage'] = covers;
  addTearDown(app.dispose);
  await tester.pumpWidget(
    AppScope(
      state: app,
      child: TvMode(
        enabled: tv,
        lightweightRendering: tv && !apple,
        appleTv: apple,
        child: MaterialApp(
          theme: tv
              ? tvTheme(ThemeData.dark(), lightweightRendering: !apple)
              : ThemeData.dark(),
          scrollBehavior: tv ? const TvScrollBehavior() : null,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                autofocus: tv,
                onPressed: () => showPlaybackMenuSheet(
                  context,
                  title: 'Episodes',
                  options: Builder(
                    builder: (sheet) => PlaybackEpisodeList(
                      queue: queue,
                      playing: queue.initial,
                      onSelected: (value) {
                        Navigator.pop(sheet);
                        select(value);
                      },
                    ),
                  ),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('Open'));
  if (queue.loading) {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  } else {
    await tester.pumpAndSettle();
  }
}

void main() {
  test('season projection excludes other shows and seasons without changing playback order', () {
    final current = _episode(4, data: {'SeasonId': 's2'});
    final queue = PlaybackQueue(FixtureApi(), current, [
      _episode(1, season: 1),
      _episode(2, data: {'SeriesId': 'other'}),
      _episode(3, season: null, data: {'ParentId': 's2'}),
      _episode(4, season: null),
      _episode(5),
      _episode(5),
      _episode(6, data: {'SeasonId': 'other-season'}),
      _episode(7, data: {'IsMissing': true}),
      _episode(8, data: {'LocationType': 'Virtual'}),
      _episode(9, data: {'IsVirtualItem': true}),
      media('movie'),
      _episode(10, season: 3),
    ]);
    addTearDown(queue.dispose);
    expect(queue.seasonEpisodes(current).map((e) => e.id), [
      'ep-3',
      'ep-4',
      'ep-5',
    ]);
    expect(queue.seasonEpisodes(media('movie')), isEmpty);
    expect(queue.adjacent(1)?.id, 'ep-5');
    expect(queue.items.length, 12);
    final next = queue.items.last;
    queue.select(next);
    expect(queue.seasonEpisodes(next).single.id, 'ep-10');
  });

  test('a partial episode lookup cannot promote its series to a season', () {
    final first = _episode(1, season: 1, data: {'SeasonId': 's1'});
    final second = _episode(2, data: {'SeasonId': 's2'});
    final third = _episode(3, data: {'SeasonId': 's2'});
    for (final series in [<String, dynamic>{}, {'SeriesId': null}]) {
      final partial = MediaItem({
        'Type': 'Episode',
        'Id': second.id,
        'ParentId': 'show',
        ...series,
      });
      final queue = PlaybackQueue(FixtureApi(), first, [first, second, third]);
      addTearDown(queue.dispose);
      for (final playing in [partial, third, partial]) {
        queue.select(playing);
        expect(queue.seasonEpisodes(playing).map((e) => e.id), ['ep-2', 'ep-3']);
      }
    }
  });

  test(
    'empty playback season fields keep the queue season and current progress',
    () {
      final indexed = _episode(2, data: {'SeasonId': 's2'});
      final queue = PlaybackQueue(FixtureApi(), indexed, [
        _episode(1, data: {'ParentId': 'other-season'}),
        indexed,
        _episode(3, data: {'SeasonId': 's2'}),
      ]);
      addTearDown(queue.dispose);
      for (final empty in [null, '']) {
        final playing = _episode(
          2,
          data: {
            'SeasonId': empty,
            'ParentId': 'show',
            'UserData': {'PlaybackPositionTicks': 123},
          },
        );
        final visible = queue.seasonEpisodes(playing);
        expect(visible.map((e) => e.id), ['ep-2', 'ep-3']);
        expect(visible.first.positionTicks, 123);
        expect(playing.seasonId, isEmpty);
      }
    },
  );

  test(
    'specials, missing season fields and single-episode seasons stay isolated',
    () {
      final current = _episode(2, season: null);
      final queue = PlaybackQueue(FixtureApi(), current, [
        _episode(1, season: 0),
        _episode(2, season: 0),
        _episode(3),
        _episode(4, season: null),
      ]);
      addTearDown(queue.dispose);
      expect(queue.seasonEpisodes(current).map((e) => e.id), ['ep-1', 'ep-2']);
      expect(queue.seasonEpisodes(_episode(4, season: null)).single.id, 'ep-4');
      expect(queue.seasonEpisodes(_episode(8, season: 9)).single.id, 'ep-8');
    },
  );

  for (final size in [const Size(320, 580), const Size(844, 390)]) {
    testWidgets('touch picker uses tagged and untagged covers at $size', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);
      final queue = PlaybackQueue(FixtureApi(), _episode(2), [
        _episode(
          1,
          data: {
            'ImageTags': {'Primary': 'tag-1'},
            'UserData': {'PlayedPercentage': 30},
          },
        ),
        _episode(2),
        _episode(3, season: 3),
      ]);
      addTearDown(queue.dispose);
      MediaItem? chosen;
      await _show(tester, queue, textScale: 1.8, select: (e) => chosen = e);
      expect(find.textContaining('正在播放'), findsOneWidget);
      expect(_row(3), findsNothing);
      final urls = tester
          .widgetList<Artwork>(find.byType(Artwork))
          .map((w) => Uri.parse(w.url!))
          .toList();
      expect(urls.map((u) => u.path), [
        '/proxy/Items/ep-1/Images/Primary',
        '/proxy/Items/ep-2/Images/Primary',
      ]);
      expect(urls.first.queryParameters['tag'], 'tag-1');
      expect(urls.last.queryParameters['tag'], isNull);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      await tester.ensureVisible(_row(1));
      await tester.tap(_row(1));
      await tester.pumpAndSettle();
      expect(chosen?.id, 'ep-1');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'an untagged episode tries its own cover before the series poster',
    (tester) async {
      final episode = _episode(1, data: {'SeriesPrimaryImageTag': 'poster'});
      final queue = PlaybackQueue(FixtureApi(), episode, [episode]);
      addTearDown(queue.dispose);
      await _show(tester, queue, select: (_) {});
      final cover = tester.widget<Artwork>(find.byType(Artwork).first);
      expect(Uri.parse(cover.url!).path, '/proxy/Items/ep-1/Images/Primary');
      final fallback = Uri.parse((cover.fallback! as Artwork).url!);
      expect(fallback.path, '/proxy/Items/show/Images/Primary');
      expect(fallback.queryParameters['tag'], 'poster');
    },
  );

  testWidgets('rotating a long season keeps the same episodes in view', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.reset);
    final queue = PlaybackQueue(FixtureApi(), _episode(600), [
      for (var i = 1; i <= 800; i++) _episode(i),
    ]);
    addTearDown(queue.dispose);
    await _show(tester, queue, select: (_) {});
    expect(_row(600).hitTestable(), findsOneWidget);
    tester.view.physicalSize = const Size(896, 380);
    await tester.pumpAndSettle();
    expect(_row(600).hitTestable(), findsOneWidget);
    final view = tester.widget<ListView>(find.byType(ListView));
    view.controller!.jumpTo(700 * view.itemExtent!);
    await tester.pumpAndSettle();
    expect(_row(702).hitTestable(), findsOneWidget);
    tester.view.physicalSize = const Size(320, 640);
    await tester.pumpAndSettle();
    expect(_row(702).hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('switching accounts hides a late queue result and its covers', (
    tester,
  ) async {
    final api = _Api()..attempts = 1;
    final queue = PlaybackQueue(api, _episode(2), []);
    addTearDown(queue.dispose);
    final pending = queue.load();
    await _show(tester, queue, select: (_) {});
    final app = AppScope.read(tester.element(find.byType(PlaybackEpisodeList)));
    final renamed = Server.fromJson({
      ...fixtureServer.toJson(),
      'name': 'Renamed',
    });
    app.servers = [renamed];
    await app.select(renamed);
    await tester.pump();
    expect(find.text('正在加载剧集列表…'), findsOneWidget);
    final other = Server.fromJson({...fixtureServer.toJson(), 'id': 'other'});
    app.servers = [fixtureServer, other];
    await app.select(other);
    api.pending.complete(MediaPage([_episode(1), _episode(2)], 2));
    await pending;
    await tester.pumpAndSettle();
    expect(find.byType(Artwork), findsNothing);
    expect(_row(2), findsNothing);
    expect(find.text('请先连接服务器'), findsOneWidget);
  });

  for (final apple in [false, true]) {
    testWidgets(
      'remote opens at episode 600, scrolls and selects (apple=$apple)',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = apple
            ? const Size(1920, 1080)
            : const Size(960, 540);
        addTearDown(tester.view.reset);
        final queue = PlaybackQueue(FixtureApi(), _episode(600), [
          for (var i = 1; i <= 800; i++) _episode(i),
        ]);
        addTearDown(queue.dispose);
        MediaItem? chosen;
        await _show(
          tester,
          queue,
          tv: true,
          apple: apple,
          textScale: apple ? 1.42 : 1.12,
          select: (e) => chosen = e,
        );
        expect(_row(1), findsNothing);
        expect(_row(600).hitTestable(), findsOneWidget);
        expect(_focused(_row(600)), isTrue);
        expect(find.byType(Artwork).evaluate().length, inInclusiveRange(3, 20));
        for (var i = 601; i <= 611; i++) {
          await tester.sendKeyEvent(
            LogicalKeyboardKey.arrowDown,
            platform: apple ? 'ios' : 'android',
          );
          await tester.pumpAndSettle();
          expect(_focused(_row(i)), isTrue, reason: 'focus on $i');
          expect(_row(i).hitTestable(), findsOneWidget);
        }
        await tester.sendKeyEvent(
          LogicalKeyboardKey.select,
          platform: apple ? 'ios' : 'android',
        );
        await tester.pumpAndSettle();
        expect(chosen?.id, 'ep-611');
        expect(_focused(find.byType(TextButton)), isTrue);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('retry keeps the drawer open and honors hidden previews', (
    tester,
  ) async {
    final api = _Api();
    final queue = PlaybackQueue(api, _episode(2), []);
    addTearDown(queue.dispose);
    await queue.load();
    await _show(
      tester,
      queue,
      tv: true,
      apple: true,
      covers: false,
      select: (_) {},
    );
    expect(find.text('剧集列表加载失败，点击重试'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    expect(find.text('正在加载剧集列表…'), findsOneWidget);
    api.pending.complete(MediaPage([_episode(1), _episode(2)], 2));
    await tester.pumpAndSettle();
    expect(find.byType(Artwork), findsNothing);
    expect(_focused(_row(2)), isTrue);
    expect(api.attempts, 2);
    expect(tester.takeException(), isNull);
  });
}
