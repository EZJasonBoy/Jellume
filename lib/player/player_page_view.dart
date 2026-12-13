part of 'player_page.dart';

extension _PlayerPageView on _PlayerPageState {
  Widget _titleLogo(BuildContext context, PlaybackSession session) {
    final api = session.app.api(session.server);
    final logo = session.app.flag('showPreviewImage')
        ? api.artwork(session.item, 'Logo', 600)
        : null;
    return Semantics(
      label: session.item.localizedDisplayTitle(context.strings),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 168, maxHeight: 40),
        child: SizedBox(
          height: 40,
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

  Widget _skipButton(PlaybackSession s) {
    return FutureBuilder<List<Json>>(
      key: ObjectKey(s),
      future: s.skipMarkers,
      builder: (context, snapshot) {
        if (!snapshot.hasData || s.closed || s.app.active != s.server) {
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
                !s.player.state.completed &&
                s.app.active == s.server &&
                s.app.flag('skipSegmentButton') &&
                !menuOpen) {
              await s.seek(target);
            }
          },
        );
      },
    );
  }

  Widget _buildPlayer(BuildContext context) {
    final s = session;
    final app = AppScope.select(
      context,
      (app) => (app.active, app.settingsRevision),
    );
    final skipEnabled =
        s != null &&
        !s.player.state.completed &&
        app?.active == s.server &&
        app?.flag('skipSegmentButton') == true;
    final state = s?.player.state;
    final adjustingTiming = s != null && identical(s, _timingSession);
    final compact = playbackWindow.compact;
    final localControls = !compact && casting == null;
    final touchControls =
        localControls && !_tv && !TvMode.isTelevision(context);
    final fit = !compact && fill ? BoxFit.cover : BoxFit.contain;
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
        body: s == null
            ? const Center(child: CircularProgressIndicator())
            : Stack(
                fit: StackFit.expand,
                children: [
                  if (s.appleTvPlayer case final player?)
                    KeyedSubtree(key: ObjectKey(s), child: player.video(fit))
                  else
                    Video(
                      key: ObjectKey(s),
                      controller: s.video,
                      controls: NoVideoControls,
                      subtitleViewConfiguration: SubtitleViewConfiguration(
                        style: const SubtitleViewConfiguration().style.copyWith(
                          fontSize: 48,
                          backgroundColor: Colors.transparent,
                          shadows: const [
                            Shadow(color: Colors.black87, blurRadius: 2),
                          ],
                        ),
                      ),
                      // This page owns lifecycle policy, including visible PiP.
                      pauseUponEnteringBackgroundMode: false,
                      fit: fit,
                    ),
                  if (casting == null && s.captions != null)
                    CaptionOverlay(
                      session: s,
                      controls: localControls && controls,
                      adjustingTiming: adjustingTiming,
                    ),
                  if (localControls &&
                      s.app.flag('danmakuEnabled') &&
                      comments.isNotEmpty)
                    ListenableBuilder(
                      listenable: s.progress,
                      builder: (_, _) => DanmakuLayer(
                        key: ObjectKey(s),
                        comments: comments,
                        interpolationRate:
                            s.appleTvPlayer != null &&
                                s.ready &&
                                !switching &&
                                !exiting &&
                                s.player.state.playing &&
                                !s.player.state.buffering &&
                                !s.player.state.completed
                            ? s.player.state.rate
                            : 0,
                        time:
                            s.player.state.position.inMilliseconds / 1000 +
                            s.app.value('danmakuOffset'),
                        duration:
                            s.app.value('danmakuDuration') *
                            AppState.danmakuDurationScale,
                        fontSize: s.app.value('danmakuFontSize'),
                        area: s.app.value('danmakuArea'),
                        opacity: s.app.value('danmakuOpacity'),
                      ),
                    ),
                  if (touchControls)
                    IgnorePointer(
                      ignoring: switching || exiting,
                      child: PlaybackGestureSurface(
                        key: ObjectKey(s),
                        readPosition: () => s.player.state.position,
                        readDuration: () => s.player.state.duration,
                        seekSecondsPerScreen: s.app.value(
                          'swipeSeekSecondsPerScreen',
                        ),
                        seekEnabled:
                            s.ready &&
                            !s.closed &&
                            s.error == null &&
                            !switching &&
                            !exiting &&
                            !menuOpen &&
                            !playbackWindow.shouldPause,
                        seek: (target) async {
                          if (!mounted ||
                              exiting ||
                              switching ||
                              menuOpen ||
                              playbackWindow.shouldPause ||
                              !identical(session, s) ||
                              s.closed ||
                              !s.ready) {
                            return;
                          }
                          await s.seek(target);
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
                        onLongPressStart: (details) => _holdRate(
                          s,
                          details.localPosition.dx <
                                  MediaQuery.sizeOf(context).width / 2
                              ? s.app.value('longPressLeftRate')
                              : s.app.value('longPressRightRate'),
                        ),
                        onLongPressEnd: (_) => releaseRate(),
                        onLongPressCancel: releaseRate,
                      ),
                    ),
                  if (localControls &&
                      (switching || s.loading || (state?.buffering ?? false)))
                    Center(
                      child: PlaybackLoadingIndicator(cacheSpeed: s.cacheSpeed),
                    ),
                  if (_heldRate case final double rate when touchControls)
                    IgnorePointer(
                      child: SafeArea(
                        left: false,
                        right: false,
                        child: Align(
                          alignment: const Alignment(0, -.32),
                          child: PlaybackGlass.controls(
                            radius: 20,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 18,
                              vertical: 8,
                            ),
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
                    ),
                  if (localControls && s.error != null)
                    SafeArea(
                      child: FeedbackPane(
                        effect: GlassEffect.playback,
                        title: context.tr('播放失败'),
                        message: readableError(s.error!, context.strings),
                        retry: s.error is FormatException ? null : s.retry,
                        actionLabel: s.error is FormatException
                            ? context.tr('播放设置')
                            : null,
                        onAction: s.error is FormatException ? more : null,
                      ),
                    ),
                  if (localControls &&
                      (controls || s.error != null || s.loading))
                    PlaybackTopBar(
                      onClose: exit,
                      titleLogo: _titleLogo(context, s),
                      cacheSpeed: s.cacheSpeed,
                      battery: battery,
                    ),
                  if (localControls &&
                      next == null &&
                      (controls || skipEnabled) &&
                      !switching)
                    PlaybackControlsArea(
                      hidden: adjustingTiming,
                      avoidAndroidFold: skipEnabled,
                      child: Align(
                        alignment: Alignment.bottomCenter,
                        child: PlaybackBottomControls(
                          padding: EdgeInsets.all(_tv ? 28 : 12),
                          skip:
                              skipEnabled &&
                                  _canControlPlayback &&
                                  !menuOpen &&
                                  !adjustingTiming
                              ? _skipButton(s)
                              : null,
                          visible: controls,
                          child: PlaybackGlass.controls(
                            radius: 26,
                            padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
                            child: LayoutBuilder(
                              builder: (context, c) {
                                final rewindSeconds = s.app
                                    .value('rewindSeconds')
                                    .round();
                                final forwardSeconds = s.app
                                    .value('forwardSeconds')
                                    .round();
                                return Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    ListenableBuilder(
                                      listenable: s.progress,
                                      builder: (context, _) {
                                        final state = s.player.state;
                                        final accent = glassControlForeground(
                                          Theme.of(context).colorScheme,
                                        );
                                        final duration = state
                                            .duration
                                            .inMilliseconds
                                            .toDouble();
                                        final progress =
                                            drag ??
                                            state.position.inMilliseconds
                                                .toDouble();
                                        return Row(
                                          children: [
                                            Text(
                                              clockTime(
                                                Duration(
                                                  milliseconds: progress
                                                      .round(),
                                                ),
                                              ),
                                              style: const TextStyle(
                                                color: Colors.white,
                                                fontSize: 11,
                                              ),
                                            ),
                                            Expanded(
                                              child: SliderTheme(
                                                data: SliderTheme.of(context).copyWith(
                                                  trackHeight: 3,
                                                  thumbShape:
                                                      const RoundSliderThumbShape(
                                                        enabledThumbRadius: 5,
                                                      ),
                                                  overlayShape:
                                                      const RoundSliderOverlayShape(
                                                        overlayRadius: 14,
                                                      ),
                                                ),
                                                child: tvSliderNavigation(
                                                  context,
                                                  Slider(
                                                    value: duration <= 0
                                                        ? 0
                                                        : progress.clamp(
                                                            0,
                                                            duration,
                                                          ),
                                                    max: duration <= 0
                                                        ? 1
                                                        : duration,
                                                    secondaryTrackValue:
                                                        duration <= 0
                                                        ? 0
                                                        : state
                                                              .buffer
                                                              .inMilliseconds
                                                              .toDouble()
                                                              .clamp(
                                                                0,
                                                                duration,
                                                              ),
                                                    activeColor: accent,
                                                    secondaryActiveColor: accent
                                                        .withValues(alpha: .38),
                                                    inactiveColor: accent
                                                        .withValues(alpha: .18),
                                                    onChangeStart: (_) {
                                                      hide?.cancel();
                                                    },
                                                    onChanged: duration <= 0
                                                        ? null
                                                        : _setDrag,
                                                    onChangeEnd: (value) {
                                                      s.seek(
                                                        Duration(
                                                          milliseconds: value
                                                              .round(),
                                                        ),
                                                      );
                                                      _setDrag(null);
                                                      armHide();
                                                    },
                                                  ),
                                                ),
                                              ),
                                            ),
                                            Text(
                                              clockTime(state.duration),
                                              style: const TextStyle(
                                                color: Colors.white,
                                                fontSize: 11,
                                              ),
                                            ),
                                          ],
                                        );
                                      },
                                    ),
                                    PlaybackTransportControls(
                                      playPauseFocusNode: _tv
                                          ? _tvTransportFocus
                                          : null,
                                      playing: state!.playing,
                                      rewindSeconds: rewindSeconds,
                                      forwardSeconds: forwardSeconds,
                                      showSwitch:
                                          s.app.flag('showSwitchMediaButton') &&
                                          queue?.hasContext == true,
                                      onPrevious:
                                          !switching &&
                                              queue?.adjacent(-1) != null
                                          ? () => adjacent(-1)
                                          : null,
                                      onNext:
                                          !switching &&
                                              queue?.adjacent(1) != null
                                          ? () => adjacent(1)
                                          : null,
                                      onPlayPause:
                                          switching ||
                                              s.loading ||
                                              s.error != null
                                          ? null
                                          : () {
                                              s.player.playOrPause();
                                              activity();
                                            },
                                      onRewind:
                                          !switching &&
                                              (_tv ||
                                                  s.app.flag(
                                                    'showSkipButtons',
                                                  ) ||
                                                  c.maxWidth > 600)
                                          ? () {
                                              s.seek(
                                                s.player.state.position -
                                                    Duration(
                                                      seconds: rewindSeconds,
                                                    ),
                                              );
                                              activity();
                                            }
                                          : null,
                                      onForward:
                                          !switching &&
                                              (_tv ||
                                                  s.app.flag(
                                                    'showSkipButtons',
                                                  ) ||
                                                  c.maxWidth > 600)
                                          ? () {
                                              s.seek(
                                                s.player.state.position +
                                                    Duration(
                                                      seconds: forwardSeconds,
                                                    ),
                                              );
                                              activity();
                                            }
                                          : null,
                                      actions: [
                                        if (!_tv && playbackWindow.supported)
                                          IconButton(
                                            tooltip: context.tr('小窗播放'),
                                            onPressed:
                                                !s.ready ||
                                                    s.error != null ||
                                                    exiting
                                                ? null
                                                : enterPictureInPicture,
                                            icon: const Icon(
                                              Icons.picture_in_picture_alt,
                                            ),
                                          ),
                                        IconButton(
                                          tooltip: context.tr('弹幕'),
                                          onPressed: () {
                                            s.app.setSetting(
                                              'danmakuEnabled',
                                              !s.app.flag('danmakuEnabled'),
                                            );
                                            if (comments.isEmpty &&
                                                s.app.flag('danmakuEnabled')) {
                                              loadDanmaku();
                                            }
                                            activity();
                                          },
                                          icon: Icon(
                                            s.app.flag('danmakuEnabled')
                                                ? CupertinoIcons.text_bubble
                                                : CupertinoIcons.bubble_left,
                                          ),
                                        ),
                                        if (_tv || c.maxWidth > 500)
                                          Builder(
                                            builder: (trigger) => IconButton(
                                              tooltip: context.tr('字幕'),
                                              onPressed: () =>
                                                  subtitles(trigger),
                                              icon: const Icon(
                                                CupertinoIcons.captions_bubble,
                                              ),
                                            ),
                                          ),
                                        Builder(
                                          builder: (trigger) => IconButton(
                                            tooltip: context.tr('更多播放设置'),
                                            onPressed: () => more(trigger),
                                            icon: const Icon(
                                              CupertinoIcons.ellipsis,
                                            ),
                                          ),
                                        ),
                                        if (_dlnaCastingEnabled &&
                                            MediaQuery.orientationOf(context) ==
                                                Orientation.landscape)
                                          Builder(
                                            builder: (trigger) => IconButton(
                                              tooltip: context.tr('DLNA 投屏'),
                                              onPressed:
                                                  s.ready && s.error == null
                                                  ? () => cast(trigger)
                                                  : null,
                                              icon: const Icon(Icons.cast),
                                            ),
                                          ),
                                        if (!_tv)
                                          IconButton(
                                            tooltip: context.tr(
                                              _fullscreen.tooltipKey,
                                            ),
                                            onPressed: exiting
                                                ? null
                                                : fullscreen,
                                            icon: Icon(
                                              _fullscreen.showExitIcon
                                                  ? CupertinoIcons
                                                        .fullscreen_exit
                                                  : CupertinoIcons.fullscreen,
                                            ),
                                          ),
                                      ],
                                    ),
                                  ],
                                );
                              },
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (next != null)
                    NextEpisodeCard(
                      key: ValueKey((s, next.id)),
                      next: next,
                      onCancel: _dismissNext,
                      onPlay: () {
                        if (_upNext?.id != next.id) return;
                        _dismissNext();
                        unawaited(_switchTo(next));
                      },
                    ),
                  if (casting case final tv?)
                    DlnaPlayback(
                      key: _castKey,
                      session: s,
                      renderer: tv,
                      onEnd: _endCasting,
                    ),
                ],
              ),
      ),
    );
  }
}
