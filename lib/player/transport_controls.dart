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
  final Widget? settingsButton, fullscreenButton;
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
    this.settingsButton,
    this.fullscreenButton,
  });

  @override
  Widget build(BuildContext context) {
    final capsules = PlaybackBar.usesCapsules(context);
    final scale = PlaybackBar.scaleOf(context);
    final diameter = capsules ? 48 * scale : 64.0;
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
        style: capsules ? null : buttonStyle(context, primary: true),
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
        final settings = settingsButton;
        final count =
            transport.length +
            actions.length +
            (settings == null ? 0 : 1) +
            (fullscreen == null ? 0 : 1);
        final separation = capsules && count > transport.length
            ? 8 * scale
            : 0.0;
        final spare = width - count * diameter - separation;
        final gap = (spare / (count + 2)).clamp(
          0.0,
          capsules ? 6 * scale : 30.0,
        );
        // Keep the episode menu beside fullscreen when there is still room
        // for at least three transport buttons in the scrollable area.
        final pinned = fullscreen != null && spare < 0 && width >= diameter * 2;
        final pinSettings =
            pinned &&
            settings != null &&
            width >= diameter * 5 &&
            MediaQuery.orientationOf(context) == Orientation.portrait;
        final fixed = [if (pinSettings) settings, if (pinned) fullscreen];
        final tools = [
          ...actions,
          if (settings != null && !pinSettings) settings,
          if (fullscreen != null && !pinned) fullscreen,
        ];
        Widget group(List<Widget> buttons) {
          return IconButtonTheme(
            data: IconButtonThemeData(style: buttonStyle(context)),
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
              minWidth: width - diameter * fixed.length,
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
        if (!capsules) return bar;
        return PlaybackGlass.controls(
          bar: PlaybackBar.transport,
          radius: diameter / 2,
          child: fixed.isNotEmpty
              ? Row(
                  children: [
                    Expanded(child: bar),
                    group(fixed),
                  ],
                )
              : bar,
        );
      },
    );
  }

  static ButtonStyle buttonStyle(
    BuildContext context, {
    bool primary = false,
    bool close = false,
  }) {
    final tv = TvMode.isTelevision(context);
    final capsules = PlaybackBar.usesCapsules(context);
    final scale = PlaybackBar.scaleOf(context);
    final flat =
        TvMode.usesLightweightRendering(context) ||
        MediaQuery.highContrastOf(context);
    const ink = Color(0xff182336);
    return ButtonStyle(
      fixedSize: WidgetStatePropertyAll(
        Size.square(capsules ? 48 * scale : 64),
      ),
      padding: const WidgetStatePropertyAll(EdgeInsets.zero),
      iconSize: WidgetStatePropertyAll(
        capsules ? (close ? 24 : 22) * scale : 28,
      ),
      animationDuration: tv ? Duration.zero : null,
      elevation: const WidgetStatePropertyAll(0),
      foregroundColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.disabled)
            ? Colors.white38
            : states.contains(WidgetState.focused)
            ? ink
            : close
            ? null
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
    final size = PlaybackBar.usesCapsules(context)
        ? 30 * PlaybackBar.scaleOf(context)
        : 36.0;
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
  final scale = PlaybackBar.scaleOf(context);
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
    child: Padding(
      padding: TvMode.isAppleTv(context)
          ? const EdgeInsets.symmetric(horizontal: 5, vertical: 2) * scale
          : EdgeInsets.zero,
      child: Builder(
        builder: (context) => DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(24 * scale),
            border: Focus.of(context).hasFocus
                ? Border.all(color: Colors.white, width: 2)
                : null,
          ),
          child: tvSliderNavigation(context, slider),
        ),
      ),
    ),
  );
}
