part of 'detail.dart';

const _badgeFiles = {
  '8K': '8k',
  '4K': '4k',
  '1440p': '1440p',
  '1080p': '1080p',
  '720p': '720p',
  '576p': '576p',
  '480p': '480p',
  'Dolby Vision': 'dolby-vision',
  'HDR10+': 'hdr10plus',
  'HDR10': 'hdr10',
  'HDR': 'hdr',
  'HLG': 'hlg',
  'SDR': 'sdr',
  'Dolby Atmos': 'atmos',
  'Dolby TrueHD': 'truehd',
  'Dolby Digital': 'dd',
  'Dolby Digital Plus': 'ddp',
  'AAC': 'aac',
  'FLAC': 'flac',
  'DTS': 'dts',
};

class _SourceList extends StatefulWidget {
  final MediaItem item;
  final String? selected;
  final ValueChanged<String> onChanged;
  const _SourceList({
    required this.item,
    required this.selected,
    required this.onChanged,
  });

  @override
  State<_SourceList> createState() => _SourceListState();
}

class _SourceListState extends State<_SourceList> {
  final _all = FocusNode(debugLabel: 'All sources');

  @override
  void dispose() {
    _all.dispose();
    super.dispose();
  }

  final keys = <int, GlobalKey>{};

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final sources = item.sources.isEmpty ? [item.data] : item.sources;
    final info = [
      for (final source in sources)
        SourceSummary(
          source,
          fallback: sources.length == 1 ? item.data : const {},
        ),
    ];
    final names = [
      for (final (i, source) in sources.indexed)
        string(source['Name']).trim().isNotEmpty
            ? string(source['Name']).trim()
            : info[i].container.isEmpty
            ? context.tr('媒体文件')
            : info[i].container,
    ];
    final seen = <String>{};
    final duplicates = names.where((n) => !seen.add(n)).toSet();
    String title(int i) =>
        duplicates.contains(names[i]) ? '${names[i]} #${i + 1}' : names[i];
    final index = sources
        .indexWhere((s) => s['Id'] == widget.selected)
        .clamp(0, sources.length - 1);
    final quality = info[index].quality;
    final foreground = Theme.of(context).colorScheme.onSurface;
    bool enabled(int i) =>
        sources.length > 1 && string(sources[i]['Id']).isNotEmpty;
    void choose(int i) {
      final target = keys[i]?.currentContext;
      if (target != null) {
        Scrollable.of(target, axis: Axis.horizontal).position.ensureVisible(
          target.findRenderObject()!,
          alignment: .5,
          duration: const Duration(milliseconds: 220),
        );
      }
      widget.onChanged(string(sources[i]['Id']));
    }

    Future<void> showAll() async {
      final result = await sheet<int>(
        context,
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SheetHeader(context.tr('资源')),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 14),
                itemCount: sources.length,
                itemBuilder: (dialog, i) => ListTile(
                  autofocus: TvMode.of(dialog) && i == 0,
                  selected: index == i,
                  title: Text(title(i)),
                  subtitle: _SourceSpecs(info[i]),
                  trailing: i == index
                      ? const Icon(CupertinoIcons.checkmark)
                      : null,
                  onTap: enabled(i) ? () => Navigator.pop(dialog, i) : null,
                ),
              ),
            ),
          ],
        ),
        effect: GlassEffect.panel,
      );
      if (context.mounted && result != null) choose(result);
    }

    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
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
                          color: foreground,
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
                              color: Theme.of(context).colorScheme.surface,
                              fontSize: 13,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              if (sources.length > 1)
                TextButton(
                  focusNode: _all,
                  onPressed: showAll,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(context.tr('全部')),
                      const Icon(CupertinoIcons.chevron_right, size: 16),
                    ],
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          LayoutBuilder(
            builder: (context, box) {
              final width = (MediaQuery.textScalerOf(context).scale(278))
                  .clamp(0.0, box.maxWidth * (sources.length > 1 ? .88 : 1));
              return Focus(
                canRequestFocus: false,
                skipTraversal: true,
                onKeyEvent: (_, event) {
                  if (event is KeyDownEvent &&
                      event.logicalKey == LogicalKeyboardKey.arrowUp &&
                      _all.context != null) {
                    _all.requestFocus();
                    return KeyEventResult.handled;
                  }
                  return KeyEventResult.ignored;
                },
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: 12,
                      children: [
                        for (final i in info.asMap().keys)
                          SizedBox(
                            key: keys.putIfAbsent(i, () => GlobalKey()),
                            width: width,
                            child: Semantics(
                              selected: index == i,
                              child: _SourceCard(
                                title: title(i),
                                info: info[i],
                                selected: index == i,
                                onTap: enabled(i) ? () => choose(i) : null,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

class _SourceCard extends StatelessWidget {
  final String title;
  final SourceSummary info;
  final bool selected;
  final VoidCallback? onTap;
  const _SourceCard({
    required this.title,
    required this.info,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.onSurface;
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
                  title,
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
          _SourceSpecs(info),
        ],
      ),
    );
    return onTap == null ? card : PressableCard(onTap: onTap!, child: card);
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
                if (_badgeFiles[label] case final file?)
                  Image.asset(
                    'assets/badges/$file.webp',
                    height: MediaQuery.textScalerOf(context).scale(21),
                    semanticLabel: label,
                    errorBuilder: (_, _, _) => Text(label),
                  )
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
