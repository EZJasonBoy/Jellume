part of 'detail.dart';

class _DetailEpisodeShelf extends StatelessWidget {
  const _DetailEpisodeShelf({
    required this.item,
    required this.episodes,
    required this.backdrop,
  });

  final MediaItem item;
  final DetailEpisodes? episodes;
  final String? backdrop;

  @override
  Widget build(BuildContext context) {
    final pager = episodes?.pager;
    if (pager == null) return _content(context, null);
    return ListenableBuilder(
      listenable: pager,
      builder: (context, _) => _content(context, pager),
    );
  }

  Widget _content(BuildContext context, MediaPager? pager) {
    final model = episodes;
    final seasons = model?.seasons ?? const <MediaItem>[];
    final items = pager?.items ?? const <MediaItem>[];
    final error = pager?.error;
    final tv = TvMode.of(context);
    final width = tv
        ? (MediaQuery.sizeOf(context).width * .18).clamp(
            164.0,
            TvMode.isAppleTv(context) ? 320.0 : 288.0,
          )
        : 235.0;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: GlassPicker<String>(
                    title: context.tr('选择季'),
                    showTitle: false,
                    value: model?.season.id,
                    options: {
                      for (final season in seasons)
                        season.id: season.localizedName(context.strings),
                    },
                    onChanged: (id) => model?.selectSeason(id),
                  ),
                ),
              ),
              Flexible(
                flex: tv ? 0 : 1,
                child: Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: TextButton(
                    onPressed: items.isEmpty || model == null
                        ? null
                        : _showAllAction(context, model),
                    child: Text(
                      context.tr('查看全部'),
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (error != null)
            InlineStatus(
              StatusKind.error,
              readableError(error, context.strings),
              retry: model?.retry,
            ),
          if (items.isNotEmpty && model != null)
            _EpisodeStrip(
              key: ObjectKey(pager),
              episodes: model,
              items: items,
              target: model.scrollTarget,
              width: width,
            )
          else if (pager?.loading == true || pager?.interrupted == true)
            const Padding(
              padding: EdgeInsets.all(32),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (error == null)
            Padding(
              padding: const EdgeInsets.all(20),
              child: Text(context.tr('此季没有可用剧集')),
            ),
        ],
      ),
    );
  }

  VoidCallback _showAllAction(BuildContext context, DetailEpisodes model) {
    // The index can switch seasons before the next frame replaces this button.
    final season = model.season;
    final fetch = model.seasonPages;
    return () => Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => BrowsePage(
          server: model.server,
          title:
              '${item.localizedName(context.strings)} · ${season.localizedName(context.strings)}',
          backdrop: backdrop,
          pageSize: MediaApi.episodePageSize,
          fetch: fetch,
        ),
      ),
    );
  }
}

/// Only the strip resets on a season change. The picker keeps its TV focus.
class _EpisodeStrip extends StatefulWidget {
  const _EpisodeStrip({
    super.key,
    required this.episodes,
    required this.items,
    required this.target,
    required this.width,
  });

  final DetailEpisodes episodes;
  final List<MediaItem> items;
  final MediaItem? target;
  final double width;

  @override
  State<_EpisodeStrip> createState() => _EpisodeStripState();
}

class _EpisodeStripState extends State<_EpisodeStrip> {
  static const _gap = 12.0;
  double get _stride => widget.width + _gap;
  late final _scroll = ScrollController(
    keepScrollOffset: false,
    initialScrollOffset: _targetOffset ?? 0,
  );

  double? get _targetOffset {
    final target = widget.episodes.scrollTarget;
    if (target == null) return null;
    final index = widget.items.indexWhere((item) => item.id == target.id);
    return index < 0 ? null : index * _stride;
  }

  @override
  void initState() {
    super.initState();
    _afterLayout();
  }

  @override
  void didUpdateWidget(_EpisodeStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    final locate = widget.target != null && widget.target != oldWidget.target;
    if (locate || widget.items != oldWidget.items) _afterLayout(locate: locate);
  }

  void _afterLayout({bool locate = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_scroll.hasClients ||
          !_scroll.position.hasContentDimensions) {
        return;
      }
      final offset = locate ? _targetOffset : null;
      if (offset != null) {
        _scroll.jumpTo(offset.clamp(0.0, _scroll.position.maxScrollExtent));
      }
      _prefetch();
    });
  }

  void _prefetch() {
    if (_scroll.position.extentAfter < 3 * _stride) widget.episodes.prefetch();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final server = widget.episodes.server;
    return SizedBox(
      height: mediaCardExtent(context, widget.width, landscape: true),
      child: Focus(
        canRequestFocus: false,
        onFocusChange: (focused) {
          if (focused) widget.episodes.markBrowsing();
        },
        child: NotificationListener<ScrollUpdateNotification>(
          onNotification: (event) {
            widget.episodes.markBrowsing();
            _prefetch();
            return false;
          },
          child: ListView.separated(
            controller: _scroll,
            scrollCacheExtent: TvMode.of(context)
                ? const ScrollCacheExtent.viewport(.5)
                : null,
            scrollDirection: Axis.horizontal,
            itemCount: widget.items.length,
            separatorBuilder: (_, _) => const SizedBox(width: _gap),
            itemBuilder: (context, i) {
              final episode = widget.items[i];
              return SizedBox(
                width: widget.width,
                child: MediaCard(
                  server: server,
                  item: episode,
                  landscape: true,
                  onTap: () => openMedia(context, server, episode),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
