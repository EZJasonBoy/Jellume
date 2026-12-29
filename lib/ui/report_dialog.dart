import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/diagnostic_report.dart';
import '../core/error_reports.dart';
import '../l10n/strings.dart';
import 'components.dart';
import 'tv_mode.dart';

Future<void> requestReport(
  BuildContext context,
  ErrorReports reports,
  DiagnosticReport report, {
  bool Function()? isValid,
}) async {
  if (report.kind == ReportKind.stutter) return;
  final focus = FocusManager.instance.primaryFocus;
  final details = context.tr(
    report.kind == ReportKind.playback || report.kind == ReportKind.recovered
        ? '是否通过 Sentry 发送本次播放报告？报告包含应用版本、设备与网络状态、播放参数、各阶段耗时和错误信息，不含片名、播放地址或账号。'
        : '是否通过 Sentry 发送本次错误报告？报告包含应用版本、设备平台、错误类型和可用的调用堆栈。',
  );
  final accepted = await showDialog<bool>(
    context: context,
    animationStyle: TvMode.animationStyleOf(context),
    builder: (dialog) => GlassConfirmation(
      scrollAll: true,
      title: Text(
        dialog.tr(switch (report.kind) {
          ReportKind.crash => '上次运行时应用意外退出',
          ReportKind.framework || ReportKind.unhandled => '上次运行时发生错误',
          ReportKind.playback => '播放失败',
          ReportKind.recovered => '遇到错误后已恢复播放',
          ReportKind.stutter => throw StateError('Automatic report'),
        }),
      ),
      content: Text(
        '$details\n\n${dialog.tr('Sentry 可能根据 IP 地址推断大致地区。若发送失败，应用会在 24 小时内重试。')}',
      ),
      actions: [
        _ReportAction(
          autofocus: true,
          onPressed: () => Navigator.pop(dialog, false),
          label: Text(dialog.tr('不发送')),
        ),
        _ReportAction(
          onPressed: () => showDialog<void>(
            context: dialog,
            animationStyle: TvMode.animationStyleOf(dialog),
            builder: (_) => _ReportPreview(report),
          ),
          label: Text(dialog.tr('查看报告')),
        ),
        _ReportAction(
          onPressed: () => Navigator.pop(dialog, true),
          label: Text(dialog.tr('发送报告')),
        ),
      ],
    ),
  );
  final active = context.mounted && ModalRoute.isCurrentOf(context) == true;
  if (active && focus?.context != null && focus!.canRequestFocus) {
    focus.requestFocus();
  }
  final send = accepted == true && active && (isValid?.call() ?? true);
  // Playback exit and route changes never have to wait for a network request.
  unawaited(
    reports.decide(report, send: send).then((outcome) {
      if (outcome == null ||
          !context.mounted ||
          ModalRoute.isCurrentOf(context) != true ||
          isValid?.call() == false) {
        return;
      }
      toast(
        context,
        context.tr(switch (outcome) {
          Delivery.sent => '报告已发送',
          Delivery.queued => '未能发送报告，将在 24 小时内重试',
          Delivery.failed => '报告发送失败',
        }),
      );
    }),
  );
}

class _ReportAction extends StatelessWidget {
  const _ReportAction({
    required this.label,
    required this.onPressed,
    this.autofocus = false,
  });

  final Text label;
  final VoidCallback onPressed;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final button = GlassActionButton(
      autofocus: autofocus,
      onPressed: onPressed,
      label: label,
    );
    if (!TvMode.of(context)) return button;
    return Focus(
      canRequestFocus: false,
      child: TvFocusHighlight(
        radius: GlassNavigationButton.diameter / 2,
        child: button,
      ),
    );
  }
}

class _ReportPreview extends StatefulWidget {
  const _ReportPreview(this.report);

  final DiagnosticReport report;

  @override
  State<_ReportPreview> createState() => _ReportPreviewState();
}

class _ReportPreviewState extends State<_ReportPreview> {
  final scroll = ScrollController();
  late final content = const JsonEncoder.withIndent('  ')
      .convert(jsonDecode(widget.report.encoded));

  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  void move(int direction) {
    if (!scroll.hasClients) return;
    final page = scroll.position.viewportDimension * .75;
    scroll.jumpTo(
      (scroll.offset + direction * page).clamp(
        0.0,
        scroll.position.maxScrollExtent,
      ),
    );
  }

  @override
  Widget build(BuildContext dialog) => CallbackShortcuts(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.arrowUp): () => move(-1),
      const SingleActivator(LogicalKeyboardKey.arrowDown): () => move(1),
    },
    child: Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      child: Glass(
        prominent: true,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              dialog.tr('诊断报告'),
              style: Theme.of(dialog).textTheme.titleLarge,
            ),
            const SizedBox(height: 12),
            Flexible(
              child: Scrollbar(
                controller: scroll,
                thumbVisibility: true,
                child: SingleChildScrollView(
                  controller: scroll,
                  padding: const EdgeInsetsDirectional.only(end: 14),
                  child: Text(
                    content,
                    style: Theme.of(dialog).textTheme.bodySmall
                        ?.copyWith(fontFamily: 'monospace'),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: _ReportAction(
                autofocus: true,
                label: Text(dialog.tr('关闭')),
                onPressed: () => Navigator.pop(dialog),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
