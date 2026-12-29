import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/strings.dart';
import '../core/api.dart';
import '../core/models.dart';
import '../core/state.dart';
import '../core/pagination.dart';
import '../core/home_controller.dart';
import '../core/top_shelf.dart';
import 'page_visibility.dart';
import 'page_control.dart';
import 'library_cover_collage.dart';
import 'media_artwork_frame.dart';
import 'browse.dart';
import 'components.dart';
import 'theme.dart';
import 'tv_mode.dart';
import 'servers.dart';
import 'disconnected_page.dart';

part 'home_hero_carousel.dart';

class HomePage extends StatefulWidget {
  final Server? server;
  final bool active;
  final VoidCallback search;
  final double bottomInset;
  final TopShelfPublisher? topShelf;
  const HomePage({
    super.key,
    this.bottomInset = 0,
    this.server,
    required this.search,
    this.active = true,
    this.topShelf,
  });
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with PageVisibility<HomePage> {
  HomeController? controller;
  (int, int)? _progressRevision;
  int? _favoriteRevision;

  @override
  bool get pageEnabled => widget.active;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncHome();
  }

  @override
  void didUpdateWidget(HomePage oldWidget) {
    final changed = oldWidget.server != widget.server;
    if (changed) {
      controller?.dispose();
      controller = null;
    }
    super.didUpdateWidget(oldWidget);
    if (changed) _syncHome();
  }

  static PageFetcher _resumeFetcher(AppState app, Server server) =>
      (offset, scope) => app.resumePage(server, offset, scope);

  void _syncHome() {
    final server = widget.server;
    if (server == null) return;
    final app = AppScope.read(context);
    final progress = (app.historyRevision(server), app.trakt.revision);
    final progressChanged = _progressRevision != progress;
    final favoritesChanged = _favoriteRevision != app.favoriteRevision;
    _progressRevision = progress;
    _favoriteRevision = app.favoriteRevision;
    if (controller case final home?) {
      if (app.active != server) return;
      if (favoritesChanged) {
        home.refreshFavorites((item) => app.current(server, item).favorite);
      }
      if (progressChanged) home.refreshProgress();
      return;
    }

    final preload = widget.topShelf != null && !isPageActive;
    final home = controller = HomeController(
      app.api(server),
      resume: _resumeFetcher(app, server),
      active: isPageActive || preload,
    )..addListener(update);
    unawaited(
      home.refresh().whenComplete(() {
        if (preload && mounted) home.setActive(isPageActive);
      }),
    );
  }

  @override
  void visibilityChanged(bool active) => controller?.setActive(active);

  void update() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final server = widget.server;
    if (server == null) {
      return DisconnectedPage(
        tab: DisconnectedTab.home,
        bottomInset: widget.bottomInset,
        onAdd: ServerForm.show,
      );
    }
    // AppScope keeps the selections from the latest build. Include Trakt even
    // on carousel or pager rebuilds that skip didChangeDependencies.
    final app = AppScope.select(
      context,
      (s) => (
        s.active,
        s.revision,
        s.favoriteRevision,
        s.historyRevision(server),
        s.trakt.revision,
        s.flag('showPreviewImage'),
      ),
    )!;
    final api = app.api(server);
    final data = controller!;
    final ready = !data.loading && data.error == null;
    final heroes = data.heroes;
    final hero = data.hero;
    if (ready) widget.topShelf?.publish(api, heroes, context.strings);
    final tv = TvMode.of(context);
    final home = Ambient(
      contentBackground: true,
      image: hero == null ? null : api.artwork(hero, 'Backdrop', 480),
      child: RefreshIndicator(
        onRefresh: data.refresh,
        child: CustomScrollView(
          key: PageStorageKey('home/${server.id}'),
          scrollCacheExtent: tv ? const ScrollCacheExtent.viewport(.75) : null,
          slivers: [
            SliverToBoxAdapter(child: _header(server, app, tv)),
            if (data.error case final error?)
              SliverToBoxAdapter(
                child: FeedbackPane(
                  title: context.tr('媒体库加载失败'),
                  message: readableError(error, context.strings),
                  retry: data.refresh,
                ),
              ),
            if (data.loading && data.libraries.isEmpty)
              const SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.all(60),
                  child: Center(child: CircularProgressIndicator()),
                ),
              ),
            if (heroes.isNotEmpty)
              SliverToBoxAdapter(
                key: ObjectKey(data),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                  child: HeroCarousel(
                    server: server,
                    items: heroes,
                    active: isPageActive,
                    onChanged: data.selectHero,
                  ),
                ),
              ),
            if (data.resumePager case final resume?)
              SliverToBoxAdapter(
                child: _section(context, server, HomeFeed.resume, resume),
              ),
            if (data.libraries.isNotEmpty)
              SliverToBoxAdapter(
                child: _libraryShelf(
                  server,
                  data,
                  tv,
                  app.flag('showPreviewImage') ? api : null,
                ),
              ),
            if (data.shelves.isNotEmpty) _shelves(server, data),
            if (ready && data.libraries.isEmpty)
              SliverToBoxAdapter(
                child: FeedbackPane(
                  title: context.tr('还没有媒体库'),
                  message: context.tr('请先在服务器中添加媒体库，并授予当前账号访问权限。'),
                ),
              ),
            SliverToBoxAdapter(
              child: SizedBox(height: widget.bottomInset + 12),
            ),
          ],
        ),
      ),
    );
    if (Theme.of(context).platform != TargetPlatform.android) return home;
    return NotificationListener<OverscrollIndicatorNotification>(
      onNotification: (notification) {
        // RefreshIndicator owns the top pull. A second, stretched rendering
        // pass moves the poster relative to the lenses' screen-space samples.
        if (notification.depth == 0 && notification.leading) {
          notification.disallowIndicator();
        }
        return false;
      },
      child: home,
    );
  }

  Widget _header(Server server, AppState app, bool tv) {
    if (tv) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
        child: Text(
          server.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.titleMedium
              ?.copyWith(color: secondaryText(context)),
        ),
      );
    }
    return PageTitle(
      context.tr('现在，开始放映'),
      subtitle: server.name,
      actions: [
        Builder(
          builder: (trigger) => IconButton(
            tooltip: context.tr('选择服务器'),
            onPressed: () => _chooseServer(trigger, app, server),
            icon: const Icon(CupertinoIcons.square_stack_3d_up),
          ),
        ),
        IconButton(
          tooltip: context.tr('搜索'),
          onPressed: widget.search,
          icon: const Icon(CupertinoIcons.search),
        ),
      ],
    );
  }

  Future<void> _chooseServer(
    BuildContext trigger,
    AppState app,
    Server current,
  ) async {
    final selected = await sheet<Server>(
      trigger,
      SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SheetHeader(context.tr('切换服务器')),
            for (final server in app.servers)
              ListTile(
                leading: ServerIcon(server.protocol),
                title: Text(server.name),
                subtitle: Text(serverSubtitle(context, server)),
                trailing: server.id == current.id
                    ? const Icon(CupertinoIcons.checkmark)
                    : null,
                onTap: () => Navigator.pop(context, server),
              ),
            const SizedBox(height: 18),
          ],
        ),
      ),
    );
    if (!mounted || selected == null) return;
    try {
      await selectSavedServer(context, app, selected);
    } on PersistenceError {
      // The app displays the storage error.
    }
  }

  Widget _shelves(Server server, HomeController data) {
    final shelves = data.shelves;
    return SliverList.builder(
      itemCount: shelves.length,
      findChildIndexCallback: (key) =>
          key is ValueKey<String> ? data.shelfIndex(key.value) : null,
      itemBuilder: (context, index) {
        final section = shelves[index];
        return _section(context, server, section, data.rows[section.key]!);
      },
    );
  }

  Widget _section(
    BuildContext context,
    Server server,
    HomeSection section,
    MediaPager pager,
  ) {
    final progress = section == HomeFeed.resume || section == HomeFeed.next;
    final title = switch (section) {
      HomeFeed.resume => context.tr('继续观看'),
      HomeFeed.next => context.tr('接下来'),
      HomeFeed.favorites => 'Favourite',
      LatestInLibrary(:final library) => context.tr('最新{0}', [
        library.localizedName(context.strings),
      ]),
    };
    return MediaSection(
      key: section == HomeFeed.resume ? ValueKey(pager) : ValueKey(section.key),
      active: isPageActive,
      server: server,
      title: title,
      pager: pager,
      landscape: progress,
      isLatest: !progress,
      isFavorites: section == HomeFeed.favorites,
    );
  }

  Widget _libraryShelf(
    Server server,
    HomeController data,
    bool tv,
    MediaApi? coverApi,
  ) {
    final libraries = data.libraries;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
          child: Text(
            context.tr('我的媒体'),
            style: tv
                ? Theme.of(context).textTheme.headlineSmall
                : const TextStyle(fontSize: 19, fontWeight: FontWeight.w600),
          ),
        ),
        LayoutBuilder(
          builder: (context, constraints) {
            final width = tv ? _tvShelfCardWidth(constraints.maxWidth) : 188.0;
            return _horizontalShelf(
              tv: tv,
              libraryTiles: true,
              cardHeight: tv ? width * 9 / 16 : 116,
              itemCount: libraries.length,
              itemBuilder: (context, index) {
                final library = libraries[index];
                return LibraryTile(
                  width: width,
                  server: server,
                  library: library,
                  items: data.rows[library.id]?.items ?? const [],
                  cover: coverApi?.artwork(library),
                  onTap: () =>
                      openMedia(context, server, library, libraryRoot: true),
                );
              },
            );
          },
        ),
        const SizedBox(height: 24),
      ],
    );
  }
}

const _tvShelfGap = 20.0;
const _tvShelfFocusGutter = 10.0;

Widget _horizontalShelf({
  required bool tv,
  required double cardHeight,
  required int itemCount,
  required IndexedWidgetBuilder itemBuilder,
  bool libraryTiles = false,
  Key? storageKey,
  ScrollController? controller,
}) {
  final gutter = tv ? _tvShelfFocusGutter : 0.0;
  final padding = EdgeInsets.fromLTRB(
    20,
    gutter,
    20,
    libraryTiles ? gutter : 0,
  );
  final gap = tv ? _tvShelfGap : (libraryTiles ? 12.0 : 13.0);
  return SizedBox(
    height: cardHeight + padding.vertical,
    child: ListView.separated(
      key: storageKey,
      controller: controller,
      scrollCacheExtent: tv ? const ScrollCacheExtent.viewport(.5) : null,
      padding: padding,
      scrollDirection: Axis.horizontal,
      itemCount: itemCount,
      separatorBuilder: (_, _) => SizedBox(width: gap),
      itemBuilder: itemBuilder,
    ),
  );
}

// Four landscape cards across a standard TV content pane, after the rail.
double _tvShelfCardWidth(double viewport, {bool portrait = false}) {
  final usable = viewport - 40;
  final columns = (usable / (portrait ? 145 : 190)).floor().clamp(
    1,
    portrait ? 6 : 4,
  );
  return (usable - (columns - 1) * _tvShelfGap) / columns;
}

class MediaSection extends StatefulWidget {
  final Server server;
  final String title;
  final MediaPager pager;
  final bool landscape, active, isLatest, isFavorites;
  const MediaSection({
    super.key,
    required this.server,
    required this.title,
    required this.pager,
    this.landscape = false,
    this.active = true,
    this.isLatest = false,
    this.isFavorites = false,
  });
  @override
  State<MediaSection> createState() => _MediaSectionState();
}

class _MediaSectionState extends State<MediaSection> {
  // A lazy row can be rebuilt with the same pager. Keep its offset without
  // letting the route's PageStorage bucket retain the pager and its media.
  static final _scrollKeys = Expando<PageStorageKey<Object>>();
  final scroll = ScrollController();
  @override
  void initState() {
    super.initState();
    scroll.addListener(() {
      if (widget.active &&
          scroll.position.extentAfter < 350 &&
          widget.pager.error == null &&
          (ModalRoute.of(context)?.isCurrent ?? true)) {
        widget.pager.load();
      }
    });
  }

  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.pager,
    builder: (context, _) => LayoutBuilder(builder: _section),
  );

  Widget _section(BuildContext context, BoxConstraints constraints) {
    final pager = widget.pager;
    // A filtered batch may have no cards yet. Keep the heading so the
    // browse page can load the next batch on demand.
    if (!pager.loading && pager.complete && pager.items.isEmpty) {
      return const SizedBox.shrink();
    }
    final tv = TvMode.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _heading(context, tv),
          if (pager.items.isNotEmpty)
            _cards(context, tv, constraints.maxWidth)
          else if (pager.loading || pager.error != null)
            SizedBox(
              height: 100,
              child: Center(
                child: pager.error == null
                    ? const CircularProgressIndicator(strokeWidth: 2)
                    : TextButton(
                        onPressed: () => pager.load(),
                        child: Text(context.tr('加载失败，点此重试')),
                      ),
              ),
            ),
        ],
      ),
    );
  }

  void _openSection() {
    final pager = widget.pager;
    final page = BrowsePage(
      server: widget.server,
      title: widget.title,
      isLatest: widget.isLatest,
      params: widget.isFavorites ? const {'Filters': 'IsFavorite'} : const {},
      fetch: pager.fetch,
      pageSize: pager.batchSize,
    );
    Navigator.push(context, MaterialPageRoute(builder: (_) => page));
  }

  Widget _heading(BuildContext context, bool tv) {
    if (tv) {
      final theme = Theme.of(context);
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20),
        child: Semantics(
          header: true,
          child: TextButton(
            onPressed: _openSection,
            style: TextButton.styleFrom(
              foregroundColor: theme.colorScheme.onSurface,
              textStyle: theme.textTheme.headlineSmall,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    widget.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 6),
                const Icon(Icons.chevron_right),
              ],
            ),
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              widget.title,
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
            ),
          ),
          TextButton(
            onPressed: _openSection,
            child: Text(
              context.tr('查看全部'),
              style: const TextStyle(fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }

  Widget _cards(BuildContext context, bool tv, double viewport) {
    final pager = widget.pager;
    final items = pager.items;
    final width = tv
        ? _tvShelfCardWidth(viewport, portrait: !widget.landscape)
        : (widget.landscape ? 235.0 : 130.0);
    return _horizontalShelf(
      tv: tv,
      storageKey: _scrollKeys[pager] ??= PageStorageKey(Object()),
      controller: scroll,
      cardHeight: mediaCardExtent(context, width, landscape: widget.landscape),
      itemCount: items.length + (pager.complete || pager.refreshing ? 0 : 1),
      itemBuilder: (context, index) {
        if (index == items.length) {
          return SizedBox(width: 130, child: PagerFooter(pager: pager));
        }
        final item = items[index];
        return SizedBox(
          width: width,
          child: MediaCard(
            server: widget.server,
            item: item,
            tvLongPress: widget.isFavorites,
            landscape: widget.landscape,
            onTap: () => openMedia(context, widget.server, item),
            onLongPress: () => mediaActions(
              context,
              widget.server,
              item,
              fromFavorites: widget.isFavorites,
            ),
          ),
        );
      },
    );
  }
}

class LibraryTile extends StatelessWidget {
  final Server server;
  final MediaItem library;
  final List<MediaItem> items;
  final String? cover;
  final double width;
  final VoidCallback onTap;
  const LibraryTile({
    super.key,
    required this.server,
    this.width = 188,
    required this.library,
    required this.items,
    required this.cover,
    required this.onTap,
  });
  @override
  Widget build(BuildContext context) {
    final app = AppScope.select(
      context,
      (s) => (
        s.flag('showPreviewImage'),
        s.libraryCoverSource,
        s.flag('thumbnailFill'),
      ),
    )!;
    final preview = app.flag('showPreviewImage');
    final useServerCover =
        preview && app.libraryCoverSource == 'server' && cover != null;
    final name = library.localizedName(context.strings);
    final fit = app.flag('thumbnailFill') ? BoxFit.cover : BoxFit.contain;
    final seen = <String>{};
    final posters = preview
        ? items
              .map(app.api(server).artwork)
              .nonNulls
              .where(seen.add)
              .take(4)
              .toList()
        : const <String>[];
    final hasImageBackdrop = useServerCover || posters.isNotEmpty;
    final fallback = _fallback(context, posters, fit);
    final artwork = useServerCover
        ? Artwork(url: cover, fit: fit, fallback: fallback)
        : fallback;
    return Semantics(
      button: true,
      label: name,
      excludeSemantics: true,
      onTap: onTap,
      child: PressableCard(
        onTap: onTap,
        showTvFocus: false,
        child: SizedBox(
          width: width,
          child: TvFocusArtwork(
            radius: 22,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(22),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  MediaArtworkFrame(radius: 22, child: artwork),
                  if (hasImageBackdrop)
                    const DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Colors.transparent, Colors.black87],
                        ),
                      ),
                    ),
                  PositionedDirectional(
                    start: 14,
                    end: 14,
                    bottom: 10,
                    child: Text(
                      name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: hasImageBackdrop
                            ? Colors.white
                            : Theme.of(context).colorScheme.onSurface,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        height: 1.2,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _fallback(BuildContext context, List<String> posters, BoxFit fit) =>
      DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: isDark(context)
                ? const [Color(0xff24364f), Color(0xff35283d)]
                : const [Color(0xffe3edfa), Color(0xfff4e9f6)],
          ),
        ),
        child: posters.isNotEmpty
            ? LibraryCoverCollage(posters: posters, fit: fit)
            : Align(
                alignment: Alignment.topLeft,
                child: Padding(
                  padding: const EdgeInsets.only(left: 14, top: 16),
                  child: Icon(
                    library.collectionType == 'tvshows'
                        ? CupertinoIcons.tv
                        : CupertinoIcons.film,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ),
              ),
      );
}
