import 'package:material_ui/material_ui.dart';

import '../ui/components.dart';
import '../ui/tv_mode.dart';

Future<void> showPlaybackMenuSheet(
  BuildContext context, {
  required String title,
  required Widget options,
  BuildContext? trigger,
  double bottomSpacing = 16,
}) async {
  final tv = TvMode.of(context);
  final owner =
      tv && trigger != null && ModalRoute.of(trigger) is ModalBottomSheetRoute
      ? trigger
      : context;
  await sheet<void>(
    owner,
    _PlaybackMenuSheetBody(
      title: title,
      options: options,
      bottomSpacing: bottomSpacing,
    ),
    trigger: trigger,
    dark: true,
    effect: GlassEffect.playback,
  );
}

/// Hide only the current menu while the viewer checks the video underneath.
Future<void> showPlaybackAdjustment(BuildContext context, Widget panel) async {
  final sheet = context.findAncestorStateOfType<_PlaybackMenuSheetBodyState>();
  sheet?.setAdjusting(true);
  try {
    await showDialog<void>(
      context: context,
      useRootNavigator: false,
      barrierColor: Colors.transparent,
      animationStyle: TvMode.animationStyleOf(context),
      builder: (_) => panel,
    );
  } finally {
    if (sheet != null && sheet.mounted) sheet.setAdjusting(false);
  }
}

class _PlaybackMenuSheetBody extends StatefulWidget {
  const _PlaybackMenuSheetBody({
    required this.title,
    required this.options,
    required this.bottomSpacing,
  });

  final String title;
  final Widget options;
  final double bottomSpacing;

  @override
  State<_PlaybackMenuSheetBody> createState() => _PlaybackMenuSheetBodyState();
}

class _PlaybackMenuSheetBodyState extends State<_PlaybackMenuSheetBody> {
  bool _adjusting = false;

  void setAdjusting(bool active) => setState(() => _adjusting = active);

  final _options = FocusNode(skipTraversal: true);
  final _header = FocusNode(skipTraversal: true);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !TvMode.of(context) ||
          ModalRoute.isCurrentOf(context) != true) {
        return;
      }
      (_options.traversalDescendants.firstOrNull ??
              _header.traversalDescendants.firstOrNull)
          ?.requestFocus();
    });
  }

  @override
  void dispose() {
    _options.dispose();
    _header.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final body = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Focus(focusNode: _header, child: SheetHeader(widget.title)),
        Flexible(
          child: Focus(focusNode: _options, child: widget.options),
        ),
        SizedBox(height: widget.bottomSpacing),
      ],
    );
    if (!TvMode.of(context)) {
      return Offstage(offstage: _adjusting, child: body);
    }

    // Keep the parent scroll position and focused row behind the submenu.
    // Only the active glass sheet and the original route's scrim are visible.
    final theme = Theme.of(context);
    return Offstage(
      offstage: ModalRoute.isCurrentOf(context) == false,
      child: Theme(
        data: theme.copyWith(
          bottomSheetTheme: theme.bottomSheetTheme.copyWith(
            modalBarrierColor: Colors.transparent,
          ),
        ),
        child: body,
      ),
    );
  }
}
