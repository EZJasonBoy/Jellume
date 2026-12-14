import 'package:material_ui/material_ui.dart';

import '../l10n/strings.dart';
import '../ui/playback_glass.dart';
import 'player_page_menu_sheet.dart';
import 'session.dart';
import 'subtitle_sync_dialog.dart';

String subtitleTimingLabel(BuildContext context, int milliseconds) {
  final seconds = (milliseconds.abs() / 1000).toStringAsFixed(1);
  if (milliseconds == 0) return '0.0${context.tr(' 秒')}';
  return milliseconds < 0
      ? context.tr('提前 {0} 秒', [seconds])
      : context.tr('延后 {0} 秒', [seconds]);
}

Future<void> showSubtitleTiming(
  BuildContext context,
  PlaybackSession session,
) => showPlaybackAdjustment(context, SubtitleTimingPanel(session: session));

class SubtitleTimingPanel extends StatefulWidget {
  const SubtitleTimingPanel({super.key, required this.session});
  final PlaybackSession session;

  @override
  State<SubtitleTimingPanel> createState() => _SubtitleTimingPanelState();
}

class _SubtitleTimingPanelState extends State<SubtitleTimingPanel> {
  bool failed = false;
  bool saved = false;
  int target = 0;
  bool undoing = false;
  String? message;
  final startFocus = FocusNode();

  @override
  void dispose() {
    startFocus.dispose();
    super.dispose();
  }

  Future<void> start(int index) async {
    final outcome = await showSubtitleSync(context, widget.session, index);
    if (!mounted) return;
    setState(() => message = outcome?.message);
  }

  Future<void> undo(int index) async {
    setState(() => undoing = true);
    try {
      await widget.session.undoSync(index);
      message = '已撤销校准';
    } catch (_) {
      message = '无法调整字幕时间，请重试';
    } finally {
      if (mounted) {
        setState(() => undoing = false);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted &&
              ModalRoute.isCurrentOf(context) == true &&
              startFocus.context != null) {
            startFocus.requestFocus();
            Scrollable.ensureVisible(startFocus.context!);
          }
        });
      }
    }
  }

  Widget syncControls(BuildContext context, Widget? child) {
    final session = widget.session;
    final targets = session.syncTargets;
    if (targets.isEmpty) return const SizedBox.shrink();
    final index = target < targets.length ? target : 0;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (targets.length > 1)
          for (var i = 0; i < targets.length; i++)
            TextButton.icon(
              key: ValueKey('subtitle-sync-target-$i'),
              onPressed: undoing
                  ? null
                  : () => setState(() {
                      target = i;
                      message = null;
                    }),
              icon: Icon(
                i == index
                    ? Icons.radio_button_checked
                    : Icons.radio_button_unchecked,
              ),
              label: Text(targets[i]),
            ),
        Wrap(
          alignment: WrapAlignment.center,
          children: [
            TextButton(
              key: const ValueKey('subtitle-sync-start'),
              focusNode: startFocus,
              onPressed: undoing ? null : () => start(index),
              child: Text(context.tr('自动校准字幕')),
            ),
            if (session.canUndoSync(index))
              TextButton(
                key: const ValueKey('subtitle-sync-undo'),
                onPressed: undoing ? null : () => undo(index),
                child: Text(context.tr('撤销校准')),
              ),
          ],
        ),
        if (undoing) const LinearProgressIndicator(),
        if (message != null)
          Semantics(
            liveRegion: true,
            child: Text(
              context.tr(message!),
              style: const TextStyle(color: Colors.white),
            ),
          ),
      ],
    );
  }

  Future<void> applySeason() async {
    try {
      await widget.session.saveSeasonDelay();
      if (mounted) {
        setState(() {
          saved = true;
          failed = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => failed = true);
    }
  }

  Future<void> adjust(int? milliseconds) async {
    try {
      await widget.session.adjustSubtitleDelay(milliseconds);
      if (mounted && (failed || saved)) {
        setState(() {
          failed = false;
          saved = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    return Align(
      alignment: Alignment.topCenter,
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 600),
          child: PlaybackGlass.controls(
            radius: 24,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Material(
              color: Colors.transparent,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: ListenableBuilder(
                            listenable: session,
                            builder: (context, _) => Semantics(
                              liveRegion: true,
                              child: Text(
                                failed
                                    ? context.tr('无法调整字幕时间，请重试')
                                    : '${context.tr('字幕时间轴校准')} · ${subtitleTimingLabel(context, session.subtitleDelayMs)}',
                                style: Theme.of(context).textTheme.titleMedium
                                    ?.copyWith(color: Colors.white),
                              ),
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: () => adjust(null),
                          child: Text(context.tr('归零')),
                        ),
                        IconButton(
                          tooltip: context.tr('完成'),
                          onPressed: () => Navigator.pop(context),
                          icon: const Icon(Icons.check, color: Colors.white),
                        ),
                      ],
                    ),
                    Wrap(
                      alignment: WrapAlignment.center,
                      children: [
                        for (final step in [
                          -5000,
                          -1000,
                          -100,
                          100,
                          1000,
                          5000,
                        ])
                          TextButton(
                            autofocus: step == -100,
                            onPressed: () => adjust(step),
                            style: TextButton.styleFrom(
                              foregroundColor: Colors.white,
                              minimumSize: const Size(48, 48),
                            ),
                            child: Text(
                              '${step < 0 ? '−' : '+'}${step.abs() == 100 ? '0.1' : step.abs() ~/ 1000}${context.tr(' 秒')}',
                              semanticsLabel: subtitleTimingLabel(
                                context,
                                step,
                              ),
                            ),
                          ),
                      ],
                    ),
                    if (session.hasSeason)
                      TextButton(
                        onPressed: applySeason,
                        child: Text(context.tr(saved ? '已应用到本季' : '应用到本季')),
                      ),
                    ListenableBuilder(
                      listenable: session,
                      builder: syncControls,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
