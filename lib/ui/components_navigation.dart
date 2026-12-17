part of 'components.dart';

class PageTitle extends StatelessWidget {
  final String title;
  final String? subtitle;
  final List<Widget> actions;
  const PageTitle(
    this.title, {
    super.key,
    this.subtitle,
    this.actions = const [],
  });
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(22, 14, 16, 20),
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                  letterSpacing: -1.1,
                ),
              ),
              if (subtitle != null) ...[
                const SizedBox(height: 6),
                Text(
                  subtitle!,
                  style: TextStyle(color: secondaryText(context), fontSize: 13),
                ),
              ],
            ],
          ),
        ),
        if (actions.isNotEmpty)
          Glass(
            radius: 26,
            effect: GlassEffect.soft,
            accentSurface: true,
            padding: EdgeInsets.zero,
            child: Row(mainAxisSize: MainAxisSize.min, children: actions),
          ),
      ],
    ),
  );
}

/// Renders side-by-side navigation controls with the same material together.
class GlassNavigationGroup extends InheritedWidget {
  final bool dark;

  static bool matches(BuildContext context, bool dark) =>
      context
          .dependOnInheritedWidgetOfExactType<GlassNavigationGroup>()
          ?.dark ==
      dark;

  factory GlassNavigationGroup({required bool dark, required Widget child}) {
    final settings = Glass.navigationSettings(dark: dark);
    return GlassNavigationGroup._(
      dark: dark,
      child: liquid.LiquidGlassLayer(
        settings: settings,
        shadows: dark ? const [] : settings.effectiveShadow,
        child: liquid.LiquidGlassBlendGroup(blend: 0, child: child),
      ),
    );
  }

  const GlassNavigationGroup._({required this.dark, required super.child});

  @override
  bool updateShouldNotify(GlassNavigationGroup oldWidget) =>
      dark != oldWidget.dark;
}

class GlassNavigationButton extends StatelessWidget {
  static const diameter = 48.0;
  final Widget child;
  const GlassNavigationButton({super.key, required this.child});

  @override
  Widget build(BuildContext context) => Glass(
    radius: diameter / 2,
    effect: GlassEffect.navigation,
    padding: EdgeInsets.zero,
    child: SizedBox.square(dimension: diameter, child: child),
  );
}

class GlassActionButton extends StatelessWidget {
  final Widget label;
  final Widget? icon;
  final EdgeInsetsGeometry? padding;
  final VoidCallback? onPressed;
  final FocusNode? focusNode;
  final bool autofocus;

  const GlassActionButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.padding,
    this.focusNode,
    this.autofocus = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Glass(
      radius: GlassNavigationButton.diameter / 2,
      effect: GlassEffect.navigation,
      padding: EdgeInsets.zero,
      child: FilledButton.icon(
        focusNode: focusNode,
        autofocus: autofocus,
        style:
            FilledButton.styleFrom(
              backgroundColor: Colors.transparent,
              foregroundColor: glassControlForeground(theme.colorScheme),
              minimumSize: const Size(0, GlassNavigationButton.diameter),
              padding: padding,
            ).copyWith(
              overlayColor: TvMode.of(context)
                  ? WidgetStateProperty.resolveWith(
                      (states) => states.contains(WidgetState.focused)
                          ? glassControlForeground(theme.colorScheme)
                                .withValues(alpha: .24)
                          : null,
                    )
                  : null,
            ),
        onPressed: onPressed,
        icon: icon,
        label: label,
      ),
    );
  }
}

class GlassBackButton extends StatelessWidget {
  const GlassBackButton({super.key});

  static bool forRoute(BuildContext context) =>
      !TvMode.isTelevision(context) &&
      ModalRoute.of(context)?.impliesAppBarDismissal == true;

  @override
  Widget build(BuildContext context) => TvMode.isTelevision(context)
      ? const SizedBox.shrink()
      : const GlassNavigationButton(child: BackButton());
}

class GlassHeaderTitle extends StatelessWidget {
  final String title;
  const GlassHeaderTitle(this.title, {super.key});

  @override
  Widget build(BuildContext context) => Semantics(
    header: true,
    child: Text(
      title,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: Theme.of(context).textTheme.titleLarge
          ?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -.5),
    ),
  );
}

/// Shared route chrome. The title can grow with system text size.
class GlassHeader extends StatelessWidget {
  static const _padding = EdgeInsets.fromLTRB(14, 6, 14, 6);
  final String title;
  final List<Widget> actions;
  final bool reserveBackButtonSpace;
  const GlassHeader(
    this.title, {
    super.key,
    this.actions = const [],
    this.reserveBackButtonSpace = false,
  });

  @override
  Widget build(BuildContext context) {
    final showBack = GlassBackButton.forRoute(context);
    return Padding(
      padding: _padding,
      child: liquid.GlassBackdropGroup(
        enabled:
            !TvMode.usesLightweightRendering(context) &&
            Theme.of(context).platform == TargetPlatform.android &&
            actions.isNotEmpty &&
            showBack,
        child: Row(
          children: [
            if (showBack) ...[
              if (reserveBackButtonSpace)
                const SizedBox.square(dimension: GlassNavigationButton.diameter)
              else
                const GlassBackButton(),
              const SizedBox(width: 12),
            ],
            Expanded(child: GlassHeaderTitle(title)),
            if (actions.isNotEmpty)
              Glass(
                radius: 24,
                effect: GlassEffect.soft,
                accentSurface: true,
                padding: EdgeInsets.zero,
                child: Row(mainAxisSize: MainAxisSize.min, children: actions),
              ),
          ],
        ),
      ),
    );
  }
}

/// Reserve the header's natural height once. The content moves with the scroll
/// offset while the title stays in place and dissolves into the page backdrop.
class FadingHeaderSliver extends StatelessWidget {
  const FadingHeaderSliver({
    super.key,
    required this.child,
    required this.fadeDistance,
  });

  final Widget child;
  final double fadeDistance;

  @override
  Widget build(BuildContext context) => SliverLayoutBuilder(
    builder: (context, constraints) {
      final offset = constraints.scrollOffset.clamp(0.0, fadeDistance);
      final opacity = 1 - Curves.easeInOut.transform(offset / fadeDistance);
      return SliverToBoxAdapter(
        child: ClipRect(
          child: Transform.translate(
            offset: Offset(0, offset),
            child: IgnorePointer(
              ignoring: opacity == 0,
              child: ExcludeSemantics(
                excluding: opacity == 0,
                child: ShaderMask(
                  blendMode: BlendMode.dstIn,
                  shaderCallback: (rect) {
                    // As on the detail poster, feather the trailing edge.
                    // End the feather where the first card row approaches.
                    final bottom = rect.bottom - offset;
                    return LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.white.withValues(alpha: opacity),
                        Colors.white.withValues(alpha: .6 * opacity),
                        Colors.transparent,
                      ],
                      stops: const [0, .55, 1],
                    ).createShader(
                      Rect.fromLTRB(
                        rect.left,
                        bottom - offset.clamp(.01, fadeDistance),
                        rect.right,
                        bottom,
                      ),
                    );
                  },
                  child: child,
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

class GlassRoutePage extends StatelessWidget {
  final String? _title;
  final Widget child;
  final bool settingsBackground;
  const GlassRoutePage({
    super.key,
    required String this._title,
    required this.child,
    this.settingsBackground = false,
  });

  const GlassRoutePage.withPinnedBackButton({
    super.key,
    required this.child,
    this.settingsBackground = false,
  }) : _title = null;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Ambient(
      settingsBackground: settingsBackground,
      projectedLight: !settingsBackground,
      child: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: _title != null
                ? Column(
                    children: [
                      GlassHeader(_title),
                      Expanded(child: child),
                    ],
                  )
                : Stack(
                    fit: StackFit.expand,
                    children: [
                      child,
                      if (GlassBackButton.forRoute(context))
                        PositionedDirectional(
                          start: GlassHeader._padding.left,
                          top: GlassHeader._padding.top,
                          child: liquid.GlassBackdropGroup(
                            enabled:
                                !TvMode.usesLightweightRendering(context) &&
                                Theme.of(context).platform ==
                                    TargetPlatform.android,
                            child: const GlassBackButton(),
                          ),
                        ),
                    ],
                  ),
          ),
        ),
      ),
    ),
  );
}

class SettingsRoutePage extends StatelessWidget {
  const SettingsRoutePage({
    super.key,
    required this.title,
    required this.padding,
    required this.sliver,
  });
  final String title;
  final EdgeInsets padding;
  final Widget sliver;

  @override
  Widget build(BuildContext context) => GlassRoutePage.withPinnedBackButton(
    settingsBackground: true,
    child: CustomScrollView(
      slivers: [
        FadingHeaderSliver(
          fadeDistance: GlassNavigationButton.diameter + 12,
          child: GlassHeader(title, reserveBackButtonSpace: true),
        ),
        SliverPadding(padding: padding, sliver: sliver),
      ],
    ),
  );
}

/// A TV sidebar can be outside the scrollable that drives the page title.
class FadingRailTitle extends StatelessWidget {
  const FadingRailTitle({super.key, required this.scroll, required this.child});
  final ScrollController scroll;
  final Widget child;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: scroll,
    child: child,
    builder: (_, title) {
      final offset = scroll.hasClients ? scroll.offset : 0.0;
      final fraction = (offset / (GlassNavigationButton.diameter + 12)).clamp(
        0.0,
        1.0,
      );
      return Opacity(
        opacity: 1 - Curves.easeInOut.transform(fraction),
        child: title,
      );
    },
  );
}
