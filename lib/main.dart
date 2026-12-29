import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as liquid;
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/apple_tv.dart';
import 'core/artwork_cache.dart';
import 'core/distribution.dart';
import 'core/error_reports.dart';
import 'core/models.dart';
import 'core/state.dart';
import 'l10n/strings.dart';
import 'player/hardware_decoding.dart';
import 'player/player_cache.dart';
import 'player/progress_recovery.dart';
import 'player/tv_disk_cache.dart';
import 'ui/components.dart';
import 'ui/detail.dart';
import 'ui/distribution_gate.dart';
import 'ui/duo_route_geometry.dart';
import 'ui/mobile_shell.dart';
import 'ui/page_visibility.dart';
import 'ui/theme.dart';
import 'ui/tv_mode.dart';

export 'ui/mobile_shell.dart' show MobileShell;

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
  final _tvTraversal = ReadingOrderTraversalPolicy(
    requestFocusCallback: tvRequestFocus,
  );
  PersistenceError? _lastError;
  ({int accent, ThemeMode mode, String language})? _appearance;
  late ThemeData _theme, _darkTheme;

  DistributionPolicy get policy =>
      widget.distribution ?? DistributionPolicy.current;
  AppState get app => widget.app;
  bool get _lightweight => widget.television;
  bool get _television => _lightweight || widget.appleTv;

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

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _attachApp();
  }

  @override
  void didUpdateWidget(JellumeApp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.app, app)) return;
    _detachApp(oldWidget.app);
    _attachApp();
  }

  void _attachApp() {
    _refreshTheme();
    ProgressRecovery(app).attach();
    app.reports?.setForeground(true);
    app.trakt.setForeground(true);
    app.addListener(_onAppChanged);
    _reportWriteFailure();
  }

  void _detachApp(AppState previous) {
    ProgressRecovery(previous).detach();
    previous.reports?.setForeground(false);
    previous.trakt.setForeground(false);
    previous.removeListener(_onAppChanged);
  }

  bool _refreshTheme() {
    final next = (
      accent: app.value('accentColor').toInt(),
      mode: appThemeMode(app.text('themeMode')),
      language: app.text('language'),
    );
    if (next == _appearance) return false;
    if (next.accent != _appearance?.accent) {
      final color = Color(next.accent);
      _theme = createAppTheme(color, Brightness.light);
      _darkTheme = createAppTheme(color, Brightness.dark);
    }
    _appearance = next;
    return true;
  }

  void _onAppChanged() {
    _reportWriteFailure();
    // AppScope still forwards every state notification to its dependents.
    if (_refreshTheme()) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final foreground = state == AppLifecycleState.resumed;
    ProgressRecovery(app).setForeground(foreground);
    app.reports?.setForeground(foreground);
    app.trakt.setForeground(foreground);
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      unawaited(ArtworkCache.instance.flush().catchError((Object _) {}));
    }
  }

  @override
  void dispose() {
    _detachApp(app);
    observer.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Widget _wrapRoutes(BuildContext context, Widget child) {
    if (!_television) return DuoRouteGeometry(child: child);
    final routes = MediaQuery.withClampedTextScaling(
      minScaleFactor: _lightweight ? 1.12 : 1.42,
      child: FocusTraversalGroup(policy: _tvTraversal, child: child),
    );
    if (!_lightweight) return routes;
    return MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: true),
      child: routes,
    );
  }

  @override
  Widget build(BuildContext context) {
    final appearance = _appearance!;
    ThemeData adapt(ThemeData theme) => _television
        ? tvTheme(theme, focus: true, lightweightRendering: _lightweight)
        : theme;

    final material = MaterialApp(
      scaffoldMessengerKey: _messenger,
      debugShowCheckedModeBanner: false,
      navigatorObservers: [observer],
      scrollBehavior: _television ? const TvScrollBehavior() : null,
      themeAnimationStyle: _lightweight ? AnimationStyle.noAnimation : null,
      builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
        value:
            (isDark(context)
                    ? SystemUiOverlayStyle.light
                    : SystemUiOverlayStyle.dark)
                .copyWith(systemNavigationBarColor: Colors.transparent),
        // The glass and video plugins still read the SDK's theme and locale.
        // ignore: deprecated_member_use
        child: MaterialUiCompatibilityBridge(
          child: DistributionGate(
            policy: policy,
            child: (_) => NavigationActivity(
              observer: observer,
              child: _wrapRoutes(context, child!),
            ),
          ),
        ),
      ),
      title: 'Jellume',
      locale: appLocale(appearance.language),
      supportedLocales: appSupportedLocales,
      localeListResolutionCallback: resolveAppLocale,
      localizationsDelegates: const [
        AppStrings.delegate,
        ...GlobalMaterialLocalizations.delegates,
      ],
      theme: adapt(_theme),
      darkTheme: adapt(_darkTheme),
      themeMode: appearance.mode,
      home: MobileShell(distribution: policy),
      onGenerateRoute: widget.appleTv ? _topShelfRoute : null,
    );
    return AppScope(
      state: app,
      child: TvMode(
        enabled: _television,
        televisionDevice: _television,
        lightweightRendering: _lightweight,
        // Keep the system preference separate from Android TV's static glass.
        reduceMotion: MediaQuery.maybeDisableAnimationsOf(context),
        appleTv: widget.appleTv,
        child: _lightweight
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
