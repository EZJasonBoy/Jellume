part of 'mobile_shell.dart';

class _TvShellLayout extends StatefulWidget {
  const _TvShellLayout({
    required this.tab,
    required this.onSelect,
    required this.child,
  });

  final _ShellTab tab;
  final ValueChanged<_ShellTab> onSelect;
  final Widget child;

  @override
  State<_TvShellLayout> createState() => _TvShellLayoutState();
}

class _TvShellLayoutState extends State<_TvShellLayout> {
  final destinations = [
    for (final tab in _ShellTab.values) FocusNode(debugLabel: tab.name),
  ];
  final content = FocusScopeNode();
  late final traversal = _TvContentTraversal(_focusDestination);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final selected = destinations[widget.tab.index].context;
      if (selected != null) Scrollable.ensureVisible(selected, alignment: .5);
    });
  }

  void _focusDestination() {
    tvRequestFocus(destinations[widget.tab.index]);
  }

  void _enterContent() {
    final previous = content.focusedChild;
    final first = previous != null && previous.canRequestFocus
        ? previous
        : traversal.findFirstFocusInDirection(content, TraversalDirection.down);
    if (first != null && first != content && first.canRequestFocus) {
      tvRequestFocus(first);
    }
  }

  @override
  void didUpdateWidget(_TvShellLayout oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.tab != oldWidget.tab) _focusDestination();
  }

  @override
  void dispose() {
    for (final node in destinations) {
      node.dispose();
    }
    content.dispose();
    super.dispose();
  }

  void _moveTab(int offset) {
    final focused = destinations.indexWhere((node) => node.hasPrimaryFocus);
    final next = focused + offset;
    if (focused < 0 || next < 0 || next >= destinations.length) return;
    tvRequestFocus(destinations[next]);
  }

  Widget _navigation(BuildContext context) {
    final theme = Theme.of(context);
    final apple = TvMode.isAppleTv(context);
    final width = MediaQuery.sizeOf(context).width;
    final colors = theme.colorScheme;
    ButtonStyle style(bool selected) => TextButton.styleFrom(
      foregroundColor: selected
          ? glassControlForeground(colors)
          : colors.onSurfaceVariant,
      backgroundColor: selected
          ? colors.onSurface.withValues(alpha: .10)
          : null,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      textStyle: theme.textTheme.titleMedium,
      minimumSize: Size((width * .14).clamp(84.0, 232.0), apple ? 54 : 46),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
    );
    final selectedStyle = style(true);
    final normalStyle = style(false);
    Widget button(_ShellTab tab) {
      final selected = widget.tab == tab;
      return Semantics(
        selected: selected,
        child: TextButton(
          focusNode: destinations[tab.index],
          autofocus: selected,
          style: selected ? selectedStyle : normalStyle,
          onPressed: () => widget.onSelect(tab),
          child: Text(tab.label(context)),
        ),
      );
    }

    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: (width * .022).clamp(4.0, 32.0),
      ),
      child: Row(
        children: [
          SizedBox(
            width: (width * .135).clamp(72.0, 220.0),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  'Jellume',
                  style: theme.textTheme.headlineSmall?.copyWith(
                    color: glassControlForeground(theme.colorScheme),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 18),
          Flexible(
            child: FocusScope(
              skipTraversal: true,
              child: CallbackShortcuts(
                bindings: {
                  const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
                      _moveTab(-1),
                  const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
                      _moveTab(1),
                  const SingleActivator(LogicalKeyboardKey.arrowDown):
                      _enterContent,
                },
                child: Glass(
                  effect: GlassEffect.scrollOverlay,
                  prominent: true,
                  radius: 16,
                  padding: const EdgeInsets.all(4),
                  child: SingleChildScrollView(
                    primary: false,
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final tab in _ShellTab.values) button(tab),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: content,
      builder: (context, child) => PopScope(
        canPop: !content.hasFocus,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && content.hasFocus) _focusDestination();
        },
        child: child!,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _navigation(context),
          const Divider(height: 14),
          Expanded(
            child: FocusTraversalGroup(
              policy: traversal,
              child: FocusScope(node: content, child: widget.child),
            ),
          ),
        ],
      ),
    );
  }
}

// Let page controls and scrolling handle Up before returning to the tabs.
class _TvContentTraversal extends ReadingOrderTraversalPolicy {
  _TvContentTraversal(this.focusDestination)
    : super(requestFocusCallback: tvRequestFocus);
  final VoidCallback focusDestination;

  @override
  bool inDirection(FocusNode currentNode, TraversalDirection direction) {
    if (super.inDirection(currentNode, direction)) return true;
    if (direction != TraversalDirection.up) return false;
    focusDestination();
    return true;
  }
}
