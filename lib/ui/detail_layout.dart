part of 'detail.dart';

Iterable<Widget> _detailSlivers({
  required EdgeInsets minimum,
  required List<Widget> children,
}) => children.map(
  (child) => SliverSafeArea(
    minimum: minimum,
    top: false,
    bottom: false,
    sliver: SliverToBoxAdapter(child: child),
  ),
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
    if (!TvMode.of(context) || (artwork == null && logo == null)) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
        child: child,
      );
    }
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
                    child: Artwork(
                      url: logo,
                      fit: BoxFit.contain,
                      fallback: const SizedBox.shrink(),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
      child: LayoutBuilder(
        builder: (context, constraints) {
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
        },
      ),
    );
  }
}

Widget _mobileResumeActions(
  BuildContext context, {
  required double width,
  required String label,
  required String semantics,
  required String restart,
  required VoidCallback? onResume,
  required VoidCallback? onRestart,
}) {
  final theme = Theme.of(context);
  final scaler = MediaQuery.textScalerOf(context);
  final style =
      theme.filledButtonTheme.style?.textStyle?.resolve({}) ??
      theme.textTheme.labelLarge;
  double measure(String text) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: Directionality.of(context),
      textScaler: scaler,
      locale: Localizations.localeOf(context),
      maxLines: 1,
    )..layout();
    final result = painter.width.ceilToDouble();
    painter.dispose();
    return result;
  }

  final playWidth = measure(label);
  final restartWidth = measure(restart);
  final available = width - 10;
  final spare = available - playWidth - restartWidth;
  final iconSize = spare < 90 ? 14.0 : 17.0;
  final padding = ((spare - 2 * (iconSize + 8)) / 4).clamp(6.0, 24.0);
  final chrome = padding * 2 + iconSize + 8;
  final largeText = scaler.scale(14) > 18;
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
    spacing: 10,
    children: [
      action(label, semantics, CupertinoIcons.play_fill, playWidth, onResume),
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

const _tvActionSpacing = 12.0;

// Keep the original independent surfaces if the Wrap needs a second row,
// accessibility changes the material, or the play label needs more height.
bool _fitsGlassActionRow(
  BuildContext context,
  double width,
  List<String> labels,
) {
  final theme = Theme.of(context);
  final scaler = MediaQuery.textScalerOf(context);
  if (!_canGroupDetailActions(context)) return false;
  final style = theme.filledButtonTheme.style;
  final padding = style?.padding
      ?.resolve({})
      ?.resolve(Directionality.of(context));
  if (padding == null) return false;
  const diameter = GlassNavigationButton.diameter;
  // Only More is circular. Every labeled button has a gap to its right.
  var requiredWidth = diameter + labels.length * _tvActionSpacing;
  for (final label in labels) {
    final text = TextPainter(
      text: TextSpan(
        text: label,
        style: style?.textStyle?.resolve({}) ?? theme.textTheme.labelLarge,
      ),
      textDirection: Directionality.of(context),
      textScaler: scaler,
      locale: Localizations.localeOf(context),
      maxLines: 1,
    )..layout();
    requiredWidth += text.width.ceilToDouble() + padding.horizontal + 17 + 8;
    final tooTall = text.height + padding.vertical > diameter + 2;
    text.dispose();
    if (tooTall) return false;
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
