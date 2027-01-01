part of 'player_page.dart';

extension _PlayerPageView on _PlayerPageState {
  Widget _buildPlayer(BuildContext context) {
    final s = session;
    if (s != null) _promptAfterFrame(s);
    final next = _upNext;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (popped) return;
        if (next != null) {
          _dismissNext();
        } else if (_tv && !controls && _segmentFocus.hasFocus) {
          _tvScreenFocus.requestFocus();
        } else if (_tv && controls && _canControlPlayback) {
          _hideTvControls();
        } else {
          unawaited(exit());
        }
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: _playerBody(context, s, next),
      ),
    );
  }

  Widget _playerBody(
    BuildContext context,
    PlaybackSession? s,
    MediaItem? next,
  ) {
    final app = AppScope.select(
      context,
      (app) => (app.active, app.settingsRevision),
    );
    if (s == null) return const Center(child: CircularProgressIndicator());

    final compact = playbackWindow.compact;
    final fit = !compact && fill ? BoxFit.cover : BoxFit.contain;
    final localControls = !compact && casting == null;
    final touchControls =
        localControls && !_tv && !TvMode.isTelevision(context);
    final adjustingTiming = identical(s, _timingSession);
    if (s.app.reports != null) {
      s.diagnosticView = (
        visible:
            _foreground &&
            !switching &&
            !exiting &&
            !playbackWindow.shouldPause &&
            ModalRoute.isCurrentOf(context) == true,
        controls: controls,
        danmaku: s.app.flag('danmakuEnabled') && comments.isNotEmpty,
        danmakuLoading: _danmaku.loading,
        refreshHz: View.of(context).display.refreshRate,
      );
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        if (s.tvSurface case final surface?)
          AndroidTvSurfaceView(
            key: ObjectKey(surface),
            surface: surface,
            player: s.player,
            fit: fit,
          ),
        _video(s, fit),
        if (casting == null &&
            (s.captions != null || s.androidDolby?.externalCaptions != null))
          CaptionOverlay(
            session: s,
            controls: localControls && controls && !menuOpen,
            adjustingTiming: adjustingTiming,
          ),
        if (localControls) ...[
          if (s.app.flag('danmakuEnabled') && comments.isNotEmpty)
            _danmakuLayer(s),
          if (touchControls) _gestureSurface(context, s),
          if (s.error == null &&
              (switching || s.loading || s.player.state.buffering))
            Center(child: PlaybackLoadingIndicator(cacheSpeed: s.cacheSpeed)),
          if (_heldRate case final double rate when touchControls)
            _rateIndicator(rate),
          if (s.error case final error?) _playbackError(context, s, error),
          _topBar(context, s),
          if (next == null && !switching)
            _bottomControls(
              context,
              s,
              adjustingTiming: adjustingTiming,
              skipEnabled: _skipEnabled(s, app),
            ),
        ],
        if (next != null) _nextCard(s, next),
        if (casting case final tv?)
          DlnaPlayback(
            key: _castKey,
            session: s,
            renderer: tv,
            onEnd: _endCasting,
          ),
      ],
    );
  }

  Widget _video(PlaybackSession s, BoxFit fit) {
    if (s.androidDolby case final player?) {
      return AndroidDolbyVideoView(
        key: ObjectKey(player),
        player: player,
        fit: fit,
      );
    }
    if (s.applePlayer case final player?) {
      return ExcludeFocus(key: ObjectKey(player), child: player.video(fit));
    }
    return Video(
      key: ObjectKey(s),
      controller: s.video,
      fill: s.tvSurface == null ? Colors.black : Colors.transparent,
      controls: NoVideoControls,
      subtitleViewConfiguration: SubtitleViewConfiguration(
        style: const SubtitleViewConfiguration().style.copyWith(
          fontSize: 48,
          backgroundColor: Colors.transparent,
          shadows: const [Shadow(color: Colors.black87, blurRadius: 2)],
        ),
      ),
      // This page owns lifecycle policy, including visible PiP.
      pauseUponEnteringBackgroundMode: false,
      fit: fit,
    );
  }

  Widget _danmakuLayer(PlaybackSession s) => ListenableBuilder(
    listenable: s.progress,
    builder: (_, _) {
      final state = s.player.state;
      final interpolate =
          (s.applePlayer != null || s.androidDolby != null) &&
          s.ready &&
          !switching &&
          !exiting &&
          state.playing &&
          !state.buffering &&
          !state.completed;
      return DanmakuLayer(
        key: ObjectKey(s),
        comments: comments,
        interpolationRate: interpolate ? state.rate : 0,
        time:
            state.position.inMilliseconds / 1000 + s.app.value('danmakuOffset'),
        duration:
            s.app.value('danmakuDuration') * AppState.danmakuDurationScale,
        fontSize: s.app.value('danmakuFontSize'),
        area: s.app.value('danmakuArea'),
        opacity: s.app.value('danmakuOpacity'),
      );
    },
  );

  Widget _gestureSurface(BuildContext context, PlaybackSession s) {
    // A queued swipe can run after a menu opens or the session changes.
    bool canSeek() =>
        s.ready &&
        !s.closed &&
        !switching &&
        !exiting &&
        !menuOpen &&
        !playbackWindow.shouldPause;

    return IgnorePointer(
      ignoring: switching || exiting,
      child: PlaybackGestureSurface(
        key: ObjectKey(s),
        readPosition: () => s.player.state.position,
        readDuration: () => s.player.state.duration,
        seekSecondsPerScreen: s.app.value('swipeSeekSecondsPerScreen'),
        seekEnabled: canSeek() && s.error == null,
        seek: (target) async {
          if (mounted && identical(session, s) && canSeek()) {
            await s.seek(target);
          }
        },
        brightness: brightness,
        readVolume: volume.read,
        setVolume: volume.set,
        onStart: () {
          gestureDragging = true;
          hide?.cancel();
          releaseRate();
        },
        onEnd: () {
          gestureDragging = false;
          armHide();
        },
        onError: (_) => toast(context, context.tr('调节失败，请重试')),
        onTap: _toggleControls,
        onDoubleTap: () => s.player.playOrPause(),
        onLongPressStart: (details) {
          final left =
              details.localPosition.dx < MediaQuery.sizeOf(context).width / 2;
          _holdRate(
            s,
            s.app.value(left ? 'longPressLeftRate' : 'longPressRightRate'),
          );
        },
        onLongPressEnd: (_) => releaseRate(),
        onLongPressCancel: releaseRate,
      ),
    );
  }

  Widget _rateIndicator(double rate) => IgnorePointer(
    child: SafeArea(
      left: false,
      right: false,
      child: Align(
        alignment: const Alignment(0, -.32),
        child: PlaybackGlass.controls(
          radius: 20,
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
          child: Semantics(
            liveRegion: true,
            child: Text(
              '${rate}x',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 20,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
      ),
    ),
  );

  Widget _playbackError(BuildContext context, PlaybackSession s, Object error) {
    final showSettings = error is FormatException;
    return SafeArea(
      child: FeedbackPane(
        effect: GlassEffect.playback,
        title: context.tr('播放失败'),
        message: readableError(error, context.strings),
        footnote: s.playbackFailureDetail,
        retry: showSettings ? null : s.retry,
        actionLabel: showSettings ? context.tr('播放设置') : null,
        onAction: showSettings ? more : null,
      ),
    );
  }

  Widget _nextCard(PlaybackSession s, MediaItem next) => NextEpisodeCard(
    key: ValueKey((s, next.id)),
    next: next,
    onCancel: _dismissNext,
    onPlay: () {
      if (_upNext?.id != next.id) return;
      _dismissNext();
      unawaited(_switchTo(next));
    },
  );

  Widget _topBar(BuildContext context, PlaybackSession s) => PlaybackTopBar(
    visible: !menuOpen && (controls || s.error != null || s.loading),
    castButton: _dlnaCastingEnabled
        ? Builder(
            builder: (trigger) => IconButton(
              tooltip: context.tr('DLNA 投屏'),
              onPressed: _canControlPlayback ? () => cast(trigger) : null,
              icon: const Icon(Icons.cast, size: 21),
            ),
          )
        : null,
    onClose: exit,
    titleLogo: _titleLogo(context, s),
    cacheSpeed: s.cacheSpeed,
    battery: battery,
  );

  Widget _titleLogo(BuildContext context, PlaybackSession session) {
    final scale = PlaybackBar.scaleOf(context);
    final api = session.app.api(session.server);
    final logo = session.app.flag('showPreviewImage')
        ? api.artwork(session.item, 'Logo', 600)
        : null;
    return Semantics(
      label: session.item.localizedDisplayTitle(context.strings),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 168 * scale,
          maxHeight: 40 * scale,
        ),
        child: SizedBox(
          height: 40 * scale,
          child: logo == null
              ? null
              : Artwork(
                  api: api,
                  url: logo,
                  fit: BoxFit.contain,
                  alignment: Alignment.centerLeft,
                  fallback: const SizedBox.shrink(),
                ),
        ),
      ),
    );
  }

  Widget _bottomControls(
    BuildContext context,
    PlaybackSession s, {
    required bool adjustingTiming,
    required bool skipEnabled,
  }) {
    final scale = PlaybackBar.scaleOf(context);
    final playing = s.player.state.playing;
    Widget? skip;
    if (skipEnabled && _canControlPlayback) {
      // Keep the skip slot while the menu owns focus.
      skip = menuOpen || adjustingTiming
          ? const SizedBox.shrink()
          : _skipButton(s);
    }
    final panel = LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _timeline(s, width, scale),
            _transport(context, s, width, playing: playing),
          ],
        );
      },
    );
    return PlaybackControlsArea(
      hidden: adjustingTiming,
      avoidAndroidFold: skipEnabled,
      child: Align(
        alignment: Alignment.bottomCenter,
        child: PlaybackBottomControls(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 6) * scale,
          skip: skip,
          visible: controls && !menuOpen,
          behindMenu: _tv && menuOpen,
          child: PlaybackControlSurface(child: panel),
        ),
      ),
    );
  }

  bool _skipEnabled(PlaybackSession s, AppState? app) =>
      !s.player.state.completed &&
      s.server.sameLogin(app?.active) &&
      app?.flag('skipSegmentButton') == true;

  Widget _skipButton(PlaybackSession s) {
    return FutureBuilder<List<Json>>(
      key: ObjectKey(s),
      future: s.skipMarkers,
      builder: (context, snapshot) {
        if (!snapshot.hasData ||
            s.closed ||
            !s.server.sameLogin(s.app.active)) {
          return const SizedBox.shrink();
        }
        final state = s.player.state;
        return SegmentButton(
          progress: s.progress,
          position: () => s.player.state.position.inMilliseconds,
          segments: resolveSegments(
            s.item,
            snapshot.data!,
            state.duration.inMilliseconds,
            intro: skipSeconds(s.app.settings, s.seasonKey, SegmentKind.intro),
            outro: skipSeconds(s.app.settings, s.seasonKey, SegmentKind.outro),
          ),
          focusNode: _segmentFocus,
          restoreFocus: () {
            if (_tv) {
              (controls ? _tvTransportFocus : _tvScreenFocus).requestFocus();
            }
          },
          seek: (target) async {
            if (_canControlPlayback &&
                identical(s, session) &&
                _skipEnabled(s, s.app) &&
                !menuOpen) {
              await s.seek(target);
            }
          },
        );
      },
    );
  }

  Widget _timeline(PlaybackSession s, double width, double scale) {
    final timeStyle = TextStyle(
      color: Colors.white,
      shadows: [Shadow(blurRadius: 4 * scale, color: Colors.black)],
      fontSize: 13,
      fontWeight: FontWeight.w600,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    Widget timestamp(Duration value) => ConstrainedBox(
      constraints: BoxConstraints(maxWidth: width * .25),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(clockTime(value), style: timeStyle),
      ),
    );

    return ListenableBuilder(
      listenable: s.progress,
      builder: (context, _) {
        final state = s.player.state;
        final progress = drag ?? state.position.inMilliseconds.toDouble();
        return PlaybackBarFade.foreground(
          Row(
            children: [
              timestamp(Duration(milliseconds: progress.round())),
              Expanded(child: _seekSlider(context, s, progress, scale)),
              timestamp(state.duration),
            ],
          ),
        );
      },
    );
  }

  Widget _seekSlider(
    BuildContext context,
    PlaybackSession s,
    double progress,
    double scale,
  ) {
    final state = s.player.state;
    final duration = state.duration.inMilliseconds.toDouble();
    final canSeek = duration > 0;
    final accent = glassControlForeground(
      Theme.of(context).colorScheme,
      brightness: Brightness.dark,
    );
    final slider = Slider(
      value: canSeek ? progress.clamp(0, duration) : 0,
      max: canSeek ? duration : 1,
      secondaryTrackValue: canSeek
          ? state.buffer.inMilliseconds.toDouble().clamp(0, duration)
          : 0,
      activeColor: accent,
      secondaryActiveColor: accent.withValues(alpha: .38),
      inactiveColor: accent.withValues(alpha: .18),
      onChangeStart: (_) => hide?.cancel(),
      onChanged: canSeek ? _setDrag : null,
      onChangeEnd: (value) {
        s.seek(Duration(milliseconds: value.round()));
        _setDrag(null);
        armHide();
      },
    );
    return SliderTheme(
      data: SliderTheme.of(context).copyWith(
        trackHeight: 4 * scale,
        thumbShape: RoundSliderThumbShape(enabledThumbRadius: 6 * scale),
        overlayShape: RoundSliderOverlayShape(overlayRadius: 14 * scale),
      ),
      child: playbackSliderNavigation(context, _tvTransportFocus, slider),
    );
  }

  Widget _transport(
    BuildContext context,
    PlaybackSession s,
    double width, {
    required bool playing,
  }) {
    final rewind = s.app.value('rewindSeconds').round();
    final forward = s.app.value('forwardSeconds').round();
    final showSeek =
        !switching && (s.app.flag('showSkipButtons') || (!_tv && width > 600));

    void seekBy(int seconds) {
      s.seek(s.player.state.position + Duration(seconds: seconds));
      activity();
    }

    return PlaybackTransportControls(
      playPauseFocusNode: _tv ? _tvTransportFocus : null,
      playing: playing,
      rewindSeconds: rewind,
      forwardSeconds: forward,
      showSwitch: _showSwitchButtons(s),
      onPrevious: _switchAction(-1),
      onNext: _switchAction(1),
      onPlayPause: switching || s.loading || s.error != null
          ? null
          : () {
              s.player.playOrPause();
              activity();
            },
      onRewind: showSeek ? () => seekBy(-rewind) : null,
      onForward: showSeek ? () => seekBy(forward) : null,
      actions: _quickActions(context, s, width),
      settingsButton: _menuButton(
        context.tr('更多播放设置'),
        CupertinoIcons.ellipsis,
        more,
      ),
      fullscreenButton: _tv
          ? null
          : IconButton(
              tooltip: context.tr(_fullscreen.tooltipKey),
              onPressed: exiting ? null : fullscreen,
              icon: Icon(
                _fullscreen.showExitIcon
                    ? CupertinoIcons.fullscreen_exit
                    : CupertinoIcons.fullscreen,
              ),
            ),
    );
  }

  List<Widget> _quickActions(
    BuildContext context,
    PlaybackSession s,
    double width,
  ) => [
    if (!_tv && playbackWindow.supported && !s.app.flag('pipInMenu'))
      IconButton(
        tooltip: context.tr('小窗播放'),
        onPressed: !s.ready || s.error != null || exiting
            ? null
            : enterPictureInPicture,
        icon: const Icon(Icons.picture_in_picture_alt),
      ),
    if (!s.app.flag('danmakuInMenu'))
      IconButton(
        tooltip: context.tr('弹幕'),
        onPressed: () => _setDanmaku(!s.app.flag('danmakuEnabled')),
        icon: Icon(
          s.app.flag('danmakuEnabled')
              ? CupertinoIcons.text_bubble
              : CupertinoIcons.bubble_left,
        ),
      ),
    if ((_tv || width > 500) && !s.app.flag('subtitlesInMenu'))
      _menuButton(context.tr('字幕'), CupertinoIcons.captions_bubble, subtitles),
  ];

  Widget _menuButton(
    String tooltip,
    IconData icon,
    ValueChanged<BuildContext> open,
  ) => Builder(
    builder: (trigger) => IconButton(
      tooltip: tooltip,
      onPressed: () => open(trigger),
      icon: Icon(icon),
    ),
  );
}
