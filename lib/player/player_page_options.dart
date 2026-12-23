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
                  if (saving ||
                      !mounted ||
                      session != s ||
                      s.closed ||
                      s.app.active != s.server) {
                    return;
                  }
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
    if (route == null || !route.isCurrent || current == null) return;
    Navigator.pop(row);
    if (parent != null) {
      if (!parent.isCurrent) return;
      parent.navigator!.pop();
      await parent.completed;
    }
    await route.completed;
    if (!mounted ||
        menuOpen ||
        !_canChangeMedia ||
        session != current ||
        item != media ||
        current.app.active != widget.server ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    await action();
  }

  void more([BuildContext? trigger]) {
    final title = context.tr('播放设置');
    final s = session!;
    _presentMenu(
      title,
      StreamBuilder(
        stream: s.player.stream.rate,
        builder: (_, _) => ListenableBuilder(
          listenable: Listenable.merge([s, queue, playbackWindow, s.app]),
          builder: (sheet, _) => SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final option in _moreOptions(sheet))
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

  List<Widget> _moreOptions(BuildContext sheet) {
    final s = session!;
    final generation = s.mediaGeneration;
    final state = s.player.state;
    final subtitleButton = playbackSubmenu(
      CupertinoIcons.captions_bubble,
      context.tr('字幕'),
      subtitles,
    );
    return [
      if (s.app.flag('subtitlesInMenu')) subtitleButton,
      if (s.app.flag('danmakuInMenu'))
        SwitchListTile.adaptive(
          secondary: const Icon(CupertinoIcons.text_bubble),
          title: Text(context.tr('弹幕')),
          value: s.app.flag('danmakuEnabled'),
          onChanged: _setDanmaku,
        ),
      if (!_tv && playbackWindow.supported && s.app.flag('pipInMenu'))
        Builder(
          builder: (row) => ListTile(
            leading: const Icon(Icons.picture_in_picture_alt),
            title: Text(context.tr('小窗播放')),
            onTap: _canControlPlayback
                ? () => _afterMenu(row, enterPictureInPicture)
                : null,
          ),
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
      if (!s.app.flag('subtitlesInMenu')) subtitleButton,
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
      if (s.dolbyVisionMode case final mode? when !state.completed)
        ListTile(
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
        ),
      if (s.app.flag('skipSegmentButton') &&
          s.app.active == s.server &&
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
      if (!_appleTv && session!.app.flag('showScreenshotButton'))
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
            child: SourceInformation(source: session!.source ?? {}),
          ),
        ], trigger),
      ),
      if (session!.app.flag('showSwitchMediaButton') &&
          queue?.hasContext == true) ...[
        ListTile(
          title: Text(context.tr('上一个视频')),
          enabled: !switching && queue!.adjacent(-1) != null,
          onTap: () => _afterMenu(sheet, () => adjacent(-1)),
        ),
        ListTile(
          title: Text(context.tr('下一个视频')),
          enabled: !switching && queue!.adjacent(1) != null,
          onTap: () => _afterMenu(sheet, () => adjacent(1)),
        ),
      ],
      if (!_appleTv)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Row(
            children: [
              const Icon(CupertinoIcons.speaker_1),
              Expanded(
                child: ListenableBuilder(
                  listenable: volume,
                  builder: (context, _) => tvSliderNavigation(
                    context,
                    Slider(
                      key: const ValueKey('system-volume-slider'),
                      value: volume.value ?? 0,
                      max: 100,
                      label: '${(volume.value ?? 0).round()}%',
                      onChanged: volume.value == null
                          ? null
                          : (v) {
                              volume.set(v).catchError((Object _) {
                                if (context.mounted && !exiting) {
                                  toast(context, context.tr('调节失败，请重试'));
                                }
                              });
                            },
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
    ];
  }
}
