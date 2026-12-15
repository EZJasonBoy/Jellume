import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import 'theme.dart';
import 'tv_mode.dart';

// Keep video overlays independent of the browsing surface brightness.
ThemeData playbackTheme(ThemeData host) {
  final night = host.brightness == Brightness.dark;
  final foreground = night ? const Color(0xffe7edf7) : const Color(0xff202b3d);
  return ThemeData(
    useMaterial3: true,
    platform: host.platform,
    colorScheme: host.colorScheme.copyWith(
      surface: night ? const Color(0xff101827) : const Color(0xffedf2f8),
      onSurface: foreground,
    ),
    textTheme: (night ? ThemeData.dark() : ThemeData.light()).textTheme.apply(
      bodyColor: foreground,
      displayColor: foreground,
    ),
    splashFactory: NoSplash.splashFactory,
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
      ),
    ),
  );
}

/// The floating bars use a lighter, neutral material over video.
enum PlaybackBar {
  status,
  transport;

  static bool usesCapsules(BuildContext context) =>
      !TvMode.isTelevision(context) || TvMode.isAppleTv(context);

  // Use the same proportions at HD and 4K. A 48-point button occupies a
  // tenth of the TV's height, with a 64-point minimum in smaller windows.
  static double scaleOf(BuildContext context) => TvMode.isAppleTv(context)
      ? (MediaQuery.sizeOf(context).shortestSide / 480).clamp(4 / 3, 2.25)
      : 1;
}

/// Share the fade value without putting an opacity layer between a moving
/// backdrop filter and the video it needs to sample.
class PlaybackBarFade extends InheritedWidget {
  const PlaybackBarFade({
    super.key,
    required this.opacity,
    required super.child,
  });

  final double opacity;

  static double of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PlaybackBarFade>()?.opacity ??
      1;

  static Widget foreground(Widget child) => Builder(
    builder: (context) => Opacity(opacity: of(context), child: child),
  );

  @override
  bool updateShouldNotify(PlaybackBarFade oldWidget) =>
      opacity != oldWidget.opacity;
}

class PlaybackGlass extends StatefulWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final bool dark, prominent, _overVideo;
  final PlaybackBar? bar;

  const PlaybackGlass({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(20),
    this.radius = 28,
    this.dark = false,
    this.prominent = false,
  }) : _overVideo = false,
       bar = null;

  const PlaybackGlass.controls({
    super.key,
    required this.child,
    required this.radius,
    this.padding = EdgeInsets.zero,
    this.bar,
  }) : dark = true,
       prominent = true,
       _overVideo = true;
  static ui.FragmentProgram? _program;
  static Future<void> initialize() async {
    if (_program != null || !ui.ImageFilter.isShaderFilterSupported) return;
    try {
      _program = await ui.FragmentProgram.fromAsset(
        'shaders/liquid_glass.frag',
      );
    } catch (error) {
      debugPrint('Playback glass shader unavailable: ${error.runtimeType}');
    }
  }

  @override
  State<PlaybackGlass> createState() => _PlaybackGlassState();
}

class _PlaybackGlassState extends State<PlaybackGlass> {
  static final _blur = ui.ImageFilter.blur(sigmaX: 16, sigmaY: 16);
  static final _prominentBlur = ui.ImageFilter.blur(sigmaX: 10, sigmaY: 10);
  static final _controlBlur = ui.ImageFilter.blur(sigmaX: 5, sigmaY: 5);
  static final _barBlur = ui.ImageFilter.blur(sigmaX: 4, sigmaY: 4);
  ui.FragmentShader? shader;
  ui.FragmentProgram? _program;
  ui.ImageFilter? _refraction;
  ({double radius, double dpr, bool controls, double transmission})? _lens;
  @override
  void dispose() {
    shader?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final content = glassForeground(
      context,
      widget.dark,
      Material(
        type: MaterialType.transparency,
        child: Padding(padding: widget.padding, child: widget.child),
      ),
    );
    final reduced = MediaQuery.highContrastOf(context);
    if (TvMode.usesLightweightRendering(context)) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(widget.radius),
        child: DecoratedBox(
          decoration: reduced
              ? _playbackDecoration(
                  context,
                  radius: widget.radius,
                  dark: widget.dark,
                )
              : tvSurfaceDecoration(
                  context,
                  radius: widget.radius,
                  dark: widget.dark,
                ),
          child: content,
        ),
      );
    }
    // White transport glyphs can let more of the frame through than the
    // smaller status text and the accent-coloured close and cast icons.
    final bar = reduced ? null : widget.bar;
    final opacity = widget.bar == null ? 1.0 : PlaybackBarFade.of(context);
    // AVPlayerLayer and mpv's Metal layer are UIKit platform views. The
    // embedder only forwards plain blur filters to those layers. A shader
    // or even a composed opacity filter would leave the video sharp.
    final nativeVideo = TvMode.isAppleTv(context);
    final transmission = switch (bar) {
      PlaybackBar.transport => .39,
      PlaybackBar.status =>
        Theme.of(context).colorScheme.surfaceTint == Colors.white ? .27 : .14,
      null => 0.0,
    };
    ui.ImageFilter filter = bar != null
        ? _barBlur
        : widget._overVideo
        ? _controlBlur
        : widget.prominent
        ? _prominentBlur
        : _blur;
    if (nativeVideo && bar != null) {
      final sigma = 4 * PlaybackBar.scaleOf(context) * opacity;
      filter = ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma);
    }
    final refracts =
        !reduced &&
        !nativeVideo &&
        widget.prominent &&
        ui.ImageFilter.isShaderFilterSupported &&
        PlaybackGlass._program != null;
    if (refracts) {
      final dpr = MediaQuery.devicePixelRatioOf(context);
      final lens = (
        radius: widget.radius * dpr,
        dpr: dpr,
        controls: widget._overVideo,
        transmission: transmission,
      );
      if (_program != PlaybackGlass._program) {
        shader?.dispose();
        _program = PlaybackGlass._program;
        shader = _program!.fragmentShader();
        _refraction = null;
      }
      // Recreating shader filters for unrelated rebuilds also constructs native
      // filters during equality checks. Retain the existing native filter.
      // The engine supplies the live backdrop and size each frame.
      if (_refraction == null || _lens != lens) {
        _lens = lens;
        shader!
          ..setFloat(2, lens.radius)
          ..setFloat(3, dpr)
          ..setFloat(4, widget._overVideo ? 1 : 0)
          ..setFloat(5, transmission);
        final lensFilter = ui.ImageFilter.shader(shader!);
        // Impeller GLES can pass the unfiltered video through when a runtime
        // shader follows a blur. Tone the bar first and frost the result.
        _refraction = bar != null
            ? ui.ImageFilter.compose(outer: filter, inner: lensFilter)
            : ui.ImageFilter.compose(outer: lensFilter, inner: filter);
      }
      filter = _refraction!;
    }
    // Blend the filtered frame over the live video. Only the rim and the
    // foreground may use an Opacity layer, inside the backdrop filter.
    if (opacity > 0 && opacity < 1 && !reduced && !nativeVideo) {
      filter = ui.ImageFilter.compose(
        outer: ColorFilter.mode(
          Colors.white.withValues(alpha: opacity),
          BlendMode.dstIn,
        ),
        inner: filter,
      );
    }
    final corners = BorderRadius.circular(widget.radius);
    final surface = DecoratedBox(
      decoration: bar != null
          ? BoxDecoration(color: refracts ? null : _barTint(transmission))
          : _playbackDecoration(
              context,
              radius: widget.radius,
              dark: widget.dark,
              prominent: widget.prominent,
              overVideo: widget._overVideo,
              refracts: refracts,
            ),
      child: widget.bar == null
          ? content
          : CustomPaint(
              painter: reduced
                  ? null
                  : _BarFrost(widget.radius, PlaybackBar.scaleOf(context)),
              child: content,
            ),
    );
    final panel = ClipRRect(
      borderRadius: corners,
      child: BackdropFilter(
        filter: filter,
        enabled: !reduced && opacity > 0,
        child: widget.bar == null
            ? surface
            : Opacity(opacity: opacity, child: surface),
      ),
    );
    // Keep the scrollable controls mounted as high contrast changes.
    if (widget.bar != null) return panel;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: corners,
        boxShadow: [
          BoxShadow(
            color: widget._overVideo
                ? const Color(0x33000000)
                : const Color(0xff4f668b)
                      .withValues(alpha: widget.dark ? .08 : .09),
            blurRadius: 28,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: panel,
    );
  }
}

// Match the shader at black and white even on blur-only renderers.
Color _barTint(double transmission) {
  final alpha = 1 - transmission;
  final grey = (44 / alpha).round();
  return Color.fromRGBO(grey, grey, grey, alpha);
}

class _BarFrost extends CustomPainter {
  const _BarFrost(this.radius, this.scale);
  final double radius, scale;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final bounds = Offset.zero & size;
    final shape = RRect.fromRectAndRadius(bounds, Radius.circular(radius));
    // A soft bevel and a narrow glint, brightest at opposite corners. Map
    // the gradient to a unit square so it also follows a very wide capsule.
    canvas.drawRect(
      bounds,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color(0x21ffffff),
            Color(0x07ffffff),
            Color(0x00ffffff),
            Color(0x00ffffff),
            Color(0x05ffffff),
            Color(0x17ffffff),
          ],
          stops: [0, .045, .12, .88, .955, 1],
        ).createShader(bounds),
    );
    canvas.drawRRect(
      shape.deflate(.45 * scale),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = .9 * scale
        ..shader = ui.Gradient.linear(
          Offset.zero,
          const Offset(1, 1),
          const [
            Color(0x99ffffff),
            Color(0x47ffffff),
            Color(0x07ffffff),
            Color(0x1dffffff),
            Color(0x4affffff),
          ],
          const [0, .23, .5, .77, 1],
          TileMode.clamp,
          Matrix4.diagonal3Values(size.width, size.height, 1).storage,
        ),
    );
  }

  @override
  bool shouldRepaint(_BarFrost old) =>
      radius != old.radius || scale != old.scale;
}

BoxDecoration _playbackDecoration(
  BuildContext context, {
  double radius = 28,
  bool dark = false,
  bool prominent = false,
  bool overVideo = false,
  bool refracts = false,
}) {
  final night = isDark(context);
  final reduced = MediaQuery.highContrastOf(context);
  final accent = Theme.of(context).colorScheme.surfaceTint;
  // Limit the light passing through the controls over a bright video frame.
  final videoTint = accent == Colors.white
      ? Colors.black
      : Color.lerp(Colors.black, accent, .12)!;
  // Without the shader's highlight compression, coloured icons need a darker backing.
  final controlOpacity = refracts ? .22 : (accent == Colors.white ? .55 : .72);
  return BoxDecoration(
    color: reduced
        ? (dark || night ? const Color(0xff202b3d) : Colors.white)
        : null,
    gradient: reduced
        ? null
        : LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: overVideo
                ? [
                    Color.lerp(
                      videoTint,
                      const Color(0xff30465e),
                      .38,
                    )!.withValues(alpha: controlOpacity + .06),
                    videoTint.withValues(alpha: controlOpacity),
                    Color.lerp(
                      videoTint,
                      const Color(0xff1b293d),
                      .6,
                    )!.withValues(alpha: controlOpacity + .12),
                  ]
                : dark
                ? [
                    videoTint.withValues(alpha: .80),
                    videoTint.withValues(alpha: .74),
                  ]
                : night
                ? [
                    const Color(0xff28364b).withValues(alpha: .92),
                    const Color(0xff1a2537).withValues(alpha: .88),
                  ]
                : [
                    Colors.white.withValues(alpha: .7),
                    Colors.white.withValues(alpha: prominent ? .32 : .52),
                  ],
          ),
    borderRadius: BorderRadius.circular(radius),
    border: Border.all(
      color: Colors.white.withValues(
        alpha: overVideo && !reduced
            ? (refracts ? .46 : .54)
            : dark
            ? .22
            : night
            ? .14
            : .8,
      ),
      width: overVideo ? 1 : .8,
    ),
  );
}
