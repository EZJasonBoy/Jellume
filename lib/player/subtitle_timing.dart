import 'package:material_ui/material_ui.dart';

import '../l10n/strings.dart';
import '../ui/playback_glass.dart';
import 'player_page_menu_sheet.dart';
import 'session.dart';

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
