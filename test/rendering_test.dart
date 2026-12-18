import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as liquid;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/ui/artwork_image.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/detail.dart';
import 'package:jellume/ui/home.dart';
import 'package:jellume/ui/tv_mode.dart';

import 'support/fixture_api.dart';
import 'support/player_route.dart';

class _SynopsisApi extends FixtureApi {
  final MediaItem movie;
  _SynopsisApi([MediaItem? custom])
    : movie =
          custom ??
          MediaItem({
            'Id': 'short-film',
            'Type': 'Movie',
            'Name': '合成影片',
            'Overview': '这段影片简介在宽屏可以完整显示，在窄屏大字号下需要展开。' * 3,
          });
  Completer<void>? pendingFavorite;
  @override
  Future<void> favorite(String id, bool value, RequestScope scope) async {
    await super.favorite(id, value, scope);
    await pendingFavorite?.future;
  }

  @override
  Future<MediaItem> item(String id, RequestScope scope) async => movie;
  @override
  Future<MediaPage> similar(
    String id,
    RequestScope scope, {
    int? limit,
  }) async => MediaPage([], 0);
}

void main() {
  testWidgets(
    'narrow detail restarts the selected edition without resetting history',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 720);
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      SharedPreferences.setMockInitialValues({});
      final api = _SynopsisApi(
        MediaItem({
          ...media('Film').data,
          'UserData': {'PlaybackPositionTicks': 200000000},
          'MediaSources': [
            {
              'Id': 'first',
              'Name': '1080p',
              'Size': 1073741824,
              'Bitrate': 2940000,
            },
            {
              'Id': 'second',
              'Name': '1080p',
              'Size': 1073741824,
              'Bitrate': 4950000,
              'MediaStreams': [
                {
                  'Type': 'Video',
                  'Width': 1920,
                  'Height': 1080,
                  'VideoRangeType': 'HDR10Plus',
                },
              ],
            },
          ],
        }),
      );
      final app = FixtureApp(await SharedPreferences.getInstance(), api);
      addTearDown(app.dispose);
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: MaterialApp(
            home: DetailPage(server: fixtureServer, initial: api.movie),
          ),
        ),
      );
      await tester.pumpAndSettle();
      void checkSourceAlignment() {
        final first = find.widgetWithText(PressableCard, '1080p #1');
        final second = find.widgetWithText(PressableCard, '1080p #2');
        expect(tester.getSize(first).height, tester.getSize(second).height);
        double rateY(Finder card, String rate) => tester
            .getBottomLeft(find.descendant(of: card, matching: find.text(rate)))
            .dy;
        expect(
          rateY(first, '2.94 Mbps'),
          closeTo(rateY(second, '4.95 Mbps'), .01),
        );
      }

      checkSourceAlignment();
      final restart = find.widgetWithText(FilledButton, '从头观看');
      expect(
        tester.getCenter(restart).dy,
        closeTo(
          tester.getCenter(find.widgetWithText(FilledButton, '继续 00:20')).dy,
          .01,
        ),
      );
      await tester.tap(find.byTooltip('更多操作'));
      await tester.pumpAndSettle();
      expect(find.text('从头播放'), findsNothing);
      expect(find.widgetWithText(ListTile, '收藏'), findsOneWidget);
      expect(find.text('标记为已观看'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.text('全部'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(SheetHeader, '资源'), findsOneWidget);
      expect(
        tester
            .widget<ListTile>(find.widgetWithText(ListTile, '1080p #1'))
            .selected,
        isTrue,
      );
      await tester.tap(find.widgetWithText(ListTile, '1080p #2'));
      await tester.pumpAndSettle();
      checkSourceAlignment();
      expect(find.text('4.95 Mbps'), findsWidgets);
      expect(find.text('1080p'), findsWidgets);
      await tester.tap(restart);
      final page = popPlayerRoute(tester.element(restart));
      expect(page.sourceId, 'second');
      expect(page.restart, isTrue);
      expect(app.current(fixtureServer, api.movie).positionTicks, 200000000);
      await tester.pumpAndSettle();
      await app.setSetting('resumeFromLastPosition', false);
      await tester.pumpAndSettle();
      expect(restart, findsNothing);
      expect(find.widgetWithText(FilledButton, '播放'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'source summary keeps raw stream fields behind advanced details',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(
              children: [
                const SourceInformation(
                  expanded: true,
                  source: {'Name': 'Edition', 'Bitrate': 5000000},
                  fallback: {
                    'Size': 1073741824,
                    'MediaStreams': [
                      {
                        'Type': 'Video',
                        'Codec': 'hevc',
                        'Width': 1920,
                        'Height': 1080,
                        'RealFrameRate': 24,
                      },
                      {'Type': 'Audio', 'DisplayTitle': 'English stereo'},
                      {'Type': 'Subtitle', 'Language': 'ja'},
                    ],
                  },
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final text in [
        '1920 × 1080',
        'HEVC',
        '5.00 Mbps',
        '1.0 GB',
        'English stereo',
        'ja',
      ]) {
        expect(find.textContaining(text, findRichText: true), findsOneWidget);
      }
      expect(find.textContaining('24.0 fps', findRichText: true), findsNothing);
      await tester.tap(find.text('高级技术信息'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('24.0 fps', findRichText: true),
        findsOneWidget,
      );
      await tester.tap(find.text('Video'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('RealFrameRate', findRichText: true),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'short landscape carousel keeps progress below the artwork and follows swipes',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(640, 320);
      tester.view.padding = const FakeViewPadding(top: 8, bottom: 12);
      tester.view.viewPadding = const FakeViewPadding(top: 8, bottom: 12);
      await tester.binding.setSurfaceSize(const Size(640, 320));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      SharedPreferences.setMockInitialValues({});
      final app = FixtureApp(
        await SharedPreferences.getInstance(),
        FixtureApi(),
      );
      addTearDown(app.dispose);
      final first = media('A very long film title ' * 9);
      final items = [first, media('Second film')];
      MediaItem? selected;
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: MaterialApp(
            home: Scaffold(
              body: ListView(
                children: [
                  HeroCarousel(
                    server: fixtureServer,
                    items: items,
                    active: true,
                    onChanged: (item) => selected = item,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final title = find.text(first.name);
      final progress = find.bySemanticsLabel('Tab 1 of 2');
      final bounds = tester.getRect(find.byType(PageView));
      expect(tester.getBottomLeft(title).dy, lessThan(bounds.bottom));
      expect(
        tester.getBottomLeft(progress).dy,
        lessThan(320),
        reason:
            'Hero bounds ${tester.getRect(find.byType(HeroCarousel))}, viewport ${MediaQuery.sizeOf(tester.element(title))}',
      );
      expect(tester.getTopLeft(progress).dy, greaterThan(bounds.bottom));
      expect(find.byTooltip('上一张'), findsNothing);
      expect(find.byTooltip('下一张'), findsNothing);
      expect(find.text('1 / 2'), findsNothing);
      expect(find.text('查看详情'), findsNothing);
      final start = Offset(bounds.right - 36, tester.getCenter(title).dy);
      final gesture = await tester.startGesture(start);
      for (var i = 0; i < 5; i++) {
        await gesture.moveBy(Offset(-bounds.width * .15, 0));
        await tester.pump(const Duration(milliseconds: 40));
      }
      await gesture.up();
      await tester.pumpAndSettle();
      expect(selected, items.last);
      expect(find.bySemanticsLabel('Tab 2 of 2'), findsOneWidget);
      await tester.pump(const Duration(seconds: 8));
      await tester.pumpAndSettle();
      expect(selected, first);
      expect(progress, findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('TV arrows switch heroes while progress stays out of focus', (
    tester,
  ) async {
    final items = [media('First film'), media('Second film')];
    SharedPreferences.setMockInitialValues({});
    final app = FixtureApp(
      await SharedPreferences.getInstance(),
      _SynopsisApi(items.last),
    );
    final above = FocusNode();
    final below = FocusNode();
    addTearDown(app.dispose);
    addTearDown(above.dispose);
    addTearDown(below.dispose);
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: TvMode(
          enabled: true,
          child: MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  TextButton(
                    focusNode: above,
                    onPressed: () {},
                    child: const Text('Above'),
                  ),
                  HeroCarousel(
                    server: fixtureServer,
                    items: items,
                    active: false,
                    onChanged: (_) {},
                  ),
                  TextButton(
                    focusNode: below,
                    onPressed: () {},
                    child: const Text('Below'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    above.requestFocus();
    await tester.pumpAndSettle();
    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }

    await press(LogicalKeyboardKey.arrowDown);
    final cardFocus = FocusManager.instance.primaryFocus;
    expect(cardFocus, isNot(above));
    expect(cardFocus, isNot(below));
    await press(LogicalKeyboardKey.arrowRight);
    expect(find.bySemanticsLabel('Tab 2 of 2'), findsOneWidget);
    expect(FocusManager.instance.primaryFocus, same(cardFocus));
    await press(LogicalKeyboardKey.select);
    final detail = tester.widget<DetailPage>(find.byType(DetailPage));
    expect(detail.initial.id, items.last.id);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus, same(cardFocus));
    await press(LogicalKeyboardKey.arrowDown);
    expect(below.hasPrimaryFocus, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'detail keeps both glass toolbar buttons inside the safe area while scrolling',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(369, 760);
      tester.view.padding = const FakeViewPadding(top: 32, left: 8, right: 12);
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final api = _SynopsisApi(
        MediaItem({...media('Film').data, 'Overview': 'Long synopsis. ' * 180}),
      );
      final app = FixtureApp(await SharedPreferences.getInstance(), api);
      addTearDown(app.dispose);
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: MaterialApp(navigatorKey: navigator, home: const Scaffold()),
        ),
      );
      navigator.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => DetailPage(server: fixtureServer, initial: api.movie),
        ),
      );
      await tester.pumpAndSettle();
      final back = find.byType(GlassBackButton);
      final more = find.byTooltip('更多操作');
      final left = tester.getRect(back);
      final right = tester.getRect(more);
      expect(left, const Rect.fromLTWH(22, 38, 48, 48));
      expect(right, const Rect.fromLTWH(295, 38, 48, 48));
      expect(
        find.ancestor(of: more, matching: find.byType(GlassNavigationButton)),
        findsOneWidget,
      );
      expect(find.text('从头观看'), findsNothing);
      await tester.tap(find.text('展开简介'));
      await tester.pumpAndSettle();
      final title = find.byType(SelectableText).first;
      final start = tester.getTopLeft(title).dy;
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -180));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(title).dy, lessThan(start));
      expect(tester.getRect(back.hitTestable()), left);
      expect(tester.getRect(more.hitTestable()), right);
    },
  );

  testWidgets(
    'landscape detail toggles favorite from More and retries a failed update',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(640, 320);
      tester.view.padding = const FakeViewPadding(top: 8, bottom: 12);
      tester.view.viewPadding = const FakeViewPadding(top: 8, bottom: 12);
      await tester.binding.setSurfaceSize(const Size(640, 320));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final api = _SynopsisApi(
        MediaItem({
          'Id': 'detail',
          'Name': 'Synthetic film',
          'Type': 'Movie',
          'BackdropImageTags': ['synthetic'],
          'CommunityRating': 8.2,
        }),
      );
      final app = FixtureApp(await SharedPreferences.getInstance(), api)
        ..settings['showPreviewImage'] = true;
      addTearDown(app.dispose);
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: MaterialApp(
            home: DetailPage(server: fixtureServer, initial: api.movie),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.getBottomLeft(find.widgetWithText(FilledButton, '播放')).dy,
        lessThan(320),
        reason:
            'Header ${tester.widget<SliverAppBar>(find.byType(SliverAppBar)).expandedHeight}, viewport ${MediaQuery.sizeOf(tester.element(find.byType(DetailPage)))}',
      );
      final rating = tester.widget<Text>(find.text('★ 8.2')).style!.color!;
      expect(
        1.05 / (.05 + rating.computeLuminance()),
        greaterThanOrEqualTo(4.5),
      );
      Future<void> openMore() async {
        await tester.tap(find.byTooltip('更多操作'));
        await tester.pumpAndSettle();
      }

      Future<void> toggle(String label) async {
        await openMore();
        final action = find.widgetWithText(ListTile, label);
        await tester.ensureVisible(action);
        await tester.tap(action);
        await tester.pumpAndSettle();
      }

      expect(find.byTooltip('收藏'), findsNothing);
      await toggle('收藏');
      expect(
        api.calls.where((c) => c.kind == 'favorite').single.params['value'],
        isTrue,
      );
      expect(app.current(fixtureServer, api.movie).favorite, isTrue);
      expect(find.byType(BottomSheet), findsNothing);
      await toggle('取消收藏');
      expect(app.current(fixtureServer, api.movie).favorite, isFalse);
      final pending = api.pendingFavorite = Completer<void>();
      await openMore();
      final favorite = find.widgetWithText(ListTile, '收藏');
      await tester.ensureVisible(favorite);
      await tester.tap(favorite);
      await tester.pump();
      expect(tester.widget<ListTile>(favorite).enabled, isFalse);
      pending.completeError(
        const FormatException('synthetic favorite failure'),
      );
      await tester.pumpAndSettle();
      expect(find.text('synthetic favorite failure'), findsOneWidget);
      expect(app.current(fixtureServer, api.movie).favorite, isFalse);
      api.pendingFavorite = null;
      await tester.tap(favorite);
      await tester.pumpAndSettle();
      expect(app.current(fixtureServer, api.movie).favorite, isTrue);
      await tester.tap(find.byTooltip('更多操作'));
      await tester.pumpAndSettle();
      expect(find.text('从头播放'), findsOneWidget);
      expect(find.text('标记为已观看'), findsOneWidget);
      expect(find.widgetWithText(ListTile, '取消收藏'), findsOneWidget);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      tester.view.physicalSize = const Size(1200, 850);
      await tester.binding.setSurfaceSize(const Size(1200, 850));
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byType(FlexibleSpaceBar)).width, 1200);
      expect(
        tester.getTopLeft(find.byType(SelectableText).first).dx,
        closeTo(200, 1),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('synopsis disclosure follows available width and text size', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    SharedPreferences.setMockInitialValues({});
    final api = _SynopsisApi();
    final app = FixtureApp(await SharedPreferences.getInstance(), api);
    addTearDown(app.dispose);
    for (final wide in [true, false]) {
      tester.view.physicalSize = Size(wide ? 900 : 360, 844);
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: MaterialApp(
            theme: wide ? ThemeData.light() : ThemeData.dark(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(wide ? 1 : 2)),
              child: child!,
            ),
            home: DetailPage(server: fixtureServer, initial: api.movie),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('展开简介'), wide ? findsNothing : findsOneWidget);
      expect(
        tester.getRect(find.byType(GlassBackButton)).bottom,
        lessThan(tester.getRect(find.byType(SelectableText).first).top),
      );
    }
    await tester.ensureVisible(find.text('展开简介'));
    await tester.tap(find.text('展开简介'));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.text(api.movie.overview)).maxLines, isNull);
    await tester.ensureVisible(find.text('收起简介'));
    await tester.tap(find.text('收起简介'));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.text(api.movie.overview)).maxLines, 4);
  });

  testWidgets(
    'detail Android stretch paints page backdrop inside StretchEffect and keeps action buttons ungrouped',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      SharedPreferences.setMockInitialValues({});
      final longMovie = MediaItem({
        'Id': 'stretch-film',
        'Type': 'Movie',
        'Name': '合成影片',
        'Overview': '这一段合成简介用于检查滚动时的页面背景。' * 60,
        'People': [
          {'Id': 'p1', 'Name': '演员甲', 'Role': '主演'},
        ],
      });
      final api = _SynopsisApi(longMovie);
      final app = FixtureApp(await SharedPreferences.getInstance(), api);
      addTearDown(app.dispose);
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: MaterialApp(
            theme: ThemeData(
              useMaterial3: true,
              platform: TargetPlatform.android,
            ),
            home: DetailPage(server: fixtureServer, initial: longMovie),
          ),
        ),
      );
      expect(find.byType(LinearProgressIndicator), findsNothing);
      final initialOverviewTop = tester.getTopLeft(
        find.text(longMovie.overview),
      );
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.text(longMovie.overview)),
        initialOverviewTop,
      );

      // The page backdrop must sit inside Android's StretchEffect so glass
      // action buttons sample the opaque page background during top pull, and
      // nested horizontal lists must not duplicate Ambient.
      expect(find.byType(Ambient), findsOneWidget);
      final verticalStretch = find.byWidgetPredicate(
        (w) => w is StretchEffect && w.axis == Axis.vertical,
      );
      expect(verticalStretch, findsOneWidget);
      expect(
        find.descendant(of: verticalStretch, matching: find.byType(Ambient)),
        findsOneWidget,
      );
      // Back button stays outside CustomScrollView / StretchEffect.
      expect(
        find.descendant(
          of: verticalStretch,
          matching: find.byType(GlassBackButton),
        ),
        findsNothing,
      );
      // Action buttons inside the scroll view do not share a BackdropKey.
      final playButton = find.widgetWithText(FilledButton, '播放');
      expect(playButton, findsOneWidget);
      expect(
        find.ancestor(
          of: playButton,
          matching: find.byType(liquid.GlassBackdropGroup),
        ),
        findsNothing,
      );

      // Verify Android top stretch activates cleanly during pull-down.
      await tester.tap(find.text('展开简介'));
      await tester.pumpAndSettle();
      final gesture = await tester.startGesture(const Offset(195, 220));
      await gesture.moveBy(const Offset(0, 40));
      await gesture.moveBy(const Offset(0, 120));
      await tester.pump();
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is StretchEffect &&
              w.axis == Axis.vertical &&
              w.stretchStrength.abs() > 0,
        ),
        findsOneWidget,
      );
      await gesture.up();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'artwork decodes to cover/contain without stretching or upscaling',
    (tester) async {
      await tester.runAsync(() async {
        final recorder = ui.PictureRecorder();
        Canvas(recorder).drawPaint(Paint()..color = Colors.blue);
        final picture = recorder.endRecording();
        final original = await picture.toImage(1200, 800);
        final bytes = (await original.toByteData(
          format: ui.ImageByteFormat.png,
        ))!;
        final source = MemoryImage(bytes.buffer.asUint8List());
        original.dispose();
        picture.dispose();

        Future<Size> decode(int width, int height, BoxFit fit) async {
          final stream = ArtworkImage(
            source,
            width: width,
            height: height,
            fit: fit,
          ).resolve(ImageConfiguration.empty);
          final result = Completer<Size>();
          final listener = ImageStreamListener((info, _) {
            result.complete(
              Size(info.image.width.toDouble(), info.image.height.toDouble()),
            );
            info.dispose();
          }, onError: result.completeError);
          stream.addListener(listener);
          try {
            return await result.future;
          } finally {
            stream.removeListener(listener);
          }
        }

        expect(await decode(300, 450, BoxFit.cover), const Size(675, 450));
        // Same URL/size but different fit must not reuse the cropped decode.
        expect(await decode(300, 450, BoxFit.contain), const Size(300, 200));
        expect(await decode(2400, 1600, BoxFit.cover), const Size(1200, 800));
        expect(await decode(150, 100, BoxFit.cover), const Size(150, 100));
      });
    },
  );

  for (final (width, accessible) in [
    (390.0, false),
    (900.0, false),
    (390.0, true),
  ]) {
    testWidgets(
      'home lazily builds rows and restores scroll at $width, accessible=$accessible',
      (tester) async {
        tester.view.physicalSize = Size(width, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        SharedPreferences.setMockInitialValues({});
        final api = FixtureApi();
        api.onViews = (_) async => MediaPage(
          List.generate(
            40,
            (i) => MediaItem({
              'Id': 'library-$i',
              'Name': 'Library $i',
              'Type': 'CollectionFolder',
              'CollectionType': 'movies',
            }),
          ),
          40,
        );
        api.onQuery = (_, _) async =>
            MediaPage(List.generate(24, (i) => media('Movie $i')), 24);
        final app = FixtureApp(await SharedPreferences.getInstance(), api);
        addTearDown(app.dispose);
        await tester.pumpWidget(
          AppScope(
            state: app,
            child: MaterialApp(
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  highContrast: accessible,
                  textScaler: TextScaler.linear(accessible ? 2 : 1),
                ),
                child: child!,
              ),
              home: Scaffold(
                body: HomePage(server: fixtureServer, search: () {}),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(MediaSection).evaluate().length, lessThan(6));
        final vertical = find.descendant(
          of: find.byType(CustomScrollView),
          matching: find.byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
          ),
        );
        await tester.scrollUntilVisible(
          find.text('最新Library 0'),
          250,
          scrollable: vertical,
        );
        await tester.pumpAndSettle();
        Finder firstRow() => find.byWidgetPredicate(
          (w) => w is MediaSection && w.title == '最新Library 0',
        );
        Finder rowScroll() =>
            find.descendant(of: firstRow(), matching: find.byType(Scrollable));
        await tester.drag(rowScroll(), const Offset(-700, 0));
        await tester.pumpAndSettle();
        final offset = tester
            .state<ScrollableState>(rowScroll())
            .position
            .pixels;
        expect(offset, greaterThan(0));
        await tester.scrollUntilVisible(
          find.text('最新Library 39'),
          600,
          scrollable: vertical,
          maxScrolls: 100,
        );
        await tester.pumpAndSettle();
        expect(firstRow(), findsNothing);
        expect(find.byType(MediaSection).evaluate().length, lessThan(6));
        await tester.scrollUntilVisible(
          find.text('最新Library 0'),
          -600,
          scrollable: vertical,
          maxScrolls: 100,
        );
        await tester.pumpAndSettle();
        expect(
          tester.state<ScrollableState>(rowScroll()).position.pixels,
          closeTo(offset, .1),
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
