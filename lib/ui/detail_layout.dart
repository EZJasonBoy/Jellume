part of 'detail.dart';

const _detailHorizontal = EdgeInsets.symmetric(horizontal: 20);
const _detailInsets = EdgeInsets.fromLTRB(20, 8, 20, 24);

bool _compactDetail(Size size) => size.width > size.height && size.height < 600;

Widget _mobileDetailBody(
  BuildContext context,
  Widget content,
  String? backdrop,
  Widget more,
) {
  final padding = MediaQuery.paddingOf(context);
  return _DetailBackdropScope(
    image: backdrop,
    child: Stack(
      fit: StackFit.expand,
      children: [
        content,
        // Glass samples the composited page outside the collapsing sliver.
        Positioned(
          left: padding.left + 14,
          right: padding.right + 14,
          top: padding.top + 6,
          child: liquid.GlassBackdropGroup(
            enabled:
                !TvMode.usesLightweightRendering(context) &&
                Theme.of(context).platform == TargetPlatform.android,
            child: Row(
              children: [const GlassBackButton(), const Spacer(), more],
            ),
          ),
        ),
      ],
    ),
  );
}

Widget _mobileDetailBar(BuildContext context, String? backdrop, String? logo) {
  final size = MediaQuery.sizeOf(context);
  final padding = MediaQuery.paddingOf(context);
  final compact = _compactDetail(size);
  final height = switch ((backdrop, logo)) {
    (null, null) => null,
    _ when compact => ((size.height - padding.vertical) * .27).clamp(
      60.0,
      130.0,
    ),
    (null, _) => 178.0,
    _ => (size.height * .8).clamp(60.0, size.width < 600 ? 340.0 : 440.0),
  };
  final overlay = isDark(context)
      ? SystemUiOverlayStyle.light
      : SystemUiOverlayStyle.dark;
  final surface = CupertinoDynamicColor.resolve(
    CupertinoColors.systemBackground,
    context,
  );
  final shade = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [surface.withValues(alpha: .65), surface.withValues(alpha: 0)],
  );
  return SliverAppBar(
    pinned: true,
    forceMaterialTransparency: true,
    backgroundColor: Colors.transparent,
    systemOverlayStyle: overlay.copyWith(statusBarColor: Colors.transparent),
    surfaceTintColor: Colors.transparent,
    elevation: 0,
    scrolledUnderElevation: 0,
    toolbarHeight: 60,
    automaticallyImplyLeading: false,
    expandedHeight: height,
    flexibleSpace: Stack(
      fit: StackFit.expand,
      children: [
        if (height != null)
          FlexibleSpaceBar(
            // Keep the feathered bottom edge attached to the body.
            collapseMode: CollapseMode.pin,
            background: Stack(
              fit: StackFit.expand,
              children: [
                if (backdrop != null)
                  ShaderMask(
                    shaderCallback: _backdropFade.createShader,
                    blendMode: BlendMode.dstIn,
                    child: Artwork(url: backdrop),
                  ),
                if (logo != null)
                  Positioned(
                    left: padding.left + 24,
                    right: padding.right + 24,
                    bottom: 24,
                    height: compact ? 40 : 90,
                    child: _detailLogo(logo, Alignment.centerLeft),
                  ),
              ],
            ),
          ),
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: padding.top + 16,
          child: IgnorePointer(
            child: DecoratedBox(decoration: BoxDecoration(gradient: shade)),
          ),
        ),
      ],
    ),
  );
}

const _backdropFade = LinearGradient(
  begin: Alignment.topCenter,
  end: Alignment.bottomCenter,
  stops: [.44, .76, 1],
  colors: [Colors.white, Color(0x99ffffff), Colors.transparent],
);

Widget _detailLogo(String? url, Alignment alignment) => Artwork(
  url: url,
  fit: BoxFit.contain,
  alignment: alignment,
  fallback: const SizedBox.shrink(),
);

class _DetailHeaderLayout extends StatelessWidget {
  const _DetailHeaderLayout({
    required this.artwork,
    required this.logo,
    required this.child,
  });

  final String? artwork, logo;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final hasVisual = TvMode.of(context) && (artwork != null || logo != null);
    return Padding(
      padding: _detailInsets,
      child: hasVisual ? LayoutBuilder(builder: _withVisual) : child,
    );
  }

  Widget _withVisual(BuildContext context, BoxConstraints constraints) {
    final visual = ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: AspectRatio(
        aspectRatio: 1.6,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (artwork != null) Artwork(url: artwork),
            if (logo != null)
              Padding(
                padding: const EdgeInsets.all(16),
                child: Align(
                  alignment: artwork == null
                      ? Alignment.center
                      : Alignment.bottomLeft,
                  child: FractionallySizedBox(
                    widthFactor: artwork == null ? .78 : .54,
                    heightFactor: artwork == null ? .65 : .28,
                    child: _detailLogo(logo, Alignment.center),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    if (constraints.maxWidth < 560) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [child, const SizedBox(height: 16), visual],
      );
    }
    final imageWidth = constraints.maxWidth * .41;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: imageWidth / 1.6),
            child: Align(alignment: Alignment.centerLeft, child: child),
          ),
        ),
        const SizedBox(width: 32),
        SizedBox(width: imageWidth, child: visual),
      ],
    );
  }
}

typedef _PlayLabel = ({String text, String semantics});
const _actionIconSize = 17.0;
const _tvActionSpacing = 12.0;

Size _actionLabelSize(BuildContext context, String text) {
  final theme = Theme.of(context);
  final style =
      theme.filledButtonTheme.style?.textStyle?.resolve({}) ??
      theme.textTheme.labelLarge;
  final painter = TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
    locale: Localizations.localeOf(context),
    maxLines: 1,
  )..layout();
  final size = Size(painter.width.ceilToDouble(), painter.height);
  painter.dispose();
  return size;
}

Widget _mobileResumeActions(
  BuildContext context, {
  required double width,
  required _PlayLabel label,
  required String restart,
  required VoidCallback? onResume,
  required VoidCallback? onRestart,
}) {
  const spacing = 10.0;
  final playWidth = _actionLabelSize(context, label.text).width;
  final restartWidth = _actionLabelSize(context, restart).width;
  final spare = width - spacing - playWidth - restartWidth;
  final iconSize = spare < 90 ? 14.0 : _actionIconSize;
  final padding = ((spare - 2 * (iconSize + 8)) / 4).clamp(6.0, 24.0);
  final chrome = padding * 2 + iconSize + 8;
  final largeText = MediaQuery.textScalerOf(context).scale(14) > 18;
  Widget action(
    String text,
    String description,
    IconData icon,
    double textWidth,
    VoidCallback? onPressed,
  ) {
    final content = Text(
      text,
      semanticsLabel: description,
      textAlign: TextAlign.center,
    );
    return Expanded(
      flex: (textWidth + chrome).round(),
      child: GlassActionButton(
        onPressed: onPressed,
        padding: EdgeInsets.symmetric(horizontal: padding, vertical: 12),
        icon: Icon(icon, size: iconSize),
        label: largeText
            ? content
            : FittedBox(fit: BoxFit.scaleDown, child: content),
      ),
    );
  }

  final row = Row(
    spacing: spacing,
    children: [
      action(
        label.text,
        label.semantics,
        CupertinoIcons.play_fill,
        playWidth,
        onResume,
      ),
      action(restart, restart, CupertinoIcons.restart, restartWidth, onRestart),
    ],
  );
  return _canGroupDetailActions(context)
      ? GlassNavigationGroup(dark: isDark(context), child: row)
      : row;
}

bool _canGroupDetailActions(BuildContext context) =>
    Theme.of(context).platform == TargetPlatform.android &&
    Glass.navigationQuality == liquid.GlassQuality.premium &&
    !TvMode.usesLightweightRendering(context) &&
    !MediaQuery.highContrastOf(context) &&
    !MediaQuery.boldTextOf(context) &&
    MediaQuery.textScalerOf(context).scale(14) == 14;

// Keep the original independent surfaces if the Wrap needs a second row,
// accessibility changes the material, or the play label needs more height.
bool _fitsGlassActionRow(
  BuildContext context,
  double width,
  List<String> labels,
) {
  if (!_canGroupDetailActions(context)) return false;
  final style = Theme.of(context).filledButtonTheme.style;
  final padding = style?.padding
      ?.resolve({})
      ?.resolve(Directionality.of(context));
  if (padding == null) return false;
  const diameter = GlassNavigationButton.diameter;
  // Only More is circular. Every labeled button has a gap to its right.
  var requiredWidth = diameter + labels.length * _tvActionSpacing;
  for (final label in labels) {
    final size = _actionLabelSize(context, label);
    requiredWidth += size.width + padding.horizontal + _actionIconSize + 8;
    if (size.height + padding.vertical > diameter + 2) return false;
  }
  return width >= requiredWidth;
}

class _DetailBackdropScope extends InheritedWidget {
  final String? image;
  const _DetailBackdropScope({required this.image, required super.child});

  static String? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_DetailBackdropScope>()?.image;

  @override
  bool updateShouldNotify(_DetailBackdropScope oldWidget) =>
      image != oldWidget.image;
}

class _DetailScrollBehavior extends ScrollBehavior {
  final ScrollBehavior parent;
  const _DetailScrollBehavior(this.parent);

  @override
  TargetPlatform getPlatform(BuildContext context) =>
      parent.getPlatform(context);

  @override
  Set<PointerDeviceKind> get dragDevices => parent.dragDevices;

  @override
  MultitouchDragStrategy getMultitouchDragStrategy(BuildContext context) =>
      parent.getMultitouchDragStrategy(context);

  @override
  Set<LogicalKeyboardKey> get pointerAxisModifiers =>
      parent.pointerAxisModifiers;

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) => parent.buildScrollbar(context, child, details);

  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    // Paint the page backdrop inside Android's StretchEffect ImageFiltered pass
    // so scrolling glass controls sample the page background rather than
    // transparent pixels when the user pulls past the edge.
    return parent.buildOverscrollIndicator(
      context,
      _DetailAmbient(child: child),
      details,
    );
  }

  @override
  GestureVelocityTrackerBuilder velocityTrackerBuilder(BuildContext context) =>
      parent.velocityTrackerBuilder(context);

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) =>
      parent.getScrollPhysics(context);

  @override
  ScrollViewKeyboardDismissBehavior getKeyboardDismissBehavior(
    BuildContext context,
  ) => parent.getKeyboardDismissBehavior(context);

  @override
  bool shouldNotify(_DetailScrollBehavior oldDelegate) =>
      parent != oldDelegate.parent;
}

class _DetailAmbient extends StatelessWidget {
  final Widget child;
  const _DetailAmbient({required this.child});

  @override
  Widget build(BuildContext context) =>
      Ambient.detail(image: _DetailBackdropScope.of(context), child: child);
}

Widget _detailShelf({
  required double height,
  required double gap,
  required int count,
  required IndexedWidgetBuilder itemBuilder,
}) => SizedBox(
  height: height,
  child: ListView.separated(
    padding: _detailHorizontal,
    scrollDirection: Axis.horizontal,
    itemCount: count,
    separatorBuilder: (_, _) => SizedBox(width: gap),
    itemBuilder: itemBuilder,
  ),
);

class _DetailSection extends StatelessWidget {
  final String title;
  final Widget child;
  final ValueChanged<BuildContext> onAll;
  const _DetailSection({
    required this.title,
    required this.child,
    required this.onAll,
  });
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 24),
    child: Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Builder(
                builder: (trigger) => TextButton(
                  onPressed: () => onAll(trigger),
                  child: Text(context.tr('查看全部')),
                ),
              ),
            ],
          ),
        ),
        child,
      ],
    ),
  );
}
