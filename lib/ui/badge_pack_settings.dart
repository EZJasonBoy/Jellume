import 'package:material_ui/material_ui.dart';

import '../core/badge_pack.dart';
import '../core/http_transport.dart';
import '../core/network_policy.dart';
import '../l10n/strings.dart';
import 'components.dart';
import 'page_visibility.dart';
import 'source_badge.dart';
import 'tv_mode.dart';

class BadgePackSettings extends StatefulWidget {
  const BadgePackSettings(this.pack, {super.key});
  final BadgePack pack;

  @override
  State<BadgePackSettings> createState() => _BadgePackSettingsState();
}

class _BadgePackSettingsState extends State<BadgePackSettings>
    with PageVisibility<BadgePackSettings> {
  late final input = TextEditingController(
    text: widget.pack.url ?? badgePresets.values.first,
  );
  final saveFocus = FocusNode();
  RequestScope? request;
  String? error;
  int done = 0, total = 0;

  @override
  void visibilityChanged(bool active) {
    if (!active) request?.cancel();
  }

  @override
  void dispose() {
    request?.cancel();
    input.dispose();
    saveFocus.dispose();
    super.dispose();
  }

  Future<void> save({bool reset = false}) async {
    if (request != null) return;
    final scope = RequestScope();
    setState(() {
      request = scope;
      error = null;
      done = total = 0;
    });
    if (TvMode.of(context)) saveFocus.requestFocus();
    try {
      await widget.pack.apply(
        reset ? null : input.text,
        scope,
        progress: (n, count) {
          if (mounted && !scope.cancelled) {
            setState(() {
              done = n;
              total = count;
            });
          }
        },
      );
      if (mounted) input.text = widget.pack.url ?? badgePresets.values.first;
    } on Cancelled {
      // Keep the previous pack and the editable draft.
    } catch (e) {
      if (mounted) {
        error = switch (e) {
          FormatException(:final message)
              when const {
                '徽章地址无效',
                '未找到可用的徽章',
                httpPolicyMessage,
              }.contains(message) =>
            message,
          _ => '操作失败，请检查配置和网络后重试',
        };
      }
    } finally {
      if (mounted) setState(() => request = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pack = widget.pack;
    final busy = request != null;
    final label = context.tr('徽章 JSON 地址');
    final field = TextField(
      controller: input,
      enabled: !busy,
      keyboardType: TextInputType.url,
      autocorrect: false,
      enableIMEPersonalizedLearning: false,
      decoration: InputDecoration(
        labelText: label,
        hintText: 'https://…/badges.json',
      ),
      onSubmitted: (_) => save(),
      onChanged: (_) => setState(() => error = null),
    );
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          ListenableBuilder(
            listenable: pack,
            builder: (context, _) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 8,
              children: [
                Text(
                  pack.url == null
                      ? context.tr('内置徽章 · Obsidian')
                      : context.tr('已保存 {0} 个本地徽章', [pack.count]),
                ),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final label in ['4K', 'Dolby Vision', 'Dolby Atmos'])
                      SourceBadge(label, pack),
                  ],
                ),
              ],
            ),
          ),
          ValueListenableBuilder(
            valueListenable: input,
            builder: (context, value, _) => GlassPicker<String>(
              title: context.tr('徽章预设'),
              value: badgePresets.containsValue(value.text.trim())
                  ? value.text.trim()
                  : '',
              options: busy
                  ? {}
                  : {
                      for (final entry in badgePresets.entries)
                        entry.value: entry.key,
                      '': context.tr('自定义地址'),
                    },
              onChanged: (url) => setState(() {
                input.text =
                    url.isEmpty && !badgePresets.containsValue(pack.url)
                    ? pack.url ?? ''
                    : url;
                error = null;
              }),
            ),
          ),
          if (TvMode.of(context))
            TvKeyboardTarget(
              label: label,
              controller: input,
              keyboardType: TextInputType.url,
              enabled: !busy,
              onSubmitted: (_) => setState(() => error = null),
              child: field,
            )
          else
            field,
          Text(
            context.tr('支持 Nuvio 徽章包。保存后自动下载匹配的图标，详情页只读取本地图片。'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
          if (busy) ...[
            LinearProgressIndicator(value: total == 0 ? null : done / total),
            if (total > 0) Text(context.tr('正在预载 {0}/{1}', [done, total])),
          ],
          if (error != null)
            Semantics(
              liveRegion: true,
              child: Text(
                context.tr(error!),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton(
                focusNode: saveFocus,
                onPressed: busy ? request!.cancel : () => save(),
                child: Text(context.tr(busy ? '取消' : '保存并预载')),
              ),
              if (pack.url != null)
                TextButton(
                  onPressed: busy ? null : () => save(reset: true),
                  child: Text(context.tr('恢复内置徽章')),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
