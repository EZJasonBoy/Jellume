import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/strings.dart';
import 'components.dart';
import 'remote_configuration.dart';
import 'tv_mode.dart';

enum DisconnectedTab { home, servers, search }

Widget serverPageTitle(
  BuildContext context,
  int count,
  ValueChanged<BuildContext> onAdd,
) => PageTitle(
  context.tr('服务器'),
  subtitle: context.tr('{0} 个连接 · 你的私人媒体世界', [count]),
  actions: [
    Builder(
      builder: (trigger) => IconButton(
        tooltip: context.tr('添加服务器'),
        onPressed: () => onAdd(trigger),
        icon: const Icon(CupertinoIcons.plus_circle),
      ),
    ),
  ],
);

class MediaSearchField extends StatelessWidget {
  final TextEditingController? controller;
  final FocusNode? focusNode;
  final VoidCallback? onClear;
  final ValueChanged<String>? onChanged, onSubmitted;
  const MediaSearchField({
    super.key,
    this.controller,
    this.focusNode,
    this.onClear,
    this.onChanged,
    this.onSubmitted,
  });

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 0, 20, 18),
    child: Glass(
      effect: GlassEffect.scrollOverlay,
      prominent: true,
      padding: EdgeInsets.zero,
      radius: 30,
      child: controller == null
          ? _input(context, false)
          : ValueListenableBuilder<TextEditingValue>(
              valueListenable: controller!,
              builder: (context, value, _) =>
                  _input(context, value.text.isNotEmpty && onClear != null),
            ),
    ),
  );

  Widget _input(BuildContext context, bool canClear) {
    final tv = TvMode.of(context) && controller != null;
    final hint = context.tr('电影、剧集、合集…');
    final clear = IconButton(
      tooltip: context.tr('清空搜索'),
      icon: const Icon(CupertinoIcons.xmark_circle_fill),
      onPressed: onClear,
    );
    final input = TextField(
      controller: controller,
      focusNode: focusNode,
      textInputAction: TextInputAction.search,
      decoration: InputDecoration(
        hintText: hint,
        prefixIcon: const Icon(CupertinoIcons.search),
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
        filled: false,
        suffixIcon: canClear && !tv ? clear : null,
      ),
      onChanged: onChanged,
      onSubmitted: onSubmitted,
    );
    if (!tv) return input;
    return Row(
      children: [
        Expanded(
          child: TvKeyboardTarget(
            label: hint,
            controller: controller!,
            onSubmitted: onSubmitted,
            child: input,
          ),
        ),
        if (canClear) clear,
      ],
    );
  }
}

class DisconnectedPage extends StatelessWidget {
  final DisconnectedTab tab;
  final double bottomInset;
  final ValueChanged<BuildContext> onAdd;
  final Widget? searchField;
  const DisconnectedPage({
    super.key,
    required this.tab,
    required this.bottomInset,
    required this.onAdd,
    this.searchField,
  });

  static const _titles = ['故事，从连接开始', '连接你的媒体世界', '还没有连接服务器'];

  Widget _tvLayout(BuildContext context) {
    final theme = Theme.of(context);
    const panelWidth = 856.0;
    final panel = SizedBox(
      width: panelWidth,
      child: Glass(
        effect: GlassEffect.surface,
        radius: 18,
        padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 40),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              header: true,
              child: Text(
                context.tr(_titles[tab.index]),
                style: theme.textTheme.displaySmall,
              ),
            ),
            const SizedBox(height: 20),
            Text(
              context.tr('添加 Jellyfin 或 Emby 服务器后即可浏览媒体。'),
              style: theme.textTheme.titleLarge?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 32),
            Wrap(
              spacing: 16,
              runSpacing: 12,
              children: [
                Builder(
                  builder: (trigger) => FilledButton(
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(200, 52),
                    ),
                    onPressed: () => onAdd(trigger),
                    child: Text(context.tr('添加服务器')),
                  ),
                ),
                if (tab == DisconnectedTab.servers &&
                    TvMode.isTelevision(context))
                  OutlinedButton.icon(
                    style: ButtonStyle(
                      minimumSize: const WidgetStatePropertyAll(Size(200, 52)),
                      side: WidgetStateProperty.resolveWith(
                        (states) => states.contains(WidgetState.focused)
                            ? BorderSide(color: tvFocusColor(theme), width: 3)
                            : null,
                      ),
                    ),
                    onPressed: () => RemoteConfigurationPage.open(context),
                    icon: const Icon(Icons.qr_code_2),
                    label: Text(context.tr('使用手机配置')),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
    return CustomScrollView(
      slivers: [
        if (tab == DisconnectedTab.search)
          SliverToBoxAdapter(
            child: Center(
              child: SizedBox(
                width: panelWidth,
                child: searchField ?? const MediaSearchField(),
              ),
            ),
          ),
        SliverLayoutBuilder(
          builder: (context, constraints) {
            // Balance the search row above the panel with space below it.
            final height =
                constraints.viewportMainAxisExtent -
                bottomInset -
                2 * constraints.precedingScrollExtent;
            return SliverToBoxAdapter(
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: math.max(0, height)),
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: panel,
                  ),
                ),
              ),
            );
          },
        ),
        SliverToBoxAdapter(child: SizedBox(height: bottomInset)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (TvMode.of(context)) return _tvLayout(context);
    final action = context.tr('添加服务器');
    // Size the text slots to their longest translation across the three tabs.
    Widget lines(List<String> keys) => IndexedStack(
      index: tab.index,
      alignment: Alignment.center,
      children: [for (final key in keys) Text(context.tr(key))],
    );
    final card = SizedBox(
      width: 410,
      child: Glass(
        child: FeedbackCardContent(
          icon: switch (tab) {
            DisconnectedTab.home => CupertinoIcons.play_rectangle,
            DisconnectedTab.servers => CupertinoIcons.square_stack_3d_up,
            DisconnectedTab.search => CupertinoIcons.film,
          },
          title: lines(_titles),
          message: lines([
            '连接你的 Jellyfin 或 Emby 服务器，\n把私人影院装进口袋。',
            '添加 Jellyfin 或 Emby 服务器，\n让喜爱的电影与剧集，随时触手可及。',
            '添加 Jellyfin 或 Emby 服务器后即可浏览媒体。',
          ]),
          footnote: Visibility(
            visible: tab == DisconnectedTab.servers,
            maintainState: true,
            maintainAnimation: true,
            maintainSize: true,
            child: Text(context.tr('支持反向代理与多个账号')),
          ),
          actionLabel: action,
          onAction: onAdd,
        ),
      ),
    );
    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(
          child: IndexedStack(
            index: tab.index,
            children: [
              const SizedBox.shrink(),
              serverPageTitle(context, 0, onAdd),
              PageTitle(context.tr('搜索'), subtitle: context.tr('请先连接服务器')),
            ],
          ),
        ),
        SliverLayoutBuilder(
          builder: (context, afterTitle) => SliverMainAxisGroup(
            slivers: [
              SliverToBoxAdapter(
                child: Visibility(
                  visible: tab == DisconnectedTab.search,
                  maintainSize: true,
                  maintainAnimation: true,
                  maintainState: true,
                  child: searchField ?? const MediaSearchField(),
                ),
              ),
              SliverLayoutBuilder(
                builder: (context, afterSearch) {
                  // Center on the server page's title-to-navigation area. Balance the
                  // search field above the card with the same space below it when it fits.
                  final fieldHeight =
                      afterSearch.precedingScrollExtent -
                      afterTitle.precedingScrollExtent;
                  final remaining =
                      afterSearch.viewportMainAxisExtent -
                      afterSearch.precedingScrollExtent -
                      bottomInset;
                  return SliverToBoxAdapter(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        minHeight: math.max(0, remaining - fieldHeight),
                      ),
                      child: Center(
                        child: Padding(
                          padding: const EdgeInsets.all(28),
                          child: card,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
        SliverToBoxAdapter(child: SizedBox(height: bottomInset)),
      ],
    );
  }
}
