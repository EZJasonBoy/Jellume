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
import '../player/external_player.dart';
import '../player/playback_fullscreen.dart';
import '../player/playback_window.dart';
import 'components.dart';
import 'ai_settings.dart';
import 'artwork_cache_settings.dart';
import 'badge_pack_settings.dart';
import 'theme.dart';
import 'settings_material.dart';
import 'sync_page.dart';
import 'trakt_settings.dart';
import 'tv_mode.dart';

part 'settings_sections.dart';
part 'settings_tv_detail.dart';
part 'update_dialog.dart';

const _sections = [
  <String, (String, IconData)>{
    'general': ('通用', CupertinoIcons.slider_horizontal_3),
    'list': ('列表', CupertinoIcons.square_grid_2x2),
    'network': ('网络设置', CupertinoIcons.globe),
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

class _SettingField extends StatefulWidget {
  final String value;
  final String? Function(String) normalize;
  final String? invalidMessage;
  final Future<bool> Function(String) onCommit;
  final InputDecoration decoration;
  final TextInputType? keyboardType;
  const _SettingField({
    required this.value,
    required this.normalize,
    required this.onCommit,
    required this.decoration,
    this.invalidMessage,
    this.keyboardType,
  });
  @override
  State<_SettingField> createState() => _SettingFieldState();
}

class _SettingFieldState extends State<_SettingField> {
  late final TextEditingController controller;
  final focus = FocusNode();
  late String _confirmed;
  ({String value, Future<bool> request})? _pending;
  String get _submitted => _pending?.value ?? _confirmed;

  @override
  void initState() {
    super.initState();
    _confirmed = widget.value;
    controller = TextEditingController(text: _confirmed);
    focus.addListener(changedFocus);
  }

  void changedFocus() {
    if (!focus.hasFocus) commit();
  }

  Future<void> commit([String? dialogValue]) async {
    final next = widget.normalize(dialogValue ?? controller.text);
    if (next == null) return;
    controller.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
    // A TV dialog value can supersede another control's queued edit. An
    // unchanged empty field must never clear an unreadable setting.
    if (next == _submitted && (dialogValue == null || next.isEmpty)) return;
    final request = widget.onCommit(next);
    _pending = (value: next, request: request);
    final saved = await request;
    if (!mounted) return;
    // AppState serializes writes. Each success counts even when another
    // submission is pending, and may resolve a default such as the URL scheme.
    if (saved) _confirmed = widget.normalize(next) ?? next;
    if (!identical(_pending?.request, request)) return;
    _pending = null;
    if (_confirmed != next && !focus.hasFocus && controller.text == next) {
      controller.text = _confirmed;
    }
  }

  @override
  void didUpdateWidget(_SettingField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value == oldWidget.value) return;
    final editing = focus.hasFocus && controller.text != _confirmed;
    _confirmed = widget.value;
    if (_pending == null && !editing && controller.text != _confirmed) {
      controller.text = _confirmed;
    }
  }

  @override
  void dispose() {
    final next = widget.normalize(controller.text), save = widget.onCommit;
    // A back gesture can remove the field before focus notifications run.
    // Save after this frame's unmounting, without notifying ancestors mid-build.
    if (next != null && next != _submitted) scheduleMicrotask(() => save(next));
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
      enableIMEPersonalizedLearning: false,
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
    return Padding(
      padding: const EdgeInsets.all(16),
      child: TvMode.of(context)
          ? TvKeyboardTarget(
              label: widget.decoration.labelText!,
              controller: controller,
              keyboardType: widget.keyboardType,
              validator: validate,
              onSubmitted: commit,
              child: field,
            )
          : field,
    );
  }
}

bool _supportsTouchControls(BuildContext context) =>
    !TvMode.isTelevision(context);

bool _available(BuildContext context, String group) => switch (group) {
  'gesture' => _supportsTouchControls(context),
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
  late final _supportsPip = PlaybackWindow.supportsPictureInPicture();
  late final _isDuo = PlaybackFullscreen.isDuoDevice();

  Widget _infoRow(String label, String key) => FutureBuilder(
    future: _appInfo,
    builder: (context, snapshot) => ListTile(
      title: Text(context.tr(label)),
      subtitle: Text(snapshot.data?[key] ?? (snapshot.hasError ? '—' : '…')),
    ),
  );

  Future<bool> _tryOpenLink(String method, [String? url]) async {
    try {
      return await _device.invokeMethod<bool>(method, url) == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Widget _legalLink(String label, String path) {
    final tv = TvMode.isTelevision(context);
    final url = 'https://jellume.altriayu.uk/$path';
    return ListTile(
      title: Text(context.tr(label)),
      trailing: Icon(
        tv ? CupertinoIcons.qrcode : CupertinoIcons.arrow_up_right_square,
      ),
      onTap: () async {
        if (!tv && await _tryOpenLink('openLegalPage', url)) return;
        if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
        await _showLinkQr(context, label, url);
      },
    );
  }

  Future<void> _joinDiscussion() async {
    if (await _tryOpenLink('openDiscussion')) return;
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

  Future<void> _confirmReset(AppState app) async {
    final confirm = await GlassConfirmation.ask(
      context,
      title: '恢复默认设置',
      message: app.networkProxy.matches(NetworkProxy.off)
          ? '将恢复显示、播放和弹幕等设置。'
          : '恢复默认设置并清除代理？',
    );
    if (confirm && mounted) await _persist(app.resetSettings);
  }

  Future<bool> _persist(Future<void> Function() write) async {
    try {
      await write();
      return true;
    } on PersistenceError {
      // AppState reports the failure. Only the edited field needs to roll back.
      return false;
    }
  }

  Future<bool> _saveSetting(AppState app, String key, Object value) =>
      _persist(() => app.setSetting(key, value));

  TextStyle? get rowStyle => Theme.of(context).textTheme.bodyLarge;
  TextStyle? get descriptionStyle =>
      Theme.of(context).textTheme.bodyMedium
          ?.copyWith(color: secondaryText(context), height: 1.5);

  Widget _subpage(
    IconData icon,
    String title,
    Widget page, {
    String? subtitle,
  }) => ListTile(
    leading: Icon(icon),
    title: Text(context.tr(title), style: rowStyle),
    subtitle: subtitle == null ? null : Text(subtitle, style: descriptionStyle),
    trailing: const Icon(CupertinoIcons.chevron_right, size: 16),
    onTap: () =>
        Navigator.push(context, MaterialPageRoute<void>(builder: (_) => page)),
  );

  Widget _toggle(AppState app, String key, String title, [String? subtitle]) {
    return _switchRow(
      title,
      app.flag(key),
      (next) => _saveSetting(app, key, next),
      subtitle,
    );
  }

  Widget _switchRow(
    String title,
    bool value,
    ValueChanged<bool>? change, [
    String? subtitle,
  ]) {
    final label = Text(context.tr(title), style: rowStyle);
    final description = subtitle == null
        ? null
        : Text(context.tr(subtitle), style: descriptionStyle);
    if (TvMode.usesLightweightRendering(context) ||
        MediaQuery.highContrastOf(context) ||
        MediaQuery.disableAnimationsOf(context)) {
      return SwitchListTile.adaptive(
        activeTrackColor: Theme.of(context).colorScheme.primary,
        title: label,
        subtitle: description,
        value: value,
        onChanged: change,
      );
    }
    return MergeSemantics(
      child: ListTile(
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

  Widget _choice(
    AppState app,
    String key,
    String title,
    Map<Object, String> options,
  ) {
    final saved = app.settings[key];
    final preferred = options.containsKey(saved)
        ? saved
        : AppState.defaults[key];
    return GlassPicker<Object>(
      key: ValueKey('setting/$key'),
      title: context.tr(title),
      value: options.containsKey(preferred) ? preferred : options.keys.first,
      options: options,
      onChanged: (next) => _saveSetting(app, key, next),
    );
  }

  Widget _slider(
    AppState app,
    String key,
    String title,
    double min,
    double max, {
    String unit = '',
    double scale = 1,
  }) {
    double? pending;
    final label = context.tr(title);
    final suffix = context.tr(unit);
    final digits = unit == '%' ? 0 : 1;

    return StatefulBuilder(
      builder: (context, local) {
        final value = pending ?? app.value(key);
        final display = (value * scale).toStringAsFixed(digits);
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
          child: Column(
            children: [
              LayoutBuilder(
                builder: (context, constraints) => Row(
                  children: [
                    Expanded(child: Text(label, style: rowStyle)),
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: constraints.maxWidth * .5,
                      ),
                      child: Text(
                        '$display$suffix',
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
                  value: value.clamp(min, max),
                  min: min,
                  max: max,
                  divisions: max - min >= 10 ? (max - min).round() : 20,
                  onChanged: (v) => local(() => pending = v),
                  onChangeEnd: (v) {
                    local(() => pending = null);
                    _saveSetting(app, key, v);
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _note(String text) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
    child: Text(context.tr(text), style: descriptionStyle),
  );

  @override
  Widget build(BuildContext context) {
    final app = AppScope.select(context, (s) => s.settings)!;
    final group = widget.group;
    if (!_available(context, group)) return const SizedBox.shrink();
    if (group == 'ai') return AiSettingsPage(app: app);

    final List<_SettingSection> sections = switch (group) {
      'general' => _generalSections(app),
      'identity' => _identitySections(app),
      'list' => _listSections(app),
      'network' => _networkSections(app),
      'playback' => _playbackSections(app),
      'interface' => _interfaceSections(app),
      'gesture' => _gestureSections(app),
      'video' => _videoSections(app),
      'audio' => _audioSections(app),
      'subtitle' => _subtitleSections(app),
      'danmaku' => _danmakuSections(app),
      'about' => _aboutSections(),
      _ => [],
    };
    final title = context.tr(
      group == 'identity' ? '客户端标识' : settingGroups[group]!.$1,
    );
    if (TvMode.isTelevision(context)) {
      return _TvSettingsDetail(
        key: ValueKey(group),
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
