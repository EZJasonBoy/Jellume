import 'dart:math' as math;
import 'dart:ui' show DisplayFeatureState, DisplayFeatureType;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../ui/tv_mode.dart';
import '../ui/playback_glass.dart';

/// Keeps the transport panel in one pane while the video uses the entire view.
class PlaybackControlsArea extends StatelessWidget {
  const PlaybackControlsArea({
    super.key,
    required this.child,
    this.hidden = false,
    this.avoidAndroidFold = false,
  });

  final Widget child;
  final bool hidden;
  final bool avoidAndroidFold;

  @override
  Widget build(BuildContext context) {
    // Keep transport focus nodes attached while a timing dialog covers the menu.
    final content = Offstage(offstage: hidden, child: child);
    final foldInsets = _foldInsets(context);
    if (foldInsets != EdgeInsets.zero ||
        TvMode.isTelevision(context) ||
        MediaQuery.orientationOf(context) != Orientation.landscape) {
      return SafeArea(minimum: foldInsets, child: content);
    }

    final padding = MediaQuery.paddingOf(context);
    return SafeArea(
      minimum: EdgeInsets.symmetric(
        horizontal: math.max(padding.left, padding.right),
      ),
      child: content,
    );
  }

  EdgeInsets _foldInsets(BuildContext context) {
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.iOS &&
            !(avoidAndroidFold &&
                defaultTargetPlatform == TargetPlatform.android)) ||
        TvMode.isTelevision(context)) {
      return EdgeInsets.zero;
    }

    // On iOS, the Duo adapter supplies fold geometry through MediaQuery.
    final folds = MediaQuery.displayFeaturesOf(context)
        .where(
          (feature) =>
              (feature.type == DisplayFeatureType.fold ||
                  feature.type == DisplayFeatureType.hinge) &&
              feature.state == DisplayFeatureState.postureHalfOpened,
        )
        .map((feature) => feature.bounds);
    if (folds.isEmpty) return EdgeInsets.zero;

    final window = Offset.zero & MediaQuery.sizeOf(context);
    final safeBounds = MediaQuery.paddingOf(context).deflateRect(window);
    Rect? pane;
    for (final screen in DisplayFeatureSubScreen.subScreensInBounds(
      window,
      folds,
    )) {
      final usable = screen.intersect(safeBounds);
      if (usable.isEmpty) continue;
      // Prefer the lower pane in tabletop posture and the wider safe pane
      // in book posture. Both the safe area and the fold use window coordinates.
      if (pane == null ||
          usable.bottom > pane.bottom ||
          (usable.bottom == pane.bottom && usable.width > pane.width)) {
        pane = usable;
      }
    }
    if (pane == null || pane == safeBounds) return EdgeInsets.zero;

    return EdgeInsets.fromLTRB(
      pane.left,
      pane.top,
      window.right - pane.right,
      window.bottom - pane.bottom,
    );
  }
}

class PlaybackControlsMotion extends StatelessWidget {
  const PlaybackControlsMotion({
    super.key,
    required this.visible,
    required this.child,
    this.top = false,
    this.collapse = false,
    this.behindMenu = false,
  });

  final bool visible, top, collapse;
  // Leave the remote's trigger attached while the modal route owns focus.
  final bool behindMenu;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scale = PlaybackBar.scaleOf(context);
    final content = TvMode.isAppleTv(context)
        ? MediaQuery.withClampedTextScaling(minScaleFactor: scale, child: child)
        : child;
    if (TvMode.reduceMotionOf(context) ||
        TvMode.usesLightweightRendering(context)) {
      if (!visible && !behindMenu) return const SizedBox.shrink();
      return Offstage(offstage: !visible, child: content);
    }
    final capsules = PlaybackBar.usesCapsules(context);
    return TweenAnimationBuilder<double>(
      tween: Tween(end: visible ? 1.0 : 0.0),
      duration: Duration(milliseconds: visible ? 240 : 180),
      curve: Curves.easeOutCubic,
      child: content,
      builder: (context, value, content) {
        final hidden = !visible && value == 0;
        if (hidden && !behindMenu) return const SizedBox.shrink();
        final moving = collapse
            ? Align(
                heightFactor: value,
                alignment: Alignment.topCenter,
                child: content,
              )
            : Transform.translate(
                offset: Offset(0, (top ? -24 : 32) * scale * (1 - value)),
                child: content,
              );
        return Offstage(
          offstage: hidden,
          child: IgnorePointer(
            ignoring: !visible,
            child: ExcludeFocus(
              excluding: !visible && !behindMenu,
              child: ExcludeSemantics(
                excluding: !visible,
                child: capsules
                    ? PlaybackBarFade(opacity: value, child: moving)
                    : Opacity(opacity: value, child: moving),
              ),
            ),
          ),
        );
      },
    );
  }
}

class PlaybackBottomControls extends StatelessWidget {
  const PlaybackBottomControls({
    super.key,
    required this.padding,
    required this.skip,
    required this.visible,
    this.behindMenu = false,
    required this.child,
  });
  final EdgeInsets padding;
  final Widget? skip;
  final bool visible, behindMenu;
  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: padding,
    child: SizedBox(
      width: double.infinity,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (skip != null) Flexible(child: skip!),
          PlaybackControlsMotion(
            key: const ValueKey('transport-motion'),
            visible: visible,
            collapse: skip != null,
            behindMenu: behindMenu,
            child: child,
          ),
        ],
      ),
    ),
  );
}

class PlaybackControlSurface extends StatelessWidget {
  const PlaybackControlSurface({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!PlaybackBar.usesCapsules(context)) {
      return PlaybackGlass.controls(
        radius: 28,
        padding: const EdgeInsets.fromLTRB(28, 12, 28, 14),
        child: child,
      );
    }
    // A feathered shadow keeps the timeline sharp without a hard-edged strip
    // above the glass. Inset by half the transport height and lift it clear.
    final scale = PlaybackBar.scaleOf(context);
    final radius = 24 * scale;
    final highContrast = MediaQuery.highContrastOf(context);
    final opacity = PlaybackBarFade.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        boxShadow: highContrast
            ? null
            : [
                BoxShadow(
                  color: Colors.black.withValues(alpha: .4 * opacity),
                  offset: Offset(0, -radius),
                  spreadRadius: -radius,
                  blurRadius: 20 * scale,
                ),
              ],
        color: highContrast
            ? const Color(0xff182336).withValues(alpha: opacity)
            : null,
      ),
      child: child,
    );
  }
}
