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
  bool detailsPending = true, similarPending = false;
  RequestScope? favoriteRequest;
  DetailEpisodes? _episodes;
  bool loading = true, overviewExpanded = false;
  Object? error, similarError;
  List<MediaItem> similar = [];
  String? sourceId;
  bool _preparing = false;

  @override
  bool get pageEnabled => AppScope.read(context).active == widget.server;

  bool _isCurrent(RequestScope work) =>
      mounted && !work.cancelled && isPageActive;

  @override
  void visibilityChanged(bool active) {
    if (!active) {
      scope.cancel();
      _episodes?.pause();
      return;
    }
    if (detailsPending) {
      load();
    } else {
      scope = RequestScope();
      _episodes?.resume();
      if (similarPending) loadSimilar();
    }
  }

  Future<void> load() async {
    if (!mounted || !isPageActive) return;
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
      if (!_isCurrent(work)) return;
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
        if (!_isCurrent(work)) return;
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
      if (!_isCurrent(work)) return;
      setState(() {
        error = e;
        loading = false;
      });
    } finally {
      // Hiding preserves pending work. A superseded load no longer owns it.
      if (!work.cancelled) detailsPending = false;
    }
    await loadSimilar();
  }

  Future<void> loadSimilar() async {
    final work = scope;
    if (!_isCurrent(work)) return;
    final api = AppScope.read(context).api(widget.server);
    similarPending = true;
    try {
      final result = await api.similar(media.id, work, limit: 12);
      if (!_isCurrent(work)) return;
      setState(() {
        similar = result.items;
        similarError = null;
      });
    } catch (e) {
      if (_isCurrent(work)) setState(() => similarError = e);
    } finally {
      if (!work.cancelled) similarPending = false;
    }
  }

  void _episodesChanged() => setState(() {});

  _PlayLabel _playLabel(MediaItem? target, bool resume) {
    _PlayLabel plain(String text) => (text: text, semantics: text);
    if (_preparing) return plain(context.tr('正在核对进度'));
    if (!resume || target == null) {
      final play = context.tr('播放');
      final code = media.isSeries ? target?.episodeCode ?? '' : '';
      return plain(code.isEmpty ? play : '$play $code');
    }
    final time = clockTime(Duration(microseconds: target.positionTicks ~/ 10));
    final tv = TvMode.of(context);
    if ((media.isSeries || (!tv && target.isEpisode)) &&
        target.episodeCode.isNotEmpty) {
      final label = '${target.episodeCode} · $time';
      final semantics = '${context.tr('继续观看')} $label';
      return (text: tv ? semantics : label, semantics: semantics);
    }
    return plain(context.tr('继续 {0}', [time]));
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
        if (selected == null || !_isCurrent(work)) return;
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
    if (favoriteRequest != null || !mounted || !isPageActive) return;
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
        // Re-evaluate PageVisibility when the page loses its account.
        s.active == widget.server,
        s.itemPatch(widget.server, media),
        s.cardSettingsRevision,
        s.flag('smartContinuation'),
        s.flag('resumeFromLastPosition'),
        s.trakt.progressRevision,
      ),
    )!;
    final api = app.api(widget.server);
    final item = app.current(widget.server, media);
    final previewApi = app.flag('showPreviewImage') ? api : null;
    final backdrop = previewApi?.artwork(item, 'Backdrop', 1920);
    final logo = previewApi?.artwork(item, 'Logo', 700);
    final hasSource =
        item.sources.isNotEmpty ||
        objects(item.data['MediaStreams']).isNotEmpty ||
        number(item.data['Size']) > 0;
    final target = item.isSeries ? _episodes?.displayTarget : item;
    final resume =
        app.flag('resumeFromLastPosition') && (target?.positionTicks ?? 0) > 0;
    final more = _moreButton(item, resume);
    final controls = _playbackActions(item, target, resume, more);

    return _page(
      backdrop: backdrop,
      logo: logo,
      more: more,
      sections: [
        _DetailHeaderLayout(
          artwork: TvMode.of(context)
              ? backdrop ?? previewApi?.artwork(item, 'Thumb', 1280)
              : null,
          logo: logo,
          child: _header(item, controls, hasSource),
        ),
        if (item.isSeries)
          _DetailEpisodeShelf(
            item: item,
            episodes: _episodes,
            backdrop: backdrop,
          ),
        if (item.people.isNotEmpty) _peopleSection(item.people),
        if (similar.isNotEmpty) _similarSection(api, item.id, backdrop),
        if (similarError != null)
          Padding(
            padding: _detailHorizontal,
            child: _loadError(similarError!, loadSimilar),
          ),
        ?_mediaInformation(item, hasSource),
      ],
    );
  }

  Widget _header(MediaItem item, Widget controls, bool hasSource) {
    final tv = TvMode.of(context);
    final genres = item.genres;
    return Column(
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
        _title(item.localizedName(context.strings)),
        const SizedBox(height: 12),
        _metadata(item, genres),
        const SizedBox(height: 20),
        controls,
        if (error != null) _loadError(error!, load),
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
        if (!tv && genres.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 16),
            child: Text(
              genres.join(' · '),
              style: TextStyle(color: secondaryText(context), fontSize: 13),
            ),
          ),
        if (item.overview.isNotEmpty) ...[
          const SizedBox(height: 15),
          _overview(item.overview),
        ],
      ],
    );
  }

  Widget _title(String title) {
    final size = MediaQuery.sizeOf(context);
    if (!TvMode.of(context)) {
      return SelectableText(
        title,
        style: TextStyle(
          fontSize: _compactDetail(size) ? 23 : 29,
          fontWeight: FontWeight.w600,
          height: 1.25,
          letterSpacing: -.7,
        ),
      );
    }
    return Semantics(
      header: true,
      child: Text(
        title,
        style: Theme.of(context).textTheme.headlineLarge?.copyWith(
          fontSize: (size.width * .043).clamp(32.0, 64.0),
          fontWeight: FontWeight.w600,
          height: 1.12,
        ),
      ),
    );
  }

  Widget _metadata(MediaItem item, List<String> genres) {
    final tv = TvMode.of(context);
    final subtitle = item.localizedSubtitle(context.strings);
    final official = string(item.data['OfficialRating']);
    final style = TextStyle(color: secondaryText(context));
    return Wrap(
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
        if (!tv || subtitle.isNotEmpty) Text(subtitle, style: style),
        if (tv && genres.isNotEmpty) Text(genres.join(' · '), style: style),
        if (official.isNotEmpty) Text(official, style: style),
      ],
    );
  }

  Widget _moreButton(MediaItem item, bool resume) {
    final showFavorite = !TvMode.of(context);
    return GlassNavigationButton(
      child: Builder(
        builder: (trigger) => IconButton(
          tooltip: trigger.tr('更多操作'),
          onPressed: () => mediaActions(
            trigger,
            widget.server,
            item,
            showFavorite: showFavorite,
            onRestart: resume ? null : () => play(restart: true),
          ),
          icon: const Icon(CupertinoIcons.ellipsis),
        ),
      ),
    );
  }

  Widget _playbackActions(
    MediaItem item,
    MediaItem? target,
    bool resume,
    Widget more,
  ) {
    final label = _playLabel(target, resume);
    final restart = resume ? context.tr('从头观看') : null;
    final onPlay = loading ? null : () => play();
    final onRestart = loading ? null : () => play(restart: true);
    return LayoutBuilder(
      builder: (context, constraints) {
        final tv = TvMode.of(context);
        final width = constraints.maxWidth;
        if (!tv && restart != null) {
          return _mobileResumeActions(
            context,
            width: width,
            label: label,
            restart: restart,
            onResume: onPlay,
            onRestart: onRestart,
          );
        }
        final playButton = GlassActionButton(
          key: tv ? ValueKey(loading) : null,
          autofocus: tv && !loading,
          focusNode: tv ? _playFocus : null,
          onPressed: onPlay,
          icon: const Icon(CupertinoIcons.play_fill, size: _actionIconSize),
          label: Text(label.text),
        );
        if (!tv) return playButton;
        final favorite = item.favorite ? context.tr('取消收藏') : context.tr('收藏');
        final controls = Wrap(
          spacing: _tvActionSpacing,
          runSpacing: 10,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            playButton,
            if (restart != null)
              GlassActionButton(
                focusNode: _restartFocus,
                onPressed: onRestart,
                icon: const Icon(CupertinoIcons.restart, size: _actionIconSize),
                label: Text(restart),
              ),
            GlassActionButton(
              onPressed: () => toggleFavorite(item),
              icon: Icon(
                item.favorite ? CupertinoIcons.star_fill : CupertinoIcons.star,
                size: _actionIconSize,
              ),
              label: Text(favorite),
            ),
            more,
          ],
        );
        final labels = [label.text, ?restart, favorite];
        return _fitsGlassActionRow(context, width, labels)
            ? GlassNavigationGroup(dark: isDark(context), child: controls)
            : controls;
      },
    );
  }

  Widget _overview(String text) => LayoutBuilder(
    builder: (context, constraints) {
      const lines = 4;
      final appleTv = TvMode.isAppleTv(context);
      final style = DefaultTextStyle.of(context).style.copyWith(
        color: secondaryText(context),
        height: 1.6,
        fontSize: appleTv ? 22.5 : 15,
      );
      final measure = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        locale: Localizations.maybeLocaleOf(context),
        maxLines: lines,
        ellipsis: '…',
      )..layout(maxWidth: constraints.maxWidth);
      final canExpand = measure.didExceedMaxLines;
      measure.dispose();
      final toggle = TextButton(
        onPressed: () => setState(() => overviewExpanded = !overviewExpanded),
        child: Text(overviewExpanded ? context.tr('收起简介') : context.tr('展开简介')),
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // On Apple TV the focused toggle must stay put as the text expands.
          if (appleTv && canExpand) toggle,
          Text(
            text,
            maxLines: overviewExpanded ? null : lines,
            overflow: overviewExpanded ? null : TextOverflow.ellipsis,
            style: style,
          ),
          if (!appleTv && canExpand) toggle,
        ],
      );
    },
  );

  Widget _peopleSection(List<Json> people) {
    final width = TvMode.of(context)
        ? (MediaQuery.sizeOf(context).width * .16).clamp(142.0, 260.0)
        : null;
    return _DetailSection(
      title: context.tr('演职人员'),
      onAll: (trigger) => showPeople(trigger, people, widget.server),
      child: _detailShelf(
        height: PersonCard.extent(context, shelfWidth: width),
        gap: 14,
        count: people.length,
        itemBuilder: (_, i) => PersonCard(
          shelfWidth: width,
          person: people[i],
          server: widget.server,
        ),
      ),
    );
  }

  Widget _similarSection(MediaApi api, String id, String? backdrop) {
    final width = TvMode.isAppleTv(context) ? 178.0 : 130.0;
    final items = similar;
    return _DetailSection(
      title: context.tr('类似作品'),
      onAll: (_) => Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) => BrowsePage(
            server: widget.server,
            title: context.tr('类似作品'),
            backdrop: backdrop,
            fetch: fullCollectionPages((scope) => api.similar(id, scope)),
          ),
        ),
      ),
      child: _detailShelf(
        height: mediaCardExtent(context, width),
        gap: 13,
        count: items.length,
        itemBuilder: (context, i) => SizedBox(
          width: width,
          child: MediaCard(
            server: widget.server,
            item: items[i],
            onTap: () => openMedia(context, widget.server, items[i]),
          ),
        ),
      ),
    );
  }

  Widget _loadError(Object failure, VoidCallback retry) => InlineStatus(
    StatusKind.error,
    readableError(failure, context.strings),
    retry: retry,
  );

  Widget? _mediaInformation(MediaItem item, bool hasSource) {
    final app = AppScope.read(context);
    final match = !loading && error == null
        ? app.trakt.match(widget.server, app.localItem(widget.server, media))
        : null;
    if (!hasSource && match == null) return null;
    return Padding(
      padding: _detailInsets,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.tr('媒体信息'),
            style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 10),
          if (match != null)
            _traktInformation(context, match.status, match.media?.ids),
          if (hasSource)
            SourceInformation(
              key: ValueKey(sourceId),
              source:
                  item.sources.where((s) => s['Id'] == sourceId).firstOrNull ??
                  item.sources.firstOrNull ??
                  item.data,
              fallback: item.sources.length == 1 ? item.data : const {},
              expanded: true,
            ),
        ],
      ),
    );
  }

  Widget _page({
    required String? backdrop,
    required String? logo,
    required Widget more,
    required List<Widget> sections,
  }) {
    final tv = TvMode.of(context);
    final padding = MediaQuery.paddingOf(context);
    final width = MediaQuery.sizeOf(context).width;
    final inset = tv ? width * .055 - 20 : (width - 840) / 2;
    final margin = EdgeInsets.symmetric(
      horizontal: inset.clamp(0.0, double.infinity),
    );
    final content = CustomScrollView(
      controller: tv ? _scroll : null,
      scrollBehavior: tv
          ? null
          : _DetailScrollBehavior(ScrollConfiguration.of(context)),
      scrollCacheExtent: tv ? const ScrollCacheExtent.viewport(.75) : null,
      slivers: [
        if (!tv) _mobileDetailBar(context, backdrop, logo),
        for (final child in sections)
          SliverSafeArea(
            minimum: margin,
            top: false,
            bottom: false,
            sliver: SliverToBoxAdapter(child: child),
          ),
        SliverToBoxAdapter(child: SizedBox(height: 32 + padding.bottom)),
      ],
    );
    return Scaffold(
      body: tv
          ? Ambient.detail(
              image: backdrop,
              child: TvScrollNavigation(
                controller: _scroll,
                // Each shelf already accounts for the horizontal safe area.
                child: SafeArea(
                  left: false,
                  right: false,
                  bottom: false,
                  child: content,
                ),
              ),
            )
          : _mobileDetailBody(context, content, backdrop, more),
    );
  }
}
