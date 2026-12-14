import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/continuation.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/l10n/strings.dart';
import 'package:jellume/player/next_episode_card.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/detail.dart';
import 'package:jellume/ui/home.dart';
import 'package:jellume/ui/page_visibility.dart';
import 'package:jellume/ui/theme.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';
import 'support/player_route.dart';

MediaItem episode(
  int season,
  int number, {
  String series = 'show',
  Json? data,
}) => MediaItem({
  'Id': '$series-$season-$number',
  'Type': 'Episode',
  'SeriesId': series,
  'SeasonId': 'season-$season',
  'Name': 'Episode $number',
  'ParentIndexNumber': season,
  'IndexNumber': number,
  'UserData': ?data,
});

class _Api extends FixtureApi {
  final series = MediaItem({'Id': 'show', 'Name': 'Series', 'Type': 'Series'});
  final all = [
    episode(0, 1),
    episode(
      1,
      1,
      data: {
        'LastPlayedDate': '2026-01-01',
        'PlaybackPositionTicks': 100000000,
      },
    ),
    for (var i = 1; i <= 7; i++) episode(3, i),
    episode(4, 1),
  ];
  String? selected;
  int requests = 0;
  Completer<MediaPage>? pending;
  RequestScope? requested;
  @override
  Future<MediaItem> item(String id, RequestScope scope) async => series;
  @override
  Future<MediaPage> seasons(String id, RequestScope scope) async => MediaPage([
    for (final i in [0, 1, 3, 4])
      MediaItem({
        'Id': 'season-$i',
        'Type': 'Season',
        'Name': 'Season $i',
        'IndexNumber': i,
      }),
  ], 4);

  @override
  Future<MediaPage> queueEpisodes(
    String id,
    int offset,
    RequestScope scope,
  ) async {
    requests++;
    requested = scope;
    if (pending != null) return pending!.future;
    return MediaPage(all.skip(offset).take(5).toList(), all.length);
  }

  @override
  Future<MediaPage> episodes(
    String id,
    String? season,
    int offset,
    RequestScope scope,
  ) async {
    selected = season;
    final items = all.where((e) => e.data['SeasonId'] == season).toList();
    return MediaPage(items, items.length);
  }

  @override
  Future<MediaPage> similar(
    String id,
    RequestScope scope, {
    int? limit,
  }) async => MediaPage([], 0);
}

Json patch(bool completed) => playbackHistoryPatch(
  position: const Duration(minutes: 23, seconds: 15),
  duration: const Duration(minutes: 30),
  completed: completed,
  watchedAt: DateTime.utc(2026, 2, 1),
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test('next is the nearest regular episode in this series only', () {
    final items = [
      episode(0, 4),
      episode(3, 1),
      episode(2, 1, series: 'other'),
      episode(2, 3),
      episode(2, 2),
      episode(2, 0),
    ];
    expect(nextEpisode(items, episode(1, 10))?.episodeCode, 'S02E02');
    expect(nextEpisode(items, episode(2, 2))?.episodeCode, 'S02E03');
    expect(nextEpisode(items, episode(3, 1)), isNull);
    expect(nextEpisode(items, episode(0, 4)), isNull);
  });

  test('offline stop supersedes old local and server progress, then completion advances across seasons', () async {
    final api = _Api();
    final app = FixtureApp(await SharedPreferences.getInstance(), api);
    addTearDown(app.dispose);
    final watched = episode(3, 7);
    MediaItem? target() =>
        continuationTarget(api.all.map((i) => app.current(fixtureServer, i)));
    app.updateUserData(fixtureServer, watched, patch(false));
    expect(target()?.episodeCode, 'S03E07');
    expect(target()?.positionTicks, 13950000000);
    expect(target()?.played, false);
    expect(target()?.userData['LastPlayedDate'], '2026-02-01T00:00:00.000Z');
    app.updateUserData(fixtureServer, watched, patch(true));
    expect(app.current(fixtureServer, watched).played, true);
    expect(app.current(fixtureServer, watched).positionTicks, 0);
    expect(target()?.episodeCode, 'S04E01');
  });

  for (final (screen, width, scale, locale) in [
    (369.0, 369.0, 1.0, AppStrings.source.locale),
    (820.0, 369.0, 1.0, AppStrings.source.locale),
    (320.0, 320.0, 1.0, AppStrings.source.locale),
    for (final language in appSupportedLocales) (320.0, 320.0, 2.0, language),
    (820.0, 820.0, 1.0, AppStrings.source.locale),
  ]) {
    testWidgets('resume layout at $width on $screen, scale $scale, $locale', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(screen, 1000);
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final api = _Api();
      final app = FixtureApp(await SharedPreferences.getInstance(), api);
      addTearDown(app.dispose);
      final long = width == 320;
      app.updateUserData(fixtureServer, episode(3, 6), {
        ...patch(false),
        if (long) 'PlaybackPositionTicks': 452960000000,
      });
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: MaterialApp(
            locale: locale,
            supportedLocales: appSupportedLocales,
            localizationsDelegates: const [
              AppStrings.delegate,
              ...GlobalMaterialLocalizations.delegates,
            ],
            theme: createAppTheme(const Color(0xff007aff), Brightness.light),
            home: Align(
              alignment: Alignment.centerLeft,
              child: SizedBox(
                width: width,
                child: DetailPage(server: fixtureServer, initial: api.series),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final strings = AppStrings(locale);
      final label = long ? 'S03E06 · 12:34:56' : 'S03E06 · 23:15';
      final resume = find.widgetWithText(FilledButton, label);
      final first = tester.getRect(resume);
      final restart = tester.getRect(
        find.widgetWithText(FilledButton, strings.text('从头观看')),
      );
      expect(find.byTooltip(strings.text('收藏')), findsNothing);
      final more = tester.getRect(find.byTooltip(strings.text('更多操作')));
      expect(more.size, const Size.square(48));
      expect(more.right, width - 14);
      expect(more.top, 6);
      expect(first.left, 20);
      expect(restart.right, width - 20);
      expect(first.center.dy, closeTo(restart.center.dy, .01));
      expect(restart.left - first.right, closeTo(10, .01));
      expect(
        tester.getSemantics(resume).label,
        contains('${strings.text('继续观看')} $label'),
      );
      if (scale == 1) {
        for (final text in [label, strings.text('从头观看')]) {
          final finder = find.text(text);
          final button = tester.getRect(
            find.widgetWithText(FilledButton, text),
          );
          final box = tester.renderObject<RenderBox>(finder);
          final bounds = Rect.fromPoints(
            box.localToGlobal(Offset.zero),
            box.localToGlobal(box.size.bottomRight(Offset.zero)),
          );
          expect(bounds.left, greaterThan(button.left));
          expect(bounds.right, lessThan(button.right));
          expect(bounds.height, lessThan(30));
        }
      }
    });
  }

  for (final enabled in [true, false]) {
    testWidgets(
      'detail locates latest season and respects smartContinuation=$enabled',
      (tester) async {
        final api = _Api();
        final app = FixtureApp(await SharedPreferences.getInstance(), api);
        addTearDown(app.dispose);
        expect(app.flag('smartContinuation'), true);
        if (!enabled) await app.setSetting('smartContinuation', false);
        app.updateUserData(fixtureServer, episode(3, 6), patch(false));
        await tester.pumpWidget(
          AppScope(
            state: app,
            child: MaterialApp(
              home: DetailPage(server: fixtureServer, initial: api.series),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('从头观看'), enabled ? findsOneWidget : findsNothing);
        expect(api.selected, enabled ? 'season-3' : 'season-0');
        expect(api.requests, enabled ? 2 : 0);
        expect(
          find.text('S03E06 · 23:15'),
          enabled ? findsOneWidget : findsNothing,
        );
        if (enabled) {
          final restart = find.text('从头观看');
          await tester.ensureVisible(restart);
          await tester.tap(restart);
          final page = popPlayerRoute(tester.element(restart));
          expect(page.restart, isTrue);
          expect(page.item.id, 'show-3-6');
          expect(page.queue.last.id, 'show-4-1');
          expect(
            app.current(fixtureServer, page.item).positionTicks,
            13950000000,
          );
          await tester.pumpAndSettle();
        }
      },
    );
  }

  testWidgets('TV restart focus survives an asynchronous episode refresh', (
    tester,
  ) async {
    final api = _Api();
    final app = FixtureApp(await SharedPreferences.getInstance(), api);
    addTearDown(app.dispose);
    final observer = BrowseRouteObserver();
    addTearDown(observer.dispose);
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: TvMode(
          enabled: true,
          child: NavigationActivity(
            observer: observer,
            child: MaterialApp(
              navigatorObservers: [observer],
              theme: tvTheme(ThemeData.dark()),
              home: DetailPage(server: fixtureServer, initial: api.series),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    final restart = find.widgetWithText(GlassActionButton, '从头观看');
    expect(
      tester.widget<GlassActionButton>(restart).focusNode!.hasFocus,
      isTrue,
    );
    final trigger = tester.element(restart);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    api.pending = Completer<MediaPage>();
    app.updateUserData(fixtureServer, api.all[1], patch(false));
    popPlayerRoute(trigger);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(restart, findsNothing);
    api.pending!.complete(MediaPage(api.all, api.all.length));
    await tester.pumpAndSettle();
    expect(
      tester.widget<GlassActionButton>(restart).focusNode!.hasFocus,
      isTrue,
    );
  });

  for (final change in ['season', 'account', 'failure']) {
    testWidgets('pending cross-season lookup handles $change', (tester) async {
      final api = _Api()..pending = Completer<MediaPage>();
      final app = FixtureApp(await SharedPreferences.getInstance(), api);
      addTearDown(app.dispose);
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: MaterialApp(
            home: DetailPage(server: fixtureServer, initial: api.series),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(api.requested, isNotNull);
      expect(api.selected, 'season-1');
      if (change == 'season') {
        tester
            .widget<GlassPicker<String>>(find.byType(GlassPicker<String>))
            .onChanged('season-4');
        expect(api.requested!.cancelled, true);
      } else if (change == 'account') {
        app.servers = [];
      }
      if (change == 'failure') {
        api.pending!.completeError(const FormatException('offline'));
      } else {
        api.pending!.complete(MediaPage(api.all, api.all.length));
      }
      await tester.pump();
      await tester.pump();
      expect(api.selected, change == 'season' ? 'season-4' : 'season-1');
      if (change == 'account') {
        expect(find.text('S01E01 · 00:10'), findsNothing);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('home defers both progress shelves until visible', (
    tester,
  ) async {
    final api = _Api();
    final app = FixtureApp(await SharedPreferences.getInstance(), api);
    addTearDown(app.dispose);
    Future<void> show(bool active) async {
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: MaterialApp(
            home: HomePage(
              server: fixtureServer,
              active: active,
              search: () {},
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
    }

    await show(true);
    await show(false);
    api.calls.clear();
    app.updateUserData(fixtureServer, episode(3, 6), patch(false));
    await tester.pump();
    expect(api.calls, isEmpty);
    await show(true);
    expect(api.calls.map((c) => c.kind), ['resume', 'next']);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final action in ['timeout', 'play', 'cancel', 'dispose']) {
    testWidgets('next card $action', (tester) async {
      var plays = 0, cancels = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: tvTheme(ThemeData.dark()),
          home: Scaffold(
            body: NextEpisodeCard(
              next: episode(3, 7),
              onPlay: () => plays++,
              onCancel: () => cancels++,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('下一集 · S03E07'), findsOneWidget);
      expect(find.text('10 秒后自动播放'), findsOneWidget);
      if (action == 'dispose') await tester.pumpWidget(const SizedBox.shrink());
      if (action == 'cancel') {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
      }
      if (action == 'play' || action == 'cancel') {
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pump();
      }
      expect(plays, action == 'play' ? 1 : 0);
      expect(cancels, action == 'cancel' ? 1 : 0);
      await tester.pump(const Duration(seconds: 9));
      expect(plays, action == 'play' ? 1 : 0);
      await tester.pump(const Duration(seconds: 1));
      expect(plays, action == 'play' || action == 'timeout' ? 1 : 0);
    });
  }
}
