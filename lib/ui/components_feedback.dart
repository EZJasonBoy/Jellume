part of 'components.dart';

class GlassConfirmation extends StatelessWidget {
  final Widget title, content;
  final List<Widget> actions;
  final bool scrollAll;
  const GlassConfirmation({
    super.key,
    required this.title,
    required this.content,
    required this.actions,
    this.scrollAll = false,
  });

  /// Standard confirmation for settings changes. Dismissal leaves them intact.
  /// Pass catalog keys so the open dialog follows locale changes.
  static Future<bool> ask(
    BuildContext context, {
    required String title,
    required String message,
    String? confirmLabel,
  }) async {
    final tv = TvMode.of(context);
    final accepted = await showDialog<bool>(
      context: context,
      animationStyle: TvMode.animationStyleOf(context),
      builder: (dialog) => GlassConfirmation(
        title: Text(dialog.tr(title)),
        content: Text(dialog.tr(message)),
        actions: [
          TextButton(
            autofocus: tv,
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(dialog.tr('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(dialog.tr(confirmLabel ?? '确认')),
          ),
        ],
      ),
    );
    return accepted == true;
  }

  @override
  Widget build(BuildContext context) => Dialog(
    backgroundColor: Colors.transparent,
    elevation: 0,
    child: Glass(
      prominent: true,
      child: scrollAll
          ? SingleChildScrollView(child: _body(context))
          : _body(context),
    ),
  );

  Widget _body(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Semantics(
        header: true,
        namesRoute: true,
        child: DefaultTextStyle(
          style: Theme.of(context).textTheme.titleLarge!,
          child: title,
        ),
      ),
      const SizedBox(height: 16),
      if (scrollAll)
        content
      else
        Flexible(child: SingleChildScrollView(child: content)),
      const SizedBox(height: 18),
      Wrap(
        alignment: WrapAlignment.end,
        spacing: 8,
        runSpacing: scrollAll ? 8 : 0,
        children: actions,
      ),
    ],
  );
}

enum StatusKind { info, loading, success, error }

class InlineStatus extends StatelessWidget {
  final StatusKind kind;
  final String message;
  final VoidCallback? retry;
  final double? progress;
  const InlineStatus(
    this.kind,
    this.message, {
    super.key,
    this.retry,
    this.progress,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = switch (kind) {
      StatusKind.error => scheme.error,
      StatusKind.success =>
        isDark(context) ? const Color(0xff80dfad) : const Color(0xff166544),
      _ => scheme.primary,
    };
    return Semantics(
      liveRegion: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (kind == StatusKind.loading)
                  SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      value: progress,
                    ),
                  )
                else
                  Icon(
                    switch (kind) {
                      StatusKind.error =>
                        CupertinoIcons.exclamationmark_triangle,
                      StatusKind.success => CupertinoIcons.checkmark_circle,
                      _ => CupertinoIcons.info_circle,
                    },
                    color: color,
                    size: 20,
                  ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(message, style: TextStyle(color: color)),
                ),
              ],
            ),
            if (retry != null)
              TextButton(onPressed: retry, child: Text(context.tr('重试'))),
          ],
        ),
      ),
    );
  }
}

class FeedbackPane extends StatelessWidget {
  final String title;
  final GlassEffect effect;
  final String? message, footnote;
  final double bottomInset;
  final IconData icon;
  final VoidCallback? retry;
  final ValueChanged<BuildContext>? onAction;
  final String? actionLabel;
  const FeedbackPane({
    super.key,
    required this.title,
    this.message,
    this.footnote,
    this.bottomInset = 0,
    this.icon = CupertinoIcons.film,
    this.retry,
    this.onAction,
    this.actionLabel,
    this.effect = GlassEffect.full,
  }) : assert((onAction == null) == (actionLabel == null)),
       assert(onAction == null || retry == null);
  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      child: Padding(
        padding: EdgeInsets.fromLTRB(28, 28, 28, bottomInset + 28),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 410),
          child: Glass(
            effect: effect,
            child: FeedbackCardContent(
              icon: icon,
              title: Text(title),
              message: message == null ? null : Text(message!),
              footnote: footnote == null ? null : Text(footnote!),
              onAction: onAction ?? (retry == null ? null : (_) => retry!()),
              actionLabel: actionLabel,
              effect: effect,
            ),
          ),
        ),
      ),
    ),
  );
}

class FeedbackCardContent extends StatelessWidget {
  final Widget title;
  final Widget? message, footnote;
  final IconData icon;
  final GlassEffect effect;
  final ValueChanged<BuildContext>? onAction;
  final String? actionLabel;

  const FeedbackCardContent({
    super.key,
    required this.title,
    required this.icon,
    this.message,
    this.footnote,
    this.onAction,
    this.actionLabel,
    this.effect = GlassEffect.full,
  });

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, size: 46, color: Theme.of(context).colorScheme.primary),
      const SizedBox(height: 20),
      DefaultTextStyle.merge(
        textAlign: TextAlign.center,
        style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w600),
        child: title,
      ),
      if (message != null) ...[
        const SizedBox(height: 10),
        DefaultTextStyle.merge(
          textAlign: TextAlign.center,
          style: TextStyle(
            color: effect == GlassEffect.playback
                ? (isDark(context)
                      ? const Color(0xffb7c4d8)
                      : const Color(0xff65738a))
                : secondaryText(context),
            height: 1.6,
          ),
          child: message!,
        ),
      ],
      if (onAction != null) ...[
        const SizedBox(height: 20),
        Builder(
          builder: (trigger) => FilledButton(
            onPressed: () => onAction!(trigger),
            child: Text(actionLabel ?? context.tr('重试')),
          ),
        ),
      ],
      if (footnote != null) ...[
        const SizedBox(height: 12),
        DefaultTextStyle.merge(
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(color: secondaryText(context)),
          child: footnote!,
        ),
      ],
    ],
  );
}

void toast(BuildContext context, String message) =>
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
    );
