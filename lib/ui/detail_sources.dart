part of 'detail.dart';

typedef _SourceOption = ({
  int index,
  String id,
  String title,
  SourceSummary info,
  bool selected,
  bool enabled,
});

class _SourceList extends StatefulWidget {
  final MediaItem item;
  final String? selected;
  final ValueChanged<String>? onChanged;
  const _SourceList({
    required this.item,
    required this.selected,
    required this.onChanged,
  });

  List<_SourceOption> _options(String unnamed) {
    final sources = item.sources.isEmpty ? [item.data] : item.sources;
    final multiple = sources.length > 1;
    final selectedIndex = sources
        .indexWhere((source) => source['Id'] == selected)
        .clamp(0, sources.length - 1);
    final counts = <String, int>{};
    final entries = sources
        .map((source) {
          final info = SourceSummary(
            source,
            fallback: multiple ? const {} : item.data,
          );
          var title = string(source['Name']).trim();
          if (title.isEmpty) {
            title = info.container.isEmpty ? unnamed : info.container;
          }
          counts[title] = (counts[title] ?? 0) + 1;
          return (title: title, id: string(source['Id']), info: info);
        })
        .toList(growable: false);

    return [
      for (final (i, entry) in entries.indexed)
        (
          index: i,
          id: entry.id,
          title: counts[entry.title] == 1
              ? entry.title
              : '${entry.title} #${i + 1}',
          info: entry.info,
          selected: i == selectedIndex,
          enabled: onChanged != null && multiple && entry.id.isNotEmpty,
        ),
    ];
  }

  @override
  State<_SourceList> createState() => _SourceListState();
}

class _SourceListState extends State<_SourceList> {
  final _all = FocusNode(debugLabel: 'All sources');
  final _cardKeys = <int, GlobalKey>{};

  @override
  void dispose() {
    _all.dispose();
    super.dispose();
  }

  void _choose(_SourceOption option) {
    final target = _cardKeys[option.index]?.currentContext;
    if (target != null) {
      Scrollable.of(target, axis: Axis.horizontal).position.ensureVisible(
        target.findRenderObject()!,
        alignment: .5,
        duration: const Duration(milliseconds: 220),
      );
    }
    widget.onChanged?.call(option.id);
  }

  KeyEventResult _handleCardKey(FocusNode _, KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.arrowUp &&
        _all.context != null) {
      _all.requestFocus();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Future<void> _showAll(List<_SourceOption> options) async {
    final result = await sheet<_SourceOption>(
      context,
      Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SheetHeader(context.tr('资源')),
          Flexible(
            child: ListView.builder(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 14),
              itemCount: options.length,
              itemBuilder: (dialog, i) {
                final option = options[i];
                return ListTile(
                  autofocus: TvMode.of(dialog) && i == 0,
                  selected: option.selected,
                  title: Text(option.title),
                  subtitle: _SourceSpecs(option.info),
                  trailing: option.selected
                      ? const Icon(CupertinoIcons.checkmark)
                      : null,
                  onTap: option.enabled
                      ? () => Navigator.pop(dialog, option)
                      : null,
                );
              },
            ),
          ),
        ],
      ),
      effect: GlassEffect.panel,
    );
    if (mounted && result != null) _choose(result);
  }

  @override
  Widget build(BuildContext context) {
    final options = widget._options(context.tr('媒体文件'));
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _header(options),
          const SizedBox(height: 6),
          _cards(options),
        ],
      ),
    );
  }

  Widget _header(List<_SourceOption> options) {
    final quality = options.firstWhere((o) => o.selected).info.quality;
    final colors = Theme.of(context).colorScheme;
    return Row(
      children: [
        Expanded(
          child: Wrap(
            spacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                context.tr('资源'),
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (quality.isNotEmpty)
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.onSurface,
                    borderRadius: BorderRadius.circular(24),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 3,
                    ),
                    child: Text(
                      quality,
                      style: TextStyle(
                        color: colors.surface,
                        fontSize: 13,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        if (options.length > 1)
          TextButton(
            focusNode: _all,
            onPressed: widget.onChanged == null ? null : () => _showAll(options),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(context.tr('全部')),
                const Icon(CupertinoIcons.chevron_right, size: 16),
              ],
            ),
          ),
      ],
    );
  }

  Widget _cards(List<_SourceOption> options) => LayoutBuilder(
    builder: (context, box) {
      final width = MediaQuery.textScalerOf(context)
          .scale(278)
          .clamp(0.0, box.maxWidth * (options.length > 1 ? .88 : 1));
      return Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: _handleCardKey,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 12,
              children: [
                for (final option in options)
                  SizedBox(
                    key: _cardKeys.putIfAbsent(option.index, () => GlobalKey()),
                    width: width,
                    child: _SourceCard(option, onChoose: _choose),
                  ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

class _SourceCard extends StatelessWidget {
  final _SourceOption option;
  final ValueChanged<_SourceOption> onChoose;
  const _SourceCard(this.option, {required this.onChoose});

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.onSurface;
    final selected = option.selected;
    final card = Container(
      decoration: panelSheen(context, 18).copyWith(
        border: Border.all(
          color: color.withValues(alpha: selected ? .9 : .2),
          width: 1.5,
        ),
        color: color.withValues(alpha: selected ? .08 : .02),
      ),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  option.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                    color: color,
                  ),
                ),
              ),
              if (selected)
                Icon(
                  CupertinoIcons.checkmark_circle_fill,
                  size: 22,
                  color: color,
                ),
            ],
          ),
          const Spacer(),
          _SourceSpecs(option.info),
        ],
      ),
    );
    return Semantics(
      selected: selected,
      child: option.enabled
          ? PressableCard(onTap: () => onChoose(option), child: card)
          : card,
    );
  }
}

class _SourceSpecs extends StatelessWidget {
  final SourceSummary info;
  const _SourceSpecs(this.info);
  @override
  Widget build(BuildContext context) {
    final labels = [
      info.quality,
      info.range,
      info.audio,
    ].where((s) => s.isNotEmpty);
    final file = [
      info.container,
      info.size,
    ].where((s) => s.isNotEmpty).join(' · ');
    final style = TextStyle(
      fontSize: 13,
      fontWeight: FontWeight.w500,
      color: secondaryText(context),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (labels.isNotEmpty) ...[
          const SizedBox(height: 12),
          Wrap(
            spacing: 5,
            runSpacing: 6,
            children: [
              for (final label in labels)
                if (badgeFiles.containsKey(label))
                  SourceBadge(label, AppScope.read(context).badges)
                else
                  Text(label, style: style),
            ],
          ),
        ],
        if (file.isNotEmpty || info.bitrate.isNotEmpty) ...[
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: Wrap(
              spacing: 10,
              runSpacing: 4,
              alignment: WrapAlignment.spaceBetween,
              children: [
                if (file.isNotEmpty) Text(file, style: style),
                if (info.bitrate.isNotEmpty)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        CupertinoIcons.waveform,
                        size: 16,
                        color: style.color,
                      ),
                      const SizedBox(width: 5),
                      Flexible(child: Text(info.bitrate, style: style)),
                    ],
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
