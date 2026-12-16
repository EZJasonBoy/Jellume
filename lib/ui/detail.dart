import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as liquid;

import '../l10n/strings.dart';
import '../core/api.dart';
import '../core/continuation.dart';
import '../core/models.dart';
import '../core/pagination.dart';
import '../core/presentation.dart';
import '../player/player_page.dart';
import '../sync/trakt_coordinator.dart';
import 'browse.dart';
import 'page_visibility.dart';
import 'components.dart';
import 'theme.dart';
import 'trakt_resume.dart';
import 'tv_mode.dart';

part 'detail_layout.dart';
part 'detail_people.dart';
part 'detail_source_information.dart';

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
  RequestScope? _restoreAfterRefresh;
  late MediaItem media = widget.initial;
  RequestScope scope = RequestScope();
  bool detailsPending = false, similarPending = false;
  RequestScope? favoriteRequest;
  RequestScope episodeScope = RequestScope();
  bool initialized = false,
      loading = true,
      episodesLoading = false,
      overviewExpanded = false;
  Object? error, episodeError, similarError;
  List<MediaItem> seasons = [], similar = [];
  MediaPager? _episodePager;
  List<MediaItem> get episodes => _episodePager?.items ?? const [];
  bool _locating = false;
  bool _browsingEpisodes = false;
  String? seasonId, sourceId;
  List<MediaItem> _series = [];
  MediaItem? _target;
  ScrollController? _episodeScroll;
  int? _historyRevision;
  bool _locate = true;
  bool _preparing = false;

  @override
  void visibilityChanged(bool active) {
    if (!active) {
      scope.cancel();
      episodeScope.cancel();
      _episodePager?.pause();
      return;
    }
    if (!initialized || detailsPending) {
      initialized = true;
      load();
    } else {
      scope = RequestScope();
      if (media.isSeries &&
          seasonId != null &&
          _historyRevision !=
              AppScope.read(context).historyRevision(widget.server)) {
        _locate = true;
        loadEpisodes();
      } else if (episodesLoading || _locating) {
        loadEpisodes();
      } else {
        _episodePager?.resume();
      }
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
        if (!mounted) return;
        setState(() {
          seasons = result.items;
          if (!seasons.any((s) => s.id == seasonId)) {
            seasonId = seasons.firstOrNull?.id;
          }
        });
        if (seasonId != null) loadEpisodes();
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

  Future<void> loadEpisodes() async {
    _restoreAfterRefresh = null;
    episodeScope.cancel();
    episodeScope = RequestScope();
    final work = episodeScope;
    final app = AppScope.read(context);
    if (app.active != widget.server) return;
    final api = app.api(widget.server);
    final smart = app.flag('smartContinuation');
    _historyRevision = app.historyRevision(widget.server);
    _browsingEpisodes = false;
    _locating = _locate && smart;
    if (_locating) {
      _series = [];
      seasonId =
          seasons.where((s) => (s.episodeNumber ?? 0) > 0).firstOrNull?.id ??
          seasonId;
    }
    // Let the shelf render while the lightweight cross-season index loads.
    var firstPage = _startSeason(api, seasonId!);
    MediaItem? preferred;
    if (_locating) {
      try {
        final (all, _) = await (
          seriesEpisodes(api, media.id, work),
          app.trakt.preload(widget.server, work),
        ).wait;
        if (!mounted || work.cancelled || app.active != widget.server) return;
        _series = all.where((e) => e.seriesId == media.id).toList();
        preferred = continuationTarget(
          _series.map((e) => app.current(widget.server, e)),
        );
      } catch (_) {
        if (!mounted || work.cancelled || app.active != widget.server) return;
      }
      _locating = false;
      final candidate = preferred;
      final season =
          seasons
              .where(
                (s) =>
                    s.id == candidate?.data['SeasonId'] ||
                    s.id == candidate?.parentId,
              )
              .firstOrNull ??
          seasons
              .where(
                (s) =>
                    candidate != null &&
                    s.episodeNumber == candidate.seasonNumber,
              )
              .firstOrNull;
      if (!_browsingEpisodes && season != null && season.id != seasonId) {
        firstPage = _startSeason(api, season.id);
      }
    }
    await firstPage;
    if (!mounted || work.cancelled || app.active != widget.server) return;
    final target = preferred;
    if (target == null) {
      setState(() => _target = _seasonTarget());
    } else {
      final index = episodes.indexWhere((e) => e.id == target.id);
      setState(() {
        _target = index < 0
            ? _series.where((e) => e.id == target.id).firstOrNull ?? target
            : episodes[index];
      });
      final scroll = _episodeScroll;
      if (!_browsingEpisodes &&
          index >= 0 &&
          scroll != null &&
          scroll.hasClients) {
        scroll.jumpTo(
          (index * _episodeStride).clamp(0.0, scroll.position.maxScrollExtent),
        );
      }
    }
    if (_restoreAfterRefresh == work) {
      _restoreAfterRefresh = null;
      _restoreRestartFocus(afterRefresh: true);
    }
  }

  double _episodeStride = 0;

  Future<void> _startSeason(MediaApi api, String season) async {
    _episodePager?.dispose();
    _episodeScroll?.dispose();
    _episodeScroll = null;
    final app = AppScope.read(context);
    final pager = _episodePager = MediaPager((offset, scope) async {
      final page = await api.episodes(media.id, season, offset, scope);
      if (!mounted || app.active != widget.server) throw const Cancelled();
      return page;
    }, batchSize: MediaApi.episodePageSize);
    setState(() {
      seasonId = season;
      _target = null;
      episodesLoading = true;
      episodeError = null;
    });
    await pager.load();
    if (!mounted || pager.disposed || !pager.active) return;
    if (app.active != widget.server) return;
    setState(() {
      episodesLoading = false;
      episodeError = pager.error;
    });
    pager.addListener(_episodesChanged);
    _prefetchAfterLayout();
  }

  MediaItem? _seasonTarget() {
    final app = AppScope.read(context);
    // Resolve the choice using projected progress, but preserve the server
    // record for the next merge immediately before playback.
    MediaItem? choose(Iterable<MediaItem> items) {
      final target = continuationTarget(
        items.map((e) => app.current(widget.server, e)),
      );
      return target == null
          ? null
          : items.where((e) => e.id == target.id).firstOrNull;
    }

    if (app.flag('smartContinuation')) {
      final sameSeason = _series.where(
        (e) => e.data['SeasonId'] == seasonId || e.parentId == seasonId,
      );
      final target = choose(sameSeason) ?? choose(episodes);
      if (target != null) return target;
    }
    return episodes
            .where((e) => !app.current(widget.server, e).played)
            .firstOrNull ??
        episodes.firstOrNull;
  }

  void _episodesChanged() {
    if (!mounted || AppScope.read(context).active != widget.server) return;
    setState(() => episodeError = _episodePager!.error);
    _prefetchAfterLayout();
  }

  void _prefetchAfterLayout() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _prefetchEpisodes();
    });
  }

  void _prefetchEpisodes() {
    final scroll = _episodeScroll;
    final pager = _episodePager;
    if (!isPageActive ||
        pager == null ||
        !pager.canPrefetch ||
        AppScope.read(context).active != widget.server) {
      return;
    }
    if (episodes.isEmpty ||
        (scroll != null &&
            scroll.hasClients &&
            scroll.position.hasContentDimensions &&
            scroll.position.extentAfter < 3 * _episodeStride)) {
      pager.load();
    }
  }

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
      if (_target == null || episodesLoading) {
        toast(context, context.tr('请先选择一季并加载剧集'));
        return;
      }
      target = _target!;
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
          queue:
              target.isEpisode &&
                  app.flag('smartContinuation') &&
                  _series.any((e) => e.id == target.id)
              ? _series
              : _episodePager?.complete == true
              ? episodes
              : const [],
        ),
      ),
    );
    if (!mounted) return;
    setState(() {});
    if (restoreRestart) {
      // A history refresh temporarily removes the series resume target.
      if (episodesLoading || _locating) _restoreAfterRefresh = episodeScope;
      _restoreRestartFocus();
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
    _episodeScroll?.dispose();
    favoriteRequest?.cancel();
    scope.cancel();
    episodeScope.cancel();
    _episodePager?.dispose();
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
    final selectedSeason = seasonId;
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
    final target = !item.isSeries
        ? item
        : app.flag('smartContinuation') && _target != null
        ? app.current(widget.server, _target!)
        : null;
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
    final episodeWidth = tv
        ? (size.width * .18).clamp(164.0, appleTv ? 320.0 : 288.0)
        : 235.0;
    _episodeStride = episodeWidth + 12;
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
        SliverSafeArea(
          minimum: bodyMargin,
          top: false,
          bottom: false,
          sliver: SliverToBoxAdapter(
            child: _DetailHeaderLayout(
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
                  if (item.sources.length > 1)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Glass(
                        effect: GlassEffect.panel,
                        radius: 22,
                        padding: EdgeInsets.zero,
                        child: GlassPicker<String>(
                          title: context.tr('媒体版本'),
                          value: sourceId,
                          options: _sourceOptions(context, item.sources),
                          valueMaxLines: 2,
                          onChanged: (id) => setState(() => sourceId = id),
                        ),
                      ),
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
          ),
        ),
        if (item.isSeries)
          SliverSafeArea(
            minimum: bodyMargin,
            top: false,
            bottom: false,
            sliver: SliverToBoxAdapter(
              child: Padding(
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
                              value: seasonId,
                              options: {
                                for (final season in seasons)
                                  season.id: season.localizedName(
                                    context.strings,
                                  ),
                              },
                              onChanged: (id) {
                                _locate = false;
                                setState(() => seasonId = id);
                                loadEpisodes();
                              },
                            ),
                          ),
                        ),
                        Flexible(
                          flex: tv ? 0 : 1,
                          child: Align(
                            alignment: AlignmentDirectional.centerEnd,
                            child: TextButton(
                              onPressed: episodes.isEmpty
                                  ? null
                                  : () => Navigator.push(
                                      context,
                                      MaterialPageRoute(
                                        builder: (_) => BrowsePage(
                                          server: widget.server,
                                          title:
                                              '${item.localizedName(context.strings)} · ${seasons.where((s) => s.id == selectedSeason).firstOrNull?.localizedName(context.strings) ?? context.tr('剧集')}',
                                          backdrop: backdrop,
                                          pageSize: MediaApi.episodePageSize,
                                          fetch: (offset, scope) =>
                                              api.episodes(
                                                item.id,
                                                selectedSeason,
                                                offset,
                                                scope,
                                              ),
                                        ),
                                      ),
                                    ),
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
                    if (episodesLoading)
                      const Padding(
                        padding: EdgeInsets.all(32),
                        child: Center(child: CircularProgressIndicator()),
                      ),
                    if (episodeError != null)
                      InlineStatus(
                        StatusKind.error,
                        readableError(episodeError!, context.strings),
                        retry: episodes.isEmpty
                            ? loadEpisodes
                            : () => _episodePager?.load(),
                      ),
                    if (!episodesLoading &&
                        episodes.isEmpty &&
                        episodeError == null)
                      Padding(
                        padding: EdgeInsets.all(20),
                        child: Text(context.tr('此季没有可用剧集')),
                      ),
                    if (!episodesLoading && episodes.isNotEmpty)
                      SizedBox(
                        height: mediaCardExtent(
                          context,
                          episodeWidth,
                          landscape: true,
                        ),
                        child: Focus(
                          canRequestFocus: false,
                          onFocusChange: (focused) {
                            if (focused) _browsingEpisodes = true;
                          },
                          child: NotificationListener<ScrollUpdateNotification>(
                            onNotification: (event) {
                              _browsingEpisodes = true;
                              _prefetchEpisodes();
                              return false;
                            },
                            child: ListView.separated(
                              key: ObjectKey(_episodePager),
                              controller: _episodeScroll ??= ScrollController(
                                keepScrollOffset: false,
                                initialScrollOffset:
                                    app.flag('smartContinuation')
                                    ? (episodeWidth + 12) *
                                          episodes
                                              .indexWhere(
                                                (e) => e.id == _target?.id,
                                              )
                                              .clamp(0, episodes.length)
                                    : 0,
                              ),
                              scrollCacheExtent: tv
                                  ? const ScrollCacheExtent.viewport(.5)
                                  : null,
                              scrollDirection: Axis.horizontal,
                              itemCount: episodes.length,
                              separatorBuilder: (_, _) =>
                                  const SizedBox(width: 12),
                              itemBuilder: (context, i) => SizedBox(
                                width: episodeWidth,
                                child: MediaCard(
                                  server: widget.server,
                                  item: episodes[i],
                                  landscape: true,
                                  onTap: () => openMedia(
                                    context,
                                    widget.server,
                                    episodes[i],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        if (item.people.isNotEmpty)
          SliverSafeArea(
            minimum: bodyMargin,
            top: false,
            bottom: false,
            sliver: SliverToBoxAdapter(
              child: _DetailSection(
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
            ),
          ),
        if (similar.isNotEmpty)
          SliverSafeArea(
            minimum: bodyMargin,
            top: false,
            bottom: false,
            sliver: SliverToBoxAdapter(
              child: _DetailSection(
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
            ),
          ),
        if (similarError != null)
          SliverSafeArea(
            minimum: bodyMargin,
            top: false,
            bottom: false,
            sliver: SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: InlineStatus(
                  StatusKind.error,
                  readableError(similarError!, context.strings),
                  retry: loadSimilar,
                ),
              ),
            ),
          ),
        if (hasSource || match != null)
          SliverSafeArea(
            minimum: bodyMargin,
            top: false,
            bottom: false,
            sliver: SliverToBoxAdapter(
              child: Padding(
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
                    if (hasSource && item.sources.isEmpty)
                      SourceInformation(source: item.data, expanded: true)
                    else
                      for (final source in item.sources)
                        SourceInformation(
                          key: ValueKey(source['Id'] ?? source),
                          source: source,
                          fallback: item.sources.length == 1
                              ? item.data
                              : const {},
                          expanded:
                              item.sources.length == 1 ||
                              sourceId != null && source['Id'] == sourceId,
                        ),
                  ],
                ),
              ),
            ),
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
