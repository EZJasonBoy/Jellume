part of 'home.dart';

class HeroCarousel extends StatefulWidget {
  final Server server;
  final List<MediaItem> items;
  final bool active;
  final ValueChanged<MediaItem> onChanged;
  const HeroCarousel({
    super.key,
    required this.server,
    required this.items,
    required this.active,
    required this.onChanged,
  });
  @override
  State<HeroCarousel> createState() => _HeroCarouselState();
}

class _HeroCarouselState extends State<HeroCarousel>
    with WidgetsBindingObserver {
  // The enclosing home view already uses its PageStorageKey for vertical scroll.
  final _pages = PageController(keepPage: false);
  late PageView _images = _buildImages();
  int _index = 0;
  ({int index, Future<void> animation})? _pendingPage;
  bool _tv = false, _interacting = false, _autoEnabled = false;
  Timer? _timer;

  bool get _canAnimate =>
      !TvMode.usesLightweightRendering(context) &&
      MediaQuery.maybeDisableAnimationsOf(context) != true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  // HomePage can leave and return to the foreground between two builds.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.inactive) _syncTimer();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final tv = TvMode.of(context);
    if (tv != _tv) {
      _tv = tv;
      _interacting = false;
      _alignPage();
    }
    _autoEnabled =
        _canAnimate &&
        TickerMode.valuesOf(context).enabled &&
        ModalRoute.isCurrentOf(context) != false;
    _syncTimer();
  }

  @override
  void didUpdateWidget(HeroCarousel old) {
    super.didUpdateWidget(old);
    if (widget.server != old.server || !identical(widget.items, old.items)) {
      _images = _buildImages();
      _reconcileSelection(old);
    } else if (widget.active == old.active) {
      return;
    }
    _syncTimer();
  }

  void _reconcileSelection(HeroCarousel old) {
    if (widget.items.isEmpty) _interacting = false;
    bool sameItem(int page) =>
        old.items.elementAtOrNull(page)?.id ==
        widget.items.elementAtOrNull(page)?.id;
    final sameServer = widget.server == old.server;
    final pending = _pendingPage?.index;
    if (sameServer &&
        sameItem(_index) &&
        (pending == null || sameItem(pending))) {
      return;
    }
    final id = sameServer ? old.items.elementAtOrNull(_index)?.id : null;
    final match = widget.items.indexWhere((item) => item.id == id);
    _index = match < 0 ? 0 : match;
    _alignPage();
  }

  void _alignPage() {
    _pendingPage = null;
    if (widget.items.isEmpty || !_pages.hasClients) return;
    final binding = WidgetsBinding.instance;
    // Stop the animation now, before the first frame on resume can advance it.
    if (!binding.framesEnabled) {
      _pages.jumpToPage(_index);
      return;
    }
    binding.addPostFrameCallback((_) {
      if (mounted && _pages.hasClients && _pendingPage == null) {
        _pages.jumpToPage(_index);
      }
    });
  }

  void _onInteractionChanged(bool active) {
    _interacting = active;
    _syncTimer();
  }

  void _syncTimer() {
    if (!_autoEnabled ||
        !WidgetsBinding.instance.framesEnabled ||
        !widget.active ||
        _interacting ||
        widget.items.length < 2) {
      if (_timer != null && _pendingPage != null) _alignPage();
      _timer?.cancel();
      _timer = null;
      return;
    }
    _timer ??= Timer.periodic(const Duration(seconds: 8), (_) {
      if (!_pages.hasClients || _pages.position.isScrollingNotifier.value) {
        return;
      }
      _moveTo(
        (_index + 1) % widget.items.length,
        duration: const Duration(milliseconds: 400),
        curve: Curves.easeInOut,
      );
    });
  }

  void _moveTo(
    int target, {
    required Duration? duration,
    required Curve curve,
  }) {
    if (!_pages.hasClients || target < 0 || target >= widget.items.length) {
      return;
    }
    if (duration == null) {
      _pendingPage = null;
      _pages.jumpToPage(target);
      return;
    }
    final animation = _pages.animateToPage(
      target,
      duration: duration,
      curve: curve,
    );
    _pendingPage = (index: target, animation: animation);
    unawaited(
      animation.whenComplete(() {
        if (_pendingPage?.animation == animation) _pendingPage = null;
      }),
    );
  }

  void _selectDot(int target, {required bool animated}) => _moveTo(
    target,
    duration: animated && _canAnimate
        ? const Duration(milliseconds: 300)
        : null,
    curve: const Cubic(0.32, 0.72, 0, 1),
  );

  KeyEventResult _handleDirection(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final direction = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowLeft => -1,
      LogicalKeyboardKey.arrowRight => 1,
      _ => 0,
    };
    if (direction == 0 || !_pages.hasClients) return KeyEventResult.ignored;
    final ltr = Directionality.of(context) == TextDirection.ltr;
    final target =
        (_pendingPage?.index ?? _index) + (ltr ? direction : -direction);
    if (target < 0 || target >= widget.items.length) {
      return _pendingPage == null
          ? KeyEventResult.ignored
          : KeyEventResult.handled;
    }
    _moveTo(
      target,
      duration: TvMode.reduceMotionOf(context) ? null : tvScrollDuration,
      curve: tvScrollCurve,
    );
    return KeyEventResult.handled;
  }

  void _onPageChanged(int page) {
    final item = widget.items.elementAtOrNull(page);
    if (item == null || page == _index) return;
    setState(() => _index = page);
    widget.onChanged(item);
  }

  // HomeController reuses a snapshot across selection and shelf updates.
  PageView _buildImages() {
    final items = widget.items;
    final server = widget.server;
    return PageView.builder(
      controller: _pages,
      itemCount: items.length,
      onPageChanged: _onPageChanged,
      itemBuilder: (_, i) => _HeroArtwork(server: server, item: items[i]),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) return const SizedBox.shrink();
    final size = MediaQuery.sizeOf(context);
    final compact = size.width > size.height && size.height < 600;
    final dots = _buildDots();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildCard(compact, dots),
        if (!_tv)
          Padding(
            padding: EdgeInsets.only(top: compact ? 2 : 4),
            child: Center(child: dots),
          ),
      ],
    );
  }

  Widget _buildCard(bool compact, Widget dots) {
    final item = widget.items[_index];
    final server = widget.server;
    final radius = _tv ? 18.0 : 30.0;
    final artwork = ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: _HeroPanel(
        item: item,
        images: _images,
        compact: compact,
        tvDots: _tv ? dots : null,
      ),
    );
    final card = TvAction(
      radius: radius,
      showFocus: !_tv,
      onPressed: () => openMedia(context, server, item),
      child: GestureDetector(
        onLongPress: () => mediaActions(context, server, item),
        child: _tv
            ? TvFocusArtwork(radius: radius, scale: 1.02, child: artwork)
            : artwork,
      ),
    );
    if (!_tv) return card;
    return Focus(
      canRequestFocus: false,
      onKeyEvent: _handleDirection,
      onFocusChange: _onInteractionChanged,
      child: card,
    );
  }

  Widget _buildDots() => CarouselPageControl(
    count: widget.items.length,
    currentPage: _index,
    controller: _pages,
    backgroundStyle: _tv
        ? PageControlBackgroundStyle.minimal
        : PageControlBackgroundStyle.automatic,
    interactive: !_tv,
    activeColor: _tv ? Colors.white : null,
    dotSize: _tv ? 8 : 7.5,
    dotPitch: _tv ? 15 : 16,
    onPageSelected: _tv ? null : _selectDot,
    onInteractionChanged: _tv ? null : _onInteractionChanged,
  );
}

class _HeroPanel extends StatelessWidget {
  const _HeroPanel({
    required this.item,
    required this.images,
    required this.compact,
    this.tvDots,
  });

  final MediaItem item;
  final Widget images;
  final bool compact;
  final Widget? tvDots;

  static const _mobileShade = BoxDecoration(
    gradient: LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      stops: [.18, .65, 1],
      colors: [Colors.transparent, Color(0x5a101a2c), Color(0xf0122031)],
    ),
  );
  static const _tvShade = BoxDecoration(
    gradient: LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      stops: [0, .3, 1],
      colors: [Colors.transparent, Color(0xb3101722), Color(0xeb101722)],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final tv = tvDots != null;
    final screen = MediaQuery.sizeOf(context);
    final caption = _caption(context, tv);
    final minHeight = tv
        ? screen.height * .60
        : compact
        ? 170.0
        : (screen.height * .36).clamp(210.0, 420.0);
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: minHeight),
      child: Stack(
        alignment: Alignment.bottomCenter,
        // The mobile gradient fills the panel. TV shades only the caption row.
        fit: tv ? StackFit.loose : StackFit.passthrough,
        children: [
          Positioned.fill(child: images),
          IgnorePointer(
            child: DecoratedBox(
              decoration: tv ? _tvShade : _mobileShade,
              child: tv
                  ? _tvOverlay(screen, caption, tvDots!)
                  : _mobileOverlay(context, caption),
            ),
          ),
        ],
      ),
    );
  }

  Widget _caption(BuildContext context, bool tv) {
    final strings = context.strings;
    final metadata = [
      item.localizedSubtitle(strings),
      if (item.rating > 0) '★ ${item.rating.toStringAsFixed(1)}',
    ].where((s) => s.isNotEmpty).join('  ');
    final align = tv ? TextAlign.left : null;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      textDirection: tv ? TextDirection.ltr : null,
      children: [
        Text(
          item.localizedName(strings),
          textAlign: align,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: tv
              ? Theme.of(context).textTheme.displaySmall?.copyWith(
                  color: Colors.white,
                  fontWeight: FontWeight.w600,
                  shadows: const [Shadow(blurRadius: 4, color: Colors.black87)],
                )
              : TextStyle(
                  color: Colors.white,
                  fontSize: compact ? 23 : 29,
                  fontWeight: FontWeight.w600,
                  height: 1.2,
                ),
        ),
        if (metadata.isNotEmpty) ...[
          SizedBox(height: tv ? 6 : 4),
          Text(
            metadata,
            textAlign: align,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: tv
                ? Theme.of(context).textTheme.titleMedium
                      ?.copyWith(color: Colors.white)
                : const TextStyle(color: Colors.white70, fontSize: 13),
          ),
        ],
      ],
    );
  }

  Widget _mobileOverlay(BuildContext context, Widget caption) => Padding(
    padding: EdgeInsets.symmetric(
      horizontal: compact ? 16 : 20,
      vertical: compact ? 8 : 14,
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          context.tr('为你精选'),
          style: const TextStyle(
            color: Colors.white,
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        ),
        Padding(
          padding: EdgeInsets.only(top: compact ? 4 : 18),
          child: caption,
        ),
      ],
    ),
  );

  Widget _tvOverlay(Size screen, Widget caption, Widget dots) {
    final inset = (screen.shortestSide * .035).clamp(12.0, 36.0);
    return Padding(
      padding: EdgeInsets.fromLTRB(inset, inset * 2, inset, inset),
      child: Row(
        textDirection: TextDirection.ltr,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(flex: 3, child: caption),
          SizedBox(width: inset),
          Expanded(
            child: Align(
              alignment: Alignment.bottomRight,
              child: FittedBox(fit: BoxFit.scaleDown, child: dots),
            ),
          ),
        ],
      ),
    );
  }
}

class _HeroArtwork extends StatelessWidget {
  const _HeroArtwork({required this.server, required this.item});
  final Server server;
  final MediaItem item;

  @override
  Widget build(BuildContext context) {
    final app = AppScope.select(context, (s) => s.flag('showPreviewImage'))!;
    if (!app.flag('showPreviewImage')) return const Artwork();
    final api = app.api(server);
    if (!TvMode.of(context)) return Artwork(url: homeHeroArtwork(api, item));
    final urls = [
      api.artwork(item, 'Backdrop', 1920),
      // With no Thumb tag the API aliases this lookup to Backdrop or Primary.
      if (string(object(item.data['ImageTags'])['Thumb']).isNotEmpty)
        api.artwork(item, 'Thumb', 1920),
      api.artwork(item, 'Primary', 1200),
    ];
    Widget? fallback;
    for (final url in urls.reversed.nonNulls) {
      fallback = Artwork(
        api: api,
        url: url,
        fit: BoxFit.cover,
        fallback: fallback,
      );
    }
    return fallback ?? const Artwork();
  }
}
