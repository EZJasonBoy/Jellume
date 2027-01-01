import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../l10n/strings.dart';
import '../core/api.dart';
import '../core/skip_segments.dart';
import '../core/continuation.dart';
import '../core/state.dart';
import '../core/models.dart';
import '../core/playback_quality.dart';
import '../sync/trakt_coordinator.dart';
import '../ui/trakt_resume.dart';
import '../ui/components.dart';
import '../ui/http_confirmation.dart';
import '../ui/playback_glass.dart';
import '../ui/report_dialog.dart';
import '../ui/detail.dart';
import '../ui/theme.dart';
import '../ui/tv_mode.dart';
import 'android_tv_surface_view.dart';
import 'android_video_view.dart';
import 'danmaku.dart';
import 'danmaku_menu.dart';
import 'dlna.dart';
import 'dlna_widgets.dart';
import 'episode_list.dart';
import 'matroska_dolby_vision.dart';
import 'session.dart';
import 'segment_button.dart';
import 'queue.dart';
import 'next_episode_card.dart';
import 'battery.dart';
import 'brightness.dart';
import 'controls_area.dart';
import 'caption_panel.dart';
import 'volume.dart';
import 'gesture_surface.dart';
import 'transport_controls.dart';
import 'playback_danmaku.dart';
import 'playback_diagnostics.dart';
import 'playback_timing.dart';
import 'playback_fullscreen.dart';
import 'playback_window.dart';
import 'playback_menus.dart';
import 'subtitle_timing.dart';
import 'status_overlay.dart';
import 'player_page_menu_sheet.dart';

export 'player_page_menu_sheet.dart' show showPlaybackMenuSheet;

part 'player_page_view.dart';
part 'player_page_options.dart';

class PlayerPage extends StatefulWidget {
  final Server server;
  final MediaItem item;
  final String? sourceId;
  final bool restart;
  final TraktPlan? traktPlan;
  final PlaybackPreparation? preparation;
  final List<MediaItem> queue;
  final DlnaDiscovery Function() discoverRenderers;
  final BatteryDevice? batteryDevice;
  const PlayerPage({
    super.key,
    required this.server,
    required this.item,
    this.sourceId,
    this.restart = false,
    this.traktPlan,
    this.preparation,
    this.queue = const [],
    this.discoverRenderers = DlnaDiscovery.new,
    this.batteryDevice,
  });
  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> with WidgetsBindingObserver {
  ThemeData? _hostTheme;
  late ThemeData _playbackTheme;
  PlaybackSession? session;
  late MediaItem item = widget.item;
  PlaybackQueue? queue;
  DlnaRenderer? casting;
  final _castKey = GlobalKey<DlnaPlaybackState>();
  final brightness = PlaybackBrightness();
  final volume = PlaybackVolume();
  late final PlaybackBattery battery;
  late final PlaybackWindow playbackWindow;
  late final PlaybackFullscreen _fullscreen;
  late final _menuRoutes = PlaybackMenuRoutes(ModalRoute.of(context));
  bool switching = false, gestureDragging = false;
  Timer? hide;
  final _segmentFocus = FocusNode(debugLabel: 'Skip segment');
  bool _stopAfterEpisode = false, _dismissedNext = false;
  int _externalNoticeSeen = 0;
  bool _foreground = true;
  bool _reportScheduled = false;

  bool _canPrompt(PlaybackSession owner) =>
      mounted &&
      _foreground &&
      _canChangeMedia &&
      !menuOpen &&
      !playbackWindow.compact &&
      !playbackWindow.shouldPause &&
      identical(session, owner) &&
      ModalRoute.isCurrentOf(context) == true;

  void _promptAfterFrame(PlaybackSession owner) {
    if (_reportScheduled || !owner.hasReport() || !_canPrompt(owner)) return;
    _reportScheduled = true;
    final generation = owner.mediaGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      _reportScheduled = false;
      if (!_canPrompt(owner) || owner.mediaGeneration != generation) return;
      final report = owner.takeReport();
      if (report == null) return;
      hide?.cancel();
      await requestReport(
        context,
        owner.app.reports!,
        report,
        isValid: () => _canPrompt(owner) && owner.mediaGeneration == generation,
      );
      if (mounted && !exiting) armHide();
    });
  }

  MediaItem? get _upNext {
    final s = session;
    if (s == null ||
        !s.player.state.completed ||
        !_canControlPlayback ||
        _dismissedNext ||
        _stopAfterEpisode ||
        _timingSession != null ||
        !_foreground ||
        menuOpen ||
        playbackWindow.shouldPause ||
        playbackWindow.compact ||
        !s.app.flag('smartContinuation') ||
        ModalRoute.of(context)?.isCurrent != true) {
      return null;
    }
    return nextEpisode(queue!.items, item);
  }

  void _dismissNext() {
    setState(() {
      _dismissedNext = true;
      controls = true;
    });
    if (_tv) _focusTvTransport();
  }

  void _focusTvTransport() {
    // The transport row remounts during layout after a switch or cancellation.
    final current = session;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !identical(session, current) ||
          !_canControlPlayback ||
          !controls ||
          menuOpen ||
          ModalRoute.isCurrentOf(context) != true) {
        return;
      }
      if (_tvTransportFocus.parent != null &&
          _tvTransportFocus.canRequestFocus) {
        _tvTransportFocus.requestFocus();
      } else {
        _tvScreenFocus.requestFocus();
      }
    });
  }

  void _setStopAfterEpisode(bool value) =>
      setState(() => _stopAfterEpisode = value);

  final _tvScreenFocus = FocusNode(debugLabel: 'TV playback');
  final _tvTransportFocus = FocusNode(debugLabel: 'TV play/pause');
  bool _tv = false, _appleTv = false;
  bool _dlnaCastingEnabled = false;
  bool controls = true, menuOpen = false, fill = false, exiting = false;
  double? drag;
  double? _heldRate, _rateBeforeHold;
  late final PlaybackDanmaku _danmaku;
  List<DanmakuComment> get comments => _danmaku.comments;
  // The playback performance test injects a dense track without a server.
  set comments(List<DanmakuComment> value) => _danmaku.comments = value;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    battery = PlaybackBattery(device: widget.batteryDevice);
    playbackWindow = PlaybackWindow(
      onTogglePlayback: () {
        final s = session;
        if (s != null &&
            !s.closed &&
            s.ready &&
            !exiting &&
            !switching &&
            casting == null) {
          s.player.playOrPause();
        }
      },
    )..addListener(windowChanged);
    playbackWindow.start();
  }

  // Use physical UI pixels, independent of logical density and PiP window size.
  Size? get _androidTvDisplay => !_appleTv && TvMode.isTelevision(context)
      ? View.of(context).display.size
      : null;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final television = TvMode.of(context);
    _dlnaCastingEnabled = supportsDlnaCasting(
      television: TvMode.isTelevision(context),
    );
    final host = Theme.of(context);
    if (!identical(host, _hostTheme)) {
      _hostTheme = host;
      final base = playbackTheme(host);
      _playbackTheme = television
          ? tvTheme(base, lightweightRendering: false)
          : base;
    }

    final state = AppScope.select(
      context,
      (s) => (s.active, s.flag('smartContinuation')),
    )!;
    if (session != null) {
      if (!widget.server.sameLogin(state.active)) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !widget.server.sameLogin(state.active)) {
            unawaited(exit());
          }
        });
      }
      return;
    }
    _tv = television;
    _appleTv = TvMode.isAppleTv(context);
    _fullscreen = PlaybackFullscreen(television: TvMode.isTelevision(context))
      ..addListener(_fullscreenChanged);
    if (!_appleTv) {
      volume.start();
      if (!_tv) battery.start();
    }
    if (_tv) controls = false;
    final app = AppScope.select(context, (s) => s.settings)!;
    queue = PlaybackQueue(app.api(widget.server), item, widget.queue)
      ..addListener(update)
      ..load();
    session =
        PlaybackSession(
            app: app,
            server: widget.server,
            item: item,
            requestedSource: widget.sourceId,
            restart: widget.restart,
            traktPlan: widget.traktPlan,
            strings: context.strings,
            androidTvDisplay: _androidTvDisplay,
            appleTv: _appleTv,
          )
          ..addListener(update)
          ..open(
            preparation: widget.preparation,
            useBitratePreset: supportsDefaultPlaybackBitrate(
              television: TvMode.isTelevision(context),
            ),
          );
    if (app.flag('autoFullscreenOnPlay')) {
      unawaited(_fullscreen.toggle(enter: true));
    } else {
      unawaited(_fullscreen.refresh());
    }
    _danmaku = PlaybackDanmaku(
      app,
      widget.server,
      item,
      canStart: () => _canChangeMedia,
      confirmHttp: _confirmDanmakuHttp,
      onTrackChanged: () => setState(() {}),
    );
    unawaited(_danmaku.loadIfEnabled());
    armHide();
  }

  void update() {
    final owner = session;
    if (owner != null &&
        owner.externalPlayerNoticeRevision != _externalNoticeSeen) {
      _externalNoticeSeen = owner.externalPlayerNoticeRevision;
      final notice = owner.externalPlayerNotice;
      if (notice != null && mounted && !exiting) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !exiting) toast(context, context.tr(notice));
        });
      }
    }
    if (owner?.externalPlaybackFinished == true && !exiting) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !exiting) unawaited(exit());
      });
    }
    if (session?.player.state.completed == false) _dismissedNext = false;
    syncPlaybackWindow();
    if (mounted) setState(() {});
  }

  void windowChanged() {
    if (!mounted) return;
    if (playbackWindow.compact) gestureDragging = false;
    syncPlaybackWindow();
    setState(() {});
  }

  void _fullscreenChanged() {
    if (mounted && !exiting) setState(() {});
  }

  void syncPlaybackWindow() {
    final s = session;
    final active =
        s != null &&
        !s.closed &&
        s.ready &&
        s.error == null &&
        casting == null &&
        !switching &&
        !exiting;
    s?.captions?.setPaused(!active || playbackWindow.shouldPause);
    if (s != null && !s.closed && playbackWindow.shouldPause) {
      if (s.player.state.playing) s.player.pause();
    }
    if (!active || playbackWindow.compact || playbackWindow.shouldPause) {
      unawaited(releaseRate());
    }
    playbackWindow.configure(
      active: active,
      playing: active && s.player.state.playing,
      width: s?.player.state.width,
      height: s?.player.state.height,
    );
  }

  Future<void> cast([BuildContext? trigger]) async {
    final current = session;
    if (!_dlnaCastingEnabled ||
        current == null ||
        !current.ready ||
        menuOpen ||
        switching ||
        exiting) {
      return;
    }
    final account = current.app.activeId;
    unawaited(releaseRate());
    hide?.cancel();
    setState(() => menuOpen = true);
    try {
      final tv = await sheet<DlnaRenderer>(
        context,
        DlnaPicker(discovery: widget.discoverRenderers),
        trigger: trigger,
        dark: true,
        effect: GlassEffect.playback,
      );
      if (mounted &&
          _dlnaCastingEnabled &&
          tv != null &&
          session == current &&
          current.app.activeId == account &&
          current.ready &&
          !current.closed &&
          !switching &&
          !exiting) {
        setState(() => casting = tv);
        syncPlaybackWindow();
      }
    } finally {
      if (mounted) {
        setState(() => menuOpen = false);
        if (casting == null) armHide();
      }
    }
  }

  Future<void> enterPictureInPicture() async {
    if (!_canControlPlayback) return;
    await releaseRate();
    syncPlaybackWindow();
    final entered = await playbackWindow.enter();
    if (!entered && mounted && !exiting) {
      toast(context, context.tr('无法进入小窗，请检查系统是否允许此应用使用画中画'));
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    setState(() => _foreground = state == AppLifecycleState.resumed);
    if (state == AppLifecycleState.resumed) {
      if (session != null && !exiting) unawaited(_fullscreen.refresh());
    } else {
      releaseRate();
    }
  }

  @override
  void didChangeMetrics() {
    if (session != null && !exiting) unawaited(_fullscreen.refresh());
  }

  void armHide() {
    hide?.cancel();
    if (_tv) return;
    final seconds = session?.app.value('autoHideControlsSeconds') ?? 3;
    if (seconds <= 0) return;
    hide = Timer(Duration(milliseconds: (seconds * 1000).round()), () {
      if (mounted &&
          !menuOpen &&
          drag == null &&
          !gestureDragging &&
          !switching) {
        setState(() => controls = false);
      }
    });
  }

  void activity() {
    setState(() => controls = true);
    armHide();
  }

  // A display-name edit replaces the Server instance. Trakt and the API
  // cache need the current instance, even when the login is unchanged.
  Server? get _activeServer {
    final active = session?.app.active;
    return widget.server.sameLogin(active) ? active : null;
  }

  // Switching away from a loading or failed episode must remain possible.
  bool get _canChangeMedia {
    final owner = session;
    return owner != null &&
        !owner.closed &&
        _activeServer != null &&
        !switching &&
        !exiting &&
        casting == null;
  }

  bool get _canControlPlayback =>
      _canChangeMedia && session!.ready && session!.error == null;

  void _hideTvControls() {
    setState(() => controls = false);
    _tvScreenFocus.requestFocus();
  }

  KeyEventResult _handleTvKey(FocusNode node, KeyEvent event) {
    if (_upNext != null) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (_segmentFocus.hasFocus && key == LogicalKeyboardKey.arrowDown) {
      if (event is KeyDownEvent) {
        (controls ? _tvTransportFocus : _tvScreenFocus).requestFocus();
      }
      return KeyEventResult.handled;
    }
    final mediaKey =
        key == LogicalKeyboardKey.mediaPlayPause ||
        key == LogicalKeyboardKey.mediaPlay ||
        key == LogicalKeyboardKey.mediaPause;
    final select =
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.gameButtonA;
    final surfaceKey =
        node.hasPrimaryFocus &&
        (select ||
            key == LogicalKeyboardKey.arrowLeft ||
            key == LogicalKeyboardKey.arrowRight ||
            key == LogicalKeyboardKey.arrowUp ||
            key == LogicalKeyboardKey.arrowDown);
    if (session?.error is FormatException &&
        node.hasPrimaryFocus &&
        select &&
        !menuOpen) {
      if (event is KeyDownEvent) more(node.context);
      return KeyEventResult.handled;
    }
    if (!_canControlPlayback || (!mediaKey && !surfaceKey)) {
      return KeyEventResult.ignored;
    }
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.arrowUp && _segmentFocus.parent != null) {
      _segmentFocus.requestFocus();
      return KeyEventResult.handled;
    }
    final s = session!;
    if (mediaKey || select) {
      if (event is KeyDownEvent) {
        if (key == LogicalKeyboardKey.mediaPlay) {
          unawaited(s.player.play());
        } else if (key == LogicalKeyboardKey.mediaPause) {
          unawaited(s.player.pause());
        } else {
          unawaited(s.player.playOrPause());
        }
      }
    } else if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight) {
      final forward = key == LogicalKeyboardKey.arrowRight;
      final seconds = s.app.value(forward ? 'forwardSeconds' : 'rewindSeconds');
      final offset = Duration(milliseconds: (seconds * 1000).round());
      unawaited(s.seek(s.player.state.position + (forward ? offset : -offset)));
    } else if (event is KeyDownEvent) {
      setState(() => controls = true);
      _focusTvTransport();
    }
    return KeyEventResult.handled;
  }

  Future<void> exit() async {
    if (!mounted || exiting) return;
    final owner = session;
    final report = owner != null && _canPrompt(owner)
        ? owner.takeReport(leaving: true)
        : null;
    exiting = true;
    _menuRoutes.close();
    _danmaku.stop();
    if (casting != null) await _castKey.currentState?.finish();
    if (!mounted) return;
    syncPlaybackWindow();
    hide?.cancel();
    try {
      await session?.stop();
    } catch (_) {
      // Keep the close action usable even if a native player fails to dispose.
    }
    try {
      await brightness.close();
    } catch (_) {}
    await _fullscreen.restore().catchError((Object _) {});
    if (!mounted) return;
    if (report != null &&
        owner != null &&
        owner.server.sameLogin(owner.app.active) &&
        _foreground &&
        ModalRoute.isCurrentOf(context) == true) {
      await requestReport(
        context,
        owner.app.reports!,
        report,
        isValid: () => owner.server.sameLogin(owner.app.active),
      );
      if (!mounted) return;
    }
    final route = ModalRoute.of(context);
    if (route?.isCurrent == true) {
      Navigator.pop(context);
    } else if (route?.isActive == true) {
      Navigator.of(context).removeRoute(route!);
    }
  }

  Future<void> fullscreen() => _fullscreen.toggle();

  Future<void> _holdRate(PlaybackSession s, double rate) async {
    if (!_canControlPlayback ||
        !identical(session, s) ||
        menuOpen ||
        playbackWindow.compact ||
        playbackWindow.shouldPause ||
        _rateBeforeHold != null) {
      return;
    }
    _rateBeforeHold = s.player.state.rate;
    setState(() => _heldRate = rate);
    try {
      await s.player.setRate(rate);
    } catch (_) {
      if (!mounted || _heldRate == null || !identical(session, s)) return;
      unawaited(releaseRate());
      toast(context, context.tr('调节失败，请重试'));
    }
  }

  Future<void> releaseRate() async {
    final s = session;
    final rate = _rateBeforeHold;
    if (_heldRate == null || rate == null) return;
    setState(() => _heldRate = null);
    try {
      if (s != null && !s.closed) await s.player.setRate(rate);
    } catch (error) {
      debugPrint('Failed to restore playback rate: ${error.runtimeType}');
    } finally {
      _rateBeforeHold = null;
    }
  }

  Future<void> menu(
    String title,
    List<Widget> children, [
    BuildContext? trigger,
  ]) => _presentMenu(
    title,
    SingleChildScrollView(
      child: Column(mainAxisSize: MainAxisSize.min, children: children),
    ),
    trigger,
  );

  bool _canUseMenu(PlaybackSession? owner) =>
      mounted && owner != null && identical(session, owner) && _canChangeMedia;

  Future<void> _presentMenu(
    String title,
    Widget options,
    BuildContext? trigger, {
    double bottomSpacing = 16,
  }) async {
    if (!_canUseMenu(session)) return;
    if (!menuOpen) {
      unawaited(releaseRate());
      setState(() {
        menuOpen = true;
        controls = true;
      });
      hide?.cancel();
    }
    try {
      await showPlaybackMenuSheet(
        context,
        owner: _menuRoutes,
        title: title,
        options: options,
        trigger: trigger,
        bottomSpacing: bottomSpacing,
      );
    } finally {
      if (mounted && !exiting && !_menuRoutes.hasOpenRoutes) {
        setState(() => menuOpen = false);
        armHide();
      }
    }
  }

  PlaybackSession? _timingSession;
  PlaybackMenus? _menus;
  PlaybackMenus get menus {
    final current = session!;
    if (_menus?.session != current) {
      _menus = PlaybackMenus(
        context,
        current,
        menu,
        () => _canUseMenu(current),
        (trigger) async {
          if (!_canUseMenu(current) || _timingSession != null) return;
          setState(() => _timingSession = current);
          try {
            await showSubtitleTiming(trigger, current);
          } finally {
            if (mounted && !exiting) setState(() => _timingSession = null);
          }
        },
      );
    }
    return _menus!;
  }

  void subtitles([BuildContext? trigger]) => menus.subtitles(trigger);
  bool get subtitleLoading => _menus?.subtitleLoading ?? false;

  Future<void> screenshot() async {
    try {
      final s = session!;
      final png = s.app.text('screenshotFormat') == 'png';
      final bytes = await s.player.screenshot(
        format: png ? 'image/png' : 'image/jpeg',
      );
      if (bytes == null || !mounted) throw const FormatException('当前视频无法截图');
      await FilePicker.platform.saveFile(
        dialogTitle: context.tr('保存视频截图'),
        fileName:
            'Jellume-${DateTime.now().millisecondsSinceEpoch}.${png ? 'png' : 'jpg'}',
        bytes: bytes,
      );
    } catch (e) {
      if (mounted) toast(context, readableError(e, context.strings));
    }
  }

  Future<void> _setDanmaku(bool enabled) async {
    final current = session;
    activity();
    try {
      await _danmaku.setEnabled(enabled);
    } on PersistenceError {
      if (mounted && !exiting && session == current) {
        toast(context, context.tr('设置保存失败'));
      }
    }
  }

  Future<bool> _confirmDanmakuHttp(
    String origin,
    bool Function() current,
  ) async {
    // Automatic matching can start in didChangeDependencies.
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || !current()) return false;
    return confirmHttp(
      context,
      origin,
      warning: '连接到 {0} 时，视频文件名和搜索内容可能被截获。建议改用 HTTPS。是否继续？',
    );
  }

  bool _showSwitchButtons(PlaybackSession s) =>
      s.app.flag('showSwitchMediaButton') && queue?.hasContext == true;

  Future<void> Function()? _switchAction(int direction) =>
      !switching && queue?.adjacent(direction) != null
      ? () => adjacent(direction)
      : null;

  Future<void> adjacent(int direction) async {
    final target = queue?.adjacent(direction);
    if (target != null) await _switchTo(target);
  }

  void _resumeAfterInterruptedSwitch() {
    setState(() => switching = false);
    unawaited(_danmaku.resumeDeferredLoad());
  }

  Future<void> _switchTo(MediaItem target) async {
    final old = session;
    if (target.id == item.id || old == null || !_canChangeMedia) return;
    final rate = _rateBeforeHold ?? old.player.state.rate;
    setState(() {
      switching = true;
      controls = true;
    });
    hide?.cancel();
    syncPlaybackWindow();
    final app = old.app;
    final reports = app.reports;
    final preparation = reports == null ? null : PlaybackPreparation();
    final cancelWatch = preparation?.watchStartup(
      reports!,
      current: () =>
          mounted &&
          switching &&
          !exiting &&
          _foreground &&
          !playbackWindow.shouldPause &&
          _activeServer != null &&
          ModalRoute.isCurrentOf(context) == true,
    );
    try {
      preparation?.details.start();
      final full = target.sources.isEmpty
          ? await app.api(_activeServer!).item(target.id, old.scope)
          : target;
      preparation?.details.stop();
      if (!mounted || exiting) return;
      final active = _activeServer;
      if (active == null) return await exit();
      final targetItem = app.localItem(active, full);
      TraktStart? selected;
      if (app.trakt.appliesTo(active)) {
        selected = await resolveTraktStart(
          context,
          app,
          active,
          targetItem,
          old.scope,
          timing: preparation?.resumeCheck,
        );
        if (!mounted || exiting) return;
        if (_activeServer == null) return await exit();
        if (selected == null) {
          _resumeAfterInterruptedSwitch();
          if (_tv) _focusTvTransport();
          armHide();
          return;
        }
      }
      preparation?.handover.start();
      final replacement = PlaybackSession(
        app: app,
        server: _activeServer!,
        item: targetItem,
        traktPlan: selected?.plan,
        restart: selected?.restart ?? false,
        strings: context.strings,
        androidTvDisplay: _androidTvDisplay,
        appleTv: _appleTv,
      );
      try {
        await replacement.player.setRate(rate);
      } catch (_) {
        replacement.dispose();
        rethrow;
      }
      if (!mounted || exiting) {
        replacement.dispose();
        return;
      }
      if (_activeServer == null) {
        replacement.dispose();
        return await exit();
      }
      _danmaku.select(targetItem);
      old.removeListener(update);
      setState(() {
        _stopAfterEpisode = false;
        _dismissedNext = false;
        item = targetItem;
        drag = null;
        gestureDragging = false;
        session = replacement..addListener(update);
      });
      try {
        await old.stop();
      } catch (_) {
        // The replacement owns the controls even if native teardown fails.
      } finally {
        old.dispose();
      }
      if (!mounted || exiting) return;
      if (_activeServer == null) return await exit();
      setState(() => switching = false);
      queue!.select(item);
      cancelWatch?.call();
      preparation?.handover.stop();
      final opened = replacement.open(
        preparation: preparation,
        useBitratePreset: supportsDefaultPlaybackBitrate(
          television: TvMode.isTelevision(context),
        ),
      );
      unawaited(_danmaku.loadIfEnabled());
      armHide();
      if (_tv) {
        await opened;
        if (mounted && identical(session, replacement)) _focusTvTransport();
      }
    } catch (e, stack) {
      if (mounted && !exiting) {
        _resumeAfterInterruptedSwitch();
        if (e is Cancelled || _activeServer == null) return;
        toast(context, context.tr('视频切换失败，请关闭播放后重试'));
        if (reports != null && _canPrompt(old)) {
          final report = preparation?.failureReport(reports.device, e, stack);
          if (report != null) {
            await requestReport(
              context,
              reports,
              report,
              isValid: () => _canPrompt(old),
            );
          }
        }
      }
    } finally {
      cancelWatch?.call();
    }
  }

  void _toggleFill() => setState(() => fill = !fill);

  void _toggleControls() {
    setState(() => controls = !controls);
    if (controls) armHide();
  }

  void _setDrag(double? value) => setState(() => drag = value);

  void _endCasting() {
    setState(() {
      casting = null;
      controls = true;
    });
    syncPlaybackWindow();
    if (!exiting) {
      unawaited(_danmaku.resumeDeferredLoad());
      armHide();
    }
  }

  @override
  void dispose() {
    hide?.cancel();
    _segmentFocus.dispose();
    _tvScreenFocus.dispose();
    _tvTransportFocus.dispose();
    WidgetsBinding.instance.removeObserver(this);
    playbackWindow.removeListener(windowChanged);
    playbackWindow.dispose();
    _danmaku.dispose();
    queue?.removeListener(update);
    queue?.dispose();
    battery.dispose();
    volume.dispose();
    brightness.close().catchError((Object _) {});
    session?.removeListener(update);
    session?.dispose();
    if (session != null) {
      _fullscreen.removeListener(_fullscreenChanged);
      unawaited(_fullscreen.restore().catchError((Object _) {}));
      _fullscreen.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Theme(
    data: _playbackTheme,
    child: _tv
        ? Focus(
            autofocus: true,
            focusNode: _tvScreenFocus,
            // The video receives keys explicitly when the bars are hidden.
            // It must not be a stop between the timeline and the close button.
            skipTraversal: true,
            onKeyEvent: _handleTvKey,
            child: Builder(builder: _buildPlayer),
          )
        : Builder(builder: _buildPlayer),
  );
}
