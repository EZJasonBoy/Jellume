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

class PlaybackGlass extends StatefulWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final bool dark, prominent, _overVideo;

  const PlaybackGlass({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(20),
    this.radius = 28,
    this.dark = false,
    this.prominent = false,
  }) : _overVideo = false;

  const PlaybackGlass.controls({
    super.key,
    required this.child,
    required this.radius,
    this.padding = EdgeInsets.zero,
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
  ui.FragmentShader? shader;
  ui.FragmentProgram? _program;
  ui.ImageFilter? _refraction;
  ({double radius, double dpr, bool controls})? _lens;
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
    ui.ImageFilter filter = widget._overVideo
        ? _controlBlur
        : widget.prominent
        ? _prominentBlur
        : _blur;
    final refracts =
        !reduced &&
        widget.prominent &&
        ui.ImageFilter.isShaderFilterSupported &&
        PlaybackGlass._program != null;
    if (refracts) {
      final dpr = MediaQuery.devicePixelRatioOf(context);
      final lens = (
        radius: widget.radius * dpr,
        dpr: dpr,
        controls: widget._overVideo,
      );
      if (_program != PlaybackGlass._program) {
        shader?.dispose();
        _program = PlaybackGlass._program;
        shader = _program!.fragmentShader();
        _refraction = null;
      }
      // Recreating shader filters for unrelated rebuilds also constructs native
      // filters during equality checks. Retain the existing native filter.
      // The engine supplies size/input each frame, so only our radius/program
      // changes require a new filter; the live backdrop is never snapshotted.
      if (_refraction == null || _lens != lens) {
        _lens = lens;
        shader!
          ..setFloat(2, lens.radius)
          ..setFloat(3, dpr)
          ..setFloat(4, widget._overVideo ? 1 : 0);
        _refraction = ui.ImageFilter.compose(
          outer: ui.ImageFilter.shader(shader!),
          inner: filter,
        );
      }
      filter = _refraction!;
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(widget.radius),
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
      child: ClipRRect(
        borderRadius: BorderRadius.circular(widget.radius),
        child: BackdropFilter(
          filter: filter,
          enabled: !reduced,
          child: DecoratedBox(
            decoration: _playbackDecoration(
              context,
              radius: widget.radius,
              dark: widget.dark,
              prominent: widget.prominent,
              overVideo: widget._overVideo,
              refracts: refracts,
            ),
            child: content,
          ),
        ),
      ),
    );
  }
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
