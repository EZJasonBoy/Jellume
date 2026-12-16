import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import 'theme.dart';
import 'tv_mode.dart';

/// The live tab control supplies the moving lens. At rest its selection is a
/// flat tint; add a stationary bevel that yields as soon as the user touches it.
class TabBarGlass extends StatefulWidget {
  static const bottomGap = 8.0;
  static double height(TextScaler scaler) => 54 + scaler.scale(12);

  final Widget child;
  final int index, count;
  final bool liveLens;
  const TabBarGlass({
    super.key,
    required this.child,
    required this.index,
    required this.count,
    required this.liveLens,
  });

  @override
  State<TabBarGlass> createState() => _TabBarGlassState();
}

class _TabBarGlassState extends State<TabBarGlass> {
  static final fallbackFilter = ui.ImageFilter.blur(sigmaX: 4, sigmaY: 4);
  bool touching = false;

  void touch(bool next) {
    if (widget.liveLens && next != touching) setState(() => touching = next);
  }

  @override
  Widget build(BuildContext context) => TvMode.usesLightweightRendering(context)
      ? DecoratedBox(
          decoration: tvSurfaceDecoration(context, radius: 100),
          child: widget.child,
        )
      : _buildLens(context);

  // The live iOS glass already draws the rim around the entire bar.
  bool get _drawBarEdge =>
      !widget.liveLens || Theme.of(context).platform != TargetPlatform.iOS;

  Widget _buildLens(BuildContext context) => Listener(
    onPointerDown: (_) => touch(true),
    onPointerCancel: (_) => touch(false),
    onPointerUp: (_) => touch(false),
    child: DecoratedBox(
      decoration: tabBarPlatter(context, drawEdge: _drawBarEdge),
      child: Stack(
        children: [
          if (widget.liveLens || MediaQuery.highContrastOf(context))
            widget.child
          else
            ClipRRect(
              borderRadius: BorderRadius.circular(100),
              child: BackdropFilter(
                filter: fallbackFilter,
                child: widget.child,
              ),
            ),
          if (!MediaQuery.highContrastOf(context))
            Positioned.fill(
              child: IgnorePointer(
                child: CustomPaint(
                  foregroundPainter: _drawBarEdge
                      ? _LensEdge(isDark(context))
                      : null,
                  child: widget.liveLens
                      ? Padding(
                          padding: const EdgeInsets.all(4),
                          child: AnimatedOpacity(
                            opacity: touching ? 0 : 1,
                            duration: Duration(
                              milliseconds: touching ? 65 : 210,
                            ),
                            child: FractionallySizedBox(
                              widthFactor: 1 / widget.count,
                              alignment: AlignmentDirectional(
                                -1 + 2 * widget.index / (widget.count - 1),
                                0,
                              ),
                              child: CustomPaint(
                                painter: _LensEdge(
                                  isDark(context),
                                  selected: true,
                                ),
                              ),
                            ),
                          ),
                        )
                      : null,
                ),
              ),
            ),
        ],
      ),
    ),
  );
}

class _LensEdge extends CustomPainter {
  final bool dark;
  final bool selected;
  const _LensEdge(this.dark, {this.selected = false});

  @override
  void paint(Canvas canvas, Size size) {
    if (size.shortestSide < 6) return;
    final rect = Offset.zero & size;
    final shape = RRect.fromRectAndRadius(
      rect.deflate(.9),
      Radius.circular(size.shortestSide / 2),
    );
    final light = Colors.white.withValues(alpha: dark ? .68 : .98);
    if (selected) {
      canvas.drawRRect(
        shape,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Colors.white.withValues(alpha: .30),
              Colors.white.withValues(alpha: .025),
              Colors.white.withValues(alpha: .12),
            ],
          ).createShader(rect),
      );
    }
    canvas.drawRRect(
      shape,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.65
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            light,
            Colors.white.withValues(alpha: .34),
            light.withValues(alpha: .10),
            Colors.white.withValues(alpha: .40),
            light,
          ],
          stops: const [0, .22, .47, .74, 1],
        ).createShader(rect),
    );
    canvas.drawRRect(
      shape.deflate(1.6),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = .8
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.white.withValues(alpha: .54),
            Colors.white.withValues(alpha: 0),
            light.withValues(alpha: .42),
          ],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(_LensEdge old) =>
      dark != old.dark || selected != old.selected;
}
