import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'tv_mode.dart';

/// Background presentation styles matching Apple's `UIPageControl.BackgroundStyle`.
enum PageControlBackgroundStyle {
  /// Shows the translucent capsule only while the person interacts with or
  /// focuses the control. Recommended when the page control is not the primary
  /// navigation element on screen.
  automatic,

  /// Always shows the translucent capsule behind the dots.
  prominent,

  /// Never shows a capsule background; intended for display-only indicators
  /// without scrubbing feedback.
  minimal,
}

/// An Apple HIG–aligned page control for horizontal carousels.
///
/// Supports continuous scroll-coupled dot interpolation, discrete tapping
/// (leading/trailing step on touch, direct dot targeting with a pointer),
/// continuous non-animated scrubbing with selection haptics, automatic
/// translucent capsule feedback, overflow edge-dot shrinking, keyboard focus
/// navigation, and VoiceOver/TalkBack adjustable semantics.
class CarouselPageControl extends StatefulWidget {
  const CarouselPageControl({
    super.key,
    required this.count,
    required this.currentPage,
    this.controller,
    this.onPageSelected,
    this.onInteractionChanged,
    this.backgroundStyle = PageControlBackgroundStyle.automatic,
    this.interactive = true,
    this.activeColor,
    this.inactiveColor,
    this.dotSize = 7.5,
    this.inactiveDotSize = 6.0,
    this.dotPitch = 16.0,
  });

  final int count;
  final int currentPage;
  final PageController? controller;

  /// Called when the user selects a page via tap, scrub, keyboard, or
  /// assistive technology.
  ///
  /// [animated] is `true` for discrete interactions (tapping, keyboard,
  /// VoiceOver) and `false` for continuous scrubbing, per Apple HIG.
  final void Function(int page, {required bool animated})? onPageSelected;
  final ValueChanged<bool>? onInteractionChanged;
  final PageControlBackgroundStyle backgroundStyle;
  final bool interactive;
  final Color? activeColor;
  final Color? inactiveColor;
  final double dotSize;
  final double inactiveDotSize;
  final double dotPitch;

  @override
  State<CarouselPageControl> createState() => _CarouselPageControlState();
}

class _CarouselPageControlState extends State<CarouselPageControl> {
  static const _capsuleHeight = 26.0;

  bool _pressed = false;
  bool _scrubbing = false;
  bool _hovered = false;
  bool _focused = false;
  int? _scrubbedPage;

  bool get _canInteract =>
      widget.interactive && widget.onPageSelected != null && widget.count > 1;

  bool get _minimal =>
      widget.backgroundStyle == PageControlBackgroundStyle.minimal;

  bool get _canScrub => _canInteract && !_minimal;

  int get _selectedPage => _scrubbedPage ?? widget.currentPage;

  bool get _isInteracting => _pressed || _scrubbing;

  bool get _showCapsule => switch (widget.backgroundStyle) {
    PageControlBackgroundStyle.prominent => true,
    PageControlBackgroundStyle.minimal => false,
    PageControlBackgroundStyle.automatic =>
      _isInteracting || _hovered || _focused,
  };

  void _setInteracting({bool? pressed, bool? scrubbing}) {
    final wasInteracting = _isInteracting;
    final nextPressed = pressed ?? _pressed;
    final nextScrubbing = scrubbing ?? _scrubbing;
    if (nextPressed == _pressed && nextScrubbing == _scrubbing) return;
    setState(() {
      _pressed = nextPressed;
      _scrubbing = nextScrubbing;
      if (!_scrubbing) _scrubbedPage = null;
    });
    final nowInteracting = _isInteracting;
    if (wasInteracting != nowInteracting) {
      widget.onInteractionChanged?.call(nowInteracting);
    }
  }

  void _triggerSelectionHaptic() {
    if (TvMode.of(context)) return;
    HapticFeedback.selectionClick();
  }

  void _selectPage(int target, {required bool animated}) {
    if (widget.count <= 0) return;
    final clamped = target.clamp(0, widget.count - 1);
    if (clamped == _selectedPage) return;
    if (!animated) _scrubbedPage = clamped;
    _triggerSelectionHaptic();
    widget.onPageSelected?.call(clamped, animated: animated);
  }

  @override
  void didUpdateWidget(CarouselPageControl oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.count != widget.count && _scrubbedPage != null) {
      if (widget.count <= 0) {
        _scrubbedPage = null;
      } else {
        _scrubbedPage = _scrubbedPage!.clamp(0, widget.count - 1);
      }
    }
    if (!widget.interactive && _isInteracting) {
      _pressed = false;
      _scrubbing = false;
      _scrubbedPage = null;
      widget.onInteractionChanged?.call(false);
    }
  }

  double _currentFractionalPage({required bool reduceMotion}) {
    if (widget.count <= 1) return 0;
    final controller = widget.controller;
    if (!reduceMotion &&
        controller != null &&
        controller.positions.length == 1 &&
        controller.position.hasContentDimensions) {
      final page = controller.page;
      if (page != null && page.isFinite) {
        return page.clamp(0.0, (widget.count - 1).toDouble());
      }
    }
    return widget.currentPage.toDouble().clamp(0, widget.count - 1);
  }

  Widget _withGestures(_DotWindow window, Widget child) {
    void tapUp(TapUpDetails details) {
      _setInteracting(pressed: false);
      if (!_canInteract) return;
      _selectPage(
        window.pageForTap(details, widget.currentPage),
        animated: true,
      );
    }

    void updateScrub(PositionedGestureDetails details) {
      if (!_canScrub) return;
      _selectPage(
        window.pageForScrub(details.localPosition.dx),
        animated: false,
      );
    }

    void startScrub(PositionedGestureDetails details) {
      final before = _selectedPage;
      _setInteracting(pressed: true, scrubbing: true);
      updateScrub(details);
      if (details is LongPressStartDetails && _selectedPage == before) {
        _triggerSelectionHaptic();
      }
    }

    void endScrub() => _setInteracting(pressed: false, scrubbing: false);

    final canScrub = _canScrub;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onTapDown: (_) => _setInteracting(pressed: true),
        onTapCancel: () => _setInteracting(pressed: false),
        onTapUp: tapUp,
        onHorizontalDragStart: canScrub ? startScrub : null,
        onHorizontalDragUpdate: canScrub ? updateScrub : null,
        onHorizontalDragEnd: canScrub ? (_) => endScrub() : null,
        onHorizontalDragCancel: canScrub ? endScrub : null,
        onLongPressStart: canScrub ? startScrub : null,
        onLongPressMoveUpdate: canScrub ? updateScrub : null,
        onLongPressEnd: canScrub ? (_) => endScrub() : null,
        onLongPressCancel: canScrub ? endScrub : null,
        child: child,
      ),
    );
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (!_canInteract) return KeyEventResult.ignored;
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final ltr = Directionality.of(context) == TextDirection.ltr;
    final target = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowLeft => widget.currentPage + (ltr ? -1 : 1),
      LogicalKeyboardKey.arrowRight => widget.currentPage + (ltr ? 1 : -1),
      LogicalKeyboardKey.home => 0,
      LogicalKeyboardKey.end => widget.count - 1,
      _ => null,
    };
    if (target == null) return KeyEventResult.ignored;
    final clamped = target.clamp(0, widget.count - 1);
    if (clamped == widget.currentPage) return KeyEventResult.ignored;
    _selectPage(clamped, animated: true);
    return KeyEventResult.handled;
  }

  @override
  void dispose() {
    if (_isInteracting) {
      widget.onInteractionChanged?.call(false);
    }
    super.dispose();
  }

  Widget _buildTrack(BuildContext context, BoxConstraints constraints) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final highContrast = MediaQuery.highContrastOf(context);
    final reduceMotion =
        TvMode.usesLightweightRendering(context) ||
        MediaQuery.disableAnimationsOf(context);
    final ltr = Directionality.of(context) == TextDirection.ltr;
    final activeColor =
        widget.activeColor ??
        _resolveDynamic(
          CupertinoColors.label,
          dark: dark,
          highContrast: highContrast,
        );
    final inactiveColor =
        widget.inactiveColor ??
        activeColor.withValues(alpha: highContrast ? .65 : .42);
    final activeDiameter = highContrast ? widget.dotSize + 0.5 : widget.dotSize;
    final visualHeight = _minimal
        ? math.max(activeDiameter, 12.0)
        : _capsuleHeight;

    Widget buildFrame(BuildContext context, Widget? _) {
      final window = _DotWindow(
        count: widget.count,
        pitch: widget.dotPitch,
        maxWidth: constraints.maxWidth,
        minimal: _minimal,
        ltr: ltr,
        fractionalPage: _currentFractionalPage(reduceMotion: reduceMotion),
      );
      Widget visual = RepaintBoundary(
        child: CustomPaint(
          size: Size(window.trackWidth, visualHeight),
          painter: _PageControlDotsPainter(
            window: window,
            activeColor: activeColor,
            inactiveColor: inactiveColor,
            activeDiameter: activeDiameter,
            inactiveDiameter: widget.inactiveDotSize,
          ),
        ),
      );
      if (!_minimal) {
        visual = _CapsuleBackdrop(
          visible: _showCapsule,
          active: _isInteracting,
          focused: _focused,
          dark: dark,
          highContrast: highContrast,
          reduceMotion: reduceMotion,
          width: window.capsuleWidth,
          height: visualHeight,
          focusColor: theme.colorScheme.primary,
          child: Center(child: visual),
        );
      }

      final interactive = _canInteract;
      final box = SizedBox(
        width: interactive ? window.hitWidth : window.capsuleWidth,
        height: interactive ? _DotWindow.minTouchExtent : visualHeight,
        child: Center(child: visual),
      );
      return interactive ? _withGestures(window, box) : box;
    }

    final controller = widget.controller;
    return Center(
      widthFactor: 1,
      child: controller == null
          ? buildFrame(context, null)
          : AnimatedBuilder(animation: controller, builder: buildFrame),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.count <= 0) return const SizedBox.shrink();

    final interactive = _canInteract;
    Widget control = LayoutBuilder(builder: _buildTrack);
    if (interactive) {
      control = Focus(
        onFocusChange: (focused) => setState(() => _focused = focused),
        onKeyEvent: _handleKeyEvent,
        child: control,
      );
    }

    final safeIndex = widget.currentPage.clamp(0, widget.count - 1);
    return Semantics(
      container: true,
      label: MaterialLocalizations.of(context)
          .tabLabel(tabIndex: safeIndex + 1, tabCount: widget.count),
      onIncrease: interactive && safeIndex < widget.count - 1
          ? () => _selectPage(safeIndex + 1, animated: true)
          : null,
      onDecrease: interactive && safeIndex > 0
          ? () => _selectPage(safeIndex - 1, animated: true)
          : null,
      child: control,
    );
  }
}

class _DotWindow {
  static const _capsuleHorizontalPadding = 12.0;
  static const minTouchExtent = 44.0;

  factory _DotWindow({
    required int count,
    required double pitch,
    required double maxWidth,
    required bool minimal,
    required bool ltr,
    required double fractionalPage,
  }) {
    final padding = minimal ? 0.0 : _capsuleHorizontalPadding * 2;
    final width = maxWidth.isFinite ? maxWidth : count * pitch + padding;
    final available = math.max(pitch, width - padding);
    final visibleCount = (available / pitch).floor().clamp(1, count);
    final center = (visibleCount - 1) / 2;
    return _DotWindow._(
      count: count,
      pitch: pitch,
      ltr: ltr,
      fractionalPage: fractionalPage,
      visibleCount: visibleCount,
      scrollOffset: (fractionalPage - center).clamp(
        0.0,
        (count - visibleCount).toDouble(),
      ),
      padding: padding,
    );
  }

  const _DotWindow._({
    required this.count,
    required this.pitch,
    required this.ltr,
    required this.fractionalPage,
    required this.visibleCount,
    required this.scrollOffset,
    required this.padding,
  });

  final int count;
  final double pitch;
  final bool ltr;
  final double fractionalPage;
  final int visibleCount;
  final double scrollOffset;
  final double padding;

  double get trackWidth => visibleCount * pitch;
  double get capsuleWidth => trackWidth + padding;
  double get hitWidth => math.max(capsuleWidth, minTouchExtent);
  double get _trackLeft => (hitWidth - trackWidth) / 2;

  double _mirrorForRtl(double slot) => ltr ? slot : visibleCount - 1 - slot;

  double centerOfSlot(double slot) => (_mirrorForRtl(slot) + 0.5) * pitch;

  int pageForTap(TapUpDetails details, int currentPage) {
    final dx = details.localPosition.dx;
    if (details.kind == PointerDeviceKind.mouse ||
        details.kind == PointerDeviceKind.trackpad ||
        details.kind == PointerDeviceKind.stylus) {
      final slot = ((dx - _trackLeft) / pitch).floor().clamp(
        0,
        visibleCount - 1,
      );
      return (scrollOffset + _mirrorForRtl(slot.toDouble())).round();
    }

    // Touch taps step once relative to the active dot.
    final activeCenter = _trackLeft + centerOfSlot(currentPage - scrollOffset);
    final delta = dx - activeCenter;
    final forward = delta.abs() > 0.5
        ? (ltr ? delta > 0 : delta < 0)
        : (ltr ? dx >= hitWidth / 2 : dx <= hitWidth / 2);
    return currentPage + (forward ? 1 : -1);
  }

  // Scrubbing spans all pages even when only a few dots fit.
  int pageForScrub(double dx) {
    final fraction = ((dx - _trackLeft) / trackWidth).clamp(0.0, 1.0);
    return ((ltr ? fraction : 1.0 - fraction) * (count - 1)).round();
  }
}

Color _resolveDynamic(
  CupertinoDynamicColor color, {
  required bool dark,
  required bool highContrast,
}) => switch ((dark, highContrast)) {
  (true, true) => color.darkHighContrastColor,
  (true, false) => color.darkColor,
  (false, true) => color.highContrastColor,
  (false, false) => color.color,
};

class _CapsuleBackdrop extends StatelessWidget {
  const _CapsuleBackdrop({
    required this.visible,
    required this.active,
    required this.focused,
    required this.dark,
    required this.highContrast,
    required this.reduceMotion,
    required this.width,
    required this.height,
    required this.focusColor,
    required this.child,
  });

  final bool visible;
  final bool active;
  final bool focused;
  final bool dark;
  final bool highContrast;
  final bool reduceMotion;
  final double width;
  final double height;
  final Color focusColor;
  final Widget child;

  static final _blurFilter = ui.ImageFilter.blur(sigmaX: 10, sigmaY: 10);

  @override
  Widget build(BuildContext context) {
    final duration = reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 180);
    final fillColor = highContrast
        ? (dark ? const Color(0xff1c1c1e) : const Color(0xfff2f2f7))
        : _resolveDynamic(
            active
                ? CupertinoColors.secondarySystemFill
                : CupertinoColors.tertiarySystemFill,
            dark: dark,
            highContrast: highContrast,
          );
    final borderColor = focused
        ? focusColor
        : highContrast
        ? (dark ? Colors.white70 : Colors.black54)
        : Colors.white.withValues(alpha: dark ? .18 : .72);
    final borderWidth = focused ? 2.0 : (highContrast ? 1.2 : 0.8);
    final radius = BorderRadius.circular(height / 2);

    Widget surface = DecoratedBox(
      decoration: BoxDecoration(
        color: fillColor,
        borderRadius: radius,
        border: Border.all(color: borderColor, width: borderWidth),
        boxShadow: active && !highContrast
            ? [
                BoxShadow(
                  color: Colors.black.withValues(alpha: dark ? .28 : .08),
                  blurRadius: 10,
                  offset: const Offset(0, 3),
                ),
              ]
            : null,
      ),
    );

    if (visible && !highContrast && !TvMode.usesLightweightRendering(context)) {
      surface = ClipRRect(
        borderRadius: radius,
        child: BackdropFilter(filter: _blurFilter, child: surface),
      );
    }

    final capsule = SizedBox(
      width: width,
      height: height,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned.fill(
            child: IgnorePointer(
              child: AnimatedOpacity(
                opacity: visible ? 1.0 : 0.0,
                duration: duration,
                curve: Curves.easeOutCubic,
                child: surface,
              ),
            ),
          ),
          child,
        ],
      ),
    );

    if (reduceMotion) return capsule;
    return AnimatedScale(
      scale: active ? 1.04 : 1.0,
      duration: duration,
      curve: Curves.easeOutCubic,
      child: capsule,
    );
  }
}

class _PageControlDotsPainter extends CustomPainter {
  const _PageControlDotsPainter({
    required this.window,
    required this.activeColor,
    required this.inactiveColor,
    required this.activeDiameter,
    required this.inactiveDiameter,
  });

  final _DotWindow window;
  final Color activeColor;
  final Color inactiveColor;
  final double activeDiameter;
  final double inactiveDiameter;

  @override
  void paint(Canvas canvas, Size size) {
    final cy = size.height / 2;
    final hasOverflow = window.count > window.visibleCount;
    final hasLeadingMore = hasOverflow && window.scrollOffset > 0.01;
    final hasTrailingMore =
        hasOverflow &&
        window.scrollOffset < (window.count - window.visibleCount) - 0.01;

    final paint = Paint()..style = PaintingStyle.fill;

    for (var i = 0; i < window.count; i++) {
      final slot = i - window.scrollOffset;
      if (slot < -0.5 || slot > window.visibleCount - 0.5) continue;

      final cx = window.centerOfSlot(slot);
      final activeWeight = (1.0 - (i - window.fractionalPage).abs()).clamp(
        0.0,
        1.0,
      );
      final baseDiameter = ui.lerpDouble(
        inactiveDiameter,
        activeDiameter,
        activeWeight,
      )!;

      // Shrink edge dots smoothly when more pages exist beyond either edge.
      var edgeScale = 1.0;
      if (hasLeadingMore && slot < 1.5) {
        final t = (slot / 1.5).clamp(0.0, 1.0);
        edgeScale = math.min(edgeScale, ui.lerpDouble(0.42, 1.0, t)!);
      }
      final distFromTrailing = (window.visibleCount - 1) - slot;
      if (hasTrailingMore && distFromTrailing < 1.5) {
        final t = (distFromTrailing / 1.5).clamp(0.0, 1.0);
        edgeScale = math.min(edgeScale, ui.lerpDouble(0.42, 1.0, t)!);
      }

      final diameter = baseDiameter * edgeScale;
      if (diameter <= 0.25) continue;

      final color = Color.lerp(inactiveColor, activeColor, activeWeight)!;
      paint.color = edgeScale < 1.0
          ? color.withValues(
              alpha: (color.a * ui.lerpDouble(0.65, 1.0, edgeScale)!).clamp(
                0.0,
                1.0,
              ),
            )
          : color;

      canvas.drawCircle(Offset(cx, cy), diameter / 2, paint);
    }
  }

  @override
  bool shouldRepaint(_PageControlDotsPainter old) =>
      old.window.count != window.count ||
      old.window.visibleCount != window.visibleCount ||
      old.window.scrollOffset != window.scrollOffset ||
      old.window.trackWidth != window.trackWidth ||
      old.window.fractionalPage != window.fractionalPage ||
      old.window.ltr != window.ltr ||
      old.activeColor != activeColor ||
      old.inactiveColor != inactiveColor ||
      old.activeDiameter != activeDiameter ||
      old.inactiveDiameter != inactiveDiameter;
}
