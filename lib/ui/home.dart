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
  int? _historyRevision, _favoriteRevision, _traktRevision;
  @override
  bool get pageEnabled => widget.active;
  List<MediaItem> get libraries => controller?.libraries ?? [];
  Map<String, MediaPager> get rows => controller?.rows ?? {};
  bool get loading => controller?.loading ?? false;
  Object? get error => controller?.error;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final server = widget.server;
    if (server == null) return;
    final app = AppScope.select(
      context,
      (s) => (
        s.active,
        s.historyRevision(server),
        s.favoriteRevision,
        s.trakt.revision,
      ),
    )!;
    final revision = app.historyRevision(server);
    final changed =
        _historyRevision != revision || _traktRevision != app.trakt.revision;
    _traktRevision = app.trakt.revision;
    _historyRevision = revision;
    final favoritesChanged = _favoriteRevision != app.favoriteRevision;
    _favoriteRevision = app.favoriteRevision;
    if (controller != null) {
      final favorites = rows[HomeController.favorites];
      if (favoritesChanged && app.active == server && favorites != null) {
        final count = favorites.items.length;
        favorites.removeWhere((item) => !app.current(server, item).favorite);
        if (favorites.items.length == count ||
            (favorites.items.isEmpty && !favorites.complete)) {
          if (favorites.refreshing) favorites.cancel();
          unawaited(favorites.load(refresh: true));
        }
      }
      if (changed && app.active == server) {
        for (final key in ['resume', 'next']) {
          final pager = rows[key];
          if (pager == null) continue;
          if (pager.refreshing) pager.cancel();
          unawaited(pager.load(refresh: true));
        }
      }
      return;
    }
    final preload = widget.topShelf != null && !isPageActive;
    final home = controller = HomeController(
      app.api(server),
      resume: (offset, scope) => app.resumePage(server, offset, scope),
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
  Future<void> load() => controller?.refresh() ?? Future.value();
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
    final app = AppScope.select(
      context,
      (s) => (
        s.active,
        s.revision,
        s.favoriteRevision,
        s.historyRevision(server),
        s.flag('showPreviewImage'),
      ),
    )!;
    final api = app.api(server);
    final heroes = controller?.heroes ?? <MediaItem>[];
    final hero = controller?.hero;
    if (controller != null && !loading && error == null) {
      widget.topShelf?.publish(api, heroes, context.strings);
    }
    final tv = TvMode.of(context);
    final sections =
        controller?.sections.where((entry) => entry.key != 'resume').toList() ??
        [];
    final actions = <Widget>[
      if (!tv) ...[
        Builder(
          builder: (trigger) => IconButton(
            tooltip: context.tr('选择服务器'),
            onPressed: () => sheet(
              trigger,
              SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SheetHeader(context.tr('切换服务器')),
                    ...app.servers.map(
                      (s) => ListTile(
                        leading: ServerIcon(s.protocol),
                        title: Text(s.name),
                        subtitle: Text(serverSubtitle(context, s)),
                        trailing: s.id == server.id
                            ? const Icon(CupertinoIcons.checkmark)
                            : null,
                        onTap: () async {
                          Navigator.pop(context);
                          try {
                            await selectSavedServer(context, app, s);
                          } on PersistenceError {
                            // The app displays the storage error.
                          }
                        },
                      ),
                    ),
                    const SizedBox(height: 18),
                  ],
                ),
              ),
            ),
            icon: const Icon(CupertinoIcons.square_stack_3d_up),
          ),
        ),
        IconButton(
          tooltip: context.tr('搜索'),
          onPressed: widget.search,
          icon: const Icon(CupertinoIcons.search),
        ),
      ],
    ];
    final home = Ambient(
      contentBackground: true,
      image: hero == null ? null : api.artwork(hero, 'Backdrop', 480),
      child: RefreshIndicator(
        onRefresh: load,
        child: CustomScrollView(
          key: PageStorageKey('home/${server.id}'),
          scrollCacheExtent: tv ? const ScrollCacheExtent.viewport(.75) : null,
          slivers: [
            SliverToBoxAdapter(
              child: tv
                  ? Padding(
                      padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                      child: Text(
                        server.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(color: secondaryText(context)),
                      ),
                    )
                  : PageTitle(
                      context.tr('现在，开始放映'),
                      subtitle: server.name,
                      actions: actions,
                    ),
            ),
            if (error != null)
              SliverToBoxAdapter(
                child: FeedbackPane(
                  title: context.tr('媒体库加载失败'),
                  message: readableError(error!, context.strings),
                  retry: load,
                ),
              ),
            if (loading && libraries.isEmpty)
              const SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.all(60),
                  child: Center(child: CircularProgressIndicator()),
                ),
              ),
            if (heroes.isNotEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                  child: HeroCarousel(
                    server: server,
                    items: heroes,
                    active: isPageActive,
                    onChanged: controller!.selectHero,
                  ),
                ),
              ),
            if (rows['resume'] case final resume?)
              SliverToBoxAdapter(
                child: MediaSection(
                  key: ValueKey(resume),
                  active: isPageActive,
                  server: server,
                  title: context.tr('继续观看'),
                  pager: resume,
                  landscape: true,
                ),
              ),
            if (libraries.isNotEmpty)
              SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: EdgeInsets.fromLTRB(20, 0, 20, 12),
                      child: Text(
                        context.tr('我的媒体'),
                        style: tv
                            ? Theme.of(context).textTheme.headlineSmall
                            : const TextStyle(
                                fontSize: 19,
                                fontWeight: FontWeight.w600,
                              ),
                      ),
                    ),
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final width = tv
                            ? _tvShelfCardWidth(constraints.maxWidth)
                            : 188.0;
                        return SizedBox(
                          height: tv
                              ? width * 9 / 16 + _tvShelfFocusGutter * 2
                              : 116,
                          child: ListView.separated(
                            scrollCacheExtent: tv
                                ? const ScrollCacheExtent.viewport(.5)
                                : null,
                            padding: EdgeInsets.symmetric(
                              horizontal: 20,
                              vertical: tv ? _tvShelfFocusGutter : 0,
                            ),
                            scrollDirection: Axis.horizontal,
                            itemCount: libraries.length,
                            separatorBuilder: (_, _) =>
                                SizedBox(width: tv ? _tvShelfGap : 12),
                            itemBuilder: (context, i) {
                              final lib = libraries[i];
                              final image = app.flag('showPreviewImage')
                                  ? api.artwork(lib)
                                  : null;
                              return LibraryTile(
                                width: width,
                                server: server,
                                library: lib,
                                items: rows[lib.id]?.items ?? const [],
                                cover: image,
                                onTap: () => openMedia(
                                  context,
                                  server,
                                  lib,
                                  libraryRoot: true,
                                ),
                              );
                            },
                          ),
                        );
                      },
                    ),
                    const SizedBox(height: 24),
                  ],
                ),
              ),
            if (sections.isNotEmpty)
              SliverList.builder(
                itemCount: sections.length,
                findChildIndexCallback: (key) {
                  final index = sections.indexWhere(
                    (entry) => ValueKey(entry.key) == key,
                  );
                  return index < 0 ? null : index;
                },
                itemBuilder: (context, index) {
                  final entry = sections[index];
                  return MediaSection(
                    key: ValueKey(entry.key),
                    isLatest: entry.key != 'next',
                    isFavorites: entry.key == HomeController.favorites,
                    active: isPageActive,
                    server: server,
                    title: entry.key == HomeController.favorites
                        ? 'Favourite'
                        : entry.key == 'next'
                        ? context.tr('接下来')
                        : context.tr('最新{0}', [
                            libraries
                                    .where((l) => l.id == entry.key)
                                    .firstOrNull
                                    ?.localizedName(context.strings) ??
                                '',
                          ]),
                    pager: entry.value,
                    landscape: entry.key == 'next',
                  );
                },
              ),
            if (!loading && error == null && libraries.isEmpty)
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
}

const _tvShelfGap = 20.0;
const _tvShelfFocusGutter = 10.0;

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
    final tv = TvMode.of(context);
    final cardWidth = tv
        ? _tvShelfCardWidth(constraints.maxWidth, portrait: !widget.landscape)
        : widget.landscape
        ? 235.0
        : 130.0;
    if (!pager.loading && pager.error == null && pager.items.isEmpty) {
      return const SizedBox.shrink();
    }
    void openSection() => Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => BrowsePage(
          server: widget.server,
          title: widget.title,
          isLatest: widget.isLatest,
          params: widget.isFavorites
              ? const {'Filters': 'IsFavorite'}
              : const {},
          fetch: pager.fetch,
          pageSize: pager.batchSize,
        ),
      ),
    );

    return Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (tv)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Semantics(
                header: true,
                child: TextButton(
                  onPressed: openSection,
                  style: TextButton.styleFrom(
                    foregroundColor: Theme.of(context).colorScheme.onSurface,
                    textStyle: Theme.of(context).textTheme.headlineSmall,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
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
            )
          else
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.title,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: openSection,
                    child: Text(
                      context.tr('查看全部'),
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                ],
              ),
            ),
          if (pager.items.isEmpty)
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
            )
          else
            SizedBox(
              height:
                  mediaCardExtent(
                    context,
                    cardWidth,
                    landscape: widget.landscape,
                  ) +
                  (tv ? _tvShelfFocusGutter : 0),
              child: ListView.separated(
                key: PageStorageKey(widget.pager),
                scrollCacheExtent: tv
                    ? const ScrollCacheExtent.viewport(.5)
                    : null,
                controller: scroll,
                padding: EdgeInsets.fromLTRB(
                  20,
                  tv ? _tvShelfFocusGutter : 0,
                  20,
                  0,
                ),
                scrollDirection: Axis.horizontal,
                itemCount:
                    pager.items.length +
                    (pager.complete || pager.refreshing ? 0 : 1),
                separatorBuilder: (_, _) =>
                    SizedBox(width: tv ? _tvShelfGap : 13),
                itemBuilder: (context, i) => i == pager.items.length
                    ? SizedBox(width: 130, child: PagerFooter(pager: pager))
                    : SizedBox(
                        width: cardWidth,
                        child: MediaCard(
                          server: widget.server,
                          item: pager.items[i],
                          tvLongPress: widget.isFavorites,
                          landscape: widget.landscape,
                          onTap: () =>
                              openMedia(context, widget.server, pager.items[i]),
                          onLongPress: () => mediaActions(
                            context,
                            widget.server,
                            pager.items[i],
                            fromFavorites: widget.isFavorites,
                          ),
                        ),
                      ),
              ),
            ),
        ],
      ),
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
    final seen = <String>{};
    final posters = preview
        ? items
              .map((item) => app.api(server).artwork(item))
              .nonNulls
              .where(seen.add)
              .take(4)
              .toList()
        : <String>[];
    final hasImageBackdrop = useServerCover || posters.isNotEmpty;
    final fallback = DecoratedBox(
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
          ? LibraryCoverCollage(
              posters: posters,
              fit: app.flag('thumbnailFill') ? BoxFit.cover : BoxFit.contain,
            )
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
    return Semantics(
      button: true,
      label: library.localizedName(context.strings),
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
                  MediaArtworkFrame(
                    radius: 22,
                    child: useServerCover
                        ? Artwork(
                            url: cover,
                            fit: app.flag('thumbnailFill')
                                ? BoxFit.cover
                                : BoxFit.contain,
                            fallback: fallback,
                          )
                        : fallback,
                  ),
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
                      library.localizedName(context.strings),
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
}
