import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../core/api.dart';
import '../core/models.dart';
import '../core/state.dart';
import '../l10n/strings.dart';
import '../sync/trakt_coordinator.dart';
import '../sync/trakt_progress.dart';
import 'components.dart';
import 'tv_mode.dart';

typedef TraktStart = ({TraktPlan? plan, bool restart});

/// Called only before a new item starts. A refresh can never seek a player.
Future<TraktStart?> resolveTraktStart(
  BuildContext context,
  AppState app,
  Server server,
  MediaItem item,
  RequestScope scope, {
  bool restart = false,
  String? sourceId,
  Stopwatch? timing,
}) async {
  final resume = app.flag('resumeFromLastPosition') && !restart;
  final selected = item.sources
      .where((source) => source['Id'] == sourceId)
      .firstOrNull;
  final ticks = number(selected?['RunTimeTicks']).toInt();
  if (differentEdition(ticks ~/ 10000, item.duration.inMilliseconds)) {
    return (plan: null, restart: restart);
  }
  timing?.start();
  final plan = await app.trakt.prepare(
    server,
    app.localItem(server, item),
    scope,
    restart: !resume,
  );
  timing?.stop();
  if (!context.mounted ||
      app.active != server ||
      scope.cancelled ||
      ModalRoute.isCurrentOf(context) == false) {
    return null;
  }
  if (plan == null || plan.source != TraktSource.ask || !resume) {
    return (plan: plan, restart: restart);
  }
  final focus = FocusManager.instance.primaryFocus;
  final result = await sheet<TraktStart>(
    context,
    TraktConflictSheet(item: item, plan: plan),
  );
  if (!context.mounted ||
      app.active != server ||
      !app.trakt.isCurrent(plan) ||
      scope.cancelled) {
    return null;
  }
  if (result == null &&
      focus != null &&
      focus.parent != null &&
      focus.canRequestFocus) {
    focus.requestFocus();
  }
  return result;
}

class TraktConflictSheet extends StatelessWidget {
  const TraktConflictSheet({super.key, required this.item, required this.plan});
  final MediaItem item;
  final TraktPlan plan;

  @override
  Widget build(BuildContext context) {
    final tv = TvMode.of(context);
    Widget option(TraktSource source, String label, WatchPoint? point) {
      final at = point?.at?.toLocal();
      String two(int value) => value.toString().padLeft(2, '0');
      final date = at == null
          ? ''
          : ' · ${at.year}-${two(at.month)}-${two(at.day)} ${two(at.hour)}:${two(at.minute)}';
      final position = point == null
          ? Duration.zero
          : plan.choose(source).position;
      final title = position == Duration.zero
          ? context.tr('从头播放')
          : context.tr('继续 {0}', [clockTime(position)]);
      return Focus(
        canRequestFocus: false,
        child: TvFocusHighlight(
          radius: 16,
          child: ListTile(
            key: ValueKey(
              'trakt-conflict-${point == null ? "restart" : source.name}',
            ),
            autofocus: tv && point == plan.server,
            leading: Icon(
              point == null
                  ? CupertinoIcons.restart
                  : source == TraktSource.trakt
                  ? CupertinoIcons.cloud
                  : CupertinoIcons.play_circle,
            ),
            title: Text(title),
            subtitle: point == null ? null : Text('$label$date'),
            onTap: () => Navigator.pop<TraktStart>(context, (
              plan: plan.choose(source),
              restart: point == null,
            )),
          ),
        ),
      );
    }

    return SingleChildScrollView(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SheetHeader(context.tr('检测到不同的播放进度')),
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 0, 22, 12),
            child: Text(
              item.localizedDisplayTitle(context.strings),
              style: Theme.of(context).textTheme.bodyLarge,
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Column(
              children: [
                option(TraktSource.server, context.tr('当前媒体服务器'), plan.server),
                option(TraktSource.trakt, 'Trakt', plan.remote),
                option(TraktSource.server, '', null),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
