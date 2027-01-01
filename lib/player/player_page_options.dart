part of 'player_page.dart';

extension _PlayerPageOptions on _PlayerPageState {
  Future<void> danmakuMenu([BuildContext? trigger]) => _presentMenu(
    context.tr('弹幕来源'),
    DanmakuMenu(controller: _danmaku, appleTv: _appleTv),
    trigger,
    bottomSpacing: 12,
  );

  void _seasonDurations(PlaybackSession s, BuildContext trigger) {
    final key = s.seasonKey!;
    final seconds = {
      for (final kind in SegmentKind.values)
        kind.name: skipSeconds(s.app.settings, key, kind),
    };
    bool saving = false;
    _presentMenu(
      context.tr('本季片头片尾时长'),
      StatefulBuilder(
        builder: (sheet, refresh) => SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(sheet.tr('仅在缺少标记和明确章节时使用，设为 0 秒停用。')),
              for (final kind in SegmentKind.values) ...[
                Text(
                  sheet.tr(
                    kind == SegmentKind.intro ? '片头 {0} 秒' : '片尾 {0} 秒',
                    [seconds[kind.name]!],
                  ),
                ),
                tvSliderNavigation(
                  sheet,
                  Slider(
                    max: 600,
                    divisions: 600,
                    value: seconds[kind.name]!.toDouble(),
                    onChanged: (value) {
                      if (!saving) {
                        refresh(() => seconds[kind.name] = value.round());
                      }
                    },
                  ),
                ),
              ],
              FilledButton(
                onPressed: () async {
                  if (saving || !_canUseMenu(s)) return;
                  saving = true;
                  try {
                    await s.app.setSetting(key, Map.of(seconds));
                    if (sheet.mounted &&
                        ModalRoute.of(sheet)?.isCurrent == true) {
                      Navigator.pop(sheet);
                    }
                  } catch (_) {
                    if (sheet.mounted) toast(sheet, sheet.tr('设置保存失败'));
                  } finally {
                    saving = false;
                  }
                },
                child: Text(sheet.tr('保存')),
              ),
            ],
          ),
        ),
      ),
      trigger,
    );
  }

  void _episodes(BuildContext trigger) {
    final settings = ModalRoute.of(trigger);
    if (settings == null || !settings.isCurrent) return;
    final season = item.seasonNumber;
    _presentMenu(
      [
        context.tr('剧集'),
        if (season != null) context.tr('第{0}季', [season]),
      ].join(' · '),
      Builder(
        builder: (sheet) => PlaybackEpisodeList(
          queue: queue!,
          playing: item,
          onSelected: (episode) =>
              _afterMenu(sheet, () => _switchTo(episode), parent: settings),
        ),
      ),
      trigger,
      bottomSpacing: 10,
    );
  }

  Widget playbackSubmenu(
    IconData icon,
    String title,
    void Function(BuildContext) open, {
    Key? key,
  }) => Builder(
    key: key ?? ValueKey(title),
    builder: (trigger) => ListTile(
      leading: Icon(icon),
      title: Text(title),
      trailing: Icon(
        CupertinoIcons.chevron_right,
        size: 16 * PlaybackBar.scaleOf(trigger),
      ),
      onTap: () => open(trigger),
    ),
  );

  // Closing drawers still listen to the session during their exit animation.
  // Remove them before replacing the session or capturing it for PiP.
  Future<void> _afterMenu(
    BuildContext row,
    Future<void> Function() action, {
    ModalRoute<Object?>? parent,
  }) async {
    final route = ModalRoute.of(row);
    final current = session;
    final media = item;
    if (route == null || !route.isCurrent || !_canUseMenu(current)) return;
    final playerRoute = ModalRoute.of(context);
    Navigator.pop(row);
    if (parent != null) {
      if (!parent.isCurrent) return;
      parent.navigator!.pop();
      await parent.completed;
    }
    await route.completed;
    if (!_canUseMenu(current) ||
        menuOpen ||
        item != media ||
        playerRoute?.isCurrent != true) {
      return;
    }
    await action();
  }

  void more([BuildContext? trigger]) {
    final s = session!;
    final changes = Listenable.merge([s, queue, playbackWindow, s.app]);
    _presentMenu(
      context.tr('播放设置'),
      StreamBuilder(
        stream: s.player.stream.rate,
        builder: (_, _) => ListenableBuilder(
          listenable: changes,
          builder: (sheet, _) => SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final option in _moreOptions(sheet, s))
                  if (_tv)
                    Focus(
                      canRequestFocus: false,
                      child: TvFocusHighlight(radius: 16, child: option),
                    )
                  else
                    option,
              ],
            ),
          ),
        ),
      ),
      trigger,
    );
  }

  List<Widget> _moreOptions(BuildContext sheet, PlaybackSession s) {
    final state = s.player.state;
    final subtitlesFirst = s.app.flag('subtitlesInMenu');
    final subtitleButton = playbackSubmenu(
      CupertinoIcons.captions_bubble,
      context.tr('字幕'),
      subtitles,
    );
    return [
      if (subtitlesFirst) subtitleButton,
      if (s.app.flag('danmakuInMenu'))
        SwitchListTile.adaptive(
          secondary: const Icon(CupertinoIcons.text_bubble),
          title: Text(context.tr('弹幕')),
          value: s.app.flag('danmakuEnabled'),
          onChanged: _setDanmaku,
        ),
      if (!_tv && playbackWindow.supported && s.app.flag('pipInMenu'))
        ListTile(
          leading: const Icon(Icons.picture_in_picture_alt),
          title: Text(context.tr('小窗播放')),
          onTap: _canControlPlayback
              ? () => _afterMenu(sheet, enterPictureInPicture)
              : null,
        ),
      if (item.isEpisode && s.app.flag('smartContinuation'))
        ListTile(
          leading: Icon(
            _stopAfterEpisode
                ? CupertinoIcons.checkmark_circle_fill
                : CupertinoIcons.circle,
          ),
          title: Text(context.tr('本次播完停止')),
          selected: _stopAfterEpisode,
          onTap: () {
            _setStopAfterEpisode(!_stopAfterEpisode);
            Navigator.pop(context);
          },
        ),
      playbackSubmenu(
        CupertinoIcons.speedometer,
        context.tr('播放速度 · {0}×', [state.rate]),
        (trigger) => menus.speeds(trigger),
        key: const ValueKey('playback-speed'),
      ),
      if (!_appleTv ||
          s.audioTracks.any(
            (track) =>
                track.id.startsWith('av:') || track.id.startsWith('server:'),
          ))
        playbackSubmenu(
          CupertinoIcons.speaker_2,
          context.tr('音轨'),
          (trigger) => menus.audio(trigger),
        ),
      if (!subtitlesFirst) subtitleButton,
      if (item.isEpisode)
        playbackSubmenu(
          CupertinoIcons.list_bullet,
          context.tr('剧集'),
          _episodes,
        ),
      playbackSubmenu(
        CupertinoIcons.rectangle_stack,
        context.tr('媒体版本与码率'),
        (trigger) => menus.versions(trigger),
      ),
      if (s.showDolbyDecoder) AndroidDolbyStatus(s.androidDolby),
      if (s.showIosDolbyDecoder)
        ListTile(
          leading: const Icon(Icons.info_outline),
          title: Text(
            context.tr('视频解码 · {0}', [
              s.applePlayer == null ? 'mpv' : 'AVPlayer',
            ]),
          ),
          subtitle: Text(context.tr('尚未确认动态元数据 RPU')),
        ),
      if (s.appleTvDolby case final stream?)
        ListTile(
          leading: const Icon(Icons.hdr_on),
          title: Text(
            context.tr('视频解码 · {0}', [
              stream.profile == 7 ? 'Dolby Vision 7 → 8.1' : 'Dolby Vision 8.1',
            ]),
          ),
          subtitle: Text(
            [
              'AVPlayer',
              context.tr('检测到动态元数据 RPU'),
              if (stream.audioPath.isNotEmpty) stream.audioPath,
              if (s.appleTvPlayer?.displayMatching == false)
                context.tr('如需自动切换，请在 Apple TV 上开启「匹配动态范围」'),
            ].join(' · '),
          ),
        ),
      if (s.dolbyVisionMode case final mode? when !state.completed)
        _dolbyVisionOption(sheet, s, mode),
      if (s.app.flag('skipSegmentButton') &&
          _canUseMenu(s) &&
          s.seasonKey != null)
        playbackSubmenu(
          CupertinoIcons.forward_end,
          context.tr('本季片头片尾时长'),
          (trigger) => _seasonDurations(s, trigger),
        ),
      if (item.chapters.isNotEmpty)
        playbackSubmenu(
          CupertinoIcons.list_bullet,
          context.tr('章节'),
          (trigger) => menus.chapters(trigger),
        ),
      playbackSubmenu(
        CupertinoIcons.text_bubble,
        context.tr('弹幕来源 / 导入'),
        danmakuMenu,
      ),
      ListTile(
        leading: const Icon(CupertinoIcons.arrow_up_left_arrow_down_right),
        title: Text(fill ? context.tr('画面 · 裁切填充') : context.tr('画面 · 适应窗口')),
        onTap: () {
          _toggleFill();
          Navigator.pop(context);
        },
      ),
      if (!_appleTv &&
          s.applePlayer == null &&
          s.app.flag('showScreenshotButton'))
        ListTile(
          leading: const Icon(CupertinoIcons.camera),
          title: Text(context.tr('视频截图')),
          onTap: () {
            Navigator.pop(context);
            screenshot();
          },
        ),
      playbackSubmenu(
        CupertinoIcons.info_circle,
        context.tr('媒体信息'),
        (trigger) => menu(context.tr('媒体信息'), [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: SourceInformation(source: s.source ?? {}),
          ),
        ], trigger),
      ),
      if (_showSwitchButtons(s)) ...[
        _switchOption(sheet, -1, context.tr('上一个视频')),
        _switchOption(sheet, 1, context.tr('下一个视频')),
      ],
      if (!_appleTv) _volumeControl(),
    ];
  }

  Widget _switchOption(BuildContext sheet, int direction, String title) {
    final action = _switchAction(direction);
    return ListTile(
      title: Text(title),
      enabled: action != null,
      onTap: action == null ? null : () => _afterMenu(sheet, action),
    );
  }

  Widget _dolbyVisionOption(
    BuildContext sheet,
    PlaybackSession s,
    DolbyVisionMode mode,
  ) {
    final generation = s.mediaGeneration;
    return ListTile(
      key: const ValueKey('dolby-vision-compatibility'),
      leading: const Icon(Icons.hdr_on),
      title: Text(
        mode == DolbyVisionMode.original
            ? context.tr('尝试 Dolby Vision 8.1 兼容播放')
            : context.tr('恢复 Dolby Vision 7 原片'),
      ),
      subtitle: Text(
        mode == DolbyVisionMode.original
            ? context.tr('仅本次播放，在电视上移除增强层')
            : context.tr('当前码流 · {0}', [
                mode == DolbyVisionMode.profile81
                    ? 'Dolby Vision 8.1'
                    : 'HDR10',
              ]),
      ),
      onTap: _canControlPlayback
          ? () => _afterMenu(sheet, () async {
              if (s.mediaGeneration == generation &&
                  s.dolbyVisionMode == mode) {
                await s.toggleDolbyVision();
              }
            })
          : null,
    );
  }

  Widget _volumeControl() => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 20),
    child: Row(
      children: [
        const Icon(CupertinoIcons.speaker_1),
        Expanded(
          child: ListenableBuilder(listenable: volume, builder: _volumeSlider),
        ),
      ],
    ),
  );

  Widget _volumeSlider(BuildContext context, Widget? _) {
    final value = volume.value;
    Future<void> adjust(double next) async {
      try {
        await volume.set(next);
      } catch (_) {
        if (context.mounted && !exiting) {
          toast(context, context.tr('调节失败，请重试'));
        }
      }
    }

    return tvSliderNavigation(
      context,
      Slider(
        key: const ValueKey('system-volume-slider'),
        value: value ?? 0,
        max: 100,
        label: '${(value ?? 0).round()}%',
        onChanged: value == null ? null : adjust,
      ),
    );
  }
}
