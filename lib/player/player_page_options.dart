part of 'player_page.dart';

extension _PlayerPageOptions on _PlayerPageState {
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

  void _tvEpisodes(BuildContext trigger) {
    final episodes = queue!.items;
    final playerRoute = ModalRoute.of(context);
    _presentMenu(
      context.tr('剧集'),
      SizedBox(
        height: MediaQuery.sizeOf(context).height * .58,
        child: ListView.builder(
          padding: EdgeInsets.zero,
          itemCount: episodes.length,
          itemBuilder: (context, index) {
            final episode = episodes[index];
            return ListTile(
              title: Text(episode.localizedDisplayTitle(context.strings)),
              trailing: episode.id == item.id
                  ? const Icon(CupertinoIcons.checkmark)
                  : null,
              onTap: () {
                Navigator.of(context).popUntil((r) => r == playerRoute);
                unawaited(_switchTo(episode));
              },
            );
          },
        ),
      ),
      trigger,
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
      onTap: () {
        if (!_tv) Navigator.pop(trigger);
        open(trigger);
      },
    ),
  );

  void more([BuildContext? trigger]) {
    final title = context.tr('播放设置');
    if (!_tv) {
      menu(title, _moreOptions(), trigger);
      return;
    }
    final s = session!;
    _presentMenu(
      title,
      StreamBuilder(
        stream: s.player.stream.rate,
        builder: (_, _) => ListenableBuilder(
          listenable: Listenable.merge([s, queue]),
          builder: (_, _) => SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: _moreOptions(),
            ),
          ),
        ),
      ),
      trigger,
    );
  }

  List<Widget> _moreOptions() {
    final s = session!;
    final state = s.player.state;
    return [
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
      playbackSubmenu(
        CupertinoIcons.captions_bubble,
        context.tr('字幕'),
        subtitles,
      ),
      if (_tv && (queue?.items.length ?? 0) > 1)
        playbackSubmenu(
          CupertinoIcons.list_bullet,
          context.tr('剧集'),
          _tvEpisodes,
        ),
      playbackSubmenu(
        CupertinoIcons.rectangle_stack,
        context.tr('媒体版本与码率'),
        (trigger) => menus.versions(trigger),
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
        if (queue!.loading) ListTile(title: Text(context.tr('正在加载剧集列表…'))),
        if (queue!.error != null)
          ListTile(
            title: Text(context.tr('剧集列表加载失败，点击重试')),
            onTap: () {
              Navigator.pop(context);
              queue!.load();
            },
          ),
        ListTile(
          title: Text(context.tr('上一个视频')),
          enabled: !switching && queue!.adjacent(-1) != null,
          onTap: () {
            Navigator.pop(context);
            adjacent(-1);
          },
        ),
        ListTile(
          title: Text(context.tr('下一个视频')),
          enabled: !switching && queue!.adjacent(1) != null,
          onTap: () {
            Navigator.pop(context);
            adjacent(1);
          },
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
