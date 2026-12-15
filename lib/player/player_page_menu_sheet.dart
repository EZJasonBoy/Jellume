import 'package:material_ui/material_ui.dart';

import '../ui/components.dart';
import '../ui/duo_route_geometry.dart';
import '../ui/playback_glass.dart';
import '../ui/tv_mode.dart';

Future<void> showPlaybackMenuSheet(
  BuildContext context, {
  required String title,
  required Widget options,
  BuildContext? trigger,
  double bottomSpacing = 16,
}) async {
  final body = _PlaybackMenuSheetBody(
    title: title,
    options: options,
    bottomSpacing: bottomSpacing,
  );
  if (PlaybackBar.usesCapsules(context)) {
    final anchor = DuoRouteGeometry.sheetAnchor(context, trigger ?? context);
    if (MediaQuery.orientationOf(context) == Orientation.landscape) {
      await showGeneralDialog<void>(
        context: context,
        useRootNavigator: false,
        anchorPoint: anchor,
        barrierDismissible: true,
        barrierLabel: MaterialLocalizations.of(context)
            .modalBarrierDismissLabel,
        barrierColor: Colors.transparent,
        transitionDuration: TvMode.reduceMotionOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 200),
        transitionBuilder: (_, animation, _, child) => SlideTransition(
          position: Tween(
            begin: const Offset(1, 0),
            end: Offset.zero,
          ).chain(CurveTween(curve: Curves.easeOutCubic)).animate(animation),
          child: child,
        ),
        pageBuilder: (_, _, _) => body,
      );
    } else {
      await showModalBottomSheet<void>(
        context: context,
        anchorPoint: anchor,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: Colors.transparent,
        barrierColor: Colors.transparent,
        builder: (_) => body,
      );
    }
    return;
  }
  final owner =
      trigger != null && ModalRoute.of(trigger) is ModalBottomSheetRoute
      ? trigger
      : context;
  await sheet<void>(
    owner,
    body,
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
    final scale = PlaybackBar.scaleOf(context);
    final body = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Focus(
          focusNode: _header,
          child: SheetHeader(widget.title, scale: scale),
        ),
        Flexible(
          child: Focus(focusNode: _options, child: widget.options),
        ),
        SizedBox(height: widget.bottomSpacing * scale),
      ],
    );
    if (PlaybackBar.usesCapsules(context)) {
      final appleTv = TvMode.isAppleTv(context);
      return Offstage(
        offstage: _adjusting || ModalRoute.isCurrentOf(context) == false,
        child: SafeArea(
          minimum: EdgeInsets.all(8 * scale),
          child: Padding(
            padding: EdgeInsets.only(
              bottom: MediaQuery.viewInsetsOf(context).bottom,
            ),
            child: LayoutBuilder(
              builder: (context, bounds) {
                final side =
                    MediaQuery.orientationOf(context) ==
                        Orientation.landscape &&
                    bounds.maxWidth >= 500;
                final width = side
                    ? (bounds.maxWidth * .40).clamp(286 * scale, 376 * scale)
                    : bounds.maxWidth.clamp(0.0, 480.0);
                return Align(
                  alignment: side
                      ? Alignment.centerRight
                      : Alignment.bottomCenter,
                  heightFactor: ModalRoute.of(context) is ModalBottomSheetRoute
                      ? 1
                      : null,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: width,
                      minWidth: width,
                      maxHeight: side
                          ? bounds.maxHeight
                          : bounds.maxHeight * .68,
                    ),
                    child: PlaybackGlass(
                      dark: true,
                      prominent: true,
                      radius: 26 * scale,
                      padding: EdgeInsets.zero,
                      child: ListTileTheme.merge(
                        minVerticalPadding: 6 * scale,
                        horizontalTitleGap: 10 * scale,
                        minLeadingWidth: 24 * scale,
                        minTileHeight: appleTv ? 56 * scale : null,
                        contentPadding: EdgeInsets.symmetric(
                          horizontal: 18 * scale,
                        ),
                        child: appleTv
                            ? MediaQuery.withClampedTextScaling(
                                minScaleFactor: scale,
                                child: IconTheme.merge(
                                  data: IconThemeData(size: 24 * scale),
                                  child: body,
                                ),
                              )
                            : body,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      );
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
