import 'package:flutter/services.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/strings.dart';
import '../ui/tv_mode.dart';
import '../ui/playback_glass.dart';

class PlaybackTransportControls extends StatelessWidget {
  final bool playing, showSwitch;
  final int rewindSeconds, forwardSeconds;
  final VoidCallback? onPlayPause, onPrevious, onNext, onRewind, onForward;
  final FocusNode? playPauseFocusNode;
  final List<Widget> actions;
  final Widget? fullscreenButton;
  const PlaybackTransportControls({
    super.key,
    required this.playing,
    required this.showSwitch,
    required this.rewindSeconds,
    required this.forwardSeconds,
    this.onPlayPause,
    this.playPauseFocusNode,
    this.onPrevious,
    this.onNext,
    this.onRewind,
    this.onForward,
    this.actions = const [],
    this.fullscreenButton,
  });

  @override
  Widget build(BuildContext context) {
    final tv = TvMode.isTelevision(context);
    final diameter = tv ? 64.0 : 48.0;
    final transport = [
      if (showSwitch)
        IconButton(
          tooltip: context.tr('上一个视频'),
          onPressed: onPrevious,
          icon: const Icon(CupertinoIcons.backward_end_fill),
        ),
      if (onRewind != null)
        _seekButton(context, rewindSeconds, forward: false, action: onRewind!),
      IconButton(
        tooltip: playing ? context.tr('暂停') : context.tr('播放'),
        onPressed: onPlayPause,
        focusNode: playPauseFocusNode,
        icon: Icon(
          playing ? CupertinoIcons.pause_fill : CupertinoIcons.play_fill,
        ),
        style: tv ? _buttonStyle(context, primary: true) : null,
      ),
      if (onForward != null)
        _seekButton(context, forwardSeconds, forward: true, action: onForward!),
      if (showSwitch)
        IconButton(
          tooltip: context.tr('下一个视频'),
          onPressed: onNext,
          icon: const Icon(CupertinoIcons.forward_end_fill),
        ),
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.hasBoundedWidth ? constraints.maxWidth : 0.0;
        final fullscreen = fullscreenButton;
        final count =
            transport.length + actions.length + (fullscreen == null ? 0 : 1);
        final separation = !tv && count > transport.length ? 8.0 : 0.0;
        final spare = width - count * diameter - separation;
        final gap = (spare / (count + 2)).clamp(0.0, tv ? 30.0 : 6.0);
        // Keep fullscreen reachable even when both seek and episode controls
        // are enabled. Only the remaining buttons scroll inside the capsule.
        final pinned = fullscreen != null && spare < 0 && width >= diameter * 2;
        final tools = [
          ...actions,
          if (fullscreen != null && !pinned) fullscreen,
        ];
        Widget group(List<Widget> buttons) {
          return IconButtonTheme(
            data: IconButtonThemeData(style: _buttonStyle(context)),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: gap,
              children: buttons,
            ),
          );
        }

        final bar = SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minWidth: pinned ? width - diameter : width,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                group(transport),
                if (tools.isNotEmpty)
                  Padding(
                    padding: EdgeInsets.only(left: separation),
                    child: group(tools),
                  ),
              ],
            ),
          ),
        );
        if (tv) return bar;
        return PlaybackGlass.controls(
          bar: PlaybackBar.transport,
          radius: 24,
          child: pinned
              ? Row(
                  children: [
                    Expanded(child: bar),
                    group([fullscreen]),
                  ],
                )
              : bar,
        );
      },
    );
  }

  ButtonStyle _buttonStyle(BuildContext context, {bool primary = false}) {
    final tv = TvMode.isTelevision(context);
    final flat =
        TvMode.usesLightweightRendering(context) ||
        MediaQuery.highContrastOf(context);
    const ink = Color(0xff182336);
    return ButtonStyle(
      fixedSize: WidgetStatePropertyAll(Size.square(tv ? 64 : 48)),
      padding: const WidgetStatePropertyAll(EdgeInsets.zero),
      iconSize: WidgetStatePropertyAll(tv ? 28 : 22),
      animationDuration: tv ? Duration.zero : null,
      elevation: const WidgetStatePropertyAll(0),
      foregroundColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.disabled)
            ? Colors.white38
            : states.contains(WidgetState.focused)
            ? ink
            : Colors.white,
      ),
      backgroundBuilder: (context, states, child) {
        final focus = states.contains(WidgetState.focused);
        if (!focus && !primary) return child!;
        return Container(
          margin: const EdgeInsets.all(2),
          padding: focus ? const EdgeInsets.all(3) : EdgeInsets.zero,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: focus ? ink : null,
            border: focus ? Border.all(color: Colors.white, width: 2) : null,
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: focus
                  ? Colors.white
                  : flat
                  ? const Color(0xff394e66)
                  : null,
              gradient: focus || flat
                  ? null
                  : const LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        Color(0x77ffffff),
                        Color(0x20162232),
                        Color(0x45ffffff),
                      ],
                      stops: [0, .54, 1],
                    ),
              border: focus ? null : Border.all(color: Colors.white54),
            ),
            child: child,
          ),
        );
      },
    );
  }

  Widget _seekButton(
    BuildContext context,
    int seconds, {
    required bool forward,
    required VoidCallback action,
  }) {
    final size = TvMode.isTelevision(context) ? 36.0 : 30.0;
    return IconButton(
      tooltip: context.tr(forward ? '快进 {0} 秒' : '快退 {0} 秒', [seconds]),
      onPressed: action,
      icon: ExcludeSemantics(
        child: Stack(
          alignment: Alignment.center,
          children: [
            Transform.flip(
              flipX: forward,
              child: Icon(Icons.replay_rounded, size: size),
            ),
            Padding(
              padding: EdgeInsets.only(top: size * .14),
              child: SizedBox.square(
                dimension: size * .46,
                child: FittedBox(
                  child: Builder(
                    builder: (context) => Text(
                      '$seconds',
                      style: TextStyle(
                        color: IconTheme.of(context).color,
                        fontWeight: FontWeight.bold,
                        height: 1,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// Horizontal seeking changes the traversal history. Return to the primary
// action explicitly so the slider's midpoint does not select a different icon.
Widget playbackSliderNavigation(
  BuildContext context,
  FocusNode play,
  Slider slider,
) {
  if (!TvMode.of(context)) return slider;
  return Focus(
    canRequestFocus: false,
    onKeyEvent: (_, event) {
      if (event.logicalKey != LogicalKeyboardKey.arrowDown ||
          play.parent == null ||
          !play.canRequestFocus) {
        return KeyEventResult.ignored;
      }
      if (event is KeyDownEvent) play.requestFocus();
      return KeyEventResult.handled;
    },
    child: Builder(
      builder: (context) => DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(24),
          border: Focus.of(context).hasFocus
              ? Border.all(color: Colors.white, width: 2)
              : null,
        ),
        child: tvSliderNavigation(context, slider),
      ),
    ),
  );
}
