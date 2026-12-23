import 'dart:ui' show DisplayFeatureState, DisplayFeatureType;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as liquid;

import '../l10n/strings.dart';
import '../core/api.dart';
import '../core/models.dart';
import '../core/pagination.dart';
import 'components.dart';
import 'theme.dart';
import 'tv_mode.dart';
import 'detail.dart';
import 'page_visibility.dart';
import 'library_poster_export_page.dart';

part 'browse_options.dart';

void openMedia(
  BuildContext context,
  Server server,
  MediaItem item, {
  bool libraryRoot = false,
}) {
  Navigator.push(
    context,
    MaterialPageRoute(
      builder: (_) => libraryRoot || item.isContainer
          ? BrowsePage(
              server: server,
              title: item.localizedName(context.strings),
              container: item,
              libraryRoot: libraryRoot,
            )
          : DetailPage(server: server, initial: item),
    ),
  );
}

class BrowsePage extends StatefulWidget {
  final Server server;
  final String title;
  final MediaItem? container;

  /// A /Views result is a library regardless of its server-provided Type.
  final bool libraryRoot;
  final bool isLatest;
  final Json params;
  final PageFetcher? fetch;
  final int pageSize;
  final String? backdrop;
  const BrowsePage({
    super.key,
    required this.server,
    required this.title,
    this.container,
    this.libraryRoot = false,
    this.isLatest = false,
    this.params = const {},
    this.fetch,
    this.pageSize = 36,
    this.backdrop,
  });
  @override
  State<BrowsePage> createState() => _BrowsePageState();
}

const _gridPadding = 18.0;
typedef _GridHinge = ({double left, double right});

class _BrowseLayout {
  _BrowseLayout(BuildContext context, BrowsePage page)
    : tv = TvMode.of(context),
      width = MediaQuery.sizeOf(context).width,
      largeText = MediaQuery.textScalerOf(context).scale(14) > 21,
      topInset = page.isLatest ? MediaQuery.paddingOf(context).top : 0,
      canPop = ModalRoute.of(context)?.impliesAppBarDismissal == true,
      showTools = page.fetch == null,
      canExport =
          !TvMode.isAppleTv(context) &&
          page.fetch == null &&
          page.container != null &&
          (page.libraryRoot || page.container!.type == 'CollectionFolder') &&
          page.container!.collectionType != 'music';

  final bool tv, largeText, canPop, showTools, canExport;
  final double width, topInset;
  double get inset => tv ? (width * .05).clamp(24.0, 96.0) : _gridPadding;
  bool get compact => !tv && (width < 520 || largeText);
  bool get focusTools => tv && canPop && showTools;
}

class _BrowsePageState extends State<BrowsePage>
    with PageVisibility<BrowsePage> {
  static const _facetKeys = {'genres': 'Genres', 'tags': 'Tags'};

  MediaPager? pager;
  bool _firstBatchAllEpisodes = false;
  final scroll = ScrollController();
  final facetSearch = TextEditingController();
  final _gridViewport = GlobalKey();
  Rect? _displayHinge;
  _GridHinge? _localHinge;
  bool _measuringHinge = false;
  late _BrowseSort sort;
  String view = 'items';
  Json filters = {};
  _FilterOptions? facets;
  Object? facetError;
  RequestScope? _facetRequest;
  bool _facetInterrupted = false;

  String get _preferenceKey => widget.container?.id ?? widget.title;
  bool get facetLoading => _facetRequest != null;
  bool get facetMode => _facetKeys.containsKey(view);

  // Only the dedicated favorites feed opts in to TV long press.
  bool get _fromFavorites => widget.params['Filters'] == 'IsFavorite';
  bool get favorites =>
      _fromFavorites ||
      view == 'favorites' ||
      filters['Filters'] == 'IsFavorite';
  Json get _activeFilters => {
    ...filters,
    if (favorites) 'Filters': 'IsFavorite',
  };

  @override
  void initState() {
    super.initState();
    scroll.addListener(() {
      if (isPageActive &&
          !facetMode &&
          scroll.position.extentAfter < 600 &&
          pager?.canPrefetch == true) {
        pager?.load();
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (pager != null) {
      reconcileFavorites();
      return;
    }
    final preference = AppScope.read(context)
        .libraryPreference(widget.server, _preferenceKey);
    sort = (
      field: librarySorts.containsKey(preference['sort'])
          ? preference['sort'] as String
          : 'SortName',
      order: preference['order'] == 'Descending' ? 'Descending' : 'Ascending',
    );
    createPager();
  }

  @override
  void visibilityChanged(bool active) {
    if (!active) {
      pager?.pause();
      _cancelFacets(resume: facetLoading);
      return;
    }
    _measureGridHinge();
    if (!facetMode) {
      pager?.resume();
    } else if (_facetInterrupted) {
      loadFacets(refresh: true);
    }
  }

  Rect? _verticalDuoHinge(BuildContext context) {
    if (kIsWeb ||
        defaultTargetPlatform != TargetPlatform.iOS ||
        TvMode.isTelevision(context) ||
        TvMode.isAppleTv(context)) {
      return null;
    }
    for (final feature in MediaQuery.displayFeaturesOf(context)) {
      if (feature.type == DisplayFeatureType.hinge &&
          feature.state == DisplayFeatureState.postureHalfOpened &&
          feature.bounds.height > feature.bounds.width) {
        return feature.bounds;
      }
    }
    return null;
  }

  _GridHinge? _gridHinge(bool showGrid) {
    final hinge = showGrid ? _verticalDuoHinge(context) : null;
    if (_displayHinge != hinge) {
      _displayHinge = hinge;
      _localHinge = null;
    }
    if (hinge == null) return null;
    _measureGridHinge();
    final inset = MediaQuery.paddingOf(context).left + _gridPadding;
    return _localHinge ??
        (left: hinge.left - inset, right: hinge.right - inset);
  }

  void _measureGridHinge() {
    if (_measuringHinge || _displayHinge == null || !isPageActive) return;
    _measuringHinge = true;
    // Ancestor layout offsets are final after the frame. Recheck on rendered
    // frames while folded so position changes without a resize are covered.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _measuringHinge = false;
      final hinge = _displayHinge;
      if (!mounted || hinge == null || !isPageActive) return;
      final route = ModalRoute.of(context);
      final box = _gridViewport.currentContext?.findRenderObject();
      if (box is RenderBox &&
          route?.animation?.isCompleted != false &&
          route?.secondaryAnimation?.isDismissed != false) {
        final local = (
          left: box.globalToLocal(hinge.centerLeft).dx - _gridPadding,
          right: box.globalToLocal(hinge.centerRight).dx - _gridPadding,
        );
        if (_localHinge != local) setState(() => _localHinge = local);
      }
      _measureGridHinge();
    });
  }

  void reconcileFavorites() {
    if (!favorites) return;
    final app = AppScope.read(context);
    pager?.removeWhere((item) => !app.current(widget.server, item).favorite);
  }

  Json _mediaQuery({required bool foldersFirst}) => {
    'ParentId': widget.container?.id,
    'IncludeItemTypes': widget.container == null
        ? 'Movie,Series,BoxSet,MusicAlbum'
        : libraryTypes(widget.container!),
    'GroupItemsIntoCollections': false,
    'Limit': widget.pageSize,
    'SortBy': foldersFirst ? 'IsFolder,${sort.field}' : sort.field,
    'SortOrder': foldersFirst ? 'Descending,${sort.order}' : sort.order,
    ...widget.params,
    ..._activeFilters,
  };

  void createPager() {
    if (!facetMode) _cancelFacets();
    pager?.dispose();
    final app = AppScope.read(context);
    final api = app.api(widget.server);
    final query = _mediaQuery(foldersFirst: app.flag('sortFoldersSeparately'));
    final page = MediaPager(
      (offset, scope) =>
          widget.fetch?.call(offset, scope) ??
          api.query({...query, 'StartIndex': offset}, scope),
      batchSize: widget.pageSize,
    );
    pager = page;
    _watchPager(page);
    if (!isPageActive || facetMode) page.pause();
    page.load();
    if (scroll.hasClients && scroll.offset != 0) scroll.jumpTo(0);
  }

  void _watchPager(MediaPager page) {
    _firstBatchAllEpisodes = false;
    var awaitingBatch = true;
    page.addListener(() {
      if (!mounted) return;
      // A refresh retains the old cards until it succeeds. Choose once from
      // the first nonempty batch after filtering and deduplication.
      if (page.refreshing) awaitingBatch = true;
      setState(() {
        if (awaitingBatch &&
            !page.loading &&
            !page.interrupted &&
            page.error == null &&
            page.items.isNotEmpty) {
          _firstBatchAllEpisodes = page.items.every((item) => item.isEpisode);
          awaitingBatch = false;
        }
      });
    });
  }

  void _cancelFacets({bool resume = false}) {
    _facetRequest?.cancel();
    _facetRequest = null;
    _facetInterrupted = resume;
  }

  Future<void> loadFacets({bool refresh = false}) async {
    final container = widget.container;
    if (container == null || facetLoading || (!refresh && facets != null)) {
      return;
    }
    if (!isPageActive) {
      _facetInterrupted = true;
      return;
    }
    final work = RequestScope();
    setState(() {
      _facetRequest = work;
      facetError = null;
      _facetInterrupted = false;
    });
    _FilterOptions? result;
    Object? error;
    try {
      result = await _fetchFilters(context, widget.server, container, work);
    } catch (e) {
      error = e;
    }
    if (!mounted || work.cancelled) return;
    setState(() {
      _facetRequest = null;
      facets = result ?? facets;
      facetError = error;
    });
  }

  void selectView(String next) {
    if (view == next) return;
    setState(() {
      view = next;
      facetSearch.clear();
      filters = {...filters}..remove('Filters');
    });
    if (facetMode) {
      pager?.pause();
      loadFacets();
    } else {
      createPager();
    }
  }

  Future<void> selectSort(BuildContext trigger) async {
    final next = await _browseOptions<_BrowseSort>(
      context,
      trigger,
      _SortSheet(title: widget.title, initial: sort),
    );
    if (next == null || !mounted) return;
    await AppScope.read(context).saveLibraryPreference(
      widget.server,
      _preferenceKey,
      {'sort': next.field, 'order': next.order},
    );
    if (!mounted) return;
    setState(() => sort = next);
    createPager();
  }

  Future<void> selectFilters(BuildContext trigger) async {
    final container = widget.container;
    if (container == null) return;
    final result = await _browseOptions<Json>(
      context,
      trigger,
      FilterSheet(
        server: widget.server,
        container: container,
        initial: _activeFilters,
      ),
    );
    if (result != null && mounted) _applyFilters(result);
  }

  void _applyFilters(Json next) {
    setState(() {
      filters = next;
      view = 'items';
    });
    createPager();
  }

  Future<void> refresh() =>
      facetMode ? loadFacets(refresh: true) : pager!.load(refresh: true);

  @override
  void dispose() {
    _cancelFacets();
    pager?.dispose();
    scroll.dispose();
    facetSearch.dispose();
    super.dispose();
  }

  static const _loading = SliverFillRemaining(
    hasScrollBody: false,
    child: Center(child: CircularProgressIndicator()),
  );

  Widget _feedback(String title, {String? message, VoidCallback? retry}) =>
      SliverFillRemaining(
        child: FeedbackPane(title: title, message: message, retry: retry),
      );

  Widget _facets(_BrowseLayout layout) {
    if (facetLoading && facets == null) return _loading;
    if (facetError case final error?) {
      return _feedback(
        context.tr('分类加载失败'),
        message: readableError(error, context.strings),
        retry: refresh,
      );
    }
    final key = _facetKeys[view]!;
    final query = facetSearch.text;
    final values = _matchingValues(facets?[key], query);
    if (values.isEmpty) {
      return _feedback(
        query.isEmpty ? context.tr('服务器暂无分类信息') : context.tr('没有匹配的分类'),
      );
    }
    return SliverPadding(
      padding: EdgeInsets.symmetric(horizontal: layout.inset, vertical: 18),
      sliver: SliverGrid.builder(
        gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: layout.tv ? 290 : 200,
          mainAxisExtent: 40 + MediaQuery.textScalerOf(context).scale(16) * 3,
          crossAxisSpacing: 12,
          mainAxisSpacing: 12,
        ),
        itemCount: values.length,
        itemBuilder: (context, index) => PressableCard(
          onTap: () => _applyFilters({...filters, key: values[index]}),
          child: Semantics(
            button: true,
            child: Glass(
              // Ambient has already blurred the library backdrop.
              effect: GlassEffect.surface,
              accentSurface: true,
              padding: const EdgeInsets.all(16),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  values[index],
                  style: layout.tv
                      ? Theme.of(context).textTheme.titleMedium
                      : null,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _emptyMedia(MediaPager page) {
    if (page.loading) return _loading;
    if (page.error case final error?) {
      return _feedback(
        context.tr('加载失败'),
        message: readableError(error, context.strings),
        retry: page.load,
      );
    }
    return page.complete
        ? _feedback(context.tr('没有符合条件的媒体'), message: context.tr('试试调整筛选条件'))
        : SliverToBoxAdapter(child: PagerFooter(pager: page));
  }

  Widget _mediaTiles(
    _BrowseLayout layout,
    List<MediaItem> items, {
    required bool episodeRows,
    _GridHinge? hinge,
  }) {
    final prefix = '$view/$filters';
    final fromFavorites = _fromFavorites;
    Widget card(BuildContext context, int index) {
      final item = items[index];
      return MediaCard(
        key: ValueKey('$prefix/${item.id}'),
        server: widget.server,
        item: item,
        horizontal: episodeRows,
        landscape: episodeRows,
        showEpisodeSeason: episodeRows,
        onTap: () => openMedia(context, widget.server, item),
        tvLongPress: fromFavorites,
        onLongPress: () => mediaActions(
          context,
          widget.server,
          item,
          fromFavorites: fromFavorites,
        ),
      );
    }

    if (episodeRows) {
      return SliverList.separated(
        itemCount: items.length,
        itemBuilder: card,
        separatorBuilder: (_, _) => const SizedBox(height: 18),
      );
    }
    final cards = SliverChildBuilderDelegate(card, childCount: items.length);
    Widget grid(SliverGridDelegate geometry) =>
        SliverGrid(delegate: cards, gridDelegate: geometry);

    if (!layout.tv) return grid(MediaGridDelegate(context, localHinge: hinge));
    return SliverLayoutBuilder(
      builder: (context, constraints) {
        const gap = 24.0;
        final width = constraints.crossAxisExtent;
        final columns = (width / 200).floor().clamp(1, 5);
        final cardWidth = (width - gap * (columns - 1)) / columns;
        return grid(
          SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            crossAxisSpacing: gap,
            mainAxisSpacing: 20,
            mainAxisExtent: mediaCardExtent(context, cardWidth),
          ),
        );
      },
    );
  }

  Widget _viewport(_BrowseLayout layout, Widget header) {
    final page = pager!;
    final items = page.items;
    final episodeRows =
        widget.container?.type == 'Season' ||
        (widget.fetch != null && !widget.isLatest && _firstBatchAllEpisodes);
    final hinge = _gridHinge(!facetMode && !episodeRows && items.isNotEmpty);
    final viewport = CustomScrollView(
      key: PageStorageKey(
        'grid/${widget.server.id}/${widget.title}/${facetMode ? view : 'media'}',
      ),
      controller: scroll,
      scrollCacheExtent: layout.tv
          ? const ScrollCacheExtent.viewport(.75)
          : null,
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        header,
        if (facetMode)
          _facets(layout)
        else if (items.isEmpty)
          _emptyMedia(page)
        else ...[
          SliverPadding(
            padding: EdgeInsets.symmetric(
              horizontal: layout.inset,
              vertical: layout.tv ? 24 : _gridPadding,
            ),
            sliver: _mediaTiles(
              layout,
              items,
              episodeRows: episodeRows,
              hinge: hinge,
            ),
          ),
          SliverToBoxAdapter(child: PagerFooter(pager: page)),
          const SliverToBoxAdapter(child: SizedBox(height: 30)),
        ],
      ],
    );
    if (layout.tv || facetMode || items.isEmpty) return viewport;
    return RefreshIndicator(onRefresh: refresh, child: viewport);
  }

  Widget _viewMenu(_BrowseLayout layout) {
    final views = {
      'items': context.tr('全部媒体'),
      'favorites': context.tr('收藏'),
      if (widget.container != null)
        for (final entry in _facetKeys.entries)
          entry.key: context.tr(_categories[entry.value]!),
    };
    final label = Text(
      views[view]!,
      style: layout.tv ? Theme.of(context).textTheme.titleMedium : null,
    );
    final menu = PopupMenuButton<String>(
      popUpAnimationStyle: TvMode.animationStyleOf(context),
      tooltip: context.tr('视图'),
      initialValue: view,
      onSelected: selectView,
      itemBuilder: (_) => [
        for (final entry in views.entries)
          CheckedPopupMenuItem(
            value: entry.key,
            checked: view == entry.key,
            child: Text(entry.value),
          ),
      ],
      icon: layout.compact ? const Icon(CupertinoIcons.square_grid_2x2) : null,
      child: layout.compact
          ? null
          : layout.tv
          ? Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 8,
                children: [
                  label,
                  const Icon(CupertinoIcons.chevron_down, size: 16),
                ],
              ),
            )
          : Chip(
              label: label,
              avatar: const Icon(CupertinoIcons.chevron_down, size: 14),
            ),
    );
    if (!layout.tv) return menu;
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(16),
      child: menu,
    );
  }

  Widget _filterButton(_BrowseLayout layout, int count) => Builder(
    builder: (trigger) {
      void open() => selectFilters(trigger);
      final label = Text(context.tr('筛选'));
      if (layout.tv) {
        return OutlinedButton.icon(
          autofocus: layout.focusTools,
          icon: const Icon(CupertinoIcons.slider_horizontal_3),
          label: label,
          onPressed: open,
        );
      }
      return ActionChip(
        label: label,
        avatar: count == 0
            ? null
            : FittedBox(fit: BoxFit.scaleDown, child: Text('$count')),
        onPressed: open,
      );
    },
  );

  Widget _sortButton(_BrowseLayout layout) => Builder(
    builder: (trigger) {
      void open() => selectSort(trigger);
      final tooltip = context.tr('排序方式');
      if (layout.compact) {
        return IconButton(
          tooltip: tooltip,
          icon: const Icon(CupertinoIcons.arrow_up_arrow_down),
          onPressed: open,
        );
      }
      final label = context.tr(librarySorts[sort.field]!);
      if (layout.tv) {
        return Tooltip(
          message: tooltip,
          child: OutlinedButton.icon(
            autofocus: layout.focusTools && widget.container == null,
            icon: _sortIcon(sort.order),
            label: Text(label),
            onPressed: open,
          ),
        );
      }
      return ActionChip(
        tooltip: tooltip,
        label: Text("${sort.order == 'Ascending' ? '↑' : '↓'} $label"),
        onPressed: open,
      );
    },
  );

  Widget _tools(_BrowseLayout layout, int filterCount) {
    final tv = layout.tv;
    final menu = _viewMenu(layout);
    final controls = Wrap(
      spacing: tv ? 12 : 6,
      runSpacing: tv ? 8 : 0,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (tv) menu,
        if (widget.container != null) _filterButton(layout, filterCount),
        _sortButton(layout),
        if (!tv) menu,
      ],
    );
    return Padding(
      padding: tv
          ? const EdgeInsets.only(top: 18)
          : const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: tv
          ? controls
          : Align(alignment: AlignmentDirectional.centerStart, child: controls),
    );
  }

  Widget _mobileTitle(_BrowseLayout layout) {
    const diameter = GlassNavigationButton.diameter;
    return Padding(
      padding: EdgeInsetsDirectional.fromSTEB(
        layout.canPop ? 14 + diameter + 12 : 14,
        layout.topInset + 6,
        14 + diameter + 12 + (layout.canExport ? diameter + 8 : 0),
        6,
      ),
      child: Container(
        constraints: const BoxConstraints(minHeight: diameter),
        alignment: AlignmentDirectional.centerStart,
        child: GlassHeaderTitle(widget.title),
      ),
    );
  }

  Widget _tvTitle(Widget? count) => Row(
    spacing: 20,
    children: [
      Expanded(
        child: Semantics(
          header: true,
          child: Text(
            widget.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.headlineLarge,
          ),
        ),
      ),
      ?count,
    ],
  );

  Widget _header(_BrowseLayout layout, int filterCount) {
    final tv = layout.tv;
    final total = facetMode ? null : pager?.total;
    final count = total == null
        ? null
        : Text(
            context.tr('{0} 项', [total]),
            style: tv
                ? Theme.of(context).textTheme.titleMedium
                      ?.copyWith(color: secondaryText(context))
                : TextStyle(color: secondaryText(context), fontSize: 12),
          );
    final showSearch =
        facetMode && facetError == null && (!facetLoading || facets != null);
    final content = Column(
      crossAxisAlignment: tv
          ? CrossAxisAlignment.start
          : CrossAxisAlignment.center,
      children: [
        if (tv) _tvTitle(count) else _mobileTitle(layout),
        if (layout.showTools) _tools(layout, filterCount),
        if (!tv && count != null)
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(22, 8, 22, 8),
              child: count,
            ),
          ),
        if (showSearch) ...[
          Padding(
            padding: tv
                ? const EdgeInsets.only(top: 16)
                : const EdgeInsets.fromLTRB(18, 0, 18, 14),
            child: _filterSearchField(
              context,
              key: ValueKey(view),
              controller: facetSearch,
              label: context.tr('搜索类型或标签'),
              onChanged: (_) => setState(() {}),
            ),
          ),
          if (facetLoading) const LinearProgressIndicator(),
        ],
      ],
    );
    if (tv) {
      return SliverToBoxAdapter(
        child: Padding(
          padding: EdgeInsets.fromLTRB(layout.inset, 16, layout.inset, 4),
          child: content,
        ),
      );
    }
    return FadingHeaderSliver(
      fadeDistance: layout.topInset + GlassNavigationButton.diameter + 12,
      child: content,
    );
  }

  Widget _navigation(_BrowseLayout layout) {
    final navigation = Row(
      children: [
        if (!layout.tv && layout.canPop) const GlassBackButton(),
        const Spacer(),
        if (layout.canExport) ...[
          GlassNavigationButton(
            child: PopupMenuButton<String>(
              popUpAnimationStyle: TvMode.animationStyleOf(context),
              iconColor: glassControlForeground(Theme.of(context).colorScheme),
              tooltip: context.tr('更多操作'),
              icon: const Icon(CupertinoIcons.ellipsis),
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: 'export',
                  child: Text(context.tr('导出海报长图')),
                ),
              ],
              onSelected: (_) => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => LibraryPosterExportPage(
                    server: widget.server,
                    library: widget.container!,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
        ],
        GlassNavigationButton(
          child: IconButton(
            autofocus: layout.tv && !layout.focusTools,
            tooltip: context.tr('刷新'),
            onPressed: facetLoading || pager?.refreshing == true
                ? null
                : refresh,
            icon: const Icon(CupertinoIcons.arrow_clockwise),
          ),
        ),
      ],
    );
    if (layout.tv) {
      return Padding(
        padding: EdgeInsets.fromLTRB(layout.inset, 14, layout.inset, 0),
        child: navigation,
      );
    }
    return PositionedDirectional(
      start: 14,
      end: 14,
      top: layout.topInset + 6,
      child: liquid.GlassBackdropGroup(
        enabled:
            layout.canPop &&
            !TvMode.usesLightweightRendering(context) &&
            Theme.of(context).platform == TargetPlatform.android,
        child: navigation,
      ),
    );
  }

  Widget _filterBar(List<String> summary) => SafeArea(
    top: false,
    left: false,
    right: false,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
      child: Glass(
        effect: GlassEffect.scrollOverlay,
        padding: const EdgeInsetsDirectional.only(start: 12, end: 4),
        child: Row(
          children: [
            Text(
              '${summary.length}',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Builder(
                builder: (trigger) => TextButton(
                  style: TextButton.styleFrom(
                    alignment: AlignmentDirectional.centerStart,
                  ),
                  onPressed: widget.container == null
                      ? null
                      : () => selectFilters(trigger),
                  child: Text(
                    summary.join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodyMedium
                        ?.copyWith(color: secondaryText(context)),
                  ),
                ),
              ),
            ),
            IconButton(
              tooltip: context.tr('清除筛选'),
              icon: const Icon(CupertinoIcons.clear_circled),
              onPressed: () => _applyFilters({}),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _topShade(double height) {
    final surface = Theme.of(context).colorScheme.surface;
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      height: height,
      child: IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                surface.withValues(alpha: .85),
                surface.withValues(alpha: .65),
                surface.withValues(alpha: 0),
              ],
              stops: const [0, .55, 1],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    AppScope.select(context, (s) => favorites ? s.favoriteRevision : 0);
    final layout = _BrowseLayout(context, widget);
    final summary = [
      for (final key in _categories.keys) ..._selectedValues(filters, key),
      if (favorites) context.tr('仅看收藏'),
    ];
    final header = _header(layout, summary.length);
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Ambient(
        image: widget.backdrop,
        child: SafeArea(
          top: layout.tv || !widget.isLatest,
          bottom: false,
          child: Stack(
            key: _gridViewport,
            fit: StackFit.expand,
            children: [
              Column(
                children: [
                  if (layout.tv) _navigation(layout),
                  Expanded(child: _viewport(layout, header)),
                  if (summary.isNotEmpty) _filterBar(summary),
                ],
              ),
              if (!layout.tv && layout.topInset > 0) _topShade(layout.topInset),
              if (!layout.tv) _navigation(layout),
            ],
          ),
        ),
      ),
    );
  }
}

class PagerFooter extends StatelessWidget {
  final MediaPager pager;
  const PagerFooter({super.key, required this.pager});
  @override
  Widget build(BuildContext context) => pager.refreshing
      ? const SizedBox.shrink()
      : Padding(
          padding: const EdgeInsets.all(14),
          child: Center(
            child: pager.loading
                ? const SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : pager.complete
                ? const SizedBox.shrink()
                : TextButton(
                    onPressed: pager.active ? pager.load : null,
                    child: Text(
                      pager.error != null
                          ? context.tr('{0} · 重试', [
                              readableError(pager.error!, context.strings),
                            ])
                          : context.tr('加载更多'),
                    ),
                  ),
          ),
        );
}
