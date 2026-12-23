part of 'components.dart';

/// Reserve the same text rows for every card; nonlinear system text scaling
/// must not squeeze text beneath a fixed-height poster grid.
double mediaCardExtent(
  BuildContext context,
  double width, {
  bool landscape = false,
}) {
  return width / (landscape ? 16 / 9 : 2 / 3) +
      _captionExtent(MediaQuery.textScalerOf(context));
}

double _captionExtent(TextScaler scale) {
  return 9 + scale.scale(15) * 1.35 * 2 + 4 + scale.scale(13) * 1.4 * 2 + 4;
}

/// Derive geometry during layout. Scrolling changes the sliver constraints,
/// but only new posters entering the cache extent need a widget build.
class MediaGridDelegate extends SliverGridDelegate {
  static const _columnGap = 14.0;
  static const _rowGap = 18.0;

  final double captionExtent;
  final double targetWidth;
  final int maxColumns;
  final ({double left, double right})? localHinge;

  MediaGridDelegate(BuildContext context, {this.localHinge})
    : captionExtent = _captionExtent(MediaQuery.textScalerOf(context)),
      maxColumns = TvMode.isAppleTv(context) ? 5 : 6,
      targetWidth = TvMode.isAppleTv(context)
          ? 245
          : TvMode.of(context)
          ? 175
          : 150;

  int columnsFor(double width) =>
      (width / targetWidth).floor().clamp(2, maxColumns);

  @override
  SliverGridLayout getLayout(SliverConstraints constraints) {
    final extent = constraints.crossAxisExtent;
    final columns = columnsFor(extent);
    final hinge = localHinge;
    if (hinge != null && hinge.right > 0 && hinge.left < extent) {
      return _hingeLayout(constraints, columns, hinge);
    }
    final width = (extent - (columns - 1) * _columnGap) / columns;
    return SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: columns,
      crossAxisSpacing: _columnGap,
      mainAxisSpacing: _rowGap,
      mainAxisExtent: width / (2 / 3) + captionExtent,
    ).getLayout(constraints);
  }

  SliverGridLayout _hingeLayout(
    SliverConstraints constraints,
    int columns,
    ({double left, double right}) hinge,
  ) {
    final extent = constraints.crossAxisExtent;
    final leftWidth = math.max(0.0, hinge.left - _columnGap / 2);
    final rightStart = math.min(extent, hinge.right + _columnGap / 2);
    final rightWidth = extent - rightStart;
    final useBoth = math.min(leftWidth, rightWidth) >= targetWidth / 2;
    final leftColumns = useBoth
        ? (columns *
                  (leftWidth + _columnGap) /
                  (leftWidth + rightWidth + 2 * _columnGap))
              .round()
              .clamp(1, columns - 1)
        : leftWidth >= rightWidth
        ? columnsFor(leftWidth)
        : 0;
    final rightColumns = useBoth
        ? columns - leftColumns
        : leftColumns == 0
        ? columnsFor(rightWidth)
        : 0;
    final panes = [
      if (leftColumns > 0) (start: 0.0, width: leftWidth, count: leftColumns),
      if (rightColumns > 0)
        (start: rightStart, width: rightWidth, count: rightColumns),
    ];
    // Use the same poster size and row pitch across both panes to keep one
    // lazy grid, so cache ranges, item order and pagination still share a row.
    final width = math.max(
      0.0,
      panes
          .map(
            (pane) => (pane.width - (pane.count - 1) * _columnGap) / pane.count,
          )
          .reduce(math.min),
    );
    final stride = width + _columnGap;
    final offsets = <double>[
      for (final pane in panes)
        for (var column = 0; column < pane.count; column++)
          pane.start +
              (pane.width - (pane.count * stride - _columnGap)) / 2 +
              column * stride,
    ];
    final height = width / (2 / 3) + captionExtent;
    return _HingeGridLayout(
      offsets: offsets,
      mainAxisStride: height + _rowGap,
      crossAxisStride: stride,
      childMainAxisExtent: height,
      childCrossAxisExtent: width,
      reverseCrossAxis: axisDirectionIsReversed(constraints.crossAxisDirection),
    );
  }

  @override
  bool shouldRelayout(MediaGridDelegate oldDelegate) =>
      captionExtent != oldDelegate.captionExtent ||
      targetWidth != oldDelegate.targetWidth ||
      maxColumns != oldDelegate.maxColumns ||
      localHinge != oldDelegate.localHinge;
}

class _HingeGridLayout extends SliverGridRegularTileLayout {
  const _HingeGridLayout({
    required this.offsets,
    required super.mainAxisStride,
    required super.crossAxisStride,
    required super.childMainAxisExtent,
    required super.childCrossAxisExtent,
    required super.reverseCrossAxis,
  }) : super(crossAxisCount: offsets.length);

  final List<double> offsets;

  @override
  SliverGridGeometry getGeometryForChildIndex(int index) {
    final column = index % crossAxisCount;
    return SliverGridGeometry(
      scrollOffset: (index ~/ crossAxisCount) * mainAxisStride,
      crossAxisOffset:
          offsets[reverseCrossAxis ? crossAxisCount - 1 - column : column],
      mainAxisExtent: childMainAxisExtent,
      crossAxisExtent: childCrossAxisExtent,
    );
  }
}

class PressableCard extends StatelessWidget {
  final Widget child;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final bool showTvFocus, tvLongPress;
  const PressableCard({
    super.key,
    required this.child,
    required this.onTap,
    this.onLongPress,
    this.showTvFocus = true,
    this.tvLongPress = false,
  });

  @override
  Widget build(BuildContext context) {
    if (TvMode.of(context)) {
      final action = TvAction(
        onPressed: onTap,
        showFocus: showTvFocus,
        child: child,
      );
      if (!tvLongPress || onLongPress == null) return action;
      return TvLongPress(
        onTap: onTap,
        onLongPress: onLongPress!,
        child: action,
      );
    }
    return CupertinoButton(
      padding: EdgeInsets.zero,
      minimumSize: Size.zero,
      alignment: AlignmentDirectional.topStart,
      pressedOpacity: .72,
      onPressed: onTap,
      onLongPress: onLongPress,
      child: DefaultTextStyle(
        style: DefaultTextStyle.of(context).style,
        child: child,
      ),
    );
  }
}

class MediaCard extends StatelessWidget {
  final Server server;
  final MediaItem item;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final bool landscape, horizontal, badgesBelowArtwork;
  final bool showEpisodeSeason, tvLongPress;
  const MediaCard({
    super.key,
    required this.server,
    required this.item,
    required this.onTap,
    this.onLongPress,
    this.landscape = false,
    this.horizontal = false,
    this.badgesBelowArtwork = false,
    this.showEpisodeSeason = false,
    this.tvLongPress = false,
  });

  static const _radius = 18.0;

  @override
  Widget build(BuildContext context) {
    final app = AppScope.select(
      context,
      (s) => (
        s.cardSettingsRevision,
        s.itemPatch(server, item),
        s.trakt.progressRevision,
      ),
    )!;
    final media = app.current(server, item);
    final strings = context.strings;
    return Semantics(
      button: true,
      label: media.localizedDisplayTitle(strings),
      child: PressableCard(
        onTap: onTap,
        onLongPress: onLongPress,
        showTvFocus: horizontal,
        tvLongPress: tvLongPress,
        child: _content(context, app, media, strings),
      ),
    );
  }

  Widget _content(
    BuildContext context,
    AppState app,
    MediaItem media,
    AppStrings strings,
  ) {
    final badgesInLabel = horizontal || badgesBelowArtwork;
    final hdr = app.flag('showHdrBadge') ? hdrLabel(videoStream(media)) : '';
    final newLabel = app.flag('showNewBadge') && isNewMedia(media)
        ? strings.text('新')
        : null;
    final favorite = media.favorite;
    final played = media.played;
    final progress = app.flag('showPlayProgress') ? media.progress : 0.0;

    final image = _artwork(media, [
      _preview(app, media),
      if (!badgesInLabel) ...[
        if (favorite)
          const Positioned(
            left: 7,
            top: 7,
            child: _Badge(icon: CupertinoIcons.star_fill),
          ),
        if (played)
          const Positioned(
            right: 7,
            bottom: 7,
            child: _Badge(icon: CupertinoIcons.checkmark),
          ),
        if (newLabel != null)
          Positioned(
            left: favorite ? 36 : 7,
            top: 7,
            child: _Badge(text: newLabel),
          ),
        if (hdr.isNotEmpty)
          Positioned(left: 7, bottom: 7, child: _Badge(text: hdr)),
      ],
      if (progress > 0)
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: LinearProgressIndicator(
            value: progress,
            minHeight: 3,
            backgroundColor: Colors.white30,
          ),
        ),
    ]);
    final badges = badgesInLabel
        ? <Widget>[
            if (hdr.isNotEmpty) Text(hdr),
            if (favorite)
              Icon(CupertinoIcons.star_fill, semanticLabel: strings.text('收藏')),
            if (played)
              Icon(
                CupertinoIcons.checkmark_circle,
                semanticLabel: strings.text('已观看'),
              ),
            if (newLabel != null) Text(newLabel),
          ]
        : const <Widget>[];
    final label = _label(context, app, media, strings, badges);
    return horizontal
        ? _horizontalLayout(image, label)
        : _column([
            TvFocusArtwork(radius: _radius, child: image),
            const SizedBox(height: 9),
            label,
          ]);
  }

  Widget _preview(AppState app, MediaItem media) {
    final previews = previewUrls(app.api(server), media, app, landscape);
    return MediaArtworkFrame(
      radius: _radius,
      child: Artwork(
        url: previews.primary,
        fallback: previews.fallback == null
            ? null
            : Artwork(url: previews.fallback),
        fit: app.flag('thumbnailFill') ? BoxFit.cover : BoxFit.contain,
      ),
    );
  }

  Widget _artwork(MediaItem media, List<Widget> layers) => AspectRatio(
    aspectRatio: landscape
        ? 16 / 9
        : horizontal && media.type == 'MusicAlbum'
        ? 1
        : 2 / 3,
    child: Container(
      decoration: const BoxDecoration(
        borderRadius: BorderRadius.all(Radius.circular(_radius)),
        boxShadow: [
          BoxShadow(
            color: Color(0x14516a8b),
            blurRadius: 12,
            offset: Offset(0, 5),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(fit: StackFit.expand, children: layers),
    ),
  );

  Widget _label(
    BuildContext context,
    AppState app,
    MediaItem media,
    AppStrings strings,
    List<Widget> badges,
  ) {
    final color = secondaryText(context);
    final caption = [
      if (media.isEpisode)
        media.localizedEpisodeSummary(strings, includeSeason: showEpisodeSeason)
      else if (media.year > 0)
        '${media.year}',
      ...listMetadata(media, app, strings),
    ].where((part) => part.isNotEmpty).join(' · ');
    final historyProgress = media.localizedWatchHistoryProgress(strings);
    final style = TextStyle(fontSize: 13, color: color, height: 1.4);
    return _column([
      Text(
        landscape && !horizontal && media.seriesName.isNotEmpty
            ? media.seriesName
            : media.localizedName(strings),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w500,
          height: 1.35,
        ),
      ),
      if (caption.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            caption,
            maxLines: media.isEpisode && showEpisodeSeason ? null : 2,
            overflow: TextOverflow.ellipsis,
            style: style,
          ),
        ),
      if (historyProgress.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: DefaultTextStyle(
            style: DefaultTextStyle.of(context).style.merge(style),
            child: Text(historyProgress),
          ),
        ),
      if (badges.isNotEmpty) _badgeRow(badges, color),
    ]);
  }

  Widget _badgeRow(List<Widget> badges, Color color) => Padding(
    padding: const EdgeInsets.only(top: 5),
    child: IconTheme(
      data: IconThemeData(size: 15, color: color),
      child: DefaultTextStyle(
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: color,
        ),
        child: Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: badges,
        ),
      ),
    ),
  );

  Widget _column(List<Widget> children) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: children,
  );

  Widget _horizontalLayout(Widget image, Widget label) => LayoutBuilder(
    builder: (context, constraints) {
      final width = (constraints.maxWidth * .30).clamp(0.0, 112.0);
      return Row(
        children: [
          SizedBox(
            width: width,
            child: Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: width * 1.25),
                child: image,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(child: label),
        ],
      );
    },
  );
}

class _Badge extends StatelessWidget {
  final IconData? icon;
  final String? text;
  const _Badge({this.icon, this.text});
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(5),
    decoration: BoxDecoration(
      gradient: const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xc8394c62), Color(0xe5182434)],
      ),
      border: Border.all(color: Colors.white38, width: .7),
      borderRadius: BorderRadius.circular(12),
    ),
    child: icon != null
        ? Icon(icon, color: Colors.white, size: 12)
        : Text(
            text!,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 9,
              fontWeight: FontWeight.w600,
            ),
          ),
  );
}

Future<void> mediaActions(
  BuildContext context,
  Server server,
  MediaItem item, {
  VoidCallback? onRestart,
  bool showFavorite = true,
  bool fromFavorites = false,
}) async {
  if (!context.mounted) return;
  final app = AppScope.read(context);
  if (!server.sameLogin(app.active)) return;
  await sheet(
    context,
    SingleChildScrollView(
      child: _MediaActions(
        app: app,
        server: server,
        item: item,
        onRestart: onRestart,
        showFavorite: showFavorite,
        fromFavorites: fromFavorites,
      ),
    ),
  );
}

class _MediaActions extends StatefulWidget {
  final AppState app;
  final Server server;
  final MediaItem item;
  final VoidCallback? onRestart;
  final bool showFavorite, fromFavorites;
  const _MediaActions({
    required this.app,
    required this.server,
    required this.item,
    this.onRestart,
    required this.showFavorite,
    required this.fromFavorites,
  });
  @override
  State<_MediaActions> createState() => _MediaActionsState();
}

class _MediaActionsState extends State<_MediaActions> {
  bool busy = false;
  Object? error;
  final scope = RequestScope();
  late final _app = widget.app;
  late final _server = widget.server;
  final _favoriteFocus = FocusNode();
  final _playedFocus = FocusNode();

  Server? get _login {
    final active = _app.active;
    return _server.sameLogin(active) ? active : null;
  }

  Server? get _actionLogin {
    if (!mounted || busy || scope.cancelled) return null;
    return ModalRoute.isCurrentOf(context) == true ? _login : null;
  }

  @override
  void initState() {
    super.initState();
    _app.addListener(_checkLogin);
    _checkLogin();
  }

  void _checkLogin() {
    if (scope.cancelled || _login != null) return;
    _release();
    if (mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _dismiss());
    }
  }

  void _dismiss() {
    if (!mounted) return;
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    if (route.isCurrent) {
      Navigator.pop(context);
    } else {
      Navigator.removeRoute(context, route);
    }
  }

  void _release() {
    _app.removeListener(_checkLogin);
    scope.cancel();
  }

  @override
  void dispose() {
    // Dismissing a sheet does not undo an already submitted write. Keep
    // watching the account until the reply, even after the sheet is gone.
    if (!busy) _release();
    _favoriteFocus.dispose();
    _playedFocus.dispose();
    super.dispose();
  }

  Future<void> save(bool favorite, bool displayed) async {
    final server = _actionLogin;
    if (server == null) return;
    // A reply may arrive between painting the action and handling the tap.
    final current = _app.current(server, widget.item);
    if ((favorite ? current.favorite : current.played) != displayed) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await _app.toggleMediaStatus(
        server,
        widget.item,
        scope,
        favorite: favorite,
      );
      if (!scope.cancelled) _dismiss();
    } catch (e) {
      if (mounted && !scope.cancelled) {
        setState(() => error = e);
      }
    } finally {
      busy = false;
      if (!mounted) _release();
    }
  }

  Widget _statusAction({
    required bool favorite,
    required bool selected,
    required IconData icon,
    required String label,
  }) {
    final tv = TvMode.of(context);
    final tile = ListTile(
      // A changed action must not receive the end of an old tap.
      key: ValueKey((favorite, selected)),
      focusNode: favorite ? _favoriteFocus : _playedFocus,
      focusColor: tv ? Colors.transparent : null,
      enabled: !busy,
      leading: Icon(icon),
      autofocus: favorite && widget.fromFavorites && tv,
      title: Text(label),
      onTap: () => save(favorite, selected),
    );
    if (!tv) return tile;
    // The tile can change while the remote stays on the same action.
    return Focus(
      canRequestFocus: false,
      child: TvFocusHighlight(radius: 18, child: tile),
    );
  }

  @override
  Widget build(BuildContext context) {
    final server = _login ?? _server;
    final media = widget.item;
    AppScope.select(context, (s) => s.itemPatch(server, media));
    final item = _app.current(server, media);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SheetHeader(item.localizedName(context.strings)),
        if (widget.onRestart case final restart?)
          ListTile(
            enabled: !busy,
            leading: const Icon(CupertinoIcons.restart),
            title: Text(context.tr('从头播放')),
            onTap: () {
              if (_actionLogin == null) return;
              Navigator.pop(context);
              restart();
            },
          ),
        if (widget.showFavorite)
          _statusAction(
            favorite: true,
            selected: item.favorite,
            icon: item.favorite
                ? CupertinoIcons.star_slash
                : CupertinoIcons.star,
            label: item.favorite
                ? (widget.fromFavorites
                      ? context.tr('移出收藏')
                      : context.tr('取消收藏'))
                : context.tr('收藏'),
          ),
        _statusAction(
          favorite: false,
          selected: item.played,
          icon: CupertinoIcons.checkmark_circle,
          label: item.played ? context.tr('标记为未观看') : context.tr('标记为已观看'),
        ),
        if (busy) const LinearProgressIndicator(),
        if (error != null)
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              readableError(error!, context.strings),
              style: const TextStyle(color: Colors.red),
            ),
          ),
        const SizedBox(height: 16),
      ],
    );
  }
}
