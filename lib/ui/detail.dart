import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as liquid;

import '../l10n/strings.dart';
import '../core/api.dart';
import '../core/badge_pack.dart';
import 'source_badge.dart';
import '../core/models.dart';
import '../core/pagination.dart';
import '../core/presentation.dart';
import '../player/player_page.dart';
import '../sync/trakt_coordinator.dart';
import 'browse.dart';
import 'detail_episodes.dart';
import 'page_visibility.dart';
import 'components.dart';
import 'theme.dart';
import 'trakt_resume.dart';
import 'tv_mode.dart';

part 'detail_episode_shelf.dart';
part 'detail_layout.dart';
part 'detail_people.dart';
part 'detail_source_information.dart';
part 'detail_sources.dart';

class DetailPage extends StatefulWidget {
  final Server server;
  final MediaItem initial;
  const DetailPage({super.key, required this.server, required this.initial});
  @override
  State<DetailPage> createState() => _DetailPageState();
}

class _DetailPageState extends State<DetailPage>
    with PageVisibility<DetailPage> {
  final _scroll = ScrollController();
  final _playFocus = FocusNode(debugLabel: 'Detail play');
  final _restartFocus = FocusNode(debugLabel: 'Detail restart');
  late MediaItem media = widget.initial;
  RequestScope scope = RequestScope();
  bool detailsPending = false, similarPending = false;
  RequestScope? favoriteRequest;
  DetailEpisodes? _episodes;
  bool initialized = false, loading = true, overviewExpanded = false;
  Object? error, similarError;
  List<MediaItem> similar = [];
  String? sourceId;
  bool _preparing = false;

  @override
  void visibilityChanged(bool active) {
    if (!active) {
      scope.cancel();
      _episodes?.pause();
      return;
    }
    if (!initialized || detailsPending) {
      initialized = true;
      load();
    } else {
      scope = RequestScope();
      _episodes?.resume();
      if (similarPending) loadSimilar();
    }
  }

  Future<void> load() async {
    scope.cancel();
    final work = scope = RequestScope();
    detailsPending = true;
    setState(() {
      loading = true;
      error = null;
    });
    final app = AppScope.read(context);
    final api = app.api(widget.server);
    try {
      final item = await api.item(media.id, work);
      if (!mounted || work.cancelled) return;
      if (!item.isSeries && app.trakt.appliesTo(widget.server)) {
        unawaited(
          app.trakt.preload(widget.server, work).onError<Cancelled>((_, _) {}),
        );
      }
      setState(() {
        media = item;
        loading = false;
        if (!item.sources.any((s) => s['Id'] == sourceId)) {
          sourceId = item.sources.firstOrNull?['Id'];
        }
      });
      if (item.isSeries) {
        final result = await api.seasons(item.id, work);
        work.check();
        if (!mounted || app.active != widget.server) return;
        _episodes?.dispose();
        final episodes = result.items.isEmpty
            ? null
            : DetailEpisodes(app, widget.server, item.id, result.items);
        episodes
          ?..load()
          ..addListener(_episodesChanged);
        setState(() => _episodes = episodes);
      }
    } catch (e) {
      if (mounted && !work.cancelled) {
        setState(() {
          error = e;
          loading = false;
        });
      }
    }
    if (work.cancelled || !mounted) return;
    detailsPending = false;
    await loadSimilar();
  }

  Future<void> loadSimilar() async {
    final api = AppScope.read(context).api(widget.server);
    final work = scope;
    similarPending = true;
    try {
      final result = await api.similar(media.id, work, limit: 12);
      work.check();
      if (mounted) {
        setState(() {
          similar = result.items;
          similarError = null;
        });
      }
    } catch (e) {
      if (mounted && !work.cancelled) setState(() => similarError = e);
    } finally {
      if (!work.cancelled) similarPending = false;
    }
  }

  void _episodesChanged() => setState(() {});

  ({String label, String semantics}) _playLabel(
    BuildContext context,
    MediaItem? target,
    bool resume,
  ) {
    final play = context.tr('播放');
    if (!resume || target == null) {
      final code = media.isSeries ? target?.episodeCode ?? '' : '';
      final label = code.isEmpty ? play : '$play $code';
      return (label: label, semantics: label);
    }
    final time = clockTime(Duration(microseconds: target.positionTicks ~/ 10));
    final tv = TvMode.of(context);
    if ((media.isSeries || (!tv && target.isEpisode)) &&
        target.episodeCode.isNotEmpty) {
      final label = '${target.episodeCode} · $time';
      final semantics = '${context.tr('继续观看')} $label';
      return (label: tv ? semantics : label, semantics: semantics);
    }
    final label = context.tr('继续 {0}', [time]);
    return (label: label, semantics: label);
  }

  Future<void> play({bool restart = false, MediaItem? item}) async {
    if (_preparing) return;
    if (TvMode.of(context) && ModalRoute.of(context)?.isCurrent != true) return;
    final app = AppScope.read(context);
    if (app.active != widget.server) return;
    var target = item ?? media;
    if (target.isSeries) {
      final episode = _episodes?.target;
      if (episode == null) {
        toast(context, context.tr('请先选择一季并加载剧集'));
        return;
      }
      target = episode;
    }
    final restoreRestart = restart && _restartFocus.hasFocus;
    TraktPlan? plan;
    if (app.trakt.appliesTo(widget.server)) {
      final work = scope;
      setState(() => _preparing = true);
      try {
        final selected = await resolveTraktStart(
          context,
          app,
          widget.server,
          target,
          work,
          restart: restart,
          sourceId: target.id == media.id ? sourceId : null,
        );
        if (selected == null ||
            !mounted ||
            !isPageActive ||
            app.active != widget.server ||
            work.cancelled) {
          return;
        }
        plan = selected.plan;
        restart = selected.restart;
      } on Cancelled {
        return;
      } finally {
        if (mounted) setState(() => _preparing = false);
      }
    }
    if (!mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PlayerPage(
          server: widget.server,
          item: target,
          traktPlan: plan,
          sourceId: target.id == media.id ? sourceId : null,
          restart: restart,
          queue: _episodes?.queueFor(target) ?? const [],
        ),
      ),
    );
    if (!mounted) return;
    setState(() {});
    if (restoreRestart) {
      // A history refresh temporarily removes the series resume target.
      final refresh = _episodes?.pending;
      _restoreRestartFocus();
      if (refresh != null && await refresh && mounted) {
        _restoreRestartFocus(afterRefresh: true);
      }
    }
  }

  void _restoreRestartFocus({bool afterRefresh = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      if (afterRefresh && !_playFocus.hasFocus) return;
      if (_restartFocus.parent != null && _restartFocus.canRequestFocus) {
        _restartFocus.requestFocus();
      } else if (_playFocus.parent != null) {
        _playFocus.requestFocus();
      }
    });
  }

  Future<void> toggleFavorite(MediaItem item) async {
    if (favoriteRequest != null) return;
    final work = RequestScope();
    setState(() => favoriteRequest = work);
    try {
      await AppScope.read(context)
          .toggleMediaStatus(widget.server, item, work, favorite: true);
    } catch (error) {
      if (mounted && isPageActive && !work.cancelled) {
        toast(context, readableError(error, context.strings));
      }
    } finally {
      if (mounted && identical(favoriteRequest, work)) {
        setState(() => favoriteRequest = null);
      }
    }
  }

  @override
  void dispose() {
    _playFocus.dispose();
    _restartFocus.dispose();
    _scroll.dispose();
    favoriteRequest?.cancel();
    scope.cancel();
    _episodes?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.select(
      context,
      (s) => (
        s.itemPatch(widget.server, media),
        s.cardSettingsRevision,
        s.flag('smartContinuation'),
        s.flag('resumeFromLastPosition'),
        s.trakt.progressRevision,
      ),
    )!;
    final api = app.api(widget.server);
    final item = app.current(widget.server, media);
    final match = !loading && error == null
        ? app.trakt.match(widget.server, app.localItem(widget.server, media))
        : null;
    final hasSource =
        item.sources.isNotEmpty ||
        objects(item.data['MediaStreams']).isNotEmpty ||
        number(item.data['Size']) > 0;
    final backdrop = app.flag('showPreviewImage')
        ? api.artwork(item, 'Backdrop', 1920)
        : null;
    final logo = app.flag('showPreviewImage')
        ? api.artwork(item, 'Logo', 700)
        : null;
    final hasArtwork = backdrop != null || logo != null;
    final surface = CupertinoDynamicColor.resolve(
      CupertinoColors.systemBackground,
      context,
    );
    final padding = MediaQuery.paddingOf(context);
    final size = MediaQuery.sizeOf(context);
    final tv = TvMode.of(context);
    final target = item.isSeries ? _episodes?.displayTarget : item;
    final resume =
        app.flag('resumeFromLastPosition') && (target?.positionTicks ?? 0) > 0;
    final playLabel = _preparing
        ? (label: context.tr('正在核对进度'), semantics: context.tr('正在核对进度'))
        : _playLabel(context, target, resume);
    final restartLabel = resume ? context.tr('从头观看') : null;
    final more = GlassNavigationButton(
      child: Builder(
        builder: (trigger) => IconButton(
          tooltip: context.tr('更多操作'),
          onPressed: () => mediaActions(
            trigger,
            widget.server,
            item,
            showFavorite: !tv,
            onRestart: resume ? null : () => play(restart: true),
          ),
          icon: const Icon(CupertinoIcons.ellipsis),
        ),
      ),
    );
    final appleTv = TvMode.isAppleTv(context);
    final personWidth = tv ? (size.width * .16).clamp(142.0, 260.0) : null;
    final tvInset = (size.width * .055 - 20).clamp(0.0, double.infinity);
    final similarWidth = appleTv ? 178.0 : 130.0;
    final compact = size.width > size.height && size.height < 600;
    final bodyMargin = EdgeInsets.symmetric(
      horizontal: tv
          ? tvInset
          : ((size.width - 840) / 2).clamp(0.0, double.infinity),
    );
    final content = CustomScrollView(
      controller: tv ? _scroll : null,
      scrollBehavior: tv
          ? null
          : _DetailScrollBehavior(ScrollConfiguration.of(context)),
      scrollCacheExtent: tv ? const ScrollCacheExtent.viewport(.75) : null,
      slivers: [
        if (!tv)
          SliverAppBar(
            pinned: true,
            forceMaterialTransparency: true,
            backgroundColor: Colors.transparent,
            systemOverlayStyle:
                (isDark(context)
                        ? SystemUiOverlayStyle.light
                        : SystemUiOverlayStyle.dark)
                    .copyWith(statusBarColor: Colors.transparent),
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            scrolledUnderElevation: 0,
            toolbarHeight: 60,
            automaticallyImplyLeading: false,
            expandedHeight: hasArtwork && compact
                ? ((size.height - padding.vertical) * .27).clamp(60.0, 130.0)
                : backdrop != null
                ? (size.height * .8).clamp(
                    60.0,
                    size.width < 600 ? 340.0 : 440.0,
                  )
                : logo != null
                ? 178
                : null,
            flexibleSpace: Stack(
              fit: StackFit.expand,
              children: [
                if (hasArtwork)
                  FlexibleSpaceBar(
                    // Keep the feathered bottom edge attached to the body as the header shrinks.
                    collapseMode: CollapseMode.pin,
                    background: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (backdrop != null)
                          ShaderMask(
                            shaderCallback: (rect) => const LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              stops: [.44, .76, 1],
                              colors: [
                                Colors.white,
                                Color(0x99ffffff),
                                Colors.transparent,
                              ],
                            ).createShader(rect),
                            blendMode: BlendMode.dstIn,
                            child: Artwork(url: backdrop),
                          ),
                        if (logo != null)
                          Positioned(
                            left: padding.left + 24,
                            right: padding.right + 24,
                            bottom: 24,
                            height: compact ? 40 : 90,
                            child: Artwork(
                              url: logo,
                              fit: BoxFit.contain,
                              alignment: Alignment.centerLeft,
                              fallback: const SizedBox.shrink(),
                            ),
                          ),
                      ],
                    ),
                  ),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  height: padding.top + 16,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            surface.withValues(alpha: .65),
                            surface.withValues(alpha: 0),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ..._detailSlivers(
          minimum: bodyMargin,
          children: [
            _DetailHeaderLayout(
              artwork: tv && app.flag('showPreviewImage')
                  ? backdrop ?? api.artwork(item, 'Thumb', 1280)
                  : null,
              logo: logo,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (item.isEpisode && item.seriesId.isNotEmpty)
                    TextButton(
                      onPressed: () => openMedia(
                        context,
                        widget.server,
                        MediaItem({
                          'Id': item.seriesId,
                          'Type': 'Series',
                          'Name': item.seriesName,
                        }),
                      ),
                      child: Text(item.seriesName),
                    ),
                  if (tv)
                    Semantics(
                      header: true,
                      child: Text(
                        item.localizedName(context.strings),
                        style: Theme.of(context).textTheme.headlineLarge
                            ?.copyWith(
                              fontSize: (size.width * .043).clamp(32.0, 64.0),
                              fontWeight: FontWeight.w600,
                              height: 1.12,
                            ),
                      ),
                    )
                  else
                    SelectableText(
                      item.localizedName(context.strings),
                      style: TextStyle(
                        fontSize: compact ? 23 : 29,
                        fontWeight: FontWeight.w600,
                        height: 1.25,
                        letterSpacing: -.7,
                      ),
                    ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      if (item.rating > 0)
                        Text(
                          '★ ${item.rating.toStringAsFixed(1)}',
                          style: TextStyle(
                            color: isDark(context)
                                ? const Color(0xffffcf73)
                                : const Color(0xff805b11),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      if (!tv ||
                          item.localizedSubtitle(context.strings).isNotEmpty)
                        Text(
                          item.localizedSubtitle(context.strings),
                          style: TextStyle(color: secondaryText(context)),
                        ),
                      if (tv && item.genres.isNotEmpty)
                        Text(
                          item.genres.join(' · '),
                          style: TextStyle(color: secondaryText(context)),
                        ),
                      if (string(item.data['OfficialRating']).isNotEmpty)
                        Text(
                          string(item.data['OfficialRating']),
                          style: TextStyle(color: secondaryText(context)),
                        ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  LayoutBuilder(
                    builder: (context, constraints) {
                      if (!tv && restartLabel != null) {
                        return _mobileResumeActions(
                          context,
                          width: constraints.maxWidth,
                          label: playLabel.label,
                          semantics: playLabel.semantics,
                          restart: restartLabel,
                          onResume: loading ? null : () => play(),
                          onRestart: loading ? null : () => play(restart: true),
                        );
                      }
                      final playButton = GlassActionButton(
                        key: tv ? ValueKey(loading) : null,
                        autofocus: tv && !loading,
                        focusNode: tv ? _playFocus : null,
                        onPressed: loading ? null : () => play(),
                        icon: const Icon(CupertinoIcons.play_fill, size: 17),
                        label: Text(playLabel.label),
                      );
                      if (!tv) return playButton;
                      final favoriteLabel = item.favorite
                          ? context.tr('取消收藏')
                          : context.tr('收藏');
                      final favoriteIcon = Icon(
                        item.favorite
                            ? CupertinoIcons.star_fill
                            : CupertinoIcons.star,
                        size: 17,
                      );
                      final controls = Wrap(
                        spacing: _tvActionSpacing,
                        runSpacing: 10,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          playButton,
                          if (restartLabel != null)
                            GlassActionButton(
                              focusNode: _restartFocus,
                              onPressed: loading
                                  ? null
                                  : () => play(restart: true),
                              icon: const Icon(
                                CupertinoIcons.restart,
                                size: 17,
                              ),
                              label: Text(restartLabel),
                            ),
                          GlassActionButton(
                            onPressed: () => toggleFavorite(item),
                            icon: favoriteIcon,
                            label: Text(favoriteLabel),
                          ),
                          more,
                        ],
                      );
                      if (!_fitsGlassActionRow(context, constraints.maxWidth, [
                        playLabel.label,
                        ?restartLabel,
                        favoriteLabel,
                      ])) {
                        return controls;
                      }
                      return GlassNavigationGroup(
                        dark: isDark(context),
                        child: controls,
                      );
                    },
                  ),
                  if (error != null)
                    InlineStatus(
                      StatusKind.error,
                      readableError(error!, context.strings),
                      retry: load,
                    ),
                  if (hasSource)
                    _SourceList(
                      item: item,
                      selected: sourceId,
                      onChanged: (id) {
                        if (media.sources.any((s) => s['Id'] == id)) {
                          setState(() => sourceId = id);
                        }
                      },
                    ),
                  if (!tv && item.genres.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 16),
                      child: Text(
                        item.genres.join(' · '),
                        style: TextStyle(
                          color: secondaryText(context),
                          fontSize: 13,
                        ),
                      ),
                    ),
                  if (item.overview.isNotEmpty) ...[
                    const SizedBox(height: 15),
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final style = DefaultTextStyle.of(context).style
                            .copyWith(
                              color: secondaryText(context),
                              height: 1.6,
                              fontSize: appleTv ? 22.5 : 15,
                            );
                        final measure = TextPainter(
                          text: TextSpan(text: item.overview, style: style),
                          textDirection: Directionality.of(context),
                          textScaler: MediaQuery.textScalerOf(context),
                          locale: Localizations.maybeLocaleOf(context),
                          maxLines: 4,
                          ellipsis: '…',
                        )..layout(maxWidth: constraints.maxWidth);
                        final canExpand = measure.didExceedMaxLines;
                        measure.dispose();
                        final toggle = TextButton(
                          onPressed: () => setState(
                            () => overviewExpanded = !overviewExpanded,
                          ),
                          child: Text(
                            overviewExpanded
                                ? context.tr('收起简介')
                                : context.tr('展开简介'),
                          ),
                        );
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // Keep the Apple TV focus target above the text as it expands.
                            if (appleTv && canExpand) toggle,
                            Text(
                              item.overview,
                              maxLines: overviewExpanded ? null : 4,
                              overflow: overviewExpanded
                                  ? null
                                  : TextOverflow.ellipsis,
                              style: style,
                            ),
                            if (!appleTv && canExpand) toggle,
                          ],
                        );
                      },
                    ),
                  ],
                ],
              ),
            ),
            if (item.isSeries)
              _DetailEpisodeShelf(
                item: item,
                episodes: _episodes,
                backdrop: backdrop,
              ),
            if (item.people.isNotEmpty)
              _DetailSection(
                title: context.tr('演职人员'),
                onAll: (trigger) =>
                    showPeople(trigger, item.people, widget.server),
                child: SizedBox(
                  height: PersonCard.extent(context, shelfWidth: personWidth),
                  child: ListView.separated(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    scrollDirection: Axis.horizontal,
                    itemCount: item.people.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 14),
                    itemBuilder: (context, i) => PersonCard(
                      shelfWidth: personWidth,
                      person: item.people[i],
                      server: widget.server,
                    ),
                  ),
                ),
              ),
            if (similar.isNotEmpty)
              _DetailSection(
                title: context.tr('类似作品'),
                onAll: (_) => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => BrowsePage(
                      server: widget.server,
                      title: context.tr('类似作品'),
                      backdrop: backdrop,
                      fetch: fullCollectionPages(
                        (scope) => api.similar(item.id, scope),
                      ),
                    ),
                  ),
                ),
                child: SizedBox(
                  height: mediaCardExtent(context, similarWidth),
                  child: ListView.separated(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    scrollDirection: Axis.horizontal,
                    itemCount: similar.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 13),
                    itemBuilder: (context, i) => SizedBox(
                      width: similarWidth,
                      child: MediaCard(
                        server: widget.server,
                        item: similar[i],
                        onTap: () =>
                            openMedia(context, widget.server, similar[i]),
                      ),
                    ),
                  ),
                ),
              ),
            if (similarError != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: InlineStatus(
                  StatusKind.error,
                  readableError(similarError!, context.strings),
                  retry: loadSimilar,
                ),
              ),
            if (hasSource || match != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      context.tr('媒体信息'),
                      style: TextStyle(
                        fontSize: 19,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 10),
                    if (match != null)
                      _traktInformation(
                        context,
                        match.status,
                        match.media?.ids,
                      ),
                    if (hasSource)
                      SourceInformation(
                        key: ValueKey(sourceId),
                        source:
                            item.sources
                                .where((s) => s['Id'] == sourceId)
                                .firstOrNull ??
                            item.sources.firstOrNull ??
                            item.data,
                        fallback: item.sources.length == 1
                            ? item.data
                            : const {},
                        expanded: true,
                      ),
                  ],
                ),
              ),
          ],
        ),
        SliverToBoxAdapter(child: SizedBox(height: 32 + padding.bottom)),
      ],
    );
    if (tv) {
      return Scaffold(
        body: Ambient.detail(
          image: backdrop,
          child: TvScrollNavigation(
            controller: _scroll,
            child: SafeArea(
              // Each shelf already accounts for the horizontal safe area.
              left: false,
              right: false,
              bottom: false,
              child: content,
            ),
          ),
        ),
      );
    }
    return Scaffold(
      body: _DetailBackdropScope(
        image: backdrop,
        child: Stack(
          fit: StackFit.expand,
          children: [
            content,
            // Match the library toolbar: sample the composited page from a
            // stationary overlay, outside the collapsing sliver's transform.
            Positioned(
              left: padding.left + 14,
              right: padding.right + 14,
              top: padding.top + 6,
              child: liquid.GlassBackdropGroup(
                enabled:
                    !TvMode.usesLightweightRendering(context) &&
                    Theme.of(context).platform == TargetPlatform.android,
                child: Row(
                  children: [const GlassBackButton(), const Spacer(), more],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
