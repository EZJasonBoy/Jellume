import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/skip_segments.dart';
import '../l10n/strings.dart';
import '../ui/playback_glass.dart';

class SegmentButton extends StatefulWidget {
  const SegmentButton({
    super.key,
    required this.progress,
    required this.position,
    required this.segments,
    required this.seek,
    required this.focusNode,
    required this.restoreFocus,
  });

  final Listenable progress;
  final int Function() position;
  final List<SkipSegment> segments;
  final Future<void> Function(Duration) seek;
  final FocusNode focusNode;
  final VoidCallback restoreFocus;

  @override
  State<SegmentButton> createState() => _SegmentButtonState();
}

class _SegmentButtonState extends State<SegmentButton> {
  SkipSegment? active;
  SkipSegment? dismissed;
  bool _reachedEnd = false;

  SkipSegment? current(int position) {
    return widget.segments
        .where((s) => position >= s.start && position < s.end)
        .firstOrNull;
  }

  @override
  void initState() {
    super.initState();
    widget.progress.addListener(update);
    active = current(widget.position());
  }

  @override
  void didUpdateWidget(SegmentButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.progress != widget.progress) {
      oldWidget.progress.removeListener(update);
      widget.progress.addListener(update);
      dismissed = null;
    }
    update();
  }

  void update() {
    final position = widget.position();
    final next = current(position);
    final skipped = dismissed;
    if (skipped != null) {
      // A seek may report the exact end, then settle a few milliseconds
      // earlier. Keep the dismissal across that boundary, not across replays.
      if ((next == null || next == skipped) && _nearEnd(skipped, position)) {
        _reachedEnd = true;
      } else if (_reachedEnd || next != skipped) {
        dismissed = null;
      }
    }
    if (active == next && dismissed == skipped) return;
    if (next == null && widget.focusNode.hasFocus) widget.restoreFocus();
    setState(() => active = next);
  }

  bool _nearEnd(SkipSegment segment, int position) {
    final tolerance = ((segment.end - segment.start) ~/ 100).clamp(0, 5);
    return (position - segment.end).abs() <= tolerance;
  }

  @override
  void dispose() {
    widget.progress.removeListener(update);
    super.dispose();
  }

  Future<void> skip(SkipSegment segment) async {
    final position = widget.position();
    if (current(position) != segment || dismissed != null) return;
    if (widget.focusNode.hasFocus) widget.restoreFocus();
    _reachedEnd = _nearEnd(segment, position);
    setState(() => dismissed = segment);
    try {
      await widget.seek(Duration(milliseconds: segment.end));
    } catch (_) {
      if (mounted) setState(() => dismissed = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final segment = active;
    if (segment == null || dismissed != null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: PlaybackGlass.controls(
        radius: 24,
        child: TextButton(
          focusNode: widget.focusNode,
          style: ButtonStyle(
            foregroundColor: const WidgetStatePropertyAll(Colors.white),
            backgroundColor: const WidgetStatePropertyAll(Colors.black45),
            side: WidgetStateProperty.resolveWith(
              (states) => states.contains(WidgetState.focused)
                  ? const BorderSide(color: Colors.white, width: 3)
                  : BorderSide.none,
            ),
          ),
          onPressed: () => unawaited(skip(segment)),
          child: Text(
            context.tr(segment.kind == SegmentKind.intro ? '跳过片头' : '跳过片尾'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ),
    );
  }
}
