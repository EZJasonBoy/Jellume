import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../core/api.dart';
import '../core/models.dart';
import '../core/presentation.dart';
import '../core/state.dart';
import '../l10n/strings.dart';
import '../ui/components.dart';
import '../ui/playback_glass.dart';
import '../ui/tv_mode.dart';
import 'queue.dart';

class PlaybackEpisodeList extends StatefulWidget {
  const PlaybackEpisodeList({
    super.key,
    required this.queue,
    required this.playing,
    required this.onSelected,
  });

  final PlaybackQueue queue;
  final MediaItem playing;
  final ValueChanged<MediaItem> onSelected;

  @override
  State<PlaybackEpisodeList> createState() => _PlaybackEpisodeListState();
}

class _PlaybackEpisodeListState extends State<PlaybackEpisodeList> {
  final _current = FocusNode(debugLabel: 'Current episode');
  ScrollController? _scroll;
  (double, int)? _layout;

  @override
  void dispose() {
    _current.dispose();
    _scroll?.dispose();
    super.dispose();
  }

  void _focusAfterLayout() {
    if (!TvMode.of(context)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          ModalRoute.isCurrentOf(context) == true &&
          _current.parent != null) {
        _current.requestFocus();
      }
    });
  }

  void _positionList(int index, int count, int visible, double extent) {
    if (_layout == (extent, visible)) return;
    final scroll = _scroll;
    // Preserve the item being browsed when rotating a long list.
    if (scroll != null && scroll.hasClients) {
      final (oldExtent, oldVisible) = _layout!;
      final first = (scroll.offset / oldExtent).round();
      if (index < first || index >= first + oldVisible) {
        index = first + oldVisible ~/ 2;
      }
    }
    _layout = (extent, visible);
    final first = (index - visible ~/ 2).clamp(0, count - visible);
    final offset = first * extent;
    if (scroll == null) {
      _scroll = ScrollController(
        keepScrollOffset: false,
        initialScrollOffset: offset,
      );
      _focusAfterLayout();
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && scroll.hasClients && _layout == (extent, visible)) {
          scroll.jumpTo(offset);
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.select(
      context,
      (s) => (s.active, s.cardSettingsRevision),
    )!;
    final queue = widget.queue;
    if (!queue.api.server.sameLogin(app.active)) {
      return ListTile(title: Text(context.tr('请先连接服务器')));
    }
    return ListenableBuilder(
      listenable: queue,
      builder: (context, _) {
        if (queue.loading) {
          return ListTile(
            leading: const SizedBox.square(
              dimension: 24,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            title: Text(context.tr('正在加载剧集列表…')),
          );
        }
        if (queue.error != null) {
          _focusAfterLayout();
          return Focus(
            canRequestFocus: false,
            child: TvFocusHighlight(
              radius: 16,
              child: ListTile(
                focusNode: _current,
                leading: const Icon(Icons.refresh_rounded),
                title: Text(context.tr('剧集列表加载失败，点击重试')),
                onTap: queue.load,
              ),
            ),
          );
        }
        final episodes = queue.seasonEpisodes(widget.playing);
        if (episodes.isEmpty) {
          return ListTile(title: Text(context.tr('此季没有可用剧集')));
        }
        final index = episodes.indexWhere((e) => e.id == widget.playing.id);
        final scale = PlaybackBar.scaleOf(context);
        final text = MediaQuery.textScalerOf(context);
        return LayoutBuilder(
          builder: (context, bounds) {
            final width = math.min(112 * scale, bounds.maxWidth * .32);
            // A fixed stride lets a long season open at the playing episode
            // without building or fetching the artwork for preceding rows.
            final lines =
                text.scale(16) * 2.5 + text.scale(13) * 1.25 + 5 * scale;
            final extent = math
                .max(width * 9 / 16 + 20 * scale, lines + 10 * scale)
                .ceilToDouble();
            final visible = (bounds.maxHeight / extent).floor().clamp(
              1,
              episodes.length,
            );
            final height = math.min(bounds.maxHeight, extent * visible);
            _positionList(index, episodes.length, visible, extent);
            return SizedBox(
              height: height,
              child: RawScrollbar(
                controller: _scroll,
                interactive: false,
                thumbVisibility: episodes.length > visible,
                thickness: 3 * scale,
                crossAxisMargin: 2 * scale,
                radius: Radius.circular(2 * scale),
                thumbColor: Colors.white38,
                child: ListView.builder(
                  padding: EdgeInsets.zero,
                  controller: _scroll,
                  itemExtent: extent,
                  itemCount: episodes.length,
                  itemBuilder: (context, i) {
                    final episode = episodes[i];
                    return _EpisodeRow(
                      key: ValueKey('playback-episode-${episode.id}'),
                      episode: episode,
                      api: queue.api,
                      width: width,
                      focus: i == index ? _current : null,
                      onTap: () => widget.onSelected(episode),
                    );
                  },
                ),
              ),
            );
          },
        );
      },
    );
  }
}

class _EpisodeRow extends StatelessWidget {
  const _EpisodeRow({
    super.key,
    required this.episode,
    required this.api,
    required this.width,
    required this.focus,
    required this.onTap,
  });

  final MediaItem episode;
  final MediaApi api;
  final double width;
  final FocusNode? focus;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scale = PlaybackBar.scaleOf(context);
    final colors = Theme.of(context).colorScheme;
    final selected = focus != null;
    final app = AppScope.select(
      context,
      (s) => s.itemPatch(api.server, episode),
    )!;
    final item = app.current(api.server, episode);
    final caption = [
      if (item.episodeNumber != null) context.tr('第{0}集', [item.episodeNumber]),
      if (selected)
        context.tr('正在播放')
      else if (app.flag('showMediaDuration') && item.duration.inSeconds > 0)
        clockTime(item.duration),
    ].join(' · ');
    final radius = BorderRadius.circular(14 * scale);
    final labels = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          item.localizedName(context.strings),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: colors.onSurface,
            fontSize: 16,
            height: 1.25,
            fontWeight: FontWeight.w600,
          ),
        ),
        if (caption.isNotEmpty) ...[
          SizedBox(height: 4 * scale),
          Text(
            caption,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: selected ? colors.primary : colors.onSurfaceVariant,
              fontSize: 13,
              fontWeight: selected ? FontWeight.w600 : null,
              height: 1.25,
            ),
          ),
        ],
      ],
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2) * scale,
      child: Semantics(
        selected: selected,
        child: Focus(
          canRequestFocus: false,
          child: TvFocusHighlight(
            radius: 14 * scale,
            child: InkWell(
              focusNode: focus,
              onTap: onTap,
              borderRadius: radius,
              focusColor: colors.onSurface.withValues(alpha: .12),
              child: Container(
                padding: EdgeInsets.symmetric(horizontal: 10 * scale),
                decoration: BoxDecoration(
                  borderRadius: radius,
                  color: selected && !TvMode.of(context)
                      ? colors.primary.withValues(alpha: .13)
                      : null,
                ),
                child: Row(
                  children: [
                    if (app.flag('showPreviewImage')) ...[
                      _cover(app, item, scale, colors.primary),
                      SizedBox(width: 12 * scale),
                    ],
                    Expanded(child: labels),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _cover(AppState app, MediaItem item, double scale, Color accent) {
    final previews = previewUrls(api, item, app, true);
    // The lightweight index can name a shared series poster while omitting
    // episode image tags. Try this episode's still before the shared image.
    final untagged =
        object(item.data['ImageTags']).isEmpty && item.chapters.isEmpty;
    final url = untagged || previews.primary == null
        ? api.image(item.id, 'Primary', width: 480)
        : previews.primary;
    final fallback = untagged ? previews.primary : previews.fallback;
    final fit = app.flag('thumbnailFill') ? BoxFit.cover : BoxFit.contain;
    return ClipRRect(
      borderRadius: BorderRadius.circular(8 * scale),
      child: SizedBox(
        width: width,
        height: width * 9 / 16,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Artwork(
              api: api,
              url: url,
              fit: fit,
              fallback: fallback == null
                  ? null
                  : Artwork(api: api, url: fallback, fit: fit),
            ),
            if (focus != null)
              ColoredBox(
                color: Colors.black38,
                child: Icon(
                  Icons.equalizer_rounded,
                  size: 28 * scale,
                  color: Colors.white,
                ),
              ),
            if (app.flag('showPlayProgress') && item.progress > 0)
              Align(
                alignment: Alignment.bottomCenter,
                child: LinearProgressIndicator(
                  value: item.progress,
                  color: accent,
                  minHeight: 3 * scale,
                  backgroundColor: Colors.white30,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
