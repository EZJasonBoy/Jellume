import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/client_identity.dart';
import 'package:jellume/core/distribution.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/main.dart';
import 'package:jellume/player/player_page_menu_sheet.dart';
import 'package:jellume/ui/browse.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/detail.dart';
import 'package:jellume/ui/library_poster_export_page.dart';
import 'package:jellume/ui/playback_glass.dart';
import 'package:jellume/ui/search_history.dart';
import 'package:jellume/ui/servers.dart';
import 'package:jellume/ui/settings.dart';
import 'package:jellume/ui/sync_page.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as liquid;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

bool _hasFocus(Finder target) {
  final focus = FocusManager.instance.primaryFocus?.context;
  return find
      .ancestor(
        of: find.byElementPredicate((element) => identical(element, focus)),
        matching: target,
      )
      .evaluate()
      .isNotEmpty;
}

Future<void> _key(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key, platform: 'android');
  await tester.pumpAndSettle();
}

Future<void> _focusControl(WidgetTester tester, Finder target) async {
  for (var i = 0; i < 24 && !_hasFocus(target); i++) {
    await _key(tester, LogicalKeyboardKey.tab);
  }
  expect(_hasFocus(target), isTrue);
}

Finder _tvField(String label) => find.byWidgetPredicate(
  (widget) => widget is TvKeyboardTarget && widget.label == label,
);

Future<void> _editWithRemote(
  WidgetTester tester,
  String label,
  String value,
) async {
  final target = _tvField(label);
  await _focusControl(tester, target);
  expect(tester.testTextInput.isVisible, isFalse);
  await _key(tester, LogicalKeyboardKey.select);
  final dialog = find.byType(AlertDialog);
  await tester.enterText(
    find.descendant(of: dialog, matching: find.byType(TextField)),
    value,
  );
  await tester.testTextInput.receiveAction(TextInputAction.done);
  await tester.pumpAndSettle();
  expect(dialog, findsNothing);
  expect(_hasFocus(target), isTrue);
}

Future<FixtureApp> _openTvPage(
  WidgetTester tester,
  Widget page, {
  FixtureApi? api,
  List<Server>? servers,
  bool appleTv = false,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(960, 540);
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final app = FixtureApp(
    await SharedPreferences.getInstance(),
    api ?? FixtureApi(),
  );
  if (servers != null) app.servers = servers;
  addTearDown(app.dispose);
  await tester.pumpWidget(
    AppScope(
      state: app,
      child: TvMode(
        enabled: true,
        appleTv: appleTv,
        child: MaterialApp(
          scrollBehavior: const TvScrollBehavior(),
          home: page,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return app;
}

class _DetailFixtureApi extends FixtureApi {
  final itemFixture = MediaItem({
    ...media('Long detail').data,
    'Overview': List.filled(
      48,
      'A paragraph of synthetic media information.',
    ).join('\n'),
  });

  @override
  Future<MediaItem> item(String id, RequestScope scope) async => itemFixture;

  @override
  Future<MediaPage> similar(
    String id,
    RequestScope scope, {
    int? limit,
  }) async => MediaPage([], 0);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('TV detection checks the native Android form factor', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    const device = MethodChannel('app.altriayu.jellume/device');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var calls = 0;
    messenger.setMockMethodCallHandler(device, (call) async {
      expect(call.method, 'isTelevision');
      calls++;
      return true;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(device, null);
      debugDefaultTargetPlatformOverride = null;
    });
    expect(await TvMode.detectAndroidTv(), isTrue);
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    expect(await TvMode.detectAndroidTv(), isFalse);
    expect(calls, 1);
  });

  testWidgets('Play on Android TV enables the remote layout', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final app = AppState(await SharedPreferences.getInstance());
    addTearDown(app.dispose);
    await tester.pumpWidget(
      JellumeApp(
        app: app,
        television: true,
        distribution: DistributionPolicy.resolve(
          platform: TargetPlatform.android,
          flavor: 'play',
          release: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final shell = tester.element(find.byType(MobileShell));
    expect(TvMode.of(shell), isTrue);
    expect(TvMode.isTelevision(shell), isTrue);
    expect(MediaQuery.disableAnimationsOf(shell), isTrue);
    expect(find.byType(BackdropFilter), findsNothing);
  });

  testWidgets('Apple TV uses remote focus with full motion in release', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(960, 540);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final app = AppState(await SharedPreferences.getInstance())
      ..settings = {...AppState.defaults, 'language': 'zh-Hans'};
    addTearDown(app.dispose);
    await tester.pumpWidget(
      JellumeApp(
        app: app,
        appleTv: true,
        distribution: DistributionPolicy.resolve(
          platform: TargetPlatform.iOS,
          flavor: null,
          release: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final shell = tester.element(find.byType(MobileShell));
    expect(TvMode.of(shell), isTrue);
    expect(TvMode.isTelevision(shell), isTrue);
    expect(TvMode.usesLightweightRendering(shell), isFalse);
    expect(TvMode.animationStyleOf(shell), isNull);
    expect(MediaQuery.disableAnimationsOf(shell), isFalse);
    expect(MediaQuery.textScalerOf(shell).scale(20), closeTo(28.4, .01));
    expect(MediaGridDelegate(shell).columnsFor(1600), 5);
    expect(find.byType(BackdropFilter), findsWidgets);

    final servers = find.widgetWithText(TextButton, '服务器');
    expect(_hasFocus(servers), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(_hasFocus(find.widgetWithText(TextButton, '搜索')), isTrue);
  });

  testWidgets(
    'TV tabs sit above full-width content while tablet and phone keep their navigation',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final app = AppState(await SharedPreferences.getInstance());
      addTearDown(app.dispose);
      app.settings = {...AppState.defaults, 'language': 'zh-Hans'};
      tester.view.physicalSize = const Size(960, 540);
      await tester.pumpWidget(JellumeApp(app: app, television: true));
      await tester.pumpAndSettle();

      final content = find.byType(IndexedStack).first;
      final tvBar = find
          .ancestor(
            of: find.widgetWithText(TextButton, '服务器'),
            matching: find.byType(Glass),
          )
          .first;
      for (final size in [const Size(960, 540), const Size(640, 360)]) {
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        final bounds = tester.getRect(content);
        expect(bounds.top, greaterThan(tester.getRect(tvBar).bottom));
        expect(bounds.left, 22);
        expect(bounds.right, size.width - 22);
      }

      tester.view.physicalSize = const Size(960, 540);
      await tester.pumpWidget(JellumeApp(app: app));
      await tester.pumpAndSettle();
      expect(
        tester.getRect(content).left,
        tester.getRect(find.byType(NavigationRail)).right,
      );

      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      expect(find.byType(NavigationRail), findsNothing);
      expect(tester.getRect(content).left, 0);
    },
  );

  for (final television in [true, false]) {
    testWidgets('Browsing and playback effects with television=$television', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final app = AppState(await SharedPreferences.getInstance());
      addTearDown(app.dispose);
      await tester.pumpWidget(JellumeApp(app: app, television: television));
      await tester.pumpAndSettle();

      final shell = tester.element(find.byType(MobileShell));
      final navigator = Navigator.of(shell);
      expect(MediaQuery.disableAnimationsOf(shell), television);
      final route = MaterialPageRoute<void>(
        builder: (_) => const Scaffold(
          body: Column(
            children: [
              Glass(child: Text('Browsing surface')),
              ArtworkControlGlass(child: Text('Artwork control')),
              PlaybackGlass.controls(
                radius: 20,
                child: Text('Player controls'),
              ),
            ],
          ),
        ),
      );
      navigator.push(route);
      await tester.pumpAndSettle();
      expect(route.transitionDuration == Duration.zero, television);
      expect(route.reverseTransitionDuration == Duration.zero, television);
      final controls = find.byType(PlaybackGlass);
      expect(controls, findsOneWidget);
      expect(
        find.descendant(of: controls, matching: find.byType(BackdropFilter)),
        findsOneWidget,
      );
      if (television) {
        expect(find.byType(BackdropFilter), findsOneWidget);
        expect(find.byType(liquid.GlassContainer), findsNothing);
      }

      showPlaybackMenuSheet(
        tester.element(controls),
        title: 'Playback options',
        options: const Text('Speed'),
      );
      await tester.pumpAndSettle();
      final options = find.text('Playback options');
      final menu = ModalRoute.of(tester.element(options))!;
      expect(menu.transitionDuration, const Duration(milliseconds: 200));
      expect(menu.reverseTransitionDuration, const Duration(milliseconds: 200));
      expect(find.byType(PlaybackGlass), findsNWidgets(2));
      if (television) expect(find.byType(BackdropFilter), findsNWidgets(2));
    });
  }

  testWidgets('TV remote can open the server form and edit a field', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(960, 540);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final app = AppState(await SharedPreferences.getInstance());
    addTearDown(app.dispose);
    app.settings = {...AppState.defaults, 'language': 'zh-Hans'};
    await tester.pumpWidget(JellumeApp(app: app, television: true));
    await tester.pumpAndSettle();

    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }

    await press(LogicalKeyboardKey.arrowDown);
    await press(LogicalKeyboardKey.select);
    final form = find.byType(ServerForm);
    expect(form, findsOneWidget);
    expect(tester.testTextInput.isVisible, isFalse);

    await press(LogicalKeyboardKey.arrowDown);
    await press(LogicalKeyboardKey.select);
    final dialog = find.byType(AlertDialog);
    final editor = find.descendant(
      of: dialog,
      matching: find.byType(TextField),
    );
    expect(dialog, findsOneWidget);
    await tester.enterText(editor, 'TV fixture');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(dialog, findsNothing);
    expect(
      find.descendant(of: form, matching: find.text('TV fixture')),
      findsOneWidget,
    );
    await press(LogicalKeyboardKey.select);
    expect(dialog, findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await press(LogicalKeyboardKey.arrowUp);
    expect(_hasFocus(find.widgetWithText(TextButton, '服务器')), isTrue);
  });

  for (final provider in ['googleDrive', 'webDav']) {
    testWidgets('TV $provider backup moves from passphrase to both actions', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(640, 360);
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({
        'cloudBackup/provider': provider,
      });
      final app = AppState(await SharedPreferences.getInstance());
      addTearDown(app.dispose);
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: const TvMode(
            enabled: true,
            child: MaterialApp(home: SyncPage()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final selectedProvider = provider == 'webDav' ? 'WebDAV' : 'Google Drive';
      expect(
        _hasFocus(find.widgetWithText(GlassActionButton, selectedProvider)),
        isTrue,
      );
      final passphrase = _tvField('加密口令（至少 10 字符）');
      for (var i = 0; i < 8 && !_hasFocus(passphrase); i++) {
        await _key(tester, LogicalKeyboardKey.arrowDown);
        expect(tester.testTextInput.isVisible, isFalse);
      }
      expect(_hasFocus(passphrase), isTrue);
      await _key(tester, LogicalKeyboardKey.select);
      final dialog = find.byType(AlertDialog);
      final editor = find.descendant(
        of: dialog,
        matching: find.byType(TextField),
      );
      expect(tester.widget<TextField>(editor).obscureText, isTrue);
      expect(tester.widget<TextField>(editor).enableSuggestions, isFalse);
      await tester.enterText(editor, 'test');
      if (provider == 'webDav') {
        await _key(tester, LogicalKeyboardKey.arrowDown);
        final confirm = find.widgetWithText(FilledButton, '确认');
        expect(_hasFocus(confirm), isTrue);
        await _key(tester, LogicalKeyboardKey.select);
      } else {
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
      }
      expect(dialog, findsNothing);
      expect(_hasFocus(passphrase), isTrue);
      expect(
        tester
            .widget<TextField>(
              find.descendant(of: passphrase, matching: find.byType(TextField)),
            )
            .controller!
            .text,
        'test',
      );

      final upload = find.widgetWithText(GlassActionButton, '预览并上传');
      final restore = find.widgetWithText(GlassActionButton, '预览并恢复');
      await _key(tester, LogicalKeyboardKey.arrowDown);
      expect(_hasFocus(restore), isTrue);
      await _key(tester, LogicalKeyboardKey.arrowLeft);
      expect(_hasFocus(upload), isTrue);
      await _key(tester, LogicalKeyboardKey.arrowRight);
      expect(_hasFocus(restore), isTrue);
      await _key(tester, LogicalKeyboardKey.select);
      final errorMessage = find.text('加密口令至少 10 个字符');
      await tester.scrollUntilVisible(
        errorMessage,
        160,
        scrollable: find.byWidgetPredicate(
          (widget) =>
              widget is Scrollable &&
              widget.axisDirection == AxisDirection.down,
        ),
      );
      expect(errorMessage, findsOneWidget);
    });
  }

  testWidgets('TV filter search can move focus to filter options', (
    tester,
  ) async {
    await _openTvPage(
      tester,
      Scaffold(
        body: FilterSheet(
          server: fixtureServer,
          container: library,
          initial: const {},
        ),
      ),
    );
    await _editWithRemote(tester, '搜索选项', '2026');
    expect(find.widgetWithText(FilterChip, '2026'), findsOneWidget);
    expect(find.widgetWithText(FilterChip, '科幻'), findsNothing);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_hasFocus(find.widgetWithText(CheckboxListTile, '仅看收藏')), isTrue);
  });

  testWidgets('TV remote scrolls across the detail summary and back to top', (
    tester,
  ) async {
    final api = _DetailFixtureApi();
    await _openTvPage(
      tester,
      DetailPage(server: fixtureServer, initial: api.itemFixture),
      api: api,
    );
    final expand = find.widgetWithText(TextButton, '展开简介');
    await _focusControl(tester, expand);
    await _key(tester, LogicalKeyboardKey.select);
    expect(find.text('收起简介'), findsOneWidget);

    final scroll = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    // Traversal may reveal the collapse control below the text. Verify both
    // directions with only the remote after reaching the end of the page.
    for (var i = 0; i < 24 && scroll.pixels < scroll.maxScrollExtent; i++) {
      await _key(tester, LogicalKeyboardKey.arrowDown);
    }
    expect(scroll.pixels, scroll.maxScrollExtent);
    expect(scroll.pixels, greaterThan(scroll.viewportDimension));
    final bottom = scroll.pixels;
    await _key(tester, LogicalKeyboardKey.arrowUp);
    for (var i = 0; i < 24 && scroll.pixels > 0; i++) {
      await _key(tester, LogicalKeyboardKey.arrowUp);
    }
    expect(scroll.pixels, scroll.minScrollExtent);
    expect(scroll.pixels, lessThan(bottom));
    expect(find.text('Long detail').hitTestable(), findsOneWidget);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(FocusManager.instance.primaryFocus, isNotNull);
  });

  testWidgets('TV remote opens series watch history and restores card focus', (
    tester,
  ) async {
    MediaItem episode(int index) => MediaItem({
      'Id': 'episode-$index',
      'Name': 'Episode $index',
      'Type': 'Episode',
      'SeriesId': 'series',
      'SeriesName': 'Test Series',
      'UserData': {'Played': true},
    });
    final episodes = [episode(1), episode(2)];
    final api = FixtureApi()
      ..onQuery = (params, _) async {
        final items = params['ParentId'] == 'series'
            ? episodes
            : [media('Movie'), ...episodes];
        return MediaPage(items, items.length);
      };
    await _openTvPage(
      tester,
      const Scaffold(
        body: SearchHistoryPage(server: fixtureServer, history: true),
      ),
      api: api,
    );
    final series = find.widgetWithText(MediaCard, 'Test Series');
    expect(series, findsOneWidget);
    expect(tester.widget<MediaCard>(series).landscape, isFalse);
    final movie = find.widgetWithText(MediaCard, 'Movie');
    await _focusControl(tester, movie);
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(_hasFocus(series), isTrue);
    await _key(tester, LogicalKeyboardKey.select);
    expect(find.text('Test Series · 观看记录'), findsOneWidget);
    expect(
      tester
          .widget<MediaCard>(find.widgetWithText(MediaCard, 'Episode 1'))
          .landscape,
      isTrue,
    );
    expect(find.text('Movie'), findsNothing);
    expect(api.calls.last.params['ParentId'], 'series');

    expect(find.byType(GlassBackButton), findsNothing);
    expect(_hasFocus(find.widgetWithText(MediaCard, 'Episode 1')), isTrue);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_hasFocus(find.widgetWithText(MediaCard, 'Episode 2')), isTrue);
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(_hasFocus(find.widgetWithText(MediaCard, 'Episode 1')), isTrue);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(_hasFocus(series), isTrue);
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(_hasFocus(movie), isTrue);
  });

  for (final apple in [false, true]) {
    final platform = apple ? 'Apple' : 'Android';
    testWidgets('$platform TV remote changes STRM and restores focus', (
      tester,
    ) async {
      final server = Server.fromJson({
        ...fixtureServer.toJson(),
        'id': 'emby',
        'name': 'Emby test',
        'protocol': 'emby',
      });
      final app = await _openTvPage(
        tester,
        Scaffold(body: ServersPage(open: (_) {})),
        servers: [server, fixtureServer],
        appleTv: apple,
      );
      final menu = find.byTooltip('服务器操作').first;
      final setting = find.widgetWithText(ListTile, 'STRM 播放方式');
      expect(_hasFocus(find.widgetWithText(ListTile, server.name)), isTrue);
      await _key(tester, LogicalKeyboardKey.arrowRight);
      expect(_hasFocus(menu), isTrue);
      await _key(tester, LogicalKeyboardKey.select);
      expect(_hasFocus(find.widgetWithText(ListTile, '编辑服务器')), isTrue);
      await _key(tester, LogicalKeyboardKey.arrowDown);
      expect(_hasFocus(setting), isTrue);
      await _key(tester, LogicalKeyboardKey.select);
      expect(_hasFocus(find.widgetWithText(ListTile, '自动').last), isTrue);
      await _key(tester, LogicalKeyboardKey.arrowDown);
      expect(_hasFocus(find.widgetWithText(ListTile, '仅服务器中转')), isTrue);
      await _key(tester, LogicalKeyboardKey.arrowDown);
      final direct = find.widgetWithText(ListTile, '仅直链');
      expect(_hasFocus(direct), isTrue);
      expect(direct.hitTestable(), findsOneWidget);
      await _key(tester, LogicalKeyboardKey.select);
      expect(app.strmPlaybackMode(server), StrmPlaybackMode.directOnly);
      expect(app.strmPlaybackMode(fixtureServer), StrmPlaybackMode.auto);
      expect(_hasFocus(setting), isTrue);
      await _key(tester, LogicalKeyboardKey.select);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(_hasFocus(setting), isTrue);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(_hasFocus(menu), isTrue);
    });
  }

  testWidgets('TV remote scrolls through the server list and back', (
    tester,
  ) async {
    final opened = <String>[];
    await _openTvPage(
      tester,
      Scaffold(body: ServersPage(open: (server) => opened.add(server.id))),
      servers: [
        for (var i = 0; i < 14; i++)
          Server.fromJson({
            ...fixtureServer.toJson(),
            'id': 'server-$i',
            'name': 'Server $i',
          }),
      ],
    );
    final first = find.widgetWithText(ListTile, 'Server 0');
    final last = find.widgetWithText(ListTile, 'Server 13');
    await _focusControl(tester, first);

    for (var i = 0; i < 30 && !_hasFocus(last); i++) {
      await _key(tester, LogicalKeyboardKey.arrowDown);
    }
    expect(_hasFocus(last), isTrue);
    expect(last.hitTestable(), findsOneWidget);
    await _key(tester, LogicalKeyboardKey.select);
    expect(opened, ['server-13']);
    for (var i = 0; i < 30 && !_hasFocus(first); i++) {
      await _key(tester, LogicalKeyboardKey.arrowUp);
    }
    expect(_hasFocus(first), isTrue);
    expect(first.hitTestable(), findsOneWidget);
  });

  testWidgets('TV can focus and scroll a view that contains only text', (
    tester,
  ) async {
    await _openTvPage(
      tester,
      const Scaffold(
        body: SingleChildScrollView(
          child: SizedBox(height: 1500, child: Text('Long content')),
        ),
      ),
    );
    final position = tester
        .state<ScrollableState>(find.byType(Scrollable))
        .position;
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    if (!position.isScrollingNotifier.value) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
    }
    await tester.pump(const Duration(milliseconds: 35));
    final inMotion = position.pixels;
    await tester.pumpAndSettle();
    expect(inMotion, inExclusiveRange(0, position.pixels));
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(position.pixels, position.minScrollExtent);
  });

  testWidgets('TV library sort can leave choices and apply them', (
    tester,
  ) async {
    final app = await _openTvPage(
      tester,
      BrowsePage(server: fixtureServer, title: '电影', container: library),
    );
    final trigger = find.byTooltip('排序方式');
    await _focusControl(tester, trigger);
    await _key(tester, LogicalKeyboardKey.select);
    final descending = find.widgetWithText(ChoiceChip, '降序');
    await _focusControl(tester, descending);
    await _key(tester, LogicalKeyboardKey.select);
    expect(tester.widget<ChoiceChip>(descending).selected, isTrue);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    final done = find.widgetWithText(FilledButton, '完成');
    expect(_hasFocus(done), isTrue);
    await _key(tester, LogicalKeyboardKey.select);
    expect(
      app.libraryPreference(fixtureServer, library.id)['order'],
      'Descending',
    );

    expect(_hasFocus(trigger), isTrue);
    await _key(tester, LogicalKeyboardKey.select);
    expect(find.byType(BackButtonIcon), findsNothing);
    final ascending = find.widgetWithText(ChoiceChip, '升序');
    await _focusControl(tester, ascending);
    await _key(tester, LogicalKeyboardKey.select);
    final cancel = find.widgetWithText(TextButton, '取消');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_hasFocus(done), isTrue);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_hasFocus(cancel), isTrue);
    await _key(tester, LogicalKeyboardKey.select);
    expect(find.text('取消'), findsNothing);
    expect(
      app.libraryPreference(fixtureServer, library.id)['order'],
      'Descending',
    );
  });

  testWidgets('TV library category search can focus the matching category', (
    tester,
  ) async {
    await _openTvPage(
      tester,
      BrowsePage(server: fixtureServer, title: '电影', container: library),
    );
    await tester.tap(find.byTooltip('视图'));
    await tester.pumpAndSettle();
    final genres = find.byWidgetPredicate(
      (widget) => widget is PopupMenuItem<String> && widget.value == 'genres',
    );
    await _focusControl(tester, genres);
    await _key(tester, LogicalKeyboardKey.select);
    await _editWithRemote(tester, '搜索类型或标签', '科');
    expect(find.text('冒险'), findsNothing);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_hasFocus(find.widgetWithText(PressableCard, '科幻')), isTrue);
  });

  testWidgets(
    'TV playback settings can leave sliders and edit the cache size',
    (tester) async {
      final app = await _openTvPage(
        tester,
        const SettingsDetail(group: 'playback'),
      );
      final sliders = find.byType(Slider);
      await _focusControl(tester, sliders.first);
      final original = app.value('rewindSeconds');
      await _key(tester, LogicalKeyboardKey.arrowRight);
      expect(app.value('rewindSeconds'), greaterThan(original));
      await _key(tester, LogicalKeyboardKey.arrowDown);
      expect(_hasFocus(sliders.at(1)), isTrue);
      // The Android-only external player toggle sits between the sliders
      // and the cache fields; the remote must land on it and operate it.
      await _key(tester, LogicalKeyboardKey.arrowDown);
      final externalToggle = find.widgetWithText(
        SwitchListTile,
        '使用外部播放器',
      );
      expect(_hasFocus(externalToggle), isTrue);
      expect(app.flag('useExternalPlayer'), isFalse);
      await _key(tester, LogicalKeyboardKey.select);
      expect(app.flag('useExternalPlayer'), isTrue);
      await _key(tester, LogicalKeyboardKey.arrowDown);
      expect(_hasFocus(_tvField('预读缓存上限')), isTrue);
      await _editWithRemote(tester, '预读缓存上限', '9000');
      expect(app.value(forwardCacheSetting), 8192);
      await _key(tester, LogicalKeyboardKey.arrowDown);
      expect(_hasFocus(_tvField('回退缓存上限')), isTrue);
      await _editWithRemote(tester, '回退缓存上限', '600');
      await _key(tester, LogicalKeyboardKey.arrowUp);
      expect(_hasFocus(_tvField('预读缓存上限')), isTrue);
      expect(app.value(backCacheSetting), 600);
      expect(app.value(tvBackCacheSetting), 32);
    },
  );

  testWidgets('Apple TV remote edits and restores both MPV cache fields', (
    tester,
  ) async {
    final app = await _openTvPage(
      tester,
      const SettingsDetail(group: 'playback'),
      appleTv: true,
    );
    expect(app.value(tvForwardCacheSetting), 128);
    expect(app.value(tvBackCacheSetting), 32);
    // The external player toggle is Android-only and must not appear here.
    expect(find.text('使用外部播放器'), findsNothing);
    await _focusControl(tester, find.byType(Slider).last);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_hasFocus(_tvField('预读缓存上限')), isTrue);
    await _editWithRemote(tester, '预读缓存上限', '9999');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_hasFocus(_tvField('回退缓存上限')), isTrue);
    await _editWithRemote(tester, '回退缓存上限', '0');
    await _key(tester, LogicalKeyboardKey.arrowUp);
    expect(_hasFocus(_tvField('预读缓存上限')), isTrue);
    expect(app.value(tvForwardCacheSetting), 8192);
    expect(app.value(tvBackCacheSetting), 1);
    expect(app.value('playerCacheSizeMB'), 150);
    expect(
      app.preferences.getString('settings'),
      contains('"tvBackCacheMiB":1'),
    );
    await app.resetSettings();
    await tester.pumpAndSettle();
    expect(find.text('128'), findsOneWidget);
    expect(find.text('32'), findsOneWidget);
  });

  for (final appleTv in [true, false]) {
    testWidgets(
      'TV remote can edit all four identity fields and return to the trigger (Apple TV $appleTv)',
      (tester) async {
        final app = await _openTvPage(
          tester,
          const SettingsDetail(group: 'general'),
          appleTv: appleTv,
        );
        final target = _tvField('自定义 UA');
        final module = find.byKey(const ValueKey('setting/defaultModule'));
        await _focusControl(tester, module);
        await _key(tester, LogicalKeyboardKey.arrowDown);
        final entry = find.widgetWithText(ListTile, '客户端标识');
        expect(_hasFocus(entry), isTrue);
        await _key(tester, LogicalKeyboardKey.select);
        expect(_hasFocus(target), isTrue);
        await _editWithRemote(tester, '自定义 UA', 'MyTV/2.0');
        expect(app.text(customUserAgentSetting), 'MyTV/2.0');
        await _key(tester, LogicalKeyboardKey.select);
        await tester.enterText(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(TextField),
          ),
          'discard',
        );
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(_hasFocus(target), isTrue);
        expect(app.text(customUserAgentSetting), 'MyTV/2.0');
        await _editWithRemote(tester, '自定义 UA', '');
        expect(app.text(customUserAgentSetting), isEmpty);
        for (final field in IdentityField.values.skip(1)) {
          await _key(tester, LogicalKeyboardKey.arrowDown);
          expect(_hasFocus(_tvField(field.label)), isTrue);
          await _editWithRemote(tester, field.label, 'TV-${field.name}');
          expect(app.text(field.key), 'TV-${field.name}');
        }
        for (final field in IdentityField.values.reversed.skip(1)) {
          await _key(tester, LogicalKeyboardKey.arrowUp);
          expect(_hasFocus(_tvField(field.label)), isTrue);
        }
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(_hasFocus(entry), isTrue);
        expect(find.text('HTTP 连接提醒'), findsNothing);
        await _key(tester, LogicalKeyboardKey.arrowDown);
        expect(_hasFocus(find.widgetWithText(ListTile, 'Trakt')), isTrue);
        await _key(tester, LogicalKeyboardKey.arrowUp);
        expect(_hasFocus(entry), isTrue);
        await _key(tester, LogicalKeyboardKey.arrowUp);
        expect(_hasFocus(module), isTrue);
      },
    );
  }

  testWidgets('TV danmaku settings can move from the URL to the slider', (
    tester,
  ) async {
    final app = await _openTvPage(
      tester,
      const SettingsDetail(group: 'danmaku'),
    );
    const address = 'https://fixture.invalid/api';
    await _editWithRemote(tester, '弹弹play 兼容 API 地址', address);
    expect(app.text('danmakuApiUrl'), address);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_hasFocus(find.byType(Slider).first), isTrue);
  });

  testWidgets('TV poster count enforces digits and can move to presets', (
    tester,
  ) async {
    await _openTvPage(
      tester,
      LibraryPosterExportPage(server: fixtureServer, library: library),
    );
    final split = find.widgetWithText(TextButton, '拆分方式');
    await _focusControl(tester, split);
    await _key(tester, LogicalKeyboardKey.select);
    await _editWithRemote(tester, '每张长图包含', '2x5');
    final count = tester.widget<TextField>(
      find.byKey(const ValueKey('poster-count')),
    );
    expect(count.controller!.text, '25');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    final preset = find.byWidgetPredicate(
      (widget) =>
          widget is GlassOptionButton &&
          (widget.label.endsWith(' 部') || widget.label == '整库一张'),
    );
    expect(_hasFocus(preset), isTrue);
  });

  testWidgets('TV restores the selected poster focus on return', (
    tester,
  ) async {
    final opened = <String>[];
    await tester.pumpWidget(
      TvMode(
        enabled: true,
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Row(
                children: [
                  for (final item in ['Alpha', 'Beta', 'Gamma'])
                    TvAction(
                      child: SizedBox(
                        width: 120,
                        height: 160,
                        child: Text(item),
                      ),
                      onPressed: () {
                        opened.add(item);
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) =>
                                const Scaffold(body: Text('Detail')),
                          ),
                        );
                      },
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    for (var i = 0; i < 2; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(opened, ['Beta']);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(opened, ['Beta', 'Beta']);
  });
}
