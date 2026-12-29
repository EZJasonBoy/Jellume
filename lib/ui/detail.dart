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
import '../core/state.dart';
import '../player/player_page.dart';
import '../player/playback_diagnostics.dart';
import '../player/playback_timing.dart';
import '../sync/trakt_coordinator.dart';
import 'browse.dart';
import 'detail_episodes.dart';
import 'page_visibility.dart';
import 'report_dialog.dart';
import 'components.dart';
import 'theme.dart';
import 'trakt_resume.dart';
import 'tv_mode.dart';

part 'detail_episode_shelf.dart';
part 'detail_layout.dart';
part 'detail_people.dart';
part 'detail_source_information.dart';
part 'detail_sources.dart';

bool _canOpenDetail(BuildContext context, Server server) =>
    context.mounted &&
    server.sameLogin(AppScope.read(context).active) &&
    ModalRoute.isCurrentOf(context) != false;

bool _watchDetailLogin(BuildContext context, Server server) =>
    server.sameLogin(AppScope.select(context, (s) => s.active)?.active);

Widget _cancelledDetailRoute(BuildContext context) =>
    GlassRoutePage.withPinnedBackButton(
      child: Center(child: Text(context.tr('操作已取消'))),
    );

void _openDetailItem(BuildContext context, Server server, MediaItem item) {
  if (_canOpenDetail(context, server)) openMedia(context, server, item);
}

void _openDetailBrowse(
  BuildContext context,
  Server server,
  WidgetBuilder page,
) {
  if (!_canOpenDetail(context, server)) return;
  Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (context) {
        // The login can change between the tap and the first grid request.
        if (_watchDetailLogin(context, server)) return page(context);
        return _cancelledDetailRoute(context);
      },
    ),
  );
}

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
  AppState? _app;
  Server? _previewLogin;
  RequestScope? scope; // Only present while visible under the original login.
  bool detailsPending = true, similarPending = false;
  RequestScope? favoriteRequest;
  DetailEpisodes? _episodes;
  bool loading = true, overviewExpanded = false;
  Object? error, similarError;
  List<MediaItem> similar = [];
  String? sourceId;
  bool _preparing = false;

  // Trakt and the API cache follow the current instance even after a rename.
  Server? get _login {
    final active = _app?.active;
    return widget.server.sameLogin(active) ? active : null;
  }

  Server? _activeLogin([RequestScope? work]) =>
      mounted && isPageActive && work?.cancelled != true ? _login : null;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final app = AppScope.read(context);
    if (app == _app) return;
    // Two account switches can be coalesced into a single widget rebuild.
    _app?.removeListener(_syncActivity);
    _app = app..addListener(_syncActivity);
    _syncActivity();
  }

  @override
  void visibilityChanged(bool active) => _syncActivity();

  void _syncActivity() {
    final server = _activeLogin();
    var work = scope;
    if (server == null) {
      if (_login == null) {
        _previewLogin = null;
        favoriteRequest?.cancel();
        favoriteRequest = null;
      }
      if (work == null) return;
      work.cancel();
      scope = null;
      _episodes?.pause();
      return;
    }
    if (work == null) {
      if (detailsPending) {
        load();
        return;
      }
      work = scope = RequestScope();
      _episodes?.resume();
      if (similarPending) loadSimilar();
    }
    _preloadTrakt(server, work);
  }

  void _preloadTrakt(Server server, RequestScope work) {
    // Replacing the login instance clears Trakt's index, even on a rename.
    if (identical(_previewLogin, server) || loading || error != null) return;
    if (media.isSeries) return;
    _previewLogin = server;
    final trakt = AppScope.read(context).trakt;
    unawaited(trakt.preload(server, work).onError<Cancelled>((_, _) {}));
  }

  Future<void> load() async {
    var server = _activeLogin();
    if (server == null) return;
    scope?.cancel();
    final work = scope = RequestScope();
    detailsPending = true;
    setState(() {
      loading = true;
      error = null;
    });
    final app = AppScope.read(context);
    try {
      final item = await app.api(server).item(media.id, work);
      server = _activeLogin(work);
      if (server == null) return;
      setState(() {
        media = item;
        loading = false;
        if (!item.sources.any((s) => s['Id'] == sourceId)) {
          sourceId = item.sources.firstOrNull?['Id'];
        }
      });
      if (item.isSeries) {
        final result = await app.api(server).seasons(item.id, work);
        server = _activeLogin(work);
        if (server == null) return;
        _episodes?.dispose();
        final episodes = result.items.isEmpty
            ? null
            : DetailEpisodes(app, server, item.id, result.items);
        episodes
          ?..load()
          ..addListener(_episodesChanged);
        setState(() => _episodes = episodes);
      } else {
        _preloadTrakt(server, work);
      }
    } catch (e) {
      if (_activeLogin(work) == null) return;
      setState(() {
        error = e;
        loading = false;
      });
    }
    detailsPending = false;
    await loadSimilar();
  }

  Future<void> loadSimilar() async {
    final work = scope;
    final server = _activeLogin(work);
    if (work == null || server == null) return;
    final api = AppScope.read(context).api(server);
    similarPending = true;
    try {
      final result = await api.similar(media.id, work, limit: 12);
      if (_activeLogin(work) == null) return;
      setState(() {
        similar = result.items;
        similarError = null;
      });
    } catch (e) {
      if (_activeLogin(work) == null) return;
      setState(() => similarError = e);
    }
    similarPending = false;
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
    final work = scope;
    final server = _activeLogin(work);
    if (_preparing || work == null || server == null) return;
    if (TvMode.of(context) && ModalRoute.of(context)?.isCurrent != true) return;
    final app = AppScope.read(context);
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
    final selectedSource = target.id == media.id ? sourceId : null;
    final preparation = app.reports == null ? null : PlaybackPreparation();
    TraktPlan? plan;
    if (app.trakt.appliesTo(server)) {
      setState(() => _preparing = true);
      try {
        final selected = await resolveTraktStart(
          context,
          app,
          server,
          target,
          work,
          restart: restart,
          sourceId: selectedSource,
          timing: preparation?.resumeCheck,
        );
        if (selected == null || _activeLogin(work) == null) return;
        plan = selected.plan;
        restart = selected.restart;
      } on Cancelled {
        return;
      } catch (error, stack) {
        if (!mounted ||
            _activeLogin(work) == null ||
            ModalRoute.isCurrentOf(context) != true) {
          return;
        }
        toast(context, readableError(error, context.strings));
        if (app.reports case final reports?) {
          final report = preparation?.failureReport(
            reports.device,
            error,
            stack,
          );
          if (report != null) {
            await requestReport(
              context,
              reports,
              report,
              isValid: () => mounted && _activeLogin(work) != null,
            );
          }
        }
        return;
      } finally {
        if (mounted) setState(() => _preparing = false);
      }
    }
    if (!mounted) return;
    preparation?.navigation.start();
    final queue = _episodes?.queueFor(target) ?? const <MediaItem>[];
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (context) {
          // The player owns account changes once its session has started.
          final active = AppScope.read(context).active;
          if (active == null || !server.sameLogin(active)) {
            return _cancelledDetailRoute(context);
          }
          return PlayerPage(
            preparation: preparation,
            server: active,
            item: target,
            traktPlan: plan != null && app.trakt.isCurrent(plan) ? plan : null,
            sourceId: selectedSource,
            restart: restart,
            queue: queue,
          );
        },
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
    final server = _activeLogin();
    if (favoriteRequest != null || server == null) return;
    final work = favoriteRequest = RequestScope();
    try {
      await AppScope.read(context)
          .toggleMediaStatus(server, item, work, favorite: true);
    } catch (error) {
      if (mounted && _activeLogin(work) != null) {
        toast(context, readableError(error, context.strings));
      }
    } finally {
      if (favoriteRequest == work) favoriteRequest = null;
    }
  }

  @override
  void dispose() {
    _app?.removeListener(_syncActivity);
    _playFocus.dispose();
    _restartFocus.dispose();
    _scroll.dispose();
    favoriteRequest?.cancel();
    scope?.cancel();
    _episodes?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final server = _login ?? widget.server;
    final app = AppScope.select(
      context,
      (s) => (
        s.itemPatch(server, media),
        s.cardSettingsRevision,
        s.flag('smartContinuation'),
        s.flag('resumeFromLastPosition'),
        s.trakt.progressRevision,
      ),
    )!;
    final api = app.api(server);
    final item = app.current(server, media);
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
        if (similar.isNotEmpty) _similarSection(app, item.id, backdrop),
        if (similarError != null)
          Padding(
            padding: _detailHorizontal,
            child: _loadError(similarError!, loadSimilar),
          ),
        ?_mediaInformation(item, hasSource),
      ],
    );
  }

  void _selectSource(String id) {
    if (!_preparing && media.sources.any((s) => s['Id'] == id)) {
      setState(() => sourceId = id);
    }
  }

  Widget _header(MediaItem item, Widget controls, bool hasSource) {
    final tv = TvMode.of(context);
    final genres = item.genres;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (item.isEpisode && item.seriesId.isNotEmpty)
          TextButton(
            onPressed: () => _openDetailItem(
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
            onChanged: _preparing ? null : _selectSource,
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
          onPressed: () {
            final server = _activeLogin();
            if (server == null) return;
            mediaActions(
              trigger,
              server,
              item,
              showFavorite: showFavorite,
              onRestart: resume ? null : () => play(restart: true),
            );
          },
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
      onAll: (trigger) {
        final server = _activeLogin();
        if (server != null) showPeople(trigger, people, server);
      },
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

  Widget _similarSection(AppState app, String id, String? backdrop) {
    final width = TvMode.isAppleTv(context) ? 178.0 : 130.0;
    final items = similar;
    final server = widget.server;
    return _DetailSection(
      title: context.tr('类似作品'),
      onAll: (trigger) => _openDetailBrowse(
        trigger,
        server,
        (context) => BrowsePage(
          server: server,
          title: context.tr('类似作品'),
          backdrop: backdrop,
          fetch: fullCollectionPages((scope) {
            if (!server.sameLogin(app.active)) throw const Cancelled();
            return app.api(server).similar(id, scope);
          }),
        ),
      ),
      child: _detailShelf(
        height: mediaCardExtent(context, width),
        gap: 13,
        count: items.length,
        itemBuilder: (context, i) => SizedBox(
          width: width,
          child: MediaCard(
            server: server,
            item: items[i],
            onTap: () => _openDetailItem(context, server, items[i]),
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
    final server = _login;
    final match = !loading && error == null && server != null
        ? app.trakt.match(server, app.localItem(server, media))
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
