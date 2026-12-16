import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'tv_mode.dart';

const accentPresets = [
  0xffffffff,
  0xff0a84ff,
  0xff30b0c7,
  0xff34c759,
  0xffbf5af2,
  0xffff6482,
  0xffff453a,
  0xff7d7aff,
];

Color contrastingForeground(Color background) =>
    background.computeLuminance() > .179 ? Colors.black : Colors.white;

// Carousel lenses stay light over artwork and playback controls stay dark
// over video, independently of the page brightness.
Color glassControlForeground(ColorScheme scheme, {Brightness? brightness}) {
  final dark = (brightness ?? scheme.brightness) == Brightness.dark;
  final neutral = dark ? Colors.white : const Color(0xff202020);
  return scheme.surfaceTint == Colors.white
      ? neutral
      : Color.lerp(neutral, scheme.surfaceTint, dark ? .42 : .36)!;
}

ThemeMode appThemeMode(String value) => switch (value) {
  'light' => ThemeMode.light,
  'dark' => ThemeMode.dark,
  _ => ThemeMode.system,
};

bool isDark(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark;

Color secondaryText(BuildContext context) =>
    isDark(context) ? const Color(0xffc0d0dd) : const Color(0xff4a5e71);

List<Color> ambientColors(BuildContext context) => isDark(context)
    ? const [Color(0xff13253b), Color(0xff101a2b), Color(0xff27324b)]
    : const [Color(0xffd3e6ee), Color(0xffedf1fa), Color(0xffcadaec)];

BoxDecoration glassDecoration(
  BuildContext context, {
  double radius = 28,
  bool dark = false,
  bool prominent = false,
}) {
  final night = dark || isDark(context);
  final contrast = MediaQuery.highContrastOf(context);
  return BoxDecoration(
    color: contrast ? (night ? const Color(0xff182336) : Colors.white) : null,
    gradient: contrast
        ? null
        : LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: night
                ? const [Color(0xf02d4053), Color(0xe81b293d)]
                : [
                    Colors.white.withValues(alpha: .85),
                    const Color(0x9ce7eff9),
                  ],
          ),
    borderRadius: BorderRadius.circular(radius),
    border: Border.all(
      color: Colors.white.withValues(alpha: night ? .22 : .86),
      width: prominent ? 1.2 : .8,
    ),
  );
}

BoxDecoration tvSurfaceDecoration(
  BuildContext context, {
  required double radius,
  bool dark = false,
}) {
  final night = dark || isDark(context);
  return BoxDecoration(
    color: night ? const Color(0xff202b3d) : const Color(0xfff2f6fc),
    borderRadius: BorderRadius.circular(radius),
    border: Border.all(
      color: night ? const Color(0xff526176) : const Color(0xffbacada),
    ),
  );
}

/// A single optical backing for the tab bar, shared by its live and reduced-motion renderers.
BoxDecoration tabBarPlatter(BuildContext context, {required bool drawEdge}) {
  final dark = isDark(context);
  final highContrast = MediaQuery.highContrastOf(context);
  const reflection = Colors.white;
  return BoxDecoration(
    borderRadius: BorderRadius.circular(100),
    color: highContrast
        ? (dark ? const Color(0xff191919) : Colors.white)
        : null,
    gradient: highContrast
        ? null
        : LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              reflection.withValues(alpha: dark ? .25 : .65),
              reflection.withValues(alpha: dark ? .06 : .15),
              reflection.withValues(alpha: dark ? .12 : .38),
            ],
            stops: const [0, .46, 1],
          ),
    border: drawEdge
        ? Border.all(
            color: reflection.withValues(alpha: dark ? .34 : .85),
            width: 1.2,
          )
        : null,
    boxShadow: highContrast
        ? null
        : [
            BoxShadow(
              color: Colors.black.withValues(alpha: dark ? .25 : .12),
              blurRadius: 16,
              offset: const Offset(0, 7),
            ),
          ],
  );
}

BoxDecoration selectionLens(BuildContext context, Color tint) {
  final night = isDark(context);
  return BoxDecoration(
    borderRadius: BorderRadius.circular(32),
    gradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [
        tint.withValues(alpha: night ? .25 : .82),
        tint.withValues(alpha: night ? .12 : .39),
      ],
    ),
    border: Border.all(color: Colors.white.withValues(alpha: night ? .32 : .9)),
    boxShadow: const [
      BoxShadow(color: Color(0x20000000), blurRadius: 5, offset: Offset(0, 2)),
    ],
  );
}

BoxDecoration panelSheen(
  BuildContext context,
  double radius, {
  bool selected = false,
  bool control = false,
}) {
  final scheme = Theme.of(context).colorScheme;
  final dark = isDark(context);
  final tint = selected
      ? scheme.surfaceTint
      : control
      ? Color.lerp(Colors.white, scheme.surfaceTint, .38)!
      : Colors.white;
  return BoxDecoration(
    borderRadius: BorderRadius.circular(radius),
    gradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [
        tint.withValues(
          alpha: selected
              ? .32
              : dark
              ? .14
              : .46,
        ),
        tint.withValues(alpha: selected ? .16 : .04),
        tint.withValues(
          alpha: selected
              ? .24
              : dark
              ? .08
              : .24,
        ),
      ],
      stops: const [0, .48, 1],
    ),
    border: Border.all(
      color: Colors.white.withValues(alpha: dark ? .27 : .78),
      width: .9,
    ),
  );
}

ThemeData panelControlsTheme(BuildContext context) {
  final theme = Theme.of(context);
  if (MediaQuery.highContrastOf(context)) return theme;
  final dark = isDark(context);
  final border = OutlineInputBorder(
    borderRadius: BorderRadius.circular(16),
    borderSide: BorderSide(
      color: Colors.white.withValues(alpha: dark ? .27 : .82),
    ),
  );
  return theme.copyWith(
    inputDecorationTheme: theme.inputDecorationTheme.copyWith(
      fillColor: dark ? const Color(0x45121f31) : const Color(0x4cffffff),
      border: border,
      enabledBorder: border,
      focusedBorder: border.copyWith(
        borderSide: BorderSide(color: theme.colorScheme.primary, width: 1.6),
      ),
    ),
  );
}

ThemeData createAppTheme(Color accent, Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final surface = dark ? const Color(0xff142034) : const Color(0xffe7eff5);
  final foreground = dark ? const Color(0xffe7edf7) : const Color(0xff202b3d);
  // Check the strongest selection tint as well as the plain surface.
  final tinted = Color.alphaBlend(accent.withValues(alpha: .24), surface);
  final baseLuminance = surface.computeLuminance();
  final tintLuminance = tinted.computeLuminance();
  final backdrop =
      (dark
          ? math.max(baseLuminance, tintLuminance)
          : math.min(baseLuminance, tintLuminance)) +
      .05;
  final hsl = HSLColor.fromColor(accent);
  var interactive = accent;
  for (var step = 1; step <= 100; step++) {
    final luminance = interactive.computeLuminance() + .05;
    if ((dark ? luminance / backdrop : backdrop / luminance) >= 4.5) break;
    interactive = hsl
        .withLightness(
          (hsl.lightness + (dark ? step : -step) / 100).clamp(0, 1),
        )
        .toColor();
  }
  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    // Snapshot the glass pages only once navigation starts.
    pageTransitionsTheme: PageTransitionsTheme(
      builders: {
        ...const PageTransitionsTheme().builders,
        TargetPlatform.android: const ZoomPageTransitionsBuilder(),
      },
    ),
    colorScheme: ColorScheme.fromSeed(
      seedColor: accent,
      brightness: brightness,
      primary: interactive,
      surfaceTint: accent,
      onPrimary: contrastingForeground(interactive),
      surface: surface,
      onSurface: foreground,
    ),
    scaffoldBackgroundColor: surface,
    textTheme: (dark ? ThemeData.dark() : ThemeData.light()).textTheme.apply(
      bodyColor: foreground,
      displayColor: foreground,
    ),
    splashFactory: NoSplash.splashFactory,
    dividerColor: dark ? const Color(0x338eabc8) : const Color(0x1165738a),
    appBarTheme: const AppBarTheme(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      scrolledUnderElevation: 0,
    ),
    listTileTheme: ListTileThemeData(
      iconColor: interactive,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
    ),
    navigationRailTheme: NavigationRailThemeData(
      indicatorColor: accent.withValues(alpha: .18),
      selectedIconTheme: IconThemeData(color: interactive),
      selectedLabelTextStyle: TextStyle(
        color: interactive,
        fontWeight: FontWeight.w600,
      ),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        backgroundColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? Color.alphaBlend(accent.withValues(alpha: .24), surface)
              : surface.withValues(alpha: .65),
        ),
        side: WidgetStatePropertyAll(
          BorderSide(color: dark ? Colors.white24 : Colors.white),
        ),
      ),
    ),
    sliderTheme: SliderThemeData(
      trackHeight: 5,
      activeTrackColor: interactive,
      inactiveTrackColor: interactive.withValues(alpha: .16),
      thumbColor: dark ? const Color(0xffd6e8f4) : Colors.white,
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: const Color(0xf0253548),
      contentTextStyle: const TextStyle(color: Colors.white),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style:
          FilledButton.styleFrom(
            shape: const StadiumBorder(),
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
          ).copyWith(
            backgroundBuilder: (context, states, child) => DecoratedBox(
              decoration: const ShapeDecoration(
                shape: StadiumBorder(
                  side: BorderSide(color: Color(0x65ffffff)),
                ),
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Color(0x24ffffff),
                    Colors.transparent,
                    Color(0x140e2336),
                  ],
                ),
              ),
              child: child,
            ),
          ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        backgroundColor: (dark ? Colors.white : Colors.white70).withValues(
          alpha: dark ? .09 : .48,
        ),
        side: BorderSide(color: interactive.withValues(alpha: .35)),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: dark ? const Color(0x68101b30) : const Color(0xb0ffffff),
      contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 15),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(20),
        borderSide: BorderSide(color: interactive.withValues(alpha: .25)),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(20),
        borderSide: BorderSide(
          color: dark ? Colors.white24 : const Color(0x4438536f),
        ),
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: dark ? const Color(0xdb25364a) : const Color(0xc9ffffff),
      selectedColor: Color.alphaBlend(accent.withValues(alpha: .2), surface),
      side: BorderSide(color: dark ? Colors.white24 : Colors.white),
      shape: const StadiumBorder(),
    ),
  );
}

// A light host may rebuild its dark controls frequently as playback advances.
final _darkGlassThemes = Expando<ThemeData>();

ThemeData _darkGlassTheme(ThemeData host) {
  final ink = glassControlForeground(
    host.colorScheme,
    brightness: Brightness.dark,
  );
  return ThemeData(
    useMaterial3: true,
    platform: host.platform,
    colorScheme: ColorScheme.fromSeed(
      seedColor: host.colorScheme.surfaceTint,
      brightness: Brightness.dark,
      surfaceTint: host.colorScheme.surfaceTint,
      primary: ink,
      onPrimary: contrastingForeground(ink),
    ),
    listTileTheme: ListTileThemeData(iconColor: ink),
  );
}

Widget glassForeground(BuildContext context, bool dark, Widget child) {
  final host = Theme.of(context);
  final forceDark = dark && host.brightness == Brightness.light;
  final theme = forceDark
      ? (_darkGlassThemes[host] ??= _darkGlassTheme(host))
      : host;
  final effectiveTheme = forceDark && TvMode.of(context)
      ? tvTheme(
          theme,
          lightweightRendering: TvMode.usesLightweightRendering(context),
        )
      : theme;
  final style = IconButton.styleFrom(
    foregroundColor: glassControlForeground(effectiveTheme.colorScheme),
    disabledForegroundColor: effectiveTheme.colorScheme.onSurface.withValues(
      alpha: .38,
    ),
  );
  final controls = IconButtonTheme(
    data: IconButtonThemeData(
      style: TvMode.of(context)
          ? effectiveTheme.iconButtonTheme.style?.merge(style) ?? style
          : style,
    ),
    child: child,
  );
  return forceDark ? Theme(data: effectiveTheme, child: controls) : controls;
}
