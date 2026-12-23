part of 'components.dart';

Future<T?> sheet<T>(
  BuildContext context,
  Widget child, {
  // Use the control's context when the route context has a larger render box.
  BuildContext? trigger,
  bool dark = false,
  GlassEffect effect = GlassEffect.full,
}) => showModalBottomSheet<T>(
  context: context,
  anchorPoint: DuoRouteGeometry.sheetAnchor(context, trigger ?? context),
  isScrollControlled: true,
  enableDrag: !TvMode.of(context),
  sheetAnimationStyle: TvMode.animationStyleOf(context),
  useSafeArea: true,
  backgroundColor: Colors.transparent,
  barrierColor: effect == GlassEffect.panel
      ? Colors.black.withValues(alpha: isDark(context) ? .38 : .22)
      : null,
  builder: (context) => Padding(
    padding: EdgeInsets.only(
      left: 10,
      right: 10,
      bottom:
          MediaQuery.viewInsetsOf(context).bottom +
          (effect == GlassEffect.panel
              ? MediaQuery.paddingOf(context).bottom
              : 0) +
          10,
    ),
    child: ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .9,
        maxWidth: 680,
      ),
      child: Glass(
        effect: effect,
        dark: dark,
        prominent: true,
        padding: EdgeInsets.zero,
        child: child,
      ),
    ),
  ),
);

/// Controls on a glass panel share its backdrop. Only their edges and the
/// selected tint are painted locally, so a row of options costs one filter.
class GlassOptionButton extends StatelessWidget {
  final String label;
  final bool selected, autofocus;
  final VoidCallback? onPressed;
  const GlassOptionButton(
    this.label, {
    super.key,
    required this.selected,
    this.autofocus = false,
    this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final contrast = MediaQuery.highContrastOf(context);
    return Semantics(
      selected: selected,
      child: TextButton(
        autofocus: autofocus,
        onPressed: onPressed,
        style:
            TextButton.styleFrom(
              foregroundColor: selected
                  ? scheme.primary
                  : glassControlForeground(scheme),
              backgroundColor: contrast ? scheme.surface : Colors.transparent,
              minimumSize: const Size(48, 48),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            ).copyWith(
              backgroundBuilder: (context, states, child) => DecoratedBox(
                decoration: panelSheen(
                  context,
                  24,
                  selected: selected && !states.contains(WidgetState.disabled),
                  control: !states.contains(WidgetState.disabled),
                ),
                child: child,
              ),
            ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (selected) ...[
              const Icon(CupertinoIcons.checkmark, size: 16),
              const SizedBox(width: 6),
            ],
            Flexible(child: Text(label, textAlign: TextAlign.center)),
          ],
        ),
      ),
    );
  }
}

class GlassPicker<T extends Object> extends StatelessWidget {
  final String title;
  final Map<T, String> options;
  final Map<T, String>? descriptions;
  final T? value;
  final ValueChanged<T> onChanged;
  final bool showTitle, notifyOnReselect;
  final int? valueMaxLines;
  const GlassPicker({
    super.key,
    required this.title,
    required this.options,
    this.descriptions,
    required this.value,
    required this.onChanged,
    this.showTitle = true,
    this.notifyOnReselect = false,
    this.valueMaxLines,
  });

  Future<void> open(BuildContext context) async {
    final entries = options.entries.toList(growable: false);
    final result = await sheet<T>(
      context,
      Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SheetHeader(title),
          Flexible(
            child: ListView.builder(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 14),
              itemCount: entries.length,
              itemBuilder: (dialog, index) {
                final entry = entries[index];
                final description = descriptions?[entry.key];
                final selected = entry.key == value;
                final option = DecoratedBox(
                  decoration: selected
                      ? panelSheen(dialog, 18, selected: true)
                      : const BoxDecoration(),
                  child: ListTile(
                    autofocus: TvMode.of(dialog) && index == 0,
                    selected: selected,
                    selectedColor: Theme.of(dialog).colorScheme.primary,
                    title: Text(entry.value),
                    subtitle: description == null ? null : Text(description),
                    trailing: selected
                        ? const Icon(CupertinoIcons.checkmark, size: 20)
                        : null,
                    onTap: () => Navigator.pop(dialog, entry.key),
                  ),
                );
                // The opaque TV fallback obscures the underlying Material ink.
                if (!TvMode.usesLightweightRendering(dialog)) return option;
                return Focus(
                  canRequestFocus: false,
                  child: TvFocusHighlight(radius: 18, child: option),
                );
              },
            ),
          ),
        ],
      ),
      effect: GlassEffect.panel,
    );
    if (!context.mounted || result == null) return;
    if (result != value || notifyOnReselect) onChanged(result);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final foreground = options.isEmpty
        ? Theme.of(context).disabledColor
        : scheme.primary;
    final button = InkWell(
      onTap: options.isEmpty ? null : () => open(context),
      borderRadius: BorderRadius.circular(22),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
          child: Row(
            mainAxisSize: showTitle ? MainAxisSize.max : MainAxisSize.min,
            children: [
              if (showTitle) ...[
                Expanded(
                  child: Text(title, style: const TextStyle(fontSize: 14)),
                ),
                const SizedBox(width: 10),
              ],
              Flexible(
                fit: showTitle ? FlexFit.tight : FlexFit.loose,
                child: Text(
                  options[value] ?? title,
                  maxLines: valueMaxLines,
                  overflow: valueMaxLines == null ? null : TextOverflow.ellipsis,
                  textAlign: showTitle ? TextAlign.end : TextAlign.start,
                  style: TextStyle(
                    color: foreground,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Icon(CupertinoIcons.chevron_down, size: 14, color: foreground),
            ],
          ),
        ),
      ),
    );
    return Semantics(
      button: true,
      enabled: options.isNotEmpty,
      child: showTitle
          ? button
          : Glass(
              effect: GlassEffect.panel,
              accentSurface: true,
              radius: 24,
              padding: EdgeInsets.zero,
              child: button,
            ),
    );
  }
}

class SheetHeader extends StatelessWidget {
  final String title;
  final double scale;
  const SheetHeader(this.title, {super.key, this.scale = 1});
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(22, 12, 8, 8) * scale,
    child: Row(
      children: [
        Expanded(
          child: Text(
            title,
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w600,
              color: Theme.of(context).colorScheme.onSurface,
            ),
          ),
        ),
        IconButton(
          tooltip: context.tr('关闭'),
          onPressed: () => Navigator.pop(context),
          padding: scale == 1 ? null : EdgeInsets.all(12 * scale),
          icon: const Icon(CupertinoIcons.xmark_circle_fill),
        ),
      ],
    ),
  );
}
