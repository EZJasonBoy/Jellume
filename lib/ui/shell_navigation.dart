part of 'mobile_shell.dart';

class _ShellNavigation {
  const _ShellNavigation(
    this.selected,
    this.onSelect, {
    required this.liveLens,
  });

  final _ShellTab selected;
  final ValueChanged<_ShellTab> onSelect;
  final bool liveLens;

  void _selectIndex(int index) => onSelect(_ShellTab.values[index]);

  Widget rail(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 12, 0, 20),
    child: Glass(
      effect: GlassEffect.scrollOverlay,
      prominent: true,
      padding: const EdgeInsets.symmetric(vertical: 18),
      child: NavigationRail(
        scrollable: true,
        backgroundColor: Colors.transparent,
        selectedIndex: selected.index,
        labelType: NavigationRailLabelType.all,
        onDestinationSelected: _selectIndex,
        destinations: [
          for (final tab in _ShellTab.values)
            NavigationRailDestination(
              icon: Icon(tab.icon),
              label: Text(tab.label(context)),
            ),
        ],
      ),
    ),
  );

  Widget bottom(BuildContext context) => TabBarGlass(
    index: selected.index,
    count: _ShellTab.values.length,
    liveLens: liveLens,
    child: _tabBar(context),
  );

  Widget _tabBar(BuildContext context, {bool vertical = false}) {
    final dark = isDark(context);
    final scheme = Theme.of(context).colorScheme;
    final primary = glassControlForeground(scheme);
    final lensTint = Color.lerp(Colors.white, scheme.surfaceTint, .45)!;
    final secondary = dark ? const Color(0xffdedede) : const Color(0xff505050);
    final textScaler = MediaQuery.textScalerOf(context);
    if (liveLens || vertical) {
      final bar = liquid.GlassTabBar.bottom(
        tabs: [
          for (final tab in _ShellTab.values)
            liquid.GlassTab(icon: Icon(tab.icon), label: tab.label(context)),
        ],
        selectedIndex: selected.index,
        onTabSelected: _selectIndex,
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

    Widget button(_ShellTab tab) {
      final active = tab == selected;
      final label = tab.label(context);
      final color = active ? primary : secondary;
      return Expanded(
        child: Semantics(
          selected: active,
          button: true,
          label: label,
          child: DecoratedBox(
            decoration: active
                ? selectionLens(context, lensTint)
                : const BoxDecoration(),
            child: InkWell(
              borderRadius: BorderRadius.circular(26),
              onTap: () => onSelect(tab),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(tab.icon, size: 24, color: color),
                    const SizedBox(height: 4),
                    ExcludeSemantics(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          color: color,
                          fontWeight: active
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
    }

    return SizedBox(
      height: TabBarGlass.height(textScaler),
      child: Material(
        type: MaterialType.transparency,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [for (final tab in _ShellTab.values) button(tab)],
          ),
        ),
      ),
    );
  }

  Widget vertical(BuildContext context, liquid.GlassVerticalBarData bar) {
    const extent = liquid.GlassVerticalBarMetrics.controlExtent;
    final trailing = bar.edge == liquid.GlassVerticalBarEdge.trailing;
    final edgeInset = bar.width - liquid.GlassVerticalBarMetrics.inset - extent;
    final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    return LayoutBuilder(
      builder: (context, constraints) {
        final availableHeight = constraints.maxHeight - bar.bottom;
        final capsuleHeight =
            _ShellTab.values.length *
                liquid.GlassVerticalBarMetrics.itemExtent +
            liquid.GlassVerticalBarMetrics.spacing;
        if (availableHeight >= capsuleHeight) {
          return _tabBar(context, vertical: true);
        }

        final primary = glassControlForeground(Theme.of(context).colorScheme);
        Widget button(_ShellTab tab) => IconButton(
          constraints: const BoxConstraints.tightFor(
            width: extent,
            height: extent,
          ),
          isSelected: selected == tab,
          selectedIcon: Icon(tab.icon, color: primary),
          icon: Icon(tab.icon),
          tooltip: tab.label(context),
          onPressed: () => onSelect(tab),
        );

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
                    children: [for (final tab in _ShellTab.values) button(tab)],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
