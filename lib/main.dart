import 'dart:async';
import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as liquid;
// The package publishes resolved strip geometry, but its native edge signal
// distinguishes UIKit's strip from ordinary asymmetric screen insets.
// ignore: implementation_imports
import 'package:liquid_glass_widgets/src/widgets/surfaces/vertical_bar_regions.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/apple_tv.dart';
import 'core/artwork_cache.dart';
import 'core/distribution.dart';
import 'core/error_reports.dart';
import 'core/state.dart';
import 'core/top_shelf.dart';
import 'l10n/strings.dart';
import 'player/hardware_decoding.dart';
import 'player/player_cache.dart';
import 'player/progress_recovery.dart';
import 'player/tv_disk_cache.dart';
import 'ui/components.dart';
import 'ui/distribution_gate.dart';
import 'ui/duo_route_geometry.dart';
import 'ui/detail.dart';
import 'core/models.dart';
import 'ui/home.dart';
import 'ui/search_history.dart';
import 'ui/servers.dart';
import 'ui/settings.dart';
import 'ui/theme.dart';
import 'ui/tv_mode.dart';
import 'ui/tab_bar_glass.dart';
import 'ui/page_visibility.dart';
import 'ui/report_dialog.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final androidTv = await TvMode.detectAndroidTv();
  if (androidTv || isAppleTv) {
    // A TV remote has focus before its first key event.
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTraditional;
  }
  final reports = await ErrorReports.start(
    isAppleTv
        ? 'tvOS'
        : androidTv
        ? 'Android TV'
        : defaultTargetPlatform.name,
  );
  if (!isAppleTv) {
    MediaKit.ensureInitialized();
    unawaited(PlayerCacheStorage.instance.cleanupStale());
  } else {
    unawaited(TvDiskCache.storage.cleanupStale());
  }
  if (!androidTv) await Glass.initialize();
  final app = AppState(
    await SharedPreferences.getInstance(),
    reports: reports,
    supportsNetworkProxy: androidTv || isAppleTv,
    supportsDirectMediaCodec: await detectDirectMediaCodecSupport(
      androidTv: androidTv,
    ),
  );
  await app.load();
  await app.badges.restore();
  runApp(JellumeApp(app: app, television: androidTv, appleTv: isAppleTv));
}

class JellumeApp extends StatefulWidget {
  final AppState app;
  final DistributionPolicy? distribution;
  final bool television, appleTv;
  const JellumeApp({
    super.key,
    required this.app,
    this.distribution,
    this.television = false,
    this.appleTv = false,
  });
  @override
  State<JellumeApp> createState() => _JellumeAppState();
}

class _JellumeAppState extends State<JellumeApp> with WidgetsBindingObserver {
  final observer = BrowseRouteObserver();
  final _messenger = GlobalKey<ScaffoldMessengerState>();
  PersistenceError? _lastError;

  void _reportWriteFailure() {
    final error = app.settingsWriteError;
    if (error == null || identical(error, _lastError)) return;
    _lastError = error;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !identical(error, _lastError)) return;
      final messenger = _messenger.currentState;
      if (messenger == null) return;
      messenger.showSnackBar(
        SnackBar(content: Text(messenger.context.tr(error.message))),
      );
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  final _tvTraversal = ReadingOrderTraversalPolicy(
    requestFocusCallback: tvRequestFocus,
  );
  late int _accentColor;
  late ThemeData _theme, _darkTheme;
  late ThemeMode _themeMode;
  late String _language;
  DistributionPolicy get policy =>
      widget.distribution ?? DistributionPolicy.current;
  AppState get app => widget.app;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _accentColor = app.value('accentColor').toInt();
    _theme = createAppTheme(Color(_accentColor), Brightness.light);
    _darkTheme = createAppTheme(Color(_accentColor), Brightness.dark);
    _themeMode = appThemeMode(app.text('themeMode'));
    _language = app.text('language');
    ProgressRecovery(app).attach();
    app.reports?.setForeground(true);
    app.trakt.setForeground(true);
    app.addListener(_updateTheme);
    _reportWriteFailure();
  }

  @override
  void didUpdateWidget(JellumeApp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.app, app)) return;
    ProgressRecovery(oldWidget.app).detach();
    oldWidget.app.reports?.setForeground(false);
    oldWidget.app.trakt.setForeground(false);
    oldWidget.app.removeListener(_updateTheme);
    ProgressRecovery(app).attach();
    app.reports?.setForeground(true);
    app.trakt.setForeground(true);
    app.addListener(_updateTheme);
    _reportWriteFailure();
    _refreshTheme();
  }

  bool _refreshTheme() {
    final color = app.value('accentColor').toInt();
    final mode = appThemeMode(app.text('themeMode'));
    final language = app.text('language');
    final changed =
        color != _accentColor || mode != _themeMode || language != _language;
    _language = language;
    if (color != _accentColor) {
      _accentColor = color;
      _theme = createAppTheme(Color(color), Brightness.light);
      _darkTheme = createAppTheme(Color(color), Brightness.dark);
    }
    _themeMode = mode;
    return changed;
  }

  void _updateTheme() {
    _reportWriteFailure();
    // AppScope still forwards every state notification to its dependents.
    // Rebuild MaterialApp only when the accent, appearance or language changes;
    // changing appearance alone keeps both cached themes.
    if (_refreshTheme()) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    ProgressRecovery(app).setForeground(state == AppLifecycleState.resumed);
    app.reports?.setForeground(state == AppLifecycleState.resumed);
    app.trakt.setForeground(state == AppLifecycleState.resumed);
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      unawaited(ArtworkCache.instance.flush().catchError((Object _) {}));
    }
  }

  @override
  void dispose() {
    ProgressRecovery(app).detach();
    app.reports?.setForeground(false);
    app.trakt.setForeground(false);
    observer.dispose();
    app.removeListener(_updateTheme);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final lightweight = widget.television;
    final television = lightweight || widget.appleTv;
    final material = MaterialApp(
      scaffoldMessengerKey: _messenger,
      debugShowCheckedModeBanner: false,
      navigatorObservers: [observer],
      scrollBehavior: television ? const TvScrollBehavior() : null,
      themeAnimationStyle: lightweight ? AnimationStyle.noAnimation : null,
      builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
        value: isDark(context)
            ? SystemUiOverlayStyle.light.copyWith(
                systemNavigationBarColor: Colors.transparent,
              )
            : SystemUiOverlayStyle.dark.copyWith(
                systemNavigationBarColor: Colors.transparent,
              ),
        // The glass and video plugins still read the SDK's theme and locale.
        // ignore: deprecated_member_use
        child: MaterialUiCompatibilityBridge(
          child: DistributionGate(
            policy: policy,
            child: (_) => NavigationActivity(
              observer: observer,
              child: lightweight
                  ? MediaQuery(
                      data: MediaQuery.of(context)
                          .copyWith(disableAnimations: true),
                      child: MediaQuery.withClampedTextScaling(
                        minScaleFactor: 1.12,
                        child: FocusTraversalGroup(
                          policy: _tvTraversal,
                          child: child!,
                        ),
                      ),
                    )
                  : television
                  ? MediaQuery.withClampedTextScaling(
                      minScaleFactor: widget.appleTv ? 1.42 : 1.12,
                      child: FocusTraversalGroup(
                        policy: _tvTraversal,
                        child: child!,
                      ),
                    )
                  : DuoRouteGeometry(child: child!),
            ),
          ),
        ),
      ),
      title: 'Jellume',
      locale: appLocale(_language),
      supportedLocales: appSupportedLocales,
      localeListResolutionCallback: resolveAppLocale,
      localizationsDelegates: const [
        AppStrings.delegate,
        ...GlobalMaterialLocalizations.delegates,
      ],
      theme: television
          ? tvTheme(_theme, focus: true, lightweightRendering: lightweight)
          : _theme,
      darkTheme: television
          ? tvTheme(_darkTheme, focus: true, lightweightRendering: lightweight)
          : _darkTheme,
      themeMode: _themeMode,
      home: MobileShell(distribution: policy),
      onGenerateRoute: widget.appleTv ? _topShelfRoute : null,
    );
    return AppScope(
      state: app,
      child: TvMode(
        enabled: television,
        televisionDevice: television,
        lightweightRendering: lightweight,
        // Keep the system preference separate from Android TV's static glass.
        reduceMotion: MediaQuery.maybeDisableAnimationsOf(context),
        appleTv: widget.appleTv,
        child: lightweight
            ? material
            : liquid.LiquidGlassWidgets.wrap(
                brightnessResolver: Theme.maybeBrightnessOf,
                child: material,
              ),
      ),
    );
  }

  @override
  Future<bool> didPushRouteInformation(RouteInformation information) async {
    if (!widget.appleTv || information.uri.scheme != 'jellume-tv') return false;
    final route = _topShelfRoute(
      RouteSettings(name: information.uri.toString()),
    );
    final navigator = observer.navigator;
    if (route != null && navigator != null) unawaited(navigator.push(route));
    return true;
  }

  Route<void>? _topShelfRoute(RouteSettings settings) {
    final uri = Uri.tryParse(settings.name ?? '');
    if (uri?.scheme != 'jellume-tv' || uri?.host != 'shelf') return null;
    final server = app.active;
    final id = uri!.queryParameters['id'];
    if (server == null ||
        id == null ||
        id.isEmpty ||
        app.api(server).artworkAccount != uri.queryParameters['account']) {
      return null;
    }
    return MaterialPageRoute<void>(
      settings: settings,
      builder: (_) => DetailPage(
        server: server,
        initial: MediaItem({'Id': id, 'Name': uri.queryParameters['title']}),
      ),
    );
  }
}

class MobileShell extends StatefulWidget {
  final DistributionPolicy? distribution;
  const MobileShell({super.key, this.distribution});
  @override
  State<MobileShell> createState() => _MobileShellState();
}

class _MobileShellState extends State<MobileShell> {
  bool _promptScheduled = false;
  final _liveBackdrop = SnapshotController();
  int tab = 0;
  bool initialized = false;
  final Set<int> loaded = {};
  TopShelfPublisher? _topShelf;
  static const labels = ['首页', '服务器', '搜索', '记录', '设置'];
  static const icons = [
    CupertinoIcons.house,
    CupertinoIcons.square_stack_3d_up,
    CupertinoIcons.search,
    CupertinoIcons.clock,
    CupertinoIcons.gear,
  ];
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final app = AppScope.select(context, (s) => s.active)!;
    if (TvMode.isAppleTv(context) && !identical(_topShelf?.app, app)) {
      _topShelf?.dispose();
      _topShelf = TopShelfPublisher(app);
      loaded.add(0);
    }
    if (!initialized) {
      initialized = true;
      tab = app.active == null
          ? 1
          : app.value('defaultModule').round().clamp(0, 4);
    }
    loaded.add(tab);
  }

  void select(int value) => setState(() {
    tab = value;
    loaded.add(value);
  });

  @override
  void dispose() {
    _topShelf?.dispose();
    _liveBackdrop.dispose();
    super.dispose();
  }

  Widget _tabBar(
    BuildContext context, {
    required bool liveLens,
    bool vertical = false,
  }) {
    final dark = isDark(context);
    final scheme = Theme.of(context).colorScheme;
    final primary = glassControlForeground(scheme);
    final lensTint = Color.lerp(Colors.white, scheme.surfaceTint, .45)!;
    final secondary = dark ? const Color(0xffdedede) : const Color(0xff505050);
    final textScaler = MediaQuery.textScalerOf(context);
    if (liveLens || vertical) {
      final bar = liquid.GlassTabBar.bottom(
        tabs: List.generate(
          labels.length,
          (i) => liquid.GlassTab(
            icon: Icon(icons[i]),
            label: context.tr(labels[i]),
          ),
        ),
        selectedIndex: tab,
        onTabSelected: select,
        horizontalPadding: 0,
        verticalPadding: 0,
        barHeight: TabBarGlass.height(textScaler),
        barBorderRadius: 100,
        iconSize: 25,
        labelFontSize: 12,
        iconLabelSpacing: 3,
        selectedLabelStyle: const TextStyle(fontWeight: FontWeight.w700),
        unselectedLabelStyle: const TextStyle(fontWeight: FontWeight.w600),
        selectedIconColor: primary,
        selectedLabelColor: primary,
        unselectedIconColor: secondary,
        unselectedLabelColor: secondary,
        settings: Glass.navigationSettings(dark: dark).copyWith(
          glassColor: dark ? const Color(0x66262626) : const Color(0x55ffffff),
          saturation: 1,
          frostOpacity: .27,
          thickness: 34,
          rimLight: 1.55,
          refractiveIndex: 1.34,
        ),
        interactionGlowColor: lensTint.withValues(alpha: .25),
        indicatorColor: lensTint.withValues(alpha: dark ? .14 : .31),
        indicatorSettings: liquid.LiquidGlassSettings.ios27Indicator.copyWith(
          refractiveIndex: 1.32,
          thickness: 34,
          rimLight: 1.65,
          lightIntensity: .48,
          fresnelStrength: .55,
          glassColor: lensTint.withValues(alpha: dark ? .10 : .20),
          saturation: 1,
        ),
        quality: liveLens
            ? Glass.navigationQuality
            : liquid.GlassQuality.minimal,
      );
      return vertical ? bar : liquid.GlassVerticalBar.disabled(child: bar);
    }

    return SizedBox(
      height: TabBarGlass.height(textScaler),
      child: Material(
        type: MaterialType.transparency,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: List.generate(labels.length, (i) {
              final selected = tab == i;
              final label = context.tr(labels[i]);
              final color = selected ? primary : secondary;
              return Expanded(
                child: Semantics(
                  selected: selected,
                  button: true,
                  label: label,
                  child: DecoratedBox(
                    decoration: selected
                        ? selectionLens(context, lensTint)
                        : const BoxDecoration(),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(26),
                      onTap: () => select(i),
                      child: Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(icons[i], size: 24, color: color),
                            const SizedBox(height: 4),
                            ExcludeSemantics(
                              child: Text(
                                label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11,
                                  color: color,
                                  fontWeight: selected
                                      ? FontWeight.w700
                                      : FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              );
            }),
          ),
        ),
      ),
    );
  }

  Widget _duoTabBar(
    BuildContext context,
    liquid.GlassVerticalBarData bar, {
    required bool liveLens,
  }) {
    const extent = liquid.GlassVerticalBarMetrics.controlExtent;
    final trailing = bar.edge == liquid.GlassVerticalBarEdge.trailing;
    final edgeInset = bar.width - liquid.GlassVerticalBarMetrics.inset - extent;
    final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    return LayoutBuilder(
      builder: (context, constraints) {
        final availableHeight = constraints.maxHeight - bar.bottom;
        final capsuleHeight =
            labels.length * liquid.GlassVerticalBarMetrics.itemExtent +
            liquid.GlassVerticalBarMetrics.spacing;
        if (availableHeight >= capsuleHeight) {
          return _tabBar(context, liveLens: liveLens, vertical: true);
        }

        // A camera cutout behind the keyboard no longer shortens the strip.
        return Padding(
          padding: EdgeInsetsDirectional.only(
            start: trailing ? 0 : edgeInset,
            end: trailing ? edgeInset : 0,
            bottom: math.max(
              liquid.GlassVerticalBarMetrics.edgeMargin,
              bar.bottom - keyboardInset,
            ),
          ),
          child: Align(
            alignment: trailing
                ? AlignmentDirectional.bottomEnd
                : AlignmentDirectional.bottomStart,
            child: SizedBox(
              width: extent,
              child: Glass(
                effect: GlassEffect.scrollOverlay,
                prominent: true,
                radius: extent / 2,
                padding: EdgeInsets.zero,
                child: SingleChildScrollView(
                  primary: false,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (var i = 0; i < labels.length; i++)
                        IconButton(
                          constraints: const BoxConstraints.tightFor(
                            width: extent,
                            height: extent,
                          ),
                          isSelected: tab == i,
                          selectedIcon: Icon(
                            icons[i],
                            color: glassControlForeground(
                              Theme.of(context).colorScheme,
                            ),
                          ),
                          icon: Icon(icons[i]),
                          tooltip: context.tr(labels[i]),
                          onPressed: () => select(i),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final reports = AppScope.select(context, (s) => s.reports)?.reports;
    final pending = reports?.previous;
    if (!_promptScheduled &&
        reports != null &&
        pending != null &&
        ModalRoute.isCurrentOf(context) == true) {
      _promptScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (mounted &&
            ModalRoute.isCurrentOf(context) == true &&
            identical(pending, reports.previous)) {
          await requestReport(context, reports, pending);
        }
        _promptScheduled = false;
      });
    }
    if (kIsWeb ||
        defaultTargetPlatform != TargetPlatform.iOS ||
        TvMode.isTelevision(context)) {
      return _buildShell(context);
    }
    return ValueListenableBuilder(
      valueListenable: VerticalBarRegions.instance.edge,
      builder: (context, nativeEdge, _) {
        final bar = nativeEdge == null
            ? null
            : liquid.GlassVerticalBar.maybeOf(context);
        final matchesNativeStrip =
            bar != null &&
            bar.edge == nativeEdge &&
            bar.width >=
                liquid.GlassVerticalBarMetrics.controlExtent +
                    liquid.GlassVerticalBarMetrics.inset;
        return _buildShell(
          context,
          verticalBar: matchesNativeStrip ? bar : null,
        );
      },
    );
  }

  Widget _buildShell(
    BuildContext context, {
    liquid.GlassVerticalBarData? verticalBar,
  }) {
    final app = AppScope.select(context, (s) => s.active)!;
    final server = app.active;
    final tv = TvMode.of(context);
    final lightweight = TvMode.usesLightweightRendering(context);
    final width = MediaQuery.sizeOf(context).width;
    final wide = tv || width >= 700;
    final showBottomBar = !wide && verticalBar == null;
    final tabBarBottom =
        MediaQuery.paddingOf(context).bottom + TabBarGlass.bottomGap;
    final bottomInset = showBottomBar
        ? tabBarBottom +
              TabBarGlass.height(MediaQuery.textScalerOf(context)) +
              2
        : MediaQuery.paddingOf(context).bottom;
    final pages = [
      HomePage(
        bottomInset: bottomInset,
        key: ValueKey('home/${server?.id}/${server?.token.hashCode}'),
        server: server,
        active: tab == 0,
        topShelf: _topShelf,
        search: () => select(2),
      ),
      ServersPage(bottomInset: bottomInset, open: (_) => select(0)),
      SearchHistoryPage(
        bottomInset: bottomInset,
        key: ValueKey('search/${server?.id}/${server?.token.hashCode}'),
        server: server,
        active: tab == 2,
      ),
      SearchHistoryPage(
        bottomInset: bottomInset,
        key: ValueKey('history/${server?.id}/${server?.token.hashCode}'),
        server: server,
        history: true,
        active: tab == 3,
      ),
      SettingsPage(bottomInset: bottomInset, distribution: widget.distribution),
    ];
    final liveLens =
        !lightweight &&
        Glass.shadersReady &&
        !MediaQuery.highContrastOf(context) &&
        !MediaQuery.disableAnimationsOf(context);
    final tabContent = Stack(
      children: [
        IndexedStack(
          index: tab,
          children: List.generate(
            5,
            (i) => loaded.contains(i)
                ? TickerMode(
                    enabled: tab == i,
                    child: tv
                        ? ExcludeFocus(excluding: tab != i, child: pages[i])
                        : pages[i],
                  )
                : const SizedBox.shrink(),
          ),
        ),
        if (showBottomBar)
          Positioned(
            left: 14,
            right: 14,
            bottom: tabBarBottom,
            child: TabBarGlass(
              index: tab,
              count: labels.length,
              liveLens: liveLens,
              child: _tabBar(context, liveLens: liveLens),
            ),
          ),
      ],
    );
    final content = SafeArea(
      bottom: false,
      minimum: tv ? const EdgeInsets.fromLTRB(22, 10, 22, 10) : EdgeInsets.zero,
      child: tv
          ? _TvShellLayout(tab: tab, onSelect: select, child: tabContent)
          : Row(
              children: [
                if (wide && verticalBar == null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 12, 0, 20),
                    child: Glass(
                      effect: GlassEffect.scrollOverlay,
                      prominent: true,
                      padding: const EdgeInsets.symmetric(vertical: 18),
                      child: NavigationRail(
                        scrollable: true,
                        backgroundColor: Colors.transparent,
                        selectedIndex: tab,
                        labelType: NavigationRailLabelType.all,
                        onDestinationSelected: select,
                        destinations: List.generate(
                          5,
                          (i) => NavigationRailDestination(
                            icon: Icon(icons[i]),
                            label: Text(context.tr(labels[i])),
                          ),
                        ),
                      ),
                    ),
                  ),
                Expanded(key: const ValueKey('tab-content'), child: tabContent),
              ],
            ),
    );
    final scaffold = Scaffold(
      body: Ambient(
        contentBackground: tab == 0 && server != null,
        settingsBackground: tab == 4,
        child: Stack(
          fit: StackFit.expand,
          children: [
            content,
            if (verticalBar != null)
              // The content's SafeArea leaves this strip free. Anchor the bar
              // in the window so the package can follow either native edge.
              Positioned.fill(
                top: verticalBar.top,
                child: ClipRect(
                  child: _duoTabBar(context, verticalBar, liveLens: liveLens),
                ),
              ),
          ],
        ),
      ),
    );
    // The static server list includes the live bottom bar. Cache them together
    // so the bar's own backdrop is present when the sheet samples the scene.
    if (lightweight) return scaffold;
    final cacheServerList =
        tab == 1 &&
        liveLens &&
        Theme.of(context).platform == TargetPlatform.android;
    return SnapshotWidget(
      controller: cacheServerList
          ? NavigationActivity.of(context)?.sheetBackdrop ?? _liveBackdrop
          : _liveBackdrop,
      mode: SnapshotMode.permissive,
      autoresize: true,
      child: scaffold,
    );
  }
}

class _TvShellLayout extends StatefulWidget {
  const _TvShellLayout({
    required this.tab,
    required this.onSelect,
    required this.child,
  });

  final int tab;
  final ValueChanged<int> onSelect;
  final Widget child;

  @override
  State<_TvShellLayout> createState() => _TvShellLayoutState();
}

class _TvShellLayoutState extends State<_TvShellLayout> {
  static const labels = ['首页', '服务器', '搜索', '观看记录', '设置'];
  final destinations = List.generate(labels.length, (_) => FocusNode());
  final content = FocusScopeNode();
  late final traversal = _TvContentTraversal(_focusDestination);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final selected = destinations[widget.tab].context;
      if (selected != null) Scrollable.ensureVisible(selected, alignment: .5);
    });
  }

  void _focusDestination() {
    tvRequestFocus(destinations[widget.tab]);
  }

  void _enterContent() {
    final previous = content.focusedChild;
    final first = previous != null && previous.canRequestFocus
        ? previous
        : traversal.findFirstFocusInDirection(content, TraversalDirection.down);
    if (first != null && first != content && first.canRequestFocus) {
      tvRequestFocus(first);
    }
  }

  @override
  void didUpdateWidget(_TvShellLayout oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.tab != oldWidget.tab) _focusDestination();
  }

  @override
  void dispose() {
    for (final node in destinations) {
      node.dispose();
    }
    content.dispose();
    super.dispose();
  }

  void _moveTab(int offset) {
    final focused = destinations.indexWhere((node) => node.hasPrimaryFocus);
    final next = focused + offset;
    if (focused < 0 || next < 0 || next >= destinations.length) return;
    tvRequestFocus(destinations[next]);
  }

  Widget _navigation(BuildContext context) {
    final theme = Theme.of(context);
    final apple = TvMode.isAppleTv(context);
    final width = MediaQuery.sizeOf(context).width;
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: (width * .022).clamp(4.0, 32.0),
      ),
      child: Row(
        children: [
          SizedBox(
            width: (width * .135).clamp(72.0, 220.0),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  'Jellume',
                  style: theme.textTheme.headlineSmall?.copyWith(
                    color: glassControlForeground(theme.colorScheme),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 18),
          Flexible(
            child: FocusScope(
              skipTraversal: true,
              child: CallbackShortcuts(
                bindings: {
                  const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
                      _moveTab(-1),
                  const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
                      _moveTab(1),
                  const SingleActivator(LogicalKeyboardKey.arrowDown):
                      _enterContent,
                },
                child: Glass(
                  effect: GlassEffect.scrollOverlay,
                  prominent: true,
                  radius: 16,
                  padding: const EdgeInsets.all(4),
                  child: SingleChildScrollView(
                    primary: false,
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (var i = 0; i < labels.length; i++)
                          Semantics(
                            selected: widget.tab == i,
                            child: TextButton(
                              focusNode: destinations[i],
                              autofocus: widget.tab == i,
                              style: TextButton.styleFrom(
                                foregroundColor: widget.tab == i
                                    ? glassControlForeground(theme.colorScheme)
                                    : theme.colorScheme.onSurfaceVariant,
                                backgroundColor: widget.tab == i
                                    ? theme.colorScheme.onSurface.withValues(
                                        alpha: .10,
                                      )
                                    : null,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                textStyle: theme.textTheme.titleMedium,
                                minimumSize: Size(
                                  (width * .14).clamp(84.0, 232.0),
                                  apple ? 54 : 46,
                                ),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 20,
                                  vertical: 6,
                                ),
                              ),
                              onPressed: () => widget.onSelect(i),
                              child: Text(context.tr(labels[i])),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: content,
      builder: (context, child) => PopScope(
        canPop: !content.hasFocus,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && content.hasFocus) _focusDestination();
        },
        child: child!,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _navigation(context),
          const Divider(height: 14),
          Expanded(
            child: FocusTraversalGroup(
              policy: traversal,
              child: FocusScope(node: content, child: widget.child),
            ),
          ),
        ],
      ),
    );
  }
}

// Let page controls and scrolling handle Up before returning to the tabs.
class _TvContentTraversal extends ReadingOrderTraversalPolicy {
  _TvContentTraversal(this.focusDestination)
    : super(requestFocusCallback: tvRequestFocus);
  final VoidCallback focusDestination;

  @override
  bool inDirection(FocusNode currentNode, TraversalDirection direction) {
    if (super.inDirection(currentNode, direction)) return true;
    if (direction != TraversalDirection.up) return false;
    focusDestination();
    return true;
  }
}
