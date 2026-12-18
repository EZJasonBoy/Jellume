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
import 'support/player_route.dart';

class _DetailApi extends FixtureApi {
  _DetailApi(this.detail);
  final MediaItem detail;

  @override
  Future<MediaItem> item(String id, RequestScope scope) async => detail;

  @override
  Future<MediaPage> seasons(String id, RequestScope scope) async => MediaPage([
    for (final season in ['Autumn', 'Winter'])
      MediaItem({'Id': season, 'Name': season, 'Type': 'Season'}),
  ], 2);

  @override
  Future<MediaPage> queueEpisodes(
    String id,
    int offset,
    RequestScope scope,
  ) async => MediaPage([], 0);

  @override
  Future<MediaPage> episodes(
    String id,
    String? season,
    int offset,
    RequestScope scope,
  ) async => MediaPage([
    MediaItem({
      'Id': '$season-1',
      'Name': '$season episode',
      'Type': 'Episode',
    }),
  ], 1);

  @override
  Future<MediaPage> similar(
    String id,
    RequestScope scope, {
    int? limit,
  }) async => MediaPage([media('Related film')], 1);
}

Future<void> _open(
  WidgetTester tester,
  _DetailApi api, {
  required bool appleTv,
  bool previews = true,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = appleTv
      ? const Size(1920, 1080)
      : const Size(960, 540);
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final app = FixtureApp(await SharedPreferences.getInstance(), api)
    ..settings['showPreviewImage'] = previews;
  addTearDown(app.dispose);
  await tester.pumpWidget(
    AppScope(
      state: app,
      child: TvMode(
        enabled: true,
        appleTv: appleTv,
        child: MaterialApp(
          builder: (_, child) => MediaQuery.withClampedTextScaling(
            minScaleFactor: appleTv ? 1.42 : 1.12,
            child: child!,
          ),
          theme: tvTheme(
            ThemeData(
              platform: appleTv ? TargetPlatform.iOS : TargetPlatform.android,
            ),
          ),
          scrollBehavior: const TvScrollBehavior(),
          home: DetailPage(server: fixtureServer, initial: api.detail),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

bool _focused(Finder control) {
  final context = FocusManager.instance.primaryFocus?.context;
  return find
      .ancestor(
        of: find.byElementPredicate((element) => identical(element, context)),
        matching: control,
      )
      .evaluate()
      .isNotEmpty;
}

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

void main() {
  for (final appleTv in [false, true]) {
    testWidgets('TV version picker restores focus (appleTv=$appleTv)', (
      tester,
    ) async {
      final api = _DetailApi(
        MediaItem({
          ...media('Film').data,
          'MediaSources': [
            {'Id': 'one', 'Name': '1080p'},
            {'Id': 'two', 'Name': '4K'},
          ],
        }),
      );
      await _open(tester, api, appleTv: appleTv);
      final picker = find.widgetWithText(TextButton, '全部');
      final first = find.widgetWithText(PressableCard, '1080p');
      final second = find.widgetWithText(PressableCard, '4K');
      await _press(tester, LogicalKeyboardKey.arrowDown);
      expect(_focused(first), isTrue);
      await _press(tester, LogicalKeyboardKey.arrowRight);
      expect(_focused(second), isTrue);
      await _press(tester, LogicalKeyboardKey.select);
      expect(_focused(second), isTrue);
      expect(
        tester
            .widget<SourceInformation>(
              find.byType(SourceInformation, skipOffstage: false),
            )
            .source['Id'],
        'two',
      );
      await _press(tester, LogicalKeyboardKey.arrowUp);
      expect(_focused(picker), isTrue);
      await _press(tester, LogicalKeyboardKey.select);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(_focused(picker), isTrue);
    });

    testWidgets('TV restart returns focus to its trigger (appleTv=$appleTv)', (
      tester,
    ) async {
      final api = _DetailApi(
        MediaItem({
          ...media('Film').data,
          'UserData': {'PlaybackPositionTicks': 200000000},
        }),
      );
      await _open(tester, api, appleTv: appleTv);
      final restart = find.widgetWithText(FilledButton, '从头观看');
      expect(_focused(find.widgetWithText(FilledButton, '继续 00:20')), isTrue);
      await _press(tester, LogicalKeyboardKey.arrowRight);
      expect(_focused(restart), isTrue);
      final context = tester.element(restart);
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      final page = popPlayerRoute(context);
      expect(page.restart, isTrue);
      expect(page.item.positionTicks, 200000000);
      await tester.pumpAndSettle();
      expect(_focused(restart), isTrue);
      await _press(tester, LogicalKeyboardKey.arrowRight);
      void checkActions(String favorite) {
        final height = tester.getSize(restart).height;
        for (final label in ['继续 00:20', '从头观看', favorite]) {
          final action = find.widgetWithText(GlassActionButton, label);
          expect(tester.getSize(action).height, height);
          expect(
            (tester.widget<GlassActionButton>(action).icon as Icon).size,
            17,
          );
        }
        expect(
          _focused(find.widgetWithText(GlassActionButton, favorite)),
          isTrue,
        );
      }

      checkActions('收藏');
      await _press(tester, LogicalKeyboardKey.select);
      checkActions('取消收藏');
      await _press(tester, LogicalKeyboardKey.select);
      checkActions('收藏');
      expect(
        api.calls
            .where((c) => c.kind == 'favorite')
            .map((c) => c.params['value']),
        [true, false],
      );
      await _press(tester, LogicalKeyboardKey.arrowLeft);
      expect(_focused(restart), isTrue);
      final trigger = tester.element(restart);
      final app = AppScope.read(trigger);
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      app.updateUserData(fixtureServer, api.detail, {
        'Played': true,
        'PlaybackPositionTicks': 0,
      });
      popPlayerRoute(trigger);
      await tester.pumpAndSettle();
      expect(restart, findsNothing);
      expect(_focused(find.widgetWithText(FilledButton, '播放')), isTrue);
    });

    testWidgets('TV film layout and remote actions (appleTv=$appleTv)', (
      tester,
    ) async {
      final api = _DetailApi(
        MediaItem({
          ...media('Fixture Film').data,
          'BackdropImageTags': ['fixture'],
          'Genres': ['Documentary'],
          'Overview': 'Fixture film synopsis.',
          'People': [
            {'Id': 'actor', 'Name': 'Fixture Actor'},
          ],
        }),
      );
      await _open(tester, api, appleTv: appleTv);
      final play = find.widgetWithText(FilledButton, '播放');
      final image = find.byWidgetPredicate(
        (w) => w is Artwork && (w.url?.contains('/Backdrop/') ?? false),
      );
      final visual = tester.getRect(image);
      expect(
        tester.getRect(find.text('Fixture Film')).right,
        lessThan(visual.left),
      );
      expect(
        tester.getCenter(play).dy,
        inInclusiveRange(visual.top, visual.bottom),
      );
      expect(
        tester.getTopLeft(find.text('演职人员')).dy,
        greaterThan(visual.bottom),
      );
      expect(find.text('Documentary'), findsOneWidget);
      expect(find.byType(GlassBackButton), findsNothing);
      expect(
        tester
            .widget<Text>(find.text('Fixture film synopsis.'))
            .style!
            .fontSize,
        appleTv ? 22.5 : 15,
      );
      expect(find.byType(BackdropFilter), findsNothing);
      expect(_focused(play), isTrue);

      await _press(tester, LogicalKeyboardKey.arrowRight);
      expect(_focused(find.widgetWithText(GlassActionButton, '收藏')), isTrue);
      await _press(tester, LogicalKeyboardKey.select);
      expect(_focused(find.widgetWithText(GlassActionButton, '取消收藏')), isTrue);
      expect(api.calls.where((call) => call.kind == 'favorite'), hasLength(1));
      final more = find.byWidgetPredicate(
        (w) => w is IconButton && w.tooltip == '更多操作',
      );
      await _press(tester, LogicalKeyboardKey.arrowRight);
      expect(_focused(more), isTrue);
      await _press(tester, LogicalKeyboardKey.select);
      expect(find.text('从头播放'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(_focused(more), isTrue);
      await _press(tester, LogicalKeyboardKey.arrowLeft);
      expect(_focused(find.widgetWithText(GlassActionButton, '取消收藏')), isTrue);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Apple TV can expand and scroll through a long synopsis', (
    tester,
  ) async {
    final synopsis = List.generate(
      60,
      (i) => 'Synopsis paragraph ${i + 1}.',
    ).join('\n');
    final api = _DetailApi(
      MediaItem({...media('Long film').data, 'Overview': synopsis}),
    );
    await _open(tester, api, appleTv: true, previews: false);
    final text = find.text(synopsis);
    final toggle = find.widgetWithText(TextButton, '展开简介');
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(_focused(toggle), isTrue);
    expect(tester.widget<Text>(text).maxLines, 4);

    final toggleTop = tester.getTopLeft(toggle).dy;
    await _press(tester, LogicalKeyboardKey.select);
    final collapse = find.widgetWithText(TextButton, '收起简介');
    expect(_focused(collapse), isTrue);
    expect(tester.getTopLeft(collapse).dy, toggleTop);
    expect(tester.widget<Text>(text).maxLines, isNull);

    final scroll = tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!
        .position;
    for (var i = 0; i < 20 && scroll.pixels < scroll.maxScrollExtent; i++) {
      await _press(tester, LogicalKeyboardKey.arrowDown);
    }
    expect(scroll.pixels, scroll.maxScrollExtent);
    expect(scroll.pixels, greaterThan(scroll.viewportDimension));
    for (var i = 0; i < 20 && !_focused(collapse); i++) {
      await _press(tester, LogicalKeyboardKey.arrowUp);
    }
    expect(_focused(collapse), isTrue);
    expect(collapse.hitTestable(), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.select);
    expect(_focused(toggle), isTrue);
    expect(tester.widget<Text>(text).maxLines, 4);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'TV series without previews navigates seasons and episode shelf',
    (tester) async {
      final api = _DetailApi(
        MediaItem({
          'Id': 'series',
          'Name': 'Fixture Series',
          'Type': 'Series',
          'BackdropImageTags': ['fixture'],
        }),
      );
      await _open(tester, api, appleTv: false, previews: false);
      final picker = find.byType(GlassPicker<String>);
      expect(
        find.byWidgetPredicate((w) => w is Artwork && w.url != null),
        findsNothing,
      );
      await _press(tester, LogicalKeyboardKey.arrowDown);
      expect(_focused(picker), isTrue);
      await _press(tester, LogicalKeyboardKey.select);
      final winter = find.widgetWithText(ListTile, 'Winter');
      for (var i = 0; i < 4 && !_focused(winter); i++) {
        await _press(tester, LogicalKeyboardKey.arrowDown);
      }
      expect(_focused(winter), isTrue);
      await _press(tester, LogicalKeyboardKey.select);
      expect(_focused(picker), isTrue);
      Finder episode(String id) => find.byWidgetPredicate(
        (widget) => widget is MediaCard && widget.item.id == id,
      );
      expect(episode('Winter-1'), findsOneWidget);
      expect(episode('Autumn-1'), findsNothing);
      await _press(tester, LogicalKeyboardKey.arrowDown);
      expect(_focused(episode('Winter-1')), isTrue);
      expect(tester.takeException(), isNull);
    },
  );
}
