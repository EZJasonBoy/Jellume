import 'package:material_ui/material_ui.dart';

import '../core/api.dart';
import '../l10n/strings.dart';
import 'components.dart';
import 'tv_mode.dart';

Future<bool> confirmHttp(
  BuildContext context,
  String destination, {
  String warning = httpWarning,
}) async {
  final accepted = await showDialog<bool>(
    context: context,
    animationStyle: TvMode.animationStyleOf(context),
    builder: (dialog) => GlassConfirmation(
      title: Text(dialog.tr('HTTP 连接未加密')),
      content: Text(dialog.tr(warning, [destination])),
      actions: [
        GlassActionButton(
          autofocus: true,
          onPressed: () => Navigator.pop(dialog, false),
          label: Text(dialog.tr('取消')),
        ),
        GlassActionButton(
          onPressed: () => Navigator.pop(dialog, true),
          label: Text(dialog.tr('继续使用 HTTP')),
        ),
      ],
    ),
  );
  return accepted == true && context.mounted;
}
