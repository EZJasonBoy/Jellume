import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/l10n/strings.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/detail.dart';
import 'package:jellume/ui/home.dart';
import 'package:jellume/ui/page_control.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

class _HeroApi extends FixtureApi {
  final artworkLookups = <String>[];

  @override
  String? artwork(MediaItem item, [String type = 'Primary', int width = 600]) {
    artworkLookups.add(item.id);
    return null;
  }

  @override
  Future<MediaItem> item(String id, RequestScope scope) async => media(id);

  @override
  Future<MediaPage> similar(
    String id,
    RequestScope scope, {
    int? limit,
  }) async => MediaPage([], 0);
}

void main() {
  late _HeroApi api;
  FixtureApp? app;
  late List<MediaItem> items;
  final changes = <String>[];

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    api = _HeroApi();
    app = null;
    addTearDown(() => app?.dispose());
    items = [media('Alpha'), media('Beta'), media('Gamma')];
    changes.clear();
  });

  Future<void> show(
    WidgetTester tester, {
    bool active = true,
    bool tv = false,
    bool lightweight = false,
    Server server = fixtureServer,
    TextDirection direction = TextDirection.ltr,
  }) async {
    final state = app ??= FixtureApp(
      await SharedPreferences.getInstance(),
      api,
    );
    await tester.pumpWidget(
      AppScope(
        state: state,
        child: TvMode(
          enabled: tv,
          lightweightRendering: lightweight,
          appleTv: tv && !lightweight,
          child: MaterialApp(
            localizationsDelegates: const [AppStrings.delegate],
            home: Scaffold(
              body: Directionality(
                textDirection: direction,
                child: ListView(
                  key: const PageStorageKey('home'),
                  children: [
                    HeroCarousel(
                      server: server,
                      items: items,
                      active: active,
                      onChanged: (item) => changes.add(item.id),
                    ),
                    if (tv)
                      TextButton(onPressed: () {}, child: const Text('More')),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  PageController pages(WidgetTester tester) =>
      tester.widget<PageView>(find.byType(PageView)).controller!;

  Future<void> elapse(WidgetTester tester, int seconds) async {
    await tester.pump(Duration(seconds: seconds));
    await tester.pumpAndSettle();
  }

  testWidgets('rebuilds keep the artwork and the running advance interval', (
    tester,
  ) async {
    await show(tester);
    expect(api.artworkLookups, isEmpty);
    await app!.setSetting('showPreviewImage', true);
    await tester.pumpAndSettle();
    expect(api.artworkLookups, contains('Alpha'));
    api.artworkLookups.clear();

    await elapse(tester, 5);
    await show(tester);
    expect(api.artworkLookups, isEmpty);
    await elapse(tester, 3);
    expect(changes, ['Beta']);
    expect(find.text('Beta'), findsOneWidget);
    expect(api.artworkLookups, isNot(contains('Alpha')));
  });

  testWidgets('hidden tabs and action sheets pause and resume auto advance', (
    tester,
  ) async {
    await show(tester);
    await elapse(tester, 6);
    await show(tester, active: false);
    await elapse(tester, 9);
    await show(tester);
    await elapse(tester, 2);
    expect(changes, isEmpty);
    await elapse(tester, 6);
    expect(changes, ['Beta']);

    await tester.longPress(find.byType(PageView));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(SheetHeader, 'Beta'), findsOneWidget);
    await elapse(tester, 9);
    expect(changes, ['Beta']);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await elapse(tester, 8);
    expect(changes, ['Beta', 'Gamma']);
  });

  void backgroundAndResume(WidgetTester tester) {
    final lifecycle = tester.binding.handleAppLifecycleStateChanged;
    lifecycle(AppLifecycleState.inactive);
    lifecycle(AppLifecycleState.hidden);
    lifecycle(AppLifecycleState.paused);
    lifecycle(AppLifecycleState.hidden);
    lifecycle(AppLifecycleState.inactive);
    lifecycle(AppLifecycleState.resumed);
  }

  testWidgets('a background round trip without a frame resets auto advance', (
    tester,
  ) async {
    await show(tester);
    await elapse(tester, 6);
    backgroundAndResume(tester);
    await elapse(tester, 7);
    expect(changes, isEmpty);
    expect(pages(tester).page, 0);
    await elapse(tester, 1);
    expect(changes, ['Beta']);
  });

  testWidgets('backgrounding cancels a running auto advance before resuming', (
    tester,
  ) async {
    await show(tester);
    await tester.pump(const Duration(seconds: 8));
    await tester.pump(const Duration(milliseconds: 60));
    expect(pages(tester).page, inExclusiveRange(0, .5));
    backgroundAndResume(tester);
    expect(pages(tester).page, 0);
    await elapse(tester, 1);
    expect(changes, isEmpty);
    expect(pages(tester).page, 0);
  });

  testWidgets('hiding mid-advance keeps the last visible film on resume', (
    tester,
  ) async {
    await show(tester);
    await tester.pump(const Duration(seconds: 8));
    await tester.pump(const Duration(milliseconds: 60));
    expect(pages(tester).page, inExclusiveRange(0, .5));
    await show(tester, active: false);
    await elapse(tester, 9);
    expect(changes, isEmpty);
    await show(tester);
    expect(pages(tester).page, 0);
    await elapse(tester, 8);
    expect(changes, ['Beta']);
  });

  testWidgets('reorders preserve the selection and empty lists forget it', (
    tester,
  ) async {
    await show(tester);
    pages(tester).jumpToPage(2);
    await tester.pumpAndSettle();
    items = [media('Gamma'), media('Alpha')];
    await show(tester);
    expect(pages(tester).page, 0);
    expect(find.text('Gamma'), findsOneWidget);
    expect(changes, ['Gamma']);

    pages(tester).jumpToPage(1);
    await tester.pumpAndSettle();
    items = [];
    await show(tester);
    expect(find.byType(PageView), findsNothing);
    await elapse(tester, 9);
    items = [media('Delta'), media('Epsilon')];
    await show(tester);
    expect(pages(tester).page, 0);
    expect(find.text('Delta'), findsOneWidget);
    expect(changes, ['Gamma', 'Alpha']);
    await elapse(tester, 8);
    expect(changes.last, 'Epsilon');
  });

  testWidgets('a replaced destination cancels an in-flight dot selection', (
    tester,
  ) async {
    await show(tester);
    final dots = tester.widget<CarouselPageControl>(
      find.byType(CarouselPageControl),
    );
    dots.onPageSelected!(1, animated: true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(pages(tester).page, inExclusiveRange(0, .5));
    items = [media('Alpha'), media('Delta')];
    await show(tester);
    expect(changes, isEmpty);
    expect(pages(tester).page, 0);
    expect(find.text('Alpha'), findsOneWidget);
  });

  testWidgets('a new server starts fresh even when media IDs match', (
    tester,
  ) async {
    await show(tester);
    pages(tester).jumpToPage(2);
    await tester.pumpAndSettle();
    final other = Server.fromJson({...fixtureServer.toJson(), 'id': 'other'});
    await show(tester, server: other);
    expect(pages(tester).page, 0);
    expect(find.text('Alpha'), findsOneWidget);
    expect(changes, ['Gamma']);
  });

  testWidgets('removing a focused TV panel releases its pause', (tester) async {
    await show(tester, tv: true);
    Focus.of(tester.element(find.byType(TvFocusArtwork))).requestFocus();
    await tester.pumpAndSettle();
    items = [];
    await show(tester, tv: true);
    items = [media('One')];
    await show(tester, tv: true);
    await elapse(tester, 9);
    expect(changes, isEmpty);
    items = [...items, media('Two')];
    await show(tester, tv: true);
    await elapse(tester, 8);
    expect(changes, ['Two']);
  });

  testWidgets('dot scrubbing pauses rotation through rebuilds until release', (
    tester,
  ) async {
    await show(tester);
    final dots = tester.getRect(find.byType(CarouselPageControl));
    final gesture = await tester.startGesture(dots.center);
    await gesture.moveTo(Offset(dots.right + 20, dots.center.dy));
    await tester.pumpAndSettle();
    expect(changes, ['Gamma']);
    await show(tester);
    await elapse(tester, 9);
    expect(changes, ['Gamma']);
    await gesture.up();
    await elapse(tester, 8);
    expect(changes.last, 'Alpha');
    expect(pages(tester).page, 0);
  });

  testWidgets('compact and TV layouts retain the selected localized caption', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(640, 320);
    addTearDown(tester.view.reset);
    items[1] = MediaItem({...items[1].data, 'CommunityRating': 8.37});
    await show(tester);
    pages(tester).jumpToPage(1);
    await tester.pumpAndSettle();
    final images = find.byType(PageView);
    final dots = find.byType(CarouselPageControl);
    final metadata = find.text('2026 · 1 min  ★ 8.4');
    expect(find.text('Picked for you'), findsOneWidget);
    expect(metadata, findsOneWidget);
    expect(tester.getSize(images).height, 170);
    expect(
      tester.getTopLeft(dots).dy,
      greaterThan(tester.getBottomLeft(images).dy),
    );

    await show(tester, tv: true, lightweight: true);
    expect(pages(tester).page, 1);
    expect(find.text('Picked for you'), findsNothing);
    expect(tester.getSize(images).height, 192);
    expect(tester.widget<Text>(metadata).textAlign, TextAlign.left);
    expect(tester.getRect(images).contains(tester.getCenter(dots)), isTrue);
    expect(tester.widget<CarouselPageControl>(dots).interactive, isFalse);
    await elapse(tester, 9);
    expect(changes, ['Beta']);
  });

  testWidgets('lightweight TV still animates arrows unless motion is reduced', (
    tester,
  ) async {
    await show(tester, tv: true, lightweight: true);
    Focus.of(tester.element(find.byType(TvFocusArtwork))).requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));
    expect(pages(tester).page, inExclusiveRange(0, 1));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(pages(tester).page, 0);

    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(pages(tester).page, 1);
    expect(changes, ['Beta']);
  });

  testWidgets(
    'TV focus pauses rotation and RTL repeats select the current film',
    (tester) async {
      await show(tester, tv: true, direction: TextDirection.rtl);
      final focus = Focus.of(tester.element(find.byType(TvFocusArtwork)));
      focus.requestFocus();
      await tester.pumpAndSettle();
      await elapse(tester, 9);
      expect(changes, isEmpty);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowLeft);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(pages(tester).page, 2);
      expect(find.text('Gamma'), findsOneWidget);
      expect(focus.hasPrimaryFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(
        tester.widget<DetailPage>(find.byType(DetailPage)).initial,
        items.last,
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(focus.hasPrimaryFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(
        Focus.of(tester.element(find.text('More'))).hasPrimaryFocus,
        isTrue,
      );
      await elapse(tester, 8);
      expect(pages(tester).page, 0);
    },
  );
}
