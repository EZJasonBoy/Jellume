import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/strings.dart';
import '../ui/playback_glass.dart';
import '../ui/tv_mode.dart';
import 'battery.dart';
import 'cache_speed.dart';
import 'controls_area.dart';
import 'transport_controls.dart';

/// Compact horizontal battery icon reflecting charge level and charging state.
///
/// Colors follow the player status specification:
/// - Charging: green (with lightning bolt)
/// - Unplugged and <= 20%: red
/// - Unplugged and > 20%: white
class BatteryIcon extends StatelessWidget {
  static const Color chargingColor = Color(0xff34c759);
  static const Color lowColor = Color(0xffff453a);
  static const Color normalColor = Colors.white;

  final BatterySnapshot snapshot;
  final Size size;

  const BatteryIcon({
    super.key,
    required this.snapshot,
    this.size = const Size(24, 12),
  });

  static Color colorFor(BatterySnapshot snapshot) {
    if (snapshot.charging) return chargingColor;
    if (snapshot.level <= 20) return lowColor;
    return normalColor;
  }

  @override
  Widget build(BuildContext context) {
    final color = colorFor(snapshot);
    return CustomPaint(
      key: const ValueKey('player-battery-icon'),
      size: size,
      painter: _BatteryIconPainter(
        level: snapshot.level,
        charging: snapshot.charging,
        color: color,
      ),
    );
  }
}

class _BatteryIconPainter extends CustomPainter {
  final int level;
  final bool charging;
  final Color color;

  const _BatteryIconPainter({
    required this.level,
    required this.charging,
    required this.color,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final strokeWidth = 1.2;
    final nubWidth = 2.0;
    final nubGap = 1.2;
    final bodyWidth = math.max(4.0, size.width - nubWidth - nubGap);
    final bodyRect = Rect.fromLTWH(
      strokeWidth / 2,
      strokeWidth / 2,
      bodyWidth - strokeWidth,
      size.height - strokeWidth,
    );
    final bodyRRect = RRect.fromRectAndRadius(
      bodyRect,
      const Radius.circular(2.6),
    );

    final outlinePaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth;
    canvas.drawRRect(bodyRRect, outlinePaint);

    final nubHeight = size.height * 0.42;
    final nubRect = Rect.fromLTWH(
      bodyWidth + nubGap,
      (size.height - nubHeight) / 2,
      nubWidth,
      nubHeight,
    );
    final nubPaint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;
    canvas.drawRRect(
      RRect.fromRectAndCorners(
        nubRect,
        topRight: const Radius.circular(1.2),
        bottomRight: const Radius.circular(1.2),
      ),
      nubPaint,
    );

    final clamped = level.clamp(0, 100);
    if (clamped > 0) {
      const inset = 2.2;
      final maxFillWidth = math.max(0.0, bodyWidth - inset * 2);
      final fillHeight = math.max(0.0, size.height - inset * 2);
      final rawFillWidth = maxFillWidth * (clamped / 100.0);
      final fillWidth = math.min(maxFillWidth, math.max(1.5, rawFillWidth));
      final fillRect = Rect.fromLTWH(inset, inset, fillWidth, fillHeight);
      final fillPaint = Paint()
        ..color = color
        ..style = PaintingStyle.fill;
      canvas.drawRRect(
        RRect.fromRectAndRadius(fillRect, const Radius.circular(1.1)),
        fillPaint,
      );
    }

    if (charging) {
      final cx = bodyWidth / 2;
      final cy = size.height / 2;
      final halfH = size.height * 0.42;
      final halfW = size.height * 0.28;
      final bolt = Path()
        ..moveTo(cx + halfW * 0.2, cy - halfH)
        ..lineTo(cx - halfW, cy + halfH * 0.12)
        ..lineTo(cx - halfW * 0.05, cy + halfH * 0.12)
        ..lineTo(cx - halfW * 0.2, cy + halfH)
        ..lineTo(cx + halfW, cy - halfH * 0.12)
        ..lineTo(cx + halfW * 0.05, cy - halfH * 0.12)
        ..close();

      canvas.drawPath(
        bolt,
        Paint()
          ..color = Colors.black.withValues(alpha: .65)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4
          ..strokeJoin = StrokeJoin.round,
      );
      canvas.drawPath(
        bolt,
        Paint()
          ..color = Colors.white
          ..style = PaintingStyle.fill,
      );
    }
  }

  @override
  bool shouldRepaint(_BatteryIconPainter oldDelegate) =>
      level != oldDelegate.level ||
      charging != oldDelegate.charging ||
      color != oldDelegate.color;
}

/// Top-right playback status pill showing live cache speed and device battery.
class PlaybackStatusBadge extends StatelessWidget {
  final ValueListenable<int> cacheSpeed;
  final PlaybackBattery battery;
  final Widget? castButton;

  const PlaybackStatusBadge({
    super.key,
    required this.cacheSpeed,
    required this.battery,
    this.castButton,
  });

  static const TextStyle _textStyle = TextStyle(
    color: Colors.white,
    fontSize: 12,
    fontWeight: FontWeight.w500,
    height: 1.15,
    fontFeatures: [FontFeature.tabularFigures()],
  );

  @override
  Widget build(BuildContext context) {
    final scale = PlaybackBar.scaleOf(context);
    final appleTv = TvMode.isAppleTv(context);
    final capsules = PlaybackBar.usesCapsules(context);
    return PlaybackGlass.controls(
      bar: capsules ? PlaybackBar.status : null,
      radius: 24 * scale,
      padding: EdgeInsets.only(
        left: 15 * scale,
        right: castButton == null ? 15 * scale : 0,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: IgnorePointer(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Container(
                  constraints: appleTv
                      ? BoxConstraints(minHeight: 48 * scale)
                      : null,
                  padding: EdgeInsets.symmetric(vertical: 9 * scale),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ValueListenableBuilder<int>(
                        valueListenable: cacheSpeed,
                        builder: (context, bytesPerSecond, _) => Text(
                          formatCacheSpeed(bytesPerSecond),
                          key: const ValueKey('player-top-cache-speed'),
                          maxLines: 1,
                          softWrap: false,
                          style: capsules
                              ? _textStyle
                              : _textStyle.copyWith(fontSize: 17),
                        ),
                      ),
                      ListenableBuilder(
                        listenable: battery,
                        builder: (context, _) {
                          final snapshot = battery.snapshot;
                          if (snapshot == null) return const SizedBox.shrink();
                          final label = snapshot.charging
                              ? context.tr('电量 {0}%，充电中', [snapshot.level])
                              : context.tr('电量 {0}%', [snapshot.level]);
                          return Semantics(
                            label: label,
                            excludeSemantics: true,
                            child: Padding(
                              padding: const EdgeInsets.only(left: 10),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.center,
                                children: [
                                  BatteryIcon(snapshot: snapshot),
                                  const SizedBox(width: 5),
                                  Text(
                                    '${snapshot.level}%',
                                    key: const ValueKey(
                                      'player-battery-percent',
                                    ),
                                    maxLines: 1,
                                    softWrap: false,
                                    style: _textStyle,
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          ?castButton,
        ],
      ),
    );
  }
}

/// Top playback bar pinning close button, title logo, cache speed, and battery
/// to the top edge in both portrait and landscape orientations.
class PlaybackTopBar extends StatelessWidget {
  final bool visible;
  final VoidCallback onClose;
  final Widget titleLogo;
  final ValueListenable<int> cacheSpeed;
  final PlaybackBattery battery;
  final Widget? castButton;

  const PlaybackTopBar({
    super.key,
    this.visible = true,
    required this.onClose,
    required this.titleLogo,
    required this.cacheSpeed,
    required this.battery,
    this.castButton,
  });

  @override
  Widget build(BuildContext context) {
    final appleTv = TvMode.isAppleTv(context);
    final showClose = PlaybackBar.usesCapsules(context);
    final scale = PlaybackBar.scaleOf(context);
    return SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: PlaybackControlsMotion(
          top: true,
          visible: visible,
          child: Padding(
            padding: EdgeInsets.all(12 * scale),
            child: LayoutBuilder(
              builder: (context, constraints) => Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  if (showClose) ...[
                    PlaybackGlass.controls(
                      bar: PlaybackBar.status,
                      radius: 24 * scale,
                      child: IconButton(
                        tooltip: context.tr('关闭播放'),
                        onPressed: onClose,
                        style: appleTv
                            ? PlaybackTransportControls.buttonStyle(
                                context,
                                close: true,
                              )
                            : null,
                        icon: const Icon(CupertinoIcons.chevron_down),
                      ),
                    ),
                    SizedBox(width: 12 * scale),
                  ],
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      heightFactor: 1,
                      child: PlaybackBarFade.foreground(titleLogo),
                    ),
                  ),
                  SizedBox(width: 12 * scale),
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: math.max(
                        0,
                        castButton == null
                            ? constraints.maxWidth -
                                  (showClose ? 72 * scale : 12)
                            : constraints.maxWidth * .60,
                      ),
                    ),
                    child: PlaybackStatusBadge(
                      cacheSpeed: cacheSpeed,
                      battery: battery,
                      castButton: castButton,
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
}

/// Center loading spinner with synchronized live cache speed underneath.
class PlaybackLoadingIndicator extends StatelessWidget {
  final ValueListenable<int> cacheSpeed;

  const PlaybackLoadingIndicator({super.key, required this.cacheSpeed});

  @override
  Widget build(BuildContext context) {
    final scale = PlaybackBar.scaleOf(context);
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        CircularProgressIndicator(
          color: Colors.white,
          strokeWidth: 2 * scale,
          constraints: scale == 1
              ? null
              : BoxConstraints.tightFor(width: 36 * scale, height: 36 * scale),
        ),
        SizedBox(height: 10 * scale),
        ValueListenableBuilder<int>(
          valueListenable: cacheSpeed,
          builder: (context, bytesPerSecond, _) => Text(
            formatCacheSpeed(bytesPerSecond),
            key: const ValueKey('player-loading-cache-speed'),
            maxLines: 1,
            softWrap: false,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 12,
              fontWeight: FontWeight.w500,
              height: 1.15,
              fontFeatures: [FontFeature.tabularFigures()],
              shadows: [Shadow(color: Colors.black87, blurRadius: 4)],
            ),
          ),
        ),
      ],
    );
    return IgnorePointer(
      child: scale == 1
          ? content
          : MediaQuery.withClampedTextScaling(
              minScaleFactor: scale,
              child: content,
            ),
    );
  }
}
