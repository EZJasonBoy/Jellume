import 'package:material_ui/material_ui.dart';

import '../l10n/strings.dart';
import '../ui/tv_mode.dart';
import 'session.dart';

enum SyncOutcome {
  applied('已校准字幕'),
  skipped('未找到可靠匹配，已保留原字幕'),
  failed('无法调整字幕时间，请重试');

  const SyncOutcome(this.message);
  final String message;
}

Future<SyncOutcome?> showSubtitleSync(
  BuildContext context,
  PlaybackSession session,
  int target, {
  bool Function()? autoApplyWhile,
}) => showDialog<SyncOutcome>(
  context: context,
  useRootNavigator: false,
  animationStyle: TvMode.reduceMotionOf(context)
      ? AnimationStyle.noAnimation
      : null,
  builder: (_) => _SyncDialog(session, target, autoApplyWhile),
);

class _SyncDialog extends StatefulWidget {
  const _SyncDialog(this.session, this.target, this.autoApplyWhile);
  final PlaybackSession session;
  final int target;
  final bool Function()? autoApplyWhile;

  @override
  State<_SyncDialog> createState() => _SyncDialogState();
}

class _SyncDialogState extends State<_SyncDialog> {
  SubtitleSyncPreview? preview;
  bool applying = false;
  bool active = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => analyze());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    if (!route.isCurrent && active) {
      cancel();
    } else if (route.isCurrent && !active) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && route.isCurrent) Navigator.pop(context);
      });
    }
  }

  bool get current =>
      mounted && active && ModalRoute.of(context)?.isCurrent == true;

  void cancel() {
    if (!active) return;
    active = false;
    widget.session.cancelSync();
  }

  @override
  void dispose() {
    cancel();
    super.dispose();
  }

  void finish(SyncOutcome outcome) {
    if (!current) return;
    if (outcome != SyncOutcome.applied) cancel();
    active = false;
    Navigator.pop(context, outcome);
  }

  Future<void> analyze() async {
    if (!current) return;
    try {
      final automatic = widget.autoApplyWhile;
      if (automatic != null && !automatic()) return finish(SyncOutcome.skipped);
      final result = await widget.session.previewSync(widget.target);
      if (!current) return;
      if (result == null || !result.confidence.isFinite) {
        return finish(SyncOutcome.skipped);
      }
      if (automatic != null) {
        if (!automatic() || result.confidence < .85 || result.confidence > 1) {
          return finish(SyncOutcome.skipped);
        }
        await apply(result);
      } else {
        setState(() => preview = result);
      }
    } catch (_) {
      finish(SyncOutcome.failed);
    }
  }

  Future<void> apply(SubtitleSyncPreview result) async {
    if (!current || applying) return;
    setState(() => applying = true);
    try {
      await widget.session.applySync(result);
      finish(SyncOutcome.applied);
    } catch (_) {
      finish(SyncOutcome.failed);
    }
  }

  @override
  Widget build(BuildContext context) {
    final result = preview;
    return PopScope<SyncOutcome>(
      onPopInvokedWithResult: (popped, _) {
        if (popped) cancel();
      },
      child: AlertDialog(
        scrollable: true,
        title: Text(context.tr('自动校准字幕')),
        content: result == null || applying
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(context.tr(applying ? '正在应用校准' : '正在匹配字幕时间轴')),
                  const SizedBox(height: 12),
                  const LinearProgressIndicator(),
                ],
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    context.tr('参考源：{0}', [
                      result.referenceLabel.isEmpty
                          ? context.tr('音频')
                          : result.referenceLabel,
                    ]),
                  ),
                  Text(
                    context.tr('偏移：{0} 毫秒', [
                      '${result.offsetMs > 0 ? '+' : ''}${result.offsetMs}',
                    ]),
                  ),
                  Text(
                    context.tr('倍率：{0}×', [result.scale.toStringAsFixed(5)]),
                  ),
                  Text(context.tr('分段数：{0}', [result.segmentCount])),
                  Text(
                    context.tr('匹配度：{0}%', [(result.confidence * 100).round()]),
                  ),
                ],
              ),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context),
            child: Text(context.tr('取消')),
          ),
          if (result != null && !applying)
            FilledButton(
              key: const ValueKey('subtitle-sync-apply'),
              onPressed: () => apply(result),
              child: Text(context.tr('应用')),
            ),
        ],
      ),
    );
  }
}
