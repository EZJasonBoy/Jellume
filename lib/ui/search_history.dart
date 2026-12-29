import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/strings.dart';
import '../core/models.dart';
import '../core/api.dart';
import '../core/pagination.dart';
import 'browse.dart';
import 'components.dart';
import 'page_visibility.dart';
import 'servers.dart';
import 'disconnected_page.dart';
import 'tv_mode.dart';

part 'tv_search.dart';
part 'tv_watch_history.dart';

class SearchHistoryPage extends StatefulWidget {
  final Server? server;
  final bool history, active;
  final MediaItem? series;
  final double bottomInset;
  const SearchHistoryPage({
    super.key,
    this.bottomInset = 0,
    this.server,
    this.history = false,
    this.series,
    this.active = true,
  }) : assert(series == null || history);
  @override
  State<SearchHistoryPage> createState() => _SearchHistoryPageState();
}

class _SearchHistoryPageState extends State<SearchHistoryPage>
    with PageVisibility<SearchHistoryPage> {
  @override
  bool get pageEnabled => widget.active;
  String? submittedTerm;
  bool needsSearch = false;
  final inputFocus = FocusNode();
  final query = TextEditingController();
  final scroll = ScrollController();
  MediaPager? pager;
  Timer? debounce;
  bool initialized = false;
  int? _historyRevision;
  final _historyFocus = _TvHistoryFocus();

  @override
  void initState() {
    super.initState();
    scroll.addListener(() {
      final position = scroll.position;
      // Load the next search rows before a remote step reaches the page end.
      final prefetch = TvMode.of(context) && !widget.history
          ? position.viewportDimension * 2
          : 500.0;
      if (position.extentAfter < prefetch &&
          pager?.canPrefetch == true &&
          isPageActive) {
        pager?.load();
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncHistory();
  }

  void _syncHistory() {
    final server = widget.history ? widget.server : null;
    if (server != null) {
      final app = AppScope.select(context, (s) => s.historyRevision(server))!;
      final revision = app.historyRevision(server);
      if (initialized && _historyRevision != revision) {
        // player.exit awaits the stop report before popping. Keep this
        // invalidation pending while a player route or another tab is active.
        if (pager?.refreshing == true) pager!.cancel();
        pager?.load(refresh: true);
      }
      _historyRevision = revision;
    }
    if (!initialized) {
      initialized = true;
      if (widget.history) search();
    }
  }

  @override
  void didUpdateWidget(SearchHistoryPage oldWidget) {
    final changed =
        widget.server != oldWidget.server ||
        widget.series?.id != oldWidget.series?.id ||
        widget.history != oldWidget.history;
    if (changed) {
      pager?.dispose();
      pager = null;
      initialized = false;
    }
    super.didUpdateWidget(oldWidget);
    if (changed) {
      _syncHistory();
      if (!widget.history) search();
    }
  }

  @override
  void visibilityChanged(bool active) {
    if (!initialized) return;
    if (!active) {
      debounce?.cancel();
      pager?.pause();
      if (inputFocus.hasFocus) inputFocus.unfocus();
    } else if (needsSearch ||
        (submittedTerm != null && submittedTerm != query.text.trim())) {
      search();
    } else {
      pager?.resume();
    }
  }

  void search() {
    debounce?.cancel();
    needsSearch = false;
    submittedTerm = query.text.trim();
    pager?.dispose();
    pager = null;
    final server = widget.server;
    if (server == null || (!widget.history && query.text.trim().isEmpty)) {
      setState(() {});
      return;
    }
    final api = AppScope.read(context).api(server);
    final term = query.text.trim();
    const batchSize = 36;
    const searchPhases = ['Movie,Series,BoxSet', 'Episode,MusicAlbum'];
    final seriesId = widget.series?.id;
    final fetch = widget.history
        ? (int offset, RequestScope scope) =>
              api.watchHistory(offset, batchSize, scope, seriesId: seriesId)
        : chainedPages([
            for (final types in searchPhases)
              (offset, limit, scope) => api.query({
                'StartIndex': offset,
                'Limit': limit,
                'IncludeItemTypes': types,
                'SearchTerm': term,
              }, scope),
          ], batchSize: batchSize);
    pager = MediaPager(fetch, batchSize: batchSize)
      ..addListener(() {
        if (!mounted) return;
        if (widget.history && !pager!.loading && pager!.error == null) {
          _historyFocus.restoreAfterUpdate();
        }
        setState(() {});
      });
    if (!isPageActive) pager!.pause();
    pager!.load();
    setState(() {});
  }

  @override
  void dispose() {
    debounce?.cancel();
    pager?.dispose();
    query.dispose();
    inputFocus.dispose();
    _historyFocus.dispose();
    scroll.dispose();
    super.dispose();
  }

  Widget pageTitle(BuildContext context) => PageTitle(
    widget.history ? context.tr('观看记录') : context.tr('搜索'),
    subtitle: widget.server?.name ?? context.tr('请先连接服务器'),
  );

  Widget _seriesHeader(BuildContext context, MediaItem series) => GlassHeader(
    context.tr('{0} · 观看记录', [series.localizedName(context.strings)]),
    reserveBackButtonSpace: true,
  );

  void _openItem(BuildContext context, MediaItem item) {
    final server = widget.server!;
    if (!widget.history || !item.isSeries) {
      openMedia(context, server, item);
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) {
          final active = AppScope.select(context, (s) => s.active)?.active;
          final sameAccount = server.sameLogin(active);
          final page = SearchHistoryPage(
            key: ValueKey(sameAccount),
            server: sameAccount ? active : null,
            history: true,
            series: item,
          );
          return TvMode.of(context)
              ? _TvSeriesHistoryRoute(child: page)
              : GlassRoutePage.withPinnedBackButton(child: page);
        },
      ),
    );
  }

  Widget results(BuildContext context, BoxConstraints constraints) {
    if (widget.history && TvMode.of(context)) {
      return Focus(
        focusNode: _historyFocus.results,
        child: _TvWatchHistoryResults(
          server: widget.server!,
          series: widget.series != null,
          pager: pager!,
          scroll: scroll,
          onOpen: (item) => _openItem(context, item),
        ),
      );
    }
    final items = pager!.items;
    final tv = TvMode.of(context);
    final tvSearch = tv && !widget.history;
    final inset = tvSearch ? _tvSearchInset(constraints.maxWidth) : 18.0;
    final width = constraints.maxWidth - 2 * inset;
    final gap = tvSearch ? (width * .04).clamp(16.0, 48.0) : 14.0;
    final historyOverview = widget.history && widget.series == null;
    final columns = tvSearch
        ? ((width + gap) / (168 + gap)).floor().clamp(1, 4)
        : historyOverview && !tv && MediaQuery.sizeOf(context).width < 700
        ? 2
        : MediaGridDelegate(context).columnsFor(width);
    final posterWidth = (width - gap * (columns - 1)) / columns;
    bool horizontal(MediaItem item) => widget.history
        ? !historyOverview
        : item.isEpisode || item.type == 'MusicAlbum';
    // Keep the server's order even when results of different shapes alternate.
    final starts = <int>[];
    for (var i = 0; i < items.length;) {
      starts.add(i);
      final start = i++;
      if (!horizontal(items[start])) {
        while (i < items.length &&
            i - start < columns &&
            !horizontal(items[i])) {
          i++;
        }
      }
    }
    Widget card(MediaItem item) => MediaCard(
      key: ValueKey(item.id),
      server: widget.server!,
      item: item,
      horizontal: horizontal(item),
      landscape: item.isEpisode && (!widget.history || widget.series != null),
      badgesBelowArtwork: historyOverview,
      showEpisodeSeason: widget.history,
      onTap: () => _openItem(context, item),
    );
    return CustomScrollView(
      controller: scroll,
      scrollCacheExtent: tv ? const ScrollCacheExtent.viewport(.75) : null,
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        if (historyOverview && items.isNotEmpty)
          SliverToBoxAdapter(child: pageTitle(context)),
        if (items.isNotEmpty && widget.series != null)
          FadingHeaderSliver(
            fadeDistance: GlassNavigationButton.diameter + 12,
            child: _seriesHeader(context, widget.series!),
          ),
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: inset),
          sliver: SliverList.separated(
            // Build the TV pager button only when navigation approaches it.
            // A separate box sliver can enter traversal ahead of uncached rows.
            itemCount: starts.length + (tvSearch ? 1 : 0),
            separatorBuilder: (_, _) => SizedBox(height: tvSearch ? 28 : 18),
            itemBuilder: (context, row) {
              if (row == starts.length) return PagerFooter(pager: pager!);
              final first = starts[row];
              if (horizontal(items[first])) {
                return card(items[first]);
              }
              final end = row + 1 == starts.length
                  ? items.length
                  : starts[row + 1];
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var i = first; i < end; i++) ...[
                    if (i > first) SizedBox(width: gap),
                    SizedBox(width: posterWidth, child: card(items[i])),
                  ],
                ],
              );
            },
          ),
        ),
        if (!tvSearch) SliverToBoxAdapter(child: PagerFooter(pager: pager!)),
        SliverToBoxAdapter(
          child: SizedBox(
            height: widget.history ? 12 : widget.bottomInset + 12,
          ),
        ),
      ],
    );
  }

  Widget _searchField() => MediaSearchField(
    controller: query,
    focusNode: inputFocus,
    onClear: () {
      query.clear();
      search();
    },
    onSubmitted: (_) => search(),
    onChanged: (_) {
      debounce?.cancel();
      pager?.pause();
      needsSearch = true;
      debounce = Timer(const Duration(milliseconds: 450), () {
        if (isPageActive) search();
      });
    },
  );

  @override
  Widget build(BuildContext context) {
    if (widget.server == null && !widget.history) {
      return DisconnectedPage(
        tab: DisconnectedTab.search,
        bottomInset: widget.bottomInset,
        searchField: _searchField(),
        onAdd: ServerForm.show,
      );
    }
    return Column(
      children: [
        if (!widget.history && TvMode.of(context))
          _TvSearchHeader(controller: query, onSearch: search)
        else if (widget.history && TvMode.of(context))
          _TvHistoryTitle(
            refreshFocus: _historyFocus.refresh,
            series: widget.series,
            pager: pager,
          )
        else ...[
          if (!widget.history || pager?.items.isNotEmpty != true)
            if (widget.series case final series?)
              _seriesHeader(context, series)
            else
              pageTitle(context),
          if (!widget.history) _searchField(),
        ],
        Expanded(
          child: widget.server == null
              ? FeedbackPane(
                  bottomInset: widget.bottomInset,
                  title: context.tr('还没有连接服务器'),
                  message: widget.series == null
                      ? context.tr('添加 Jellyfin 或 Emby 服务器后即可浏览媒体。')
                      : null,
                  actionLabel: widget.series == null
                      ? context.tr('添加服务器')
                      : null,
                  onAction: widget.series == null ? ServerForm.show : null,
                )
              : pager == null
              ? FeedbackPane(
                  bottomInset: widget.bottomInset,
                  title: context.tr('找一部想看的'),
                  message: context.tr('搜索当前服务器中的电影、剧集与合集'),
                  icon: CupertinoIcons.search,
                )
              : pager!.items.isEmpty && pager!.loading
              ? const Center(child: CircularProgressIndicator())
              : pager!.items.isEmpty &&
                    (pager!.complete || pager!.error != null)
              ? FeedbackPane(
                  bottomInset: widget.bottomInset,
                  title: pager!.error != null
                      ? context.tr('加载失败')
                      : widget.history
                      ? context.tr('还没有观看记录')
                      : context.tr('没有找到相关媒体'),
                  message: pager!.error != null
                      ? readableError(pager!.error!, context.strings)
                      : context.tr('试试其他内容'),
                  retry: pager!.error == null ? null : pager!.load,
                )
              : Padding(
                  padding: EdgeInsets.only(
                    bottom: widget.history ? widget.bottomInset : 0,
                  ),
                  child: RefreshIndicator(
                    onRefresh: () => pager!.load(refresh: true),
                    child: LayoutBuilder(builder: results),
                  ),
                ),
        ),
      ],
    );
  }
}
