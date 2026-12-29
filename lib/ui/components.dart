import 'dart:async' show scheduleMicrotask;
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/rendering.dart'
    show
        SliverConstraints,
        SliverGridGeometry,
        SliverGridLayout,
        SliverGridRegularTileLayout;
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as liquid;

import '../l10n/strings.dart';
import '../core/api.dart';
import '../core/models.dart';
import '../core/state.dart';
import '../core/presentation.dart';
import 'artwork_image.dart';
import 'duo_route_geometry.dart';
import 'media_artwork_frame.dart';
import 'theme.dart';
import 'tv_mode.dart';
import 'settings_material.dart';
import 'playback_glass.dart';

part 'components_navigation.dart';
part 'components_feedback.dart';
part 'components_sheets.dart';
part 'components_media.dart';

class AppScope extends StatelessWidget {
  final AppState state;
  final Widget child;
  const AppScope({super.key, required this.state, required this.child});

  static AppState of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_AppSnapshot>()!.state;

  static AppState read(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_AppSnapshot>()!.state;

  static AppState? select(
    BuildContext context,
    Object? Function(AppState) select,
  ) => context
      .dependOnInheritedWidgetOfExactType<_AppSnapshot>(aspect: select)
      ?.state;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: state,
    child: child,
    builder: (_, child) => _AppSnapshot(state: state, child: child!),
  );
}

class _AppSnapshot extends InheritedWidget {
  final AppState state;
  const _AppSnapshot({required this.state, required super.child});
  @override
  bool updateShouldNotify(_AppSnapshot oldWidget) => true;
  @override
  InheritedElement createElement() => _AppElement(this);
}

typedef _Selection = (Object? Function(AppState), Object?);

class _Selections {
  final values = <_Selection>[];
  bool collecting = false;

  void add(_Selection selection) {
    // Group synchronous selects from one build. Inline closures from older
    // builds must not keep obsolete widget arguments alive.
    if (!collecting) {
      values.clear();
      collecting = true;
      scheduleMicrotask(() => collecting = false);
    }
    values.add(selection);
  }
}

class _AppElement extends InheritedElement {
  _AppElement(_AppSnapshot super.widget);
  AppState get state => (widget as _AppSnapshot).state;
  @override
  void updateDependencies(Element dependent, Object? aspect) {
    final current = getDependencies(dependent);
    if (current == true) return;
    if (aspect is Object? Function(AppState)) {
      final selections = current is _Selections ? current : _Selections();
      selections.add((aspect, aspect(state)));
      setDependencies(dependent, selections);
    } else {
      setDependencies(dependent, true);
    }
  }

  @override
  void notifyDependent(_AppSnapshot oldWidget, Element dependent) {
    final selected = getDependencies(dependent);
    if (identical(oldWidget.state, state) &&
        selected is _Selections &&
        selected.values.every((entry) => entry.$1(state) == entry.$2)) {
      return;
    }
    super.notifyDependent(oldWidget, dependent);
  }
}

/// On Android, scrolling cards reuse the ambient backdrop; overlays above
/// scrolling content retain a single live frosted surface.
enum GlassEffect {
  full,
  soft,
  surface,
  scrolling,
  scrollOverlay,
  navigation,
  panel,
  playback,
}

class Glass extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final bool dark, prominent, accentSurface;
  final GlassEffect effect;

  const Glass({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(20),
    double? radius,
    this.dark = false,
    this.prominent = false,
    this.accentSurface = false,
    this.effect = GlassEffect.full,
  }) : radius = radius ?? (effect == GlassEffect.playback ? 28 : 26);

  static bool shadersReady = false;

  static liquid.GlassQuality get navigationQuality => !shadersReady
      ? liquid.GlassQuality.minimal
      : ui.ImageFilter.isShaderFilterSupported
      ? liquid.GlassQuality.premium
      : liquid.GlassQuality.standard;

  static liquid.LiquidGlassSettings navigationSettings({required bool dark}) {
    final material = dark
        ? liquid.LiquidGlassSettings.ios27Dark
        : liquid.LiquidGlassSettings.ios27Light;
    return material.copyWith(
      glassColor: dark ? const Color(0xb5121b26) : const Color(0xbff5f8ff),
      blur: 1.5,
      frost: 8,
      frostOpacity: .42,
      thickness: 30,
      refractiveIndex: 1.27,
      lightIntensity: .35,
      fresnelStrength: .45,
      rimLight: 1.2,
    );
  }

  static Future<void> initialize() async {
    try {
      await Future.wait([
        PlaybackGlass.initialize(),
        MediaArtworkFrame.initialize(),
        liquid.LiquidGlassWidgets.initialize(enablePerformanceMonitor: false),
      ]);
      shadersReady = true;
    } catch (error) {
      shadersReady = false;
      debugPrint(
        'Liquid glass shader warm-up unavailable: ${error.runtimeType}',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (effect == GlassEffect.playback) {
      return PlaybackGlass(
        radius: radius,
        dark: dark,
        prominent: prominent,
        padding: padding,
        child: child,
      );
    }
    final contrast = MediaQuery.highContrastOf(context);
    final lightweight = TvMode.usesLightweightRendering(context);
    final night = dark || isDark(context);
    final android = Theme.of(context).platform == TargetPlatform.android;
    final resolvedEffect = switch (effect) {
      GlassEffect.scrolling => android ? GlassEffect.surface : GlassEffect.full,
      GlassEffect.scrollOverlay =>
        android ? GlassEffect.soft : GlassEffect.full,
      _ => effect,
    };
    final shape = liquid.LiquidRoundedSuperellipse(borderRadius: radius);
    final accent = Theme.of(context).colorScheme.surfaceTint;
    final tintControl = accentSurface || effect == GlassEffect.navigation;
    final body = Material(
      type: MaterialType.transparency,
      child: Padding(padding: padding, child: child),
    );
    final surface = tintControl && accent != Colors.white
        ? ColoredBox(color: accent.withValues(alpha: .16), child: body)
        : body;
    final content = glassForeground(
      context,
      dark,
      resolvedEffect == GlassEffect.panel
          ? Theme(data: panelControlsTheme(context), child: surface)
          : surface,
    );
    // The outer glass already sampled this backdrop. In particular, the
    // package's minimal renderer otherwise starts another backdrop filter.
    final outerGlass = context
        .dependOnInheritedWidgetOfExactType<liquid.InheritedLiquidGlass>();
    if (lightweight ||
        contrast ||
        resolvedEffect == GlassEffect.surface ||
        outerGlass?.avoidsRefraction == true) {
      return ClipRSuperellipse(
        borderRadius: BorderRadius.circular(radius),
        child: DecoratedBox(
          decoration: lightweight && !contrast
              ? tvSurfaceDecoration(context, dark: dark, radius: radius)
              : glassDecoration(context, dark: dark, radius: radius),
          child: content,
        ),
      );
    }
    final navigation = resolvedEffect == GlassEffect.navigation;
    final panel = resolvedEffect == GlassEffect.panel;
    final material = night
        ? liquid.LiquidGlassSettings.ios27Dark
        : liquid.LiquidGlassSettings.ios27Light;
    final quality =
        !shadersReady || (android && resolvedEffect == GlassEffect.soft)
        ? liquid.GlassQuality.minimal
        : prominent &&
              resolvedEffect == GlassEffect.full &&
              ui.ImageFilter.isShaderFilterSupported
        ? liquid.GlassQuality.premium
        : liquid.GlassQuality.standard;
    return liquid.GlassContainer(
      shape: shape,
      useOwnLayer: !navigation || !GlassNavigationGroup.matches(context, night),
      clipBehavior: Clip.antiAlias,
      quality: navigation || (panel && prominent) ? navigationQuality : quality,
      settings: panel
          ? navigationSettings(dark: night).copyWith(
              glassColor: night
                  ? const Color(0x76233248)
                  : const Color(0x91f3f8ff),
              blur: prominent ? 8 : 2,
              thickness: prominent ? 28 : 18,
            )
          : navigation
          ? navigationSettings(dark: night)
          : material.copyWith(
              glassColor: night
                  ? const Color(0x92202b40)
                  : const Color(0x99f3f9ff),
              blur: resolvedEffect == GlassEffect.soft ? 2 : 5,
            ),
      child: panel
          ? DecoratedBox(
              decoration: panelSheen(context, radius),
              child: CustomPaint(
                foregroundPainter: _PanelRim(radius, night),
                child: content,
              ),
            )
          : navigation
          ? content
          : ColoredBox(
              // Anchor text contrast over video and very bright poster imagery.
              color: night ? const Color(0x99121c2e) : const Color(0x44ffffff),
              child: content,
            ),
    );
  }
}

/// A clear lens over the carousel artwork, with dark ink in both themes.
class ArtworkControlGlass extends StatelessWidget {
  static Color foreground(BuildContext context) {
    final accent = Theme.of(context).colorScheme.surfaceTint;
    const ink = Color(0xff080c12);
    return accent == Colors.white ? ink : Color.lerp(ink, accent, .10)!;
  }

  static const radius = 24.0;
  static final _fallbackBlur = ui.ImageFilter.blur(sigmaX: 2, sigmaY: 2);
  static final _lens = liquid.LiquidGlassSettings.ios27Light.copyWith(
    glassColor: const Color(0x08ffffff),
    blur: .6,
    frost: 2,
    frostOpacity: .08,
    saturation: 1.1,
    thickness: 24,
    refractiveIndex: 1.38,
    lightIntensity: .45,
    fresnelStrength: .55,
    rimLight: 1.35,
  );
  final Widget child;
  const ArtworkControlGlass({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final tint = Color.lerp(
      Colors.white,
      Theme.of(context).colorScheme.surfaceTint,
      .08,
    )!;
    if (TvMode.usesLightweightRendering(context) ||
        MediaQuery.highContrastOf(context)) {
      return Material(
        color: Colors.white,
        shape: StadiumBorder(side: BorderSide(color: foreground(context))),
        clipBehavior: Clip.antiAlias,
        child: child,
      );
    }
    final face = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          stops: const [0, .48, 1],
          colors: [
            tint.withValues(alpha: .62),
            tint.withValues(alpha: .54),
            tint.withValues(alpha: .57),
          ],
        ),
      ),
      child: Material(type: MaterialType.transparency, child: child),
    );
    if (Glass.shadersReady && ui.ImageFilter.isShaderFilterSupported) {
      const shape = liquid.LiquidRoundedSuperellipse(borderRadius: radius);
      // Clip the refraction pass as well as its child to the button outline.
      return ClipRSuperellipse(
        borderRadius: shape.toBorderRadius(),
        child: liquid.GlassContainer(
          shape: shape,
          quality: liquid.GlassQuality.premium,
          useOwnLayer: true,
          settings: _lens,
          child: face,
        ),
      );
    }
    return ClipRSuperellipse(
      borderRadius: BorderRadius.circular(radius),
      child: BackdropFilter(
        filter: _fallbackBlur,
        child: CustomPaint(
          foregroundPainter: const _PanelRim(radius, false),
          child: face,
        ),
      ),
    );
  }
}

/// A narrow bevel catches light on opposite edges of the continuous corner.
/// Painting the stroke keeps the highlight outside the text and form controls.
class _PanelRim extends CustomPainter {
  final double radius;
  final bool dark;
  const _PanelRim(this.radius, this.dark);

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final bounds = Offset.zero & size;
    final rim = RSuperellipse.fromRectAndRadius(
      bounds.deflate(.7),
      Radius.circular(radius),
    );
    final light = dark ? const Color(0x99e3f6ff) : const Color(0xfaffffff);
    canvas.drawRSuperellipse(
      rim,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.35
        ..shader = LinearGradient(
          begin: const Alignment(-.85, -1),
          end: const Alignment(.85, 1),
          colors: [light, Colors.transparent, const Color(0x336687ad), light],
          stops: const [0, .33, .65, 1],
        ).createShader(bounds),
    );
  }

  @override
  bool shouldRepaint(_PanelRim old) => radius != old.radius || dark != old.dark;
}

class Ambient extends StatelessWidget {
  final Widget child;
  final String? image;
  final bool contentBackground;
  final bool projectedLight, settingsBackground;
  final bool _detail;
  const Ambient({
    super.key,
    required this.child,
    this.image,
    this.contentBackground = false,
    this.projectedLight = false,
    this.settingsBackground = false,
  }) : _detail = false;

  const Ambient.detail({super.key, required this.child, required this.image})
    : contentBackground = true,
      projectedLight = false,
      settingsBackground = false,
      _detail = true;
  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      if (settingsBackground)
        const SettingsBackdrop()
      else if (contentBackground &&
          !(_detail && TvMode.usesLightweightRendering(context)))
        ColoredBox(
          color: CupertinoDynamicColor.resolve(
            _detail && !MediaQuery.highContrastOf(context)
                ? CupertinoColors.systemGroupedBackground
                : CupertinoColors.systemBackground,
            context,
          ),
        )
      else
        DecoratedBox(
          decoration: BoxDecoration(
            color: Theme.of(context).scaffoldBackgroundColor,
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: ambientColors(context),
            ),
          ),
        ),
      if (projectedLight &&
          !TvMode.usesLightweightRendering(context) &&
          !MediaQuery.highContrastOf(context))
        RepaintBoundary(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: const Alignment(1.12, -.63),
                radius: 1.42,
                colors: isDark(context)
                    ? const [
                        Color(0x99445e87),
                        Color(0x88576791),
                        Color(0x183b556e),
                        Color(0x003b556e),
                      ]
                    : const [
                        Color(0xb7b7d5fc),
                        Color(0x9dbbb9e8),
                        Color(0x4485c4d2),
                        Color(0x0085c4d2),
                      ],
                stops: const [0, .49, .55, 1],
              ),
            ),
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(-1.35, 1.15),
                  radius: 1.36,
                  colors: isDark(context)
                      ? const [
                          Color(0x14253d51),
                          Color(0x38456379),
                          Color(0x62558596),
                          Color(0x00558596),
                        ]
                      : const [
                          Color(0x237eabc2),
                          Color(0x33accddd),
                          Color(0x9ae1f7f6),
                          Color(0x00e1f7f6),
                        ],
                  stops: const [0, .66, .715, .76],
                ),
              ),
            ),
          ),
        ),
      if (!TvMode.usesLightweightRendering(context) &&
          image != null &&
          AppScope.select(
            context,
            (s) => s.flag('showPreviewImage'),
          )!.flag('showPreviewImage') &&
          !(contentBackground && MediaQuery.highContrastOf(context)))
        Positioned.fill(
          child: RepaintBoundary(
            child: Opacity(
              opacity: _detail
                  ? .22
                  : contentBackground
                  ? .07
                  : (isDark(context) ? .16 : .24),
              child:
                  contentBackground &&
                      !kIsWeb &&
                      Theme.of(context).platform == TargetPlatform.android
                  ? Artwork._ambient(url: image)
                  : _ambientBlur(Artwork(url: image, retainFrame: true)),
            ),
          ),
        ),
      child,
    ],
  );
}

final _ambientImageFilter = ui.ImageFilter.blur(sigmaX: 35, sigmaY: 35);

Widget _ambientBlur(Widget child) =>
    ImageFiltered(imageFilter: _ambientImageFilter, child: child);

class _AmbientStill extends StatefulWidget {
  const _AmbientStill({required super.key, required this.child});
  final Widget child;

  @override
  State<_AmbientStill> createState() => _AmbientStillState();
}

class _AmbientStillState extends State<_AmbientStill>
    with WidgetsBindingObserver {
  final controller = SnapshotController()..allowSnapshotting = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didHaveMemoryPressure() {
    controller.allowSnapshotting = false;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SnapshotWidget(
    controller: controller,
    autoresize: true,
    child: widget.child,
  );
}

class Artwork extends StatelessWidget {
  final MediaApi? api;
  final bool _ambient;
  final bool retainFrame;
  final String? url;
  final BoxFit fit;
  final AlignmentGeometry alignment;
  final Widget? fallback;
  const Artwork({
    this.api,
    this.retainFrame = false,
    super.key,
    this.url,
    this.fit = BoxFit.cover,
    this.alignment = Alignment.center,
    this.fallback,
  }) : _ambient = false;

  const Artwork._ambient({required this.url})
    : api = null,
      _ambient = true,
      retainFrame = true,
      fit = BoxFit.cover,
      alignment = Alignment.center,
      fallback = null;

  @override
  Widget build(BuildContext context) {
    final empty =
        fallback ??
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: isDark(context)
                  ? const [Color(0xff27364d), Color(0xff1b293e)]
                  : const [Color(0xffdce5f4), Color(0xffc9d8ed)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
          ),
          child: Center(
            child: Icon(
              CupertinoIcons.film,
              color: Color(0xff8c9db8),
              size: 32,
            ),
          ),
        );
    final placeholder = _ambient ? _ambientBlur(empty) : empty;
    if (url == null) return placeholder;
    final pixelRatio = MediaQuery.devicePixelRatioOf(context);
    final app = api == null ? AppScope.select(context, (s) => s.active) : null;
    final server = app?.active;
    final source = api ?? (server == null ? null : app!.api(server));
    final account = source?.artworkAccount ?? '';
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        final provider = CachedArtworkImage(
          url!,
          account: account,
          headers: source?.resourceHeaders(Uri.parse(url!)) ?? const {},
          approvedServer: source?.approvedHttpServer,
        );
        final decoded = size.isFinite && !size.isEmpty
            ? ArtworkImage(
                provider,
                width: (size.width * pixelRatio).ceil(),
                height: (size.height * pixelRatio).ceil(),
                fit: fit,
              )
            : null;
        final canSnapshot =
            _ambient &&
            decoded != null &&
            decoded.width * decoded.height <= 3 * 1024 * 1024 &&
            TickerMode.valuesOf(context).enabled &&
            ModalRoute.isCurrentOf(context) != false;
        return Image(
          key: retainFrame ? ValueKey(account) : ValueKey(provider.identity),
          image: decoded ?? provider,
          fit: fit,
          alignment: alignment,
          gaplessPlayback: true,
          excludeFromSemantics: true,
          errorBuilder: (_, _, _) => placeholder,
          frameBuilder: (context, child, frame, _) {
            // Keep a retained poster visible while its replacement is loading.
            if (frame == null && !(child is RawImage && child.image != null)) {
              return placeholder;
            }
            if (!_ambient) return child;
            final filtered = _ambientBlur(child);
            if (!canSnapshot ||
                frame != 0 ||
                child is! RawImage ||
                child.image == null) {
              return filtered;
            }
            // The Image widget keeps listening above the snapshot. A second
            // decoded frame switches to the live blur on that same build.
            return _AmbientStill(
              key: ValueKey((child.image, child.invertColors)),
              child: filtered,
            );
          },
        );
      },
    );
  }
}
