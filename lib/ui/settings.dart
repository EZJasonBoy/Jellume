import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as liquid;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/strings.dart';
import '../core/api.dart' show normalizeAddress;
import '../core/network_policy.dart';
import '../core/network_proxy.dart';
import '../core/client_identity.dart';
import '../core/models.dart';
import '../core/direct_update.dart';
import '../core/distribution.dart';
import 'link_qr.dart';
import 'remote_configuration.dart';
import '../core/playback_quality.dart';
import '../core/state.dart';
import '../player/playback_fullscreen.dart';
import '../player/playback_window.dart';
import 'components.dart';
import 'ai_settings.dart';
import 'artwork_cache_settings.dart';
import 'theme.dart';
import 'settings_material.dart';
import 'sync_page.dart';
import 'trakt_settings.dart';
import 'tv_mode.dart';

part 'settings_tv_detail.dart';
part 'update_dialog.dart';

const _sections = [
  <String, (String, IconData)>{
    'general': ('通用', CupertinoIcons.slider_horizontal_3),
    'list': ('列表', CupertinoIcons.square_grid_2x2),
  },
  {
    'playback': ('播放', CupertinoIcons.play_circle),
    'interface': ('播放界面', CupertinoIcons.rectangle),
    'gesture': ('手势', CupertinoIcons.hand_draw),
  },
  {
    'video': ('视频', CupertinoIcons.film),
    'audio': ('音频', CupertinoIcons.speaker_2),
    'subtitle': ('字幕', CupertinoIcons.captions_bubble),
    'danmaku': ('弹幕', CupertinoIcons.text_bubble),
    'ai': ('AI 配置', CupertinoIcons.sparkles),
  },
  {'about': ('关于', CupertinoIcons.info_circle)},
];
final settingGroups = Map<String, (String, IconData)>.unmodifiable({
  for (final section in _sections) ...section,
});
const _networkSettings = MapEntry('network', ('网络设置', CupertinoIcons.globe));

class _SettingField extends StatefulWidget {
  final String value;
  final String? Function(String) normalize;
  final String? invalidMessage;
  final void Function(String) onCommit;
  final InputDecoration decoration;
  final TextInputType? keyboardType;
  final int revision;
  const _SettingField({
    required this.value,
    required this.normalize,
    required this.onCommit,
    required this.decoration,
    this.invalidMessage,
    this.keyboardType,
    this.revision = 0,
  });
  @override
  State<_SettingField> createState() => _SettingFieldState();
}

class _SettingFieldState extends State<_SettingField> {
  late final controller = TextEditingController(text: widget.value);
  late String committed = widget.value;
  final focus = FocusNode();
  @override
  void initState() {
    super.initState();
    focus.addListener(changedFocus);
  }

  void changedFocus() {
    if (!focus.hasFocus) commit();
  }

  void commit() {
    final next = widget.normalize(controller.text);
    if (next == null) return;
    controller.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
    if (next == committed) return;
    committed = next;
    widget.onCommit(next);
  }

  @override
  void didUpdateWidget(_SettingField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((widget.value != oldWidget.value ||
            widget.revision != oldWidget.revision) &&
        !focus.hasFocus) {
      committed = widget.value;
      controller.text = widget.value;
    }
  }

  @override
  void dispose() {
    final next = widget.normalize(controller.text), save = widget.onCommit;
    // A back gesture can remove the field before focus notifications run.
    // Save after this frame's unmounting, without notifying ancestors mid-build.
    if (next != null && next != committed) scheduleMicrotask(() => save(next));
    focus.removeListener(changedFocus);
    focus.dispose();
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final validate = widget.invalidMessage == null
        ? null
        : (String? text) => widget.normalize(text ?? '') == null
              ? widget.invalidMessage
              : null;
    final field = TextFormField(
      controller: controller,
      focusNode: focus,
      keyboardType: widget.keyboardType,
      autocorrect: false,
      enableSuggestions: false,
      smartDashesType: SmartDashesType.disabled,
      smartQuotesType: SmartQuotesType.disabled,
      decoration: widget.decoration,
      autovalidateMode: widget.normalize(widget.value) == null
          ? AutovalidateMode.always
          : AutovalidateMode.onUserInteraction,
      validator: validate,
      onFieldSubmitted: (_) => commit(),
      onTapOutside: (_) => focus.unfocus(),
    );
    return TvMode.of(context)
        ? TvKeyboardTarget(
            label: widget.decoration.labelText!,
            controller: controller,
            keyboardType: widget.keyboardType,
            validator: validate,
            onSubmitted: (_) => commit(),
            child: field,
          )
        : field;
  }
}

bool _supportsTouchControls(BuildContext context) =>
    !TvMode.isTelevision(context);

bool _available(BuildContext context, String group) => switch (group) {
  'gesture' => _supportsTouchControls(context),
  'network' =>
    TvMode.isTelevision(context) && AppScope.read(context).supportsNetworkProxy,
  'video' => !TvMode.isAppleTv(context),
  _ => true,
};

class SettingsPage extends StatelessWidget {
  final double bottomInset;
  final DistributionPolicy? distribution;
  const SettingsPage({super.key, this.bottomInset = 0, this.distribution});
  void _openGroup(BuildContext context, String group) {
    if (group == 'remote') {
      RemoteConfigurationPage.open(context);
      return;
    }
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) =>
            SettingsDetail(group: group, distribution: distribution),
      ),
    );
  }

  Widget _tvGrid(BuildContext context) {
    final groups = [
      for (final entry in settingGroups.entries) ...[
        if (entry.key == 'playback' &&
            _available(context, _networkSettings.key))
          _networkSettings,
        if (entry.key == 'about' && TvMode.isTelevision(context))
          const MapEntry('remote', ('远程配置', CupertinoIcons.qrcode)),
        if (_available(context, entry.key)) entry,
      ],
    ];
    final theme = Theme.of(context).textTheme;
    final scaler = MediaQuery.textScalerOf(context);
    return LayoutBuilder(
      builder: (context, bounds) {
        final inset = (bounds.maxWidth * .035).clamp(12.0, 40.0);
        final gap = (bounds.maxWidth * .024).clamp(12.0, 26.0);
        final width = bounds.maxWidth - inset * 2;
        final minWidth = scaler.scale(22) * 6 + 40;
        final columns = ((width + gap) / (minWidth + gap)).floor().clamp(1, 3);
        return CustomScrollView(
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                inset,
                (bounds.maxHeight * .07).clamp(16.0, 52.0),
                inset,
                (bounds.maxHeight * .065).clamp(16.0, 48.0),
              ),
              sliver: SliverToBoxAdapter(
                child: Semantics(
                  header: true,
                  child: Text(context.tr('设置'), style: theme.headlineLarge),
                ),
              ),
            ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(inset, 0, inset, bottomInset + gap),
              sliver: SliverGrid.builder(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: columns,
                  crossAxisSpacing: gap,
                  mainAxisSpacing: gap,
                  mainAxisExtent: (bounds.maxHeight * .16).clamp(
                    scaler.scale(22) * 2.8 + 20,
                    double.infinity,
                  ),
                ),
                itemCount: groups.length,
                itemBuilder: (_, index) {
                  final entry = groups[index];
                  return TvAction(
                    key: ValueKey(entry.key),
                    radius: 14,
                    onPressed: () => _openGroup(context, entry.key),
                    child: Glass(
                      radius: 14,
                      effect: GlassEffect.surface,
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: Text(
                          context.tr(entry.value.$1),
                          style: theme.titleLarge,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _row(
    BuildContext context,
    MapEntry<String, (String, IconData)> entry,
  ) => ListTile(
    minTileHeight: 50,
    contentPadding: const EdgeInsets.symmetric(horizontal: 18),
    leading: Icon(
      entry.value.$2,
      size: 25,
      color: Color.lerp(
        Theme.of(context).colorScheme.primary,
        Theme.of(context).colorScheme.surfaceTint,
        .42,
      ),
    ),
    title: Text(
      context.tr(entry.value.$1),
      style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
    ),
    trailing: Icon(
      CupertinoIcons.chevron_right,
      size: 15,
      color: secondaryText(context),
    ),
    onTap: () => _openGroup(context, entry.key),
  );

  @override
  Widget build(BuildContext context) =>
      TvMode.of(context) ? _tvGrid(context) : _mobileList(context);

  Widget _mobileList(BuildContext context) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 720),
      child: ListView(
        padding: EdgeInsets.only(bottom: bottomInset + 8),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 8, 22, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    context.tr('设置'),
                    style: const TextStyle(
                      fontSize: 34,
                      fontWeight: FontWeight.w700,
                      height: 1.18,
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  context.tr('让观看，更合你的心意'),
                  style: TextStyle(fontSize: 14, color: secondaryText(context)),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Column(
              children: [
                for (final section in _sections) ...[
                  SettingsGroup(
                    divided: true,
                    children: [
                      for (final entry in section.entries)
                        if (_available(context, entry.key))
                          _row(context, entry),
                    ],
                  ),
                  if (!identical(section, _sections.last))
                    const SizedBox(height: 18),
                ],
                const SizedBox(height: 17),
                Text(
                  'Jellume',
                  style: TextStyle(
                    color: secondaryText(context),
                    fontSize: 16,
                    letterSpacing: .2,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

class SettingsDetail extends StatefulWidget {
  final String group;
  final DistributionPolicy? distribution;
  const SettingsDetail({super.key, required this.group, this.distribution});
  @override
  State<SettingsDetail> createState() => _SettingsDetailState();
}

class _SettingsDetailState extends State<SettingsDetail> {
  static const _device = MethodChannel('app.altriayu.jellume/device');
  late final _appInfo = _device.invokeMapMethod<String, String>('appInfo');

  Widget _infoRow(String label, String key) => FutureBuilder(
    future: _appInfo,
    builder: (context, snapshot) => ListTile(
      title: Text(context.tr(label)),
      subtitle: Text(snapshot.data?[key] ?? (snapshot.hasError ? '—' : '…')),
    ),
  );

  Widget _legalLink(String label, String path) {
    final tv = TvMode.isTelevision(context);
    final url = 'https://jellume.altriayu.uk/$path';
    return ListTile(
      title: Text(context.tr(label)),
      trailing: Icon(
        tv ? CupertinoIcons.qrcode : CupertinoIcons.arrow_up_right_square,
      ),
      onTap: () async {
        if (!tv) {
          try {
            final opened = await _device.invokeMethod<bool>('openLegalPage', url);
            if (opened == true) return;
          } on MissingPluginException {
            // Show the address and QR code instead.
          } on PlatformException {
            // The device rejected the browser request.
          }
        }
        if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
        await _showLinkQr(context, label, url);
      },
    );
  }

  Future<void> _joinDiscussion() async {
    try {
      if (await _device.invokeMethod<bool>('openDiscussion') == true) return;
    } on MissingPluginException {
      // Fall back to the QR code on platforms without a link handler.
    } on PlatformException {
      // The system could not launch the link.
    }
    if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.tr('用手机扫码加入 Telegram 讨论组')),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Image.asset(
              'assets/telegram.png',
              width: 200,
              filterQuality: FilterQuality.none,
            ),
            const SizedBox(height: 12),
            const Text('@AltriaJellume'),
          ],
        ),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context),
            child: Text(context.tr('关闭')),
          ),
        ],
      ),
    );
  }

  late final _supportsPip = PlaybackWindow.supportsPictureInPicture();
  late final _isDuo = PlaybackFullscreen.isDuoDevice();

  TextStyle? get rowStyle => Theme.of(context).textTheme.bodyLarge;
  TextStyle? get descriptionStyle =>
      Theme.of(context).textTheme.bodyMedium
          ?.copyWith(color: secondaryText(context), height: 1.5);

  Widget toggle(
    AppState app,
    String key,
    String title, [
    String? subtitle,
    Widget? leading,
  ]) {
    return _switchRow(
      title,
      app.flag(key),
      (next) => app.setSetting(key, next),
      subtitle,
      leading,
    );
  }

  Widget _switchRow(
    String title,
    bool value,
    ValueChanged<bool>? change, [
    String? subtitle,
    Widget? leading,
  ]) {
    final label = Text(title, style: rowStyle);
    final description = subtitle == null
        ? null
        : Text(subtitle, style: descriptionStyle);
    if (TvMode.usesLightweightRendering(context) ||
        MediaQuery.highContrastOf(context) ||
        MediaQuery.disableAnimationsOf(context)) {
      return SwitchListTile.adaptive(
        activeTrackColor: Theme.of(context).colorScheme.primary,
        secondary: leading,
        title: label,
        subtitle: description,
        value: value,
        onChanged: change,
      );
    }
    return MergeSemantics(
      child: ListTile(
        leading: leading,
        title: label,
        subtitle: description,
        enabled: change != null,
        onTap: change == null ? null : () => change(!value),
        // On TV the row handles Select. A focus stop on its trailing switch
        // would consume an extra directional step on the way back.
        trailing: ExcludeFocus(
          excluding: TvMode.isTelevision(context),
          child: liquid.GlassSwitch(
            value: value,
            onChanged: change,
            activeColor: Theme.of(context).colorScheme.primary,
            quality: Glass.shadersReady
                ? liquid.GlassQuality.standard
                : liquid.GlassQuality.minimal,
          ),
        ),
      ),
    );
  }

  Widget choices(
    AppState app,
    String key,
    String title,
    List<String> options, {
    List<Object>? values,
  }) {
    final items = values ?? options;
    final value = app.settings[key];
    return GlassPicker<Object>(
      key: ValueKey('setting/$key'),
      title: title,
      value: items.contains(value)
          ? value
          : items.contains(AppState.defaults[key])
          ? AppState.defaults[key]
          : items.first,
      options: Map.fromIterables(items, options),
      onChanged: (next) => app.setSetting(key, next),
    );
  }

  Widget ratePicker(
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
    return choices(app, key, title, [
      for (final rate in rates)
        '${rate == rate.truncate() ? rate.toInt() : rate}×',
    ], values: rates);
  }

  Widget slider(
    AppState app,
    String key,
    String title,
    double min,
    double max, {
    String unit = '',
    double scale = 1,
  }) {
    double? pending;
    return StatefulBuilder(
      builder: (context, local) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
        child: Column(
          children: [
            LayoutBuilder(
              builder: (context, constraints) => Row(
                children: [
                  Expanded(child: Text(title, style: rowStyle)),
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: constraints.maxWidth * .5,
                    ),
                    child: Text(
                      '${((pending ?? app.value(key)) * scale).toStringAsFixed(unit == '%' ? 0 : 1)}$unit',
                      textAlign: TextAlign.right,
                      style: descriptionStyle,
                    ),
                  ),
                ],
              ),
            ),
            tvSliderNavigation(
              context,
              Slider(
                value: (pending ?? app.value(key)).clamp(min, max),
                min: min,
                max: max,
                divisions: max - min >= 10 ? (max - min).round() : 20,
                onChanged: (v) => local(() => pending = v),
                onChangeEnd: (v) {
                  local(() => pending = null);
                  app.setSetting(key, v);
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget note(String text) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
    child: Text(text, style: descriptionStyle),
  );

  int _proxyFieldRevision = 0;

  _SettingSection _networkSection(AppState app) {
    final saved = app.networkProxy;
    Future<void> save(String url, {ProxyType? type, bool? enabled}) async {
      try {
        await app.saveNetworkProxy(url, type: type, enabled: enabled);
      } on PersistenceError {
        // The application reports storage failures without showing the URL.
        if (mounted) setState(() => _proxyFieldRevision++);
      }
    }

    return _SettingSection(context.tr('网络代理'), [
      GlassPicker<ProxyType>(
        key: const ValueKey('setting/proxyType'),
        title: context.tr('代理类型'),
        options: {for (final option in ProxyType.values) option: option.label},
        value: saved.type,
        onChanged: (next) {
          final address = saved.authority;
          save(address.isEmpty ? '' : '${next.name}://$address', type: next);
        },
      ),
      Padding(
        padding: const EdgeInsets.all(16),
        child: _SettingField(
          revision: _proxyFieldRevision,
          value: saved.url,
          keyboardType: TextInputType.url,
          normalize: (text) => NetworkProxy.tryParse(
            text,
            type: saved.type,
            enabled: false,
          )?.url,
          invalidMessage: context.tr(NetworkProxy.invalidMessage),
          decoration: InputDecoration(
            labelText: context.tr('代理地址'),
            hintText: '${saved.type.name}://127.0.0.1:7890',
            floatingLabelBehavior: FloatingLabelBehavior.always,
            errorMaxLines: 4,
          ),
          onCommit: save,
        ),
      ),
      _switchRow(
        context.tr('开启代理'),
        saved.enabled,
        saved.url.isEmpty
            ? null
            : (enabled) => save(saved.url, enabled: enabled),
        saved.url.isEmpty ? context.tr('请先填写有效的代理地址') : null,
      ),
      if (saved.blocked)
        ListTile(
          title: Text(context.tr('无法读取代理设置，请重新保存')),
          trailing: Text(context.tr('清空')),
          onTap: () => save('', type: ProxyType.http, enabled: false),
        ),
      note(context.tr('可填写主机和端口，或粘贴完整 URL。清空地址会关闭代理。')),
      note(
        context.tr(
          '开启后，所有应用内 HTTP 和 HTTPS 请求都经过代理，包括局域网请求。代理不可用时不会直连。请只使用可信的代理。',
        ),
      ),
    ]);
  }

  _SettingSection _defaultBitrates(AppState app) {
    final options = [
      context.tr('原画'),
      for (final rate in fixedPlaybackBitrates) '${rate ~/ 1000000} Mbps',
    ];
    const values = [0, ...fixedPlaybackBitrates];
    return _SettingSection(context.tr('默认码率'), [
      choices(app, defaultWifiBitrateSetting, 'Wi-Fi', options, values: values),
      choices(
        app,
        defaultCellularBitrateSetting,
        context.tr('蜂窝流量'),
        options,
        values: values,
      ),
      note(context.tr('打开视频时使用当前网络的默认码率。服务器允许当前账号进行视频转码时，固定码率才会生效。')),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.select(context, (s) => s.settings)!;
    if (widget.group == 'network') {
      AppScope.select(context, (s) => s.networkProxy);
    }
    if (!_available(context, widget.group)) return const SizedBox.shrink();
    if (widget.group == 'ai') return AiSettingsPage(app: app);
    final appleTv = TvMode.isAppleTv(context);
    final touch = _supportsTouchControls(context);
    final List<_SettingSection> sections = switch (widget.group) {
      'network' => [_networkSection(app)],
      'about' => [
        _SettingSection('Jellume', [
          _infoRow('应用版本', 'version'),
          _infoRow('构建号', 'build'),
          if ((widget.distribution ?? DistributionPolicy.current).channel ==
              DistributionChannel.direct)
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
      ],
      'general' => [
        _SettingSection(context.tr('个性化'), [
          choices(app, 'language', context.tr('语言'), [
            context.tr('跟随系统'),
            ...appLanguageNames.skip(1),
          ], values: appLanguageValues),
          choices(
            app,
            'themeMode',
            context.tr('外观'),
            [context.tr('跟随系统'), context.tr('浅色'), context.tr('深色')],
            values: ['system', 'light', 'dark'],
          ),
          _AccentColorSetting(
            selected: app.value('accentColor').toInt(),
            onSelected: (color) => app.setSetting('accentColor', color),
          ),
          choices(
            app,
            'defaultModule',
            context.tr('默认打开'),
            [
              context.tr('首页'),
              context.tr('服务器'),
              context.tr('搜索'),
              context.tr('观看记录'),
              context.tr('设置'),
            ],
            values: [0, 1, 2, 3, 4],
          ),
        ]),
        _SettingSection(context.tr('高级设置'), [
          ListTile(
            leading: const Icon(CupertinoIcons.person_crop_rectangle),
            title: Text(context.tr('客户端标识'), style: rowStyle),
            subtitle: Text(
              'UA · Client · Device · Version',
              style: descriptionStyle,
            ),
            trailing: const Icon(CupertinoIcons.chevron_right, size: 16),
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => const SettingsDetail(group: 'identity'),
              ),
            ),
          ),
          toggle(
            app,
            networkSetting,
            context.tr('网络'),
            context.tr('开启后，使用未加密 HTTP 连接前会弹窗提醒'),
            const Icon(CupertinoIcons.globe),
          ),
        ]),
        _SettingSection(context.tr('设备之间'), [
          ListTile(
            leading: const Icon(CupertinoIcons.play_circle),
            title: Text('Trakt', style: rowStyle),
            trailing: const Icon(CupertinoIcons.chevron_right, size: 16),
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const TraktSettingsPage()),
            ),
          ),
          ListTile(
            leading: const Icon(CupertinoIcons.cloud),
            title: Text(context.tr('云端备份'), style: rowStyle),
            trailing: const Icon(CupertinoIcons.chevron_right, size: 16),
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const SyncPage()),
            ),
          ),
        ]),
        _SettingSection(null, [
          ListTile(
            title: Text(context.tr('恢复默认设置')),
            onTap: () async {
              final confirm = await showDialog<bool>(
                context: context,
                animationStyle: TvMode.animationStyleOf(context),
                builder: (dialog) => GlassConfirmation(
                  title: Text(dialog.tr('恢复默认设置')),
                  content: Text(
                    dialog.tr(
                      app.networkProxy.matches(NetworkProxy.off)
                          ? '将恢复显示、播放和弹幕等设置。'
                          : '恢复默认设置并清除代理？',
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(dialog, false),
                      child: Text(dialog.tr('取消')),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(dialog, true),
                      child: Text(dialog.tr('确认')),
                    ),
                  ],
                ),
              );
              if (confirm == true) await app.resetSettings();
            },
          ),
        ]),
      ],
      'identity' => [
        _SettingSection('Jellyfin / Emby', [
          for (final field in IdentityField.values)
            Padding(
              padding: const EdgeInsets.all(16),
              child: _SettingField(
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
                onCommit: (v) => app.setSetting(field.key, v),
              ),
            ),
          note(
            context.tr('用于自托管媒体服务器的兼容性配置与连接调试。各项可单独修改，留空使用默认值。设备 ID 保持不变。请遵守服务器管理员的访问策略及相关服务条款。'),
          ),
        ]),
      ],
      'list' => [
        _SettingSection(context.tr('媒体库封面'), [
          choices(
            app,
            'libraryCoverSource',
            context.tr('封面来源'),
            [context.tr('服务器封面'), context.tr('库内封面拼图')],
            values: ['server', 'collage'],
          ),
          note(
            context.tr(
              '仅影响“我的媒体”中的媒体库入口。拼图使用库内最多 4 张可用影视封面；服务器封面加载失败时仍自动回退到拼图。',
            ),
          ),
        ]),
        _SettingSection(context.tr('图片缓存'), [const ArtworkCacheSettings()]),
        _SettingSection(context.tr('媒体展示'), [
          toggle(app, 'thumbnailFill', context.tr('缩略图铺满')),
          toggle(
            app,
            'showPreviewImage',
            context.tr('显示预览图片'),
            context.tr('关闭后不加载海报、详情背景和 LOGO'),
          ),
          toggle(app, 'showPlayProgress', context.tr('显示播放进度')),
          toggle(app, 'showMediaDuration', context.tr('显示媒体时长')),
          toggle(app, 'showResolution', context.tr('显示分辨率')),
          toggle(app, 'simplifyResolution', context.tr('简化分辨率')),
          toggle(app, 'showNewBadge', context.tr('最近添加标记')),
          toggle(app, 'showHdrBadge', context.tr('HDR 标记')),
          toggle(app, 'showFolderTime', context.tr('显示文件夹日期')),
          toggle(app, 'preferEmbeddedCover', context.tr('优先使用媒体封面')),
          slider(
            app,
            'previewTimePercent',
            context.tr('章节预览位置'),
            0,
            100,
            unit: '%',
          ),
          toggle(
            app,
            'sortFoldersSeparately',
            context.tr('文件夹优先排序'),
            context.tr('下次查询列表时生效'),
          ),
        ]),
      ],
      'playback' => [
        _SettingSection(context.tr('进度与跳转'), [
          toggle(app, 'resumeFromLastPosition', context.tr('从上次位置继续播放')),
          toggle(app, 'smartContinuation', context.tr('智能续播与自动连播')),
          slider(
            app,
            'rewindSeconds',
            context.tr('后退间隔'),
            5,
            120,
            unit: context.tr(' 秒'),
          ),
          slider(
            app,
            'forwardSeconds',
            context.tr('前进间隔'),
            5,
            120,
            unit: context.tr(' 秒'),
          ),
        ]),
        if (supportsDefaultPlaybackBitrate(
          television: TvMode.isTelevision(context),
        ))
          _defaultBitrates(app),
        _SettingSection(context.tr('缓存'), [
          for (final (key, label) in [
            (
              appleTv ? tvForwardCacheSetting : forwardCacheSetting,
              context.tr('预读缓存上限'),
            ),
            (
              appleTv ? tvBackCacheSetting : backCacheSetting,
              context.tr('回退缓存上限'),
            ),
          ])
            Padding(
              padding: const EdgeInsets.all(16),
              child: _SettingField(
                value: '${app.value(key).round()}',
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: label,
                  suffixText: 'MiB',
                  helperText: '1–8192 MiB',
                ),
                normalize: (v) =>
                    '${(int.tryParse(v) ?? app.value(key).round()).clamp(1, 8192)}',
                onCommit: (v) => app.setSetting(key, int.parse(v)),
              ),
            ),
          note(
            context.tr(
              appleTv
                  ? '仅用于 MPV，下次播放生效。预读超过 192 MiB 或回退超过 64 MiB 时使用临时磁盘缓存，空间不足时自动缩小。'
                  : '下次播放时生效。存储空间不足时，播放器会自动调低缓存上限。',
            ),
          ),
        ]),
      ],
      'interface' => [
        _SettingSection(context.tr('播放控件'), [
          if (touch)
            slider(
              app,
              'autoHideControlsSeconds',
              context.tr('自动隐藏控件'),
              1,
              15,
              unit: context.tr(' 秒'),
            ),
          if (touch)
            FutureBuilder<bool>(
              future: _isDuo,
              builder: (context, device) => toggle(
                app,
                'autoFullscreenOnPlay',
                context.tr(device.data == true ? '开始播放时全屏' : '开始播放时横屏'),
              ),
            ),
          toggle(app, 'skipSegmentButton', context.tr('显示跳过片头片尾按钮')),
          toggle(app, 'showSkipButtons', context.tr('显示快进快退按钮')),
          toggle(app, 'showSwitchMediaButton', context.tr('显示上一个 / 下一个视频按钮')),
          if (!appleTv)
            toggle(app, 'showScreenshotButton', context.tr('显示截图入口')),
        ]),
        _SettingSection(context.tr('移入更多播放设置'), [
          note(context.tr('开启后，按钮会从播放控制栏移到「…」菜单。')),
          toggle(app, 'subtitlesInMenu', context.tr('字幕')),
          toggle(app, 'danmakuInMenu', context.tr('弹幕')),
          if (touch)
            FutureBuilder<bool>(
              future: _supportsPip,
              builder: (_, available) => available.data == true
                  ? toggle(app, 'pipInMenu', context.tr('小窗播放'))
                  : const SizedBox.shrink(),
            ),
        ]),
      ],
      'gesture' => [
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
          slider(
            app,
            'swipeSeekSecondsPerScreen',
            context.tr('横向拖动灵敏度'),
            30,
            300,
            unit: context.tr(' 秒/屏宽'),
          ),
          note(context.tr('横向拖动实时快进 / 快退并预览画面，松手停在目标位置。数值越大越灵敏；按整屏宽度换算跳转秒数。')),
          ratePicker(app, 'longPressLeftRate', context.tr('长按左侧倍速'), [
            .25,
            .5,
            1.0,
            1.5,
            2.0,
            3.0,
          ]),
          ratePicker(app, 'longPressRightRate', context.tr('长按右侧倍速'), [
            .5,
            1.0,
            1.5,
            2.0,
            3.0,
          ]),
        ]),
      ],
      'video' => [
        _SettingSection(context.tr('解码与截图'), [
          toggle(
            app,
            'preferHwDecode',
            context.tr('优先硬件加速'),
            context.tr('下次播放时生效'),
          ),
          if (app.supportsDirectMediaCodec && app.flag('preferHwDecode'))
            toggle(
              app,
              'preferDirectMediaCodec',
              context.tr('优先使用 MediaCodec 直接解码'),
              context.tr('减少视频帧复制。若画面异常，可关闭以恢复自动硬解。下次播放时生效。'),
            ),
          if (TvMode.isTelevision(context) && !TvMode.isAppleTv(context))
            toggle(
              app,
              'tvSkia',
              context.tr('Skia 兼容模式'),
              context.tr('播放花屏时可尝试开启。切换后，请在电视系统设置中强行停止 Jellume，再重新打开。'),
            ),
          choices(
            app,
            'screenshotFormat',
            context.tr('截图格式'),
            ['JPEG', 'PNG'],
            values: ['jpg', 'png'],
          ),
        ]),
      ],
      'audio' => [
        _SettingSection(context.tr('音轨'), [
          toggle(app, 'rememberAudioTrack', context.tr('记住选择的音轨')),
          choices(
            app,
            'preferredAudioLanguage',
            context.tr('偏好音频语言'),
            [
              context.tr('默认'),
              context.tr('中文'),
              context.tr('英文'),
              context.tr('日语'),
            ],
            values: ['auto', 'chi', 'eng', 'jpn'],
          ),
        ]),
      ],
      'subtitle' => [
        _SettingSection(context.tr('字幕偏好'), [
          toggle(app, 'rememberSubtitle', context.tr('记住选择的字幕')),
          choices(
            app,
            'preferredSubtitleLanguage',
            context.tr('偏好字幕语言'),
            [
              context.tr('默认'),
              context.tr('简体中文'),
              context.tr('繁体中文'),
              context.tr('英文'),
              context.tr('关闭字幕'),
            ],
            values: ['auto', 'zh-Hans', 'zh-Hant', 'eng', 'off'],
          ),
          choices(
            app,
            'externalSubtitleRule',
            context.tr('外挂字幕规则'),
            [context.tr('同目录同名'), context.tr('同目录'), context.tr('不加载')],
            values: ['sameFolderSameName', 'sameFolder', 'none'],
          ),
          if (!appleTv) note(context.tr('播放设置中可选择音轨、字幕或导入本地字幕文件。')),
        ]),
      ],
      'danmaku' => [
        _SettingSection(context.tr('弹幕来源'), [
          toggle(app, 'danmakuEnabled', context.tr('启用弹幕')),
          choices(
            app,
            'danmakuSource',
            context.tr('默认来源'),
            [context.tr('服务器插件'), context.tr('自定义 API')],
            values: ['server', 'api'],
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: _SettingField(
              value: app.text('danmakuApiUrl'),
              normalize: (v) {
                try {
                  if (v.trim().isNotEmpty) normalizeAddress(v);
                  return v.trim();
                } on FormatException {
                  return null;
                }
              },
              invalidMessage: context.tr(httpPolicyMessage),
              keyboardType: TextInputType.url,
              decoration: InputDecoration(
                labelText: context.tr('弹弹play 兼容 API 地址'),
                errorMaxLines: 5,
              ),
              onCommit: (v) => app.setSetting('danmakuApiUrl', v),
            ),
          ),
        ]),
        _SettingSection(context.tr('显示与同步'), [
          slider(
            app,
            'danmakuOpacity',
            context.tr('不透明度'),
            .1,
            1,
            unit: '%',
            scale: 100,
          ),
          slider(app, 'danmakuFontSize', context.tr('字号'), 12, 48),
          slider(
            app,
            'danmakuArea',
            context.tr('显示区域'),
            .25,
            1,
            unit: '%',
            scale: 100,
          ),
          slider(
            app,
            'danmakuDuration',
            context.tr('显示时长'),
            4,
            20,
            unit: context.tr(' 秒'),
            scale: AppState.danmakuDurationScale,
          ),
          slider(
            app,
            'danmakuOffset',
            context.tr('时间偏移'),
            -600,
            600,
            unit: context.tr(' 秒'),
          ),
        ]),
      ],
      _ => [],
    };
    final title = context.tr(switch (widget.group) {
      'identity' => '客户端标识',
      'network' => _networkSettings.value.$1,
      _ => settingGroups[widget.group]!.$1,
    });
    if (TvMode.isTelevision(context)) {
      return _TvSettingsDetail(
        key: ValueKey(widget.group),
        title: title,
        sections: sections,
      );
    }
    return SettingsRoutePage(
      title: title,
      padding: const EdgeInsets.fromLTRB(12, 14, 12, 32),
      sliver: SliverList.separated(
        itemCount: sections.length,
        itemBuilder: (_, index) => sections[index],
        separatorBuilder: (_, _) => const SizedBox(height: 20),
      ),
    );
  }
}

class _AccentColorSetting extends StatelessWidget {
  const _AccentColorSetting({required this.selected, required this.onSelected});

  final int selected;
  final ValueChanged<int> onSelected;

  Widget _swatch(BuildContext context, int value) {
    final tv = TvMode.of(context);
    final color = Color(value);
    final chosen = selected == value;
    final circle = Container(
      width: 32,
      height: 32,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color,
        border: color == Colors.white
            ? Border.all(color: Colors.black26)
            : null,
      ),
      child: chosen
          ? Icon(
              CupertinoIcons.checkmark,
              color: contrastingForeground(color),
              size: 18,
            )
          : null,
    );
    final swatch = Align(
      alignment: AlignmentDirectional.centerStart,
      child: tv
          ? TvFocusArtwork(radius: 16, scale: 1.18, child: circle)
          : circle,
    );
    void select() => onSelected(value);

    return Semantics(
      label: context.tr('强调色 {0}', [value.toRadixString(16)]),
      selected: chosen,
      button: true,
      child: tv
          ? TvAction(onPressed: select, showFocus: false, child: swatch)
          : InkWell(
              customBorder: const CircleBorder(),
              onTap: select,
              child: swatch,
            ),
    );
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(context.tr('主题强调色'), style: Theme.of(context).textTheme.bodyLarge),
        const SizedBox(height: 6),
        LayoutBuilder(
          builder: (context, constraints) {
            final columns = constraints.maxWidth >= accentPresets.length * 44
                ? accentPresets.length
                : 4;
            return Wrap(
              children: [
                for (final color in accentPresets)
                  SizedBox(
                    width: constraints.maxWidth / columns,
                    height: 44,
                    child: _swatch(context, color),
                  ),
              ],
            );
          },
        ),
      ],
    ),
  );
}

class _SettingSection extends StatelessWidget {
  const _SettingSection(this.title, this.rows);
  final String? title;
  final List<Widget> rows;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (title != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 9),
          child: Semantics(
            header: true,
            child: Text(
              title!,
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
            ),
          ),
        ),
      SettingsGroup(divided: true, children: rows),
    ],
  );
}
