import 'package:material_ui/material_ui.dart';

import '../ui/components.dart';
import '../ui/duo_route_geometry.dart';
import '../ui/playback_glass.dart';
import '../ui/tv_mode.dart';

/// Each player owns its menus and their subtitle dialogs, even when another
/// route covers them. Record routes at push time, before their first build.
class PlaybackMenuRoutes {
  PlaybackMenuRoutes([Route<dynamic>? player]) {
    // The host can remove the player directly, bypassing its exit action.
    player?.popped.then((_) => close());
  }

  final _routes = <Route<dynamic>>[];
  // The timing panel and both sync entry points inherit the same owner.
  late final _settings = RouteSettings(arguments: this);
  bool _closed = false;

  bool get hasOpenRoutes => _routes.isNotEmpty;

  void close() {
    if (_closed) return;
    _closed = true;
    for (final route in _routes.reversed) {
      if (route.isActive) route.navigator!.removeRoute(route);
    }
  }

  Future<T?> _push<T>(NavigatorState navigator, Route<T> route) async {
    if (_closed) return null;
    _routes.add(route);
    try {
      return await navigator.push(route);
    } finally {
      _routes.remove(route);
    }
  }
}

Future<void> showPlaybackMenuSheet(
  BuildContext context, {
  required String title,
  required Widget options,
  BuildContext? trigger,
  double bottomSpacing = 16,
  PlaybackMenuRoutes? owner,
}) {
  final routes = owner ?? PlaybackMenuRoutes();
  final navigator = Navigator.of(context);
  final labels = MaterialLocalizations.of(context);
  final body = _PlaybackMenuSheetBody(
    title: title,
    options: options,
    bottomSpacing: bottomSpacing,
  );
  final anchor = DuoRouteGeometry.sheetAnchor(context, trigger ?? context);
  final Route<void> route;
  if (MediaQuery.orientationOf(context) == Orientation.landscape) {
    route = RawDialogRoute<void>(
      settings: routes._settings,
      anchorPoint: anchor,
      barrierDismissible: true,
      barrierLabel: labels.modalBarrierDismissLabel,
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
    route = ModalBottomSheetRoute<void>(
      settings: routes._settings,
      capturedThemes: InheritedTheme.capture(
        from: context,
        to: navigator.context,
      ),
      barrierLabel: labels.scrimLabel,
      barrierOnTapHint: labels.scrimOnTapHint(labels.bottomSheetLabel),
      anchorPoint: anchor,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      modalBarrierColor: Colors.transparent,
      builder: (_) => body,
    );
  }
  return routes._push(navigator, route);
}

Future<T?> showPlaybackDialog<T>(
  BuildContext context,
  Widget dialog, {
  Color? barrierColor,
}) {
  final owner = ModalRoute.settingsOf(context)?.arguments;
  final routes = owner is PlaybackMenuRoutes ? owner : PlaybackMenuRoutes();
  final navigator = Navigator.of(context);
  return routes._push(
    navigator,
    DialogRoute<T>(
      context: context,
      settings: routes._settings,
      themes: InheritedTheme.capture(from: context, to: navigator.context),
      barrierColor:
          barrierColor ??
          DialogTheme.of(context).barrierColor ??
          Theme.of(context).dialogTheme.barrierColor ??
          Colors.black54,
      traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
      animationStyle: TvMode.reduceMotionOf(context)
          ? AnimationStyle.noAnimation
          : null,
      builder: (_) => dialog,
    ),
  );
}

Future<void> showPlaybackAdjustment(BuildContext context, Widget panel) =>
    showPlaybackDialog<void>(context, panel, barrierColor: Colors.transparent);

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
    final tv = TvMode.isTelevision(context);
    return Offstage(
      offstage: ModalRoute.isCurrentOf(context) == false,
      child: SafeArea(
        minimum: tv
            ? PlaybackBar.safeInsetsOf(context)
            : const EdgeInsets.all(8),
        child: Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: LayoutBuilder(
            builder: (context, bounds) {
              final side =
                  MediaQuery.orientationOf(context) == Orientation.landscape &&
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
                    maxHeight: side ? bounds.maxHeight : bounds.maxHeight * .68,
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
                      minTileHeight: tv ? 56 * scale : null,
                      contentPadding: EdgeInsets.symmetric(
                        horizontal: 18 * scale,
                      ),
                      child: tv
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
}
