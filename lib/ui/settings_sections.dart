part of 'settings.dart';

extension _SettingsSections on _SettingsDetailState {
  List<_SettingSection> _generalSections(AppState app) => [
    _SettingSection(context.tr('个性化'), [
      _choice(app, 'language', '语言', {
        for (final (index, value) in appLanguageValues.indexed)
          value: index == 0 ? context.tr('跟随系统') : appLanguageNames[index],
      }),
      _choice(app, 'themeMode', '外观', {
        'system': context.tr('跟随系统'),
        'light': context.tr('浅色'),
        'dark': context.tr('深色'),
      }),
      _AccentColorSetting(
        selected: app.value('accentColor').toInt(),
        onSelected: (color) => _saveSetting(app, 'accentColor', color),
      ),
      _choice(app, defaultModuleSetting, '默认打开', {
        for (final module in AppModule.values)
          module.id: context.tr(module.title),
      }),
    ]),
    _SettingSection(context.tr('高级设置'), [
      _subpage(
        CupertinoIcons.person_crop_rectangle,
        '客户端标识',
        const SettingsDetail(group: 'identity'),
        subtitle: 'UA · Client · Device · Version',
      ),
    ]),
    _SettingSection(context.tr('设备之间'), [
      _subpage(CupertinoIcons.play_circle, 'Trakt', const TraktSettingsPage()),
      _subpage(CupertinoIcons.cloud, '云端备份', const SyncPage()),
    ]),
    _SettingSection(null, [
      ListTile(
        title: Text(context.tr('恢复默认设置')),
        onTap: () => _confirmReset(app),
      ),
    ]),
  ];

  List<_SettingSection> _identitySections(AppState app) => [
    _SettingSection('Jellyfin / Emby', [
      for (final field in IdentityField.values)
        _SettingField(
          value: app.text(field.key),
          normalize: field.normalize,
          invalidMessage: context.tr(
            field == IdentityField.userAgent
                ? 'UA 只能使用可打印的 ASCII 字符，最多 {0} 个。'
                : '请使用单行文本，最多 {0} 个字符，不含控制字符。',
            [field.maxLength],
          ),
          decoration: InputDecoration(
            labelText: context.tr(field.label),
            hintText: field.fallback,
            floatingLabelBehavior: FloatingLabelBehavior.always,
            errorMaxLines: 4,
          ),
          onCommit: (v) => _saveSetting(app, field.key, v),
        ),
      _note(
        '用于自托管媒体服务器的兼容性配置与连接调试。各项可单独修改，留空使用默认值。设备 ID 保持不变。请遵守服务器管理员的访问策略及相关服务条款。',
      ),
    ]),
  ];

  List<_SettingSection> _listSections(AppState app) => [
    _SettingSection(context.tr('媒体库封面'), [
      _choice(app, 'libraryCoverSource', '封面来源', {
        'server': context.tr('服务器封面'),
        'collage': context.tr('库内封面拼图'),
      }),
      _note('仅影响“我的媒体”中的媒体库入口。拼图使用库内最多 4 张可用影视封面；服务器封面加载失败时仍自动回退到拼图。'),
    ]),
    _SettingSection(context.tr('图片缓存'), [const ArtworkCacheSettings()]),
    _SettingSection(context.tr('资源徽章'), [BadgePackSettings(app.badges)]),
    _SettingSection(context.tr('媒体展示'), [
      _toggle(app, 'thumbnailFill', '缩略图铺满'),
      _toggle(app, 'showPreviewImage', '显示预览图片', '关闭后不加载海报、详情背景和 LOGO'),
      _toggle(app, 'showPlayProgress', '显示播放进度'),
      _toggle(app, 'showMediaDuration', '显示媒体时长'),
      _toggle(app, 'showResolution', '显示分辨率'),
      _toggle(app, 'simplifyResolution', '简化分辨率'),
      _toggle(app, 'showNewBadge', '最近添加标记'),
      _toggle(app, 'showHdrBadge', 'HDR 标记'),
      _toggle(app, 'showFolderTime', '显示文件夹日期'),
      _toggle(app, 'preferEmbeddedCover', '优先使用媒体封面'),
      _slider(app, 'previewTimePercent', '章节预览位置', 0, 100, unit: '%'),
      _toggle(app, 'sortFoldersSeparately', '文件夹优先排序', '下次查询列表时生效'),
    ]),
  ];

  List<_SettingSection> _networkSections(AppState app) => [
    _SettingSection(context.tr('连接安全'), [
      _toggle(
        app,
        networkSetting,
        'HTTP 连接提醒',
        '开启后，使用 HTTP 前会提醒。媒体服务器使用域名或公网 IP 时，始终需要单独确认。',
      ),
    ]),
    if (TvMode.isTelevision(context) && app.supportsNetworkProxy)
      _proxySection(),
  ];

  _SettingSection _proxySection() {
    final app = AppScope.select(context, (s) => s.networkProxy)!;
    final saved = app.networkProxy;
    return _SettingSection(context.tr('网络代理'), [
      GlassPicker<ProxyType>(
        key: const ValueKey('setting/proxyType'),
        title: context.tr('代理类型'),
        options: {for (final option in ProxyType.values) option: option.label},
        value: saved.type,
        // The displayed type can still be replaced by a pending write.
        notifyOnReselect: true,
        onChanged: (next) => _persist(() => app.setNetworkProxyType(next)),
      ),
      _SettingField(
        value: saved.url,
        keyboardType: TextInputType.url,
        normalize: app.normalizeProxyAddress,
        invalidMessage: context.tr(NetworkProxy.invalidMessage),
        decoration: InputDecoration(
          labelText: context.tr('代理地址'),
          hintText: '${saved.type.name}://127.0.0.1:7890',
          floatingLabelBehavior: FloatingLabelBehavior.always,
          errorMaxLines: 4,
        ),
        onCommit: (url) => _persist(() => app.saveNetworkProxy(url)),
      ),
      _switchRow(
        '开启代理',
        saved.enabled,
        saved.url.isEmpty
            ? null
            : (enabled) => _persist(() => app.setNetworkProxyEnabled(enabled)),
        saved.url.isEmpty ? '请先填写有效的代理地址' : null,
      ),
      if (saved.blocked)
        ListTile(
          title: Text(context.tr('无法读取代理设置，请重新保存')),
          trailing: Text(context.tr('清空')),
          onTap: () => _persist(
            () =>
                app.saveNetworkProxy('', type: ProxyType.http, enabled: false),
          ),
        ),
      _note('可填写主机和端口，或粘贴完整 URL。清空地址会关闭代理。'),
      _note('开启后，所有应用内 HTTP 和 HTTPS 请求都经过代理，包括局域网请求。代理不可用时不会直连。请只使用可信的代理。'),
    ]);
  }

  List<_SettingSection> _playbackSections(AppState app) {
    final appleTv = TvMode.isAppleTv(context);
    return [
      _SettingSection(context.tr('进度与跳转'), [
        _toggle(app, 'resumeFromLastPosition', '从上次位置继续播放'),
        _toggle(app, 'smartContinuation', '智能续播与自动连播'),
        _slider(app, 'rewindSeconds', '后退间隔', 5, 120, unit: ' 秒'),
        _slider(app, 'forwardSeconds', '前进间隔', 5, 120, unit: ' 秒'),
      ]),
      if (externalPlayerSupported && !appleTv)
        _SettingSection(context.tr('外部播放器'), [
          _toggle(
            app,
            externalPlayerSetting,
            '使用外部播放器',
            '仅杜比视界片源使用外部播放器（如 DV Player），其他片子仍用内置播放器，保留字幕与弹幕。外部播放时没有弹幕。',
          ),
        ]),
      if (supportsDefaultPlaybackBitrate(
        television: TvMode.isTelevision(context),
      ))
        _defaultBitrates(app),
      _SettingSection(context.tr('缓存'), [
        _cacheField(
          app,
          appleTv ? tvForwardCacheSetting : forwardCacheSetting,
          '预读缓存上限',
        ),
        _cacheField(
          app,
          appleTv ? tvBackCacheSetting : backCacheSetting,
          '回退缓存上限',
        ),
        _note(
          appleTv
              ? '仅用于 MPV，下次播放生效。预读超过 192 MiB 或回退超过 64 MiB 时使用临时磁盘缓存，空间不足时自动缩小。'
              : '下次播放时生效。存储空间不足时，播放器会自动调低缓存上限。',
        ),
      ]),
      if (!appleTv &&
          TvMode.isTelevision(context) &&
          app.reports?.supportsStutterReports == true)
        _SettingSection(context.tr('播放诊断'), [
          _toggle(
            app,
            AppState.stutterSetting,
            '自动上报播放卡顿',
            '仅在这台电视上生效。加载慢、缓冲或掉帧时自动向 Sentry 发送性能数据，不再询问。不含片名、地址或账号。Sentry 可能通过 IP 推断大致地区。',
          ),
        ]),
    ];
  }

  _SettingSection _defaultBitrates(AppState app) {
    final options = {
      0: context.tr('原画'),
      for (final rate in fixedPlaybackBitrates) rate: '${rate ~/ 1000000} Mbps',
    };
    return _SettingSection(context.tr('默认码率'), [
      _choice(app, defaultWifiBitrateSetting, 'Wi-Fi', options),
      _choice(app, defaultCellularBitrateSetting, '蜂窝流量', options),
      _note('打开视频时使用当前网络的默认码率。服务器允许当前账号进行视频转码时，固定码率才会生效。'),
    ]);
  }

  Widget _cacheField(AppState app, String key, String label) => _SettingField(
    value: '${app.value(key).round()}',
    keyboardType: TextInputType.number,
    decoration: InputDecoration(
      labelText: context.tr(label),
      suffixText: 'MiB',
      helperText: '1–8192 MiB',
    ),
    normalize: (v) =>
        '${(int.tryParse(v) ?? app.value(key).round()).clamp(1, 8192)}',
    onCommit: (v) => _saveSetting(app, key, int.parse(v)),
  );

  List<_SettingSection> _interfaceSections(AppState app) {
    final touch = _supportsTouchControls(context);
    return [
      _SettingSection(context.tr('播放控件'), [
        if (touch) ...[
          _slider(app, 'autoHideControlsSeconds', '自动隐藏控件', 1, 15, unit: ' 秒'),
          FutureBuilder<bool>(
            future: _isDuo,
            builder: (_, device) => _toggle(
              app,
              'autoFullscreenOnPlay',
              device.data == true ? '开始播放时全屏' : '开始播放时横屏',
            ),
          ),
        ],
        _toggle(app, 'skipSegmentButton', '显示跳过片头片尾按钮'),
        _toggle(app, 'showSkipButtons', '显示快进快退按钮'),
        _toggle(app, 'showSwitchMediaButton', '显示上一个 / 下一个视频按钮'),
        if (!TvMode.isAppleTv(context))
          _toggle(app, 'showScreenshotButton', '显示截图入口'),
      ]),
      _SettingSection(context.tr('移入更多播放设置'), [
        _note('开启后，按钮会从播放控制栏移到「…」菜单。'),
        _toggle(app, 'subtitlesInMenu', '字幕'),
        _toggle(app, 'danmakuInMenu', '弹幕'),
        if (touch)
          FutureBuilder<bool>(
            future: _supportsPip,
            builder: (_, available) => available.data == true
                ? _toggle(app, 'pipInMenu', '小窗播放')
                : const SizedBox.shrink(),
          ),
      ]),
    ];
  }

  List<_SettingSection> _gestureSections(AppState app) {
    const rates = <double>[.5, 1, 1.5, 2, 3];
    return [
      _SettingSection(context.tr('触屏操作'), [
        ListTile(
          title: Text(context.tr('轻点显示 / 隐藏控件'), style: rowStyle),
          subtitle: Text(
            context.tr(
              '双击画面暂停 / 播放；长按左右两侧临时变速；左侧上下滑动调亮度，右侧调系统媒体音量，最高 100%；屏幕顶部为调节死区',
            ),
            style: descriptionStyle,
          ),
        ),
        _slider(
          app,
          'swipeSeekSecondsPerScreen',
          '横向拖动灵敏度',
          30,
          300,
          unit: ' 秒/屏宽',
        ),
        _note('横向拖动实时快进 / 快退并预览画面，松手停在目标位置。数值越大越灵敏；按整屏宽度换算跳转秒数。'),
        _ratePicker(app, 'longPressLeftRate', '长按左侧倍速', const [.25, ...rates]),
        _ratePicker(app, 'longPressRightRate', '长按右侧倍速', rates),
      ]),
    ];
  }

  Widget _ratePicker(
    AppState app,
    String key,
    String title,
    List<double> presets,
  ) {
    final current = app.settings[key];
    final rates = {
      ...presets,
      if (current is num && current >= .1 && current <= 10) current.toDouble(),
    }.toList()..sort();
    return _choice(app, key, title, {
      for (final rate in rates)
        rate: '${rate == rate.truncate() ? rate.toInt() : rate}×',
    });
  }

  List<_SettingSection> _videoSections(AppState app) => [
    _SettingSection(context.tr('解码与截图'), [
      _toggle(app, 'preferHwDecode', '优先硬件加速', '下次播放时生效'),
      if (app.supportsDirectMediaCodec && app.flag('preferHwDecode'))
        _toggle(
          app,
          'preferDirectMediaCodec',
          '优先使用 MediaCodec 直接解码',
          '减少视频帧复制。若画面异常，可关闭以恢复自动硬解。下次播放时生效。',
        ),
      if (TvMode.isTelevision(context) && !TvMode.isAppleTv(context))
        _toggle(
          app,
          'tvSkia',
          'Skia 兼容模式',
          '播放花屏时可尝试开启。切换后，请在电视系统设置中强行停止 Jellume，再重新打开。',
        ),
      _choice(app, 'screenshotFormat', '截图格式', const {
        'jpg': 'JPEG',
        'png': 'PNG',
      }),
    ]),
  ];

  List<_SettingSection> _audioSections(AppState app) => [
    _SettingSection(context.tr('音轨'), [
      _toggle(app, 'rememberAudioTrack', '记住选择的音轨'),
      _choice(app, 'preferredAudioLanguage', '偏好音频语言', {
        'auto': context.tr('默认'),
        'chi': context.tr('中文'),
        'eng': context.tr('英文'),
        'jpn': context.tr('日语'),
      }),
    ]),
  ];

  List<_SettingSection> _subtitleSections(AppState app) => [
    _SettingSection(context.tr('字幕偏好'), [
      _toggle(app, 'rememberSubtitle', '记住选择的字幕'),
      _choice(app, 'preferredSubtitleLanguage', '偏好字幕语言', {
        'auto': context.tr('默认'),
        'zh-Hans': context.tr('简体中文'),
        'zh-Hant': context.tr('繁体中文'),
        'eng': context.tr('英文'),
        'off': context.tr('关闭字幕'),
      }),
      _choice(app, 'externalSubtitleRule', '外挂字幕规则', {
        'sameFolderSameName': context.tr('同目录同名'),
        'sameFolder': context.tr('同目录'),
        'none': context.tr('不加载'),
      }),
      if (!TvMode.isAppleTv(context)) _note('播放设置中可选择音轨、字幕或导入本地字幕文件。'),
    ]),
  ];

  List<_SettingSection> _danmakuSections(AppState app) => [
    _SettingSection(context.tr('弹幕来源'), [
      _toggle(app, 'danmakuEnabled', '启用弹幕'),
      _choice(app, 'danmakuSource', '默认来源', {
        'server': context.tr('服务器插件'),
        'api': context.tr('自定义 API'),
      }),
      _SettingField(
        value: app.text('danmakuApiUrl'),
        normalize: _normalizeDanmakuUrl,
        invalidMessage: context.tr(httpPolicyMessage),
        keyboardType: TextInputType.url,
        decoration: InputDecoration(
          labelText: context.tr('弹弹play 兼容 API 地址'),
          errorMaxLines: 5,
        ),
        onCommit: (v) => _saveSetting(app, 'danmakuApiUrl', v),
      ),
    ]),
    _SettingSection(context.tr('显示与同步'), [
      _slider(app, 'danmakuOpacity', '不透明度', .1, 1, unit: '%', scale: 100),
      _slider(app, 'danmakuFontSize', '字号', 12, 48),
      _slider(app, 'danmakuArea', '显示区域', .25, 1, unit: '%', scale: 100),
      _slider(
        app,
        'danmakuDuration',
        '显示时长',
        4,
        20,
        unit: ' 秒',
        scale: AppState.danmakuDurationScale,
      ),
      _slider(app, 'danmakuOffset', '时间偏移', -600, 600, unit: ' 秒'),
    ]),
  ];

  List<_SettingSection> _aboutSections() {
    final policy = widget.distribution ?? DistributionPolicy.current;
    return [
      _SettingSection('Jellume', [
        _infoRow('应用版本', 'version'),
        _infoRow('构建号', 'build'),
        if (policy.channel == DistributionChannel.direct)
          ListTile(
            title: Text(context.tr('检查更新')),
            trailing: const Icon(CupertinoIcons.arrow_clockwise),
            onTap: () => showDialog<void>(
              context: context,
              barrierDismissible: false,
              builder: (_) => _UpdateDialog(info: _appInfo),
            ),
          ),
        ListTile(
          title: Text(context.tr('开发者')),
          subtitle: const Text('Altria Yu'),
        ),
        ListTile(
          title: Text(context.tr('查看仓库')),
          subtitle: const Text('GitHub · eater-altria/Jellume'),
          trailing: const Icon(CupertinoIcons.arrow_up_right_square),
          onTap: () => _openGitHub(context, release: false),
        ),
        ListTile(
          title: Text(context.tr('加入讨论组')),
          subtitle: const Text('Telegram · @AltriaJellume'),
          trailing: const Icon(CupertinoIcons.arrow_up_right_square),
          onTap: _joinDiscussion,
        ),
        _legalLink('隐私政策', 'privacy'),
        _legalLink('使用条款', 'terms'),
      ]),
    ];
  }
}

String? _normalizeDanmakuUrl(String value) {
  try {
    if (value.trim().isNotEmpty) normalizeAddress(value);
    return value.trim();
  } on FormatException {
    return null;
  }
}
