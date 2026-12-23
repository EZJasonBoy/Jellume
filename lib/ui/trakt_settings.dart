import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/api.dart';
import '../l10n/strings.dart';
import '../sync/trakt_api.dart';
import '../sync/trakt_coordinator.dart';
import 'components.dart';
import 'link_qr.dart';
import 'settings_material.dart';
import 'theme.dart';
import 'tv_mode.dart';

class TraktSettingsPage extends StatefulWidget {
  const TraktSettingsPage({super.key});

  @override
  State<TraktSettingsPage> createState() => _TraktSettingsPageState();
}

class _TraktSettingsPageState extends State<TraktSettingsPage> {
  static const _device = MethodChannel('app.altriayu.jellume/device');
  final _client = TextEditingController(text: traktClientId);
  final _connectFocus = FocusNode();
  final _cancelFocus = FocusNode();
  final _profileFocus = FocusNode();
  final _disconnectFocus = FocusNode();
  RequestScope? _login;
  TraktDeviceCode? _code;
  String? _feedback;
  bool _saving = false, _syncing = false;

  @override
  void dispose() {
    _login?.cancel();
    _client.dispose();
    _connectFocus.dispose();
    _cancelFocus.dispose();
    _profileFocus.dispose();
    _disconnectFocus.dispose();
    super.dispose();
  }

  void _focus(FocusNode node) {
    if (!TvMode.of(context)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && ModalRoute.isCurrentOf(context) == true) {
        tvRequestFocus(node);
      }
    });
  }

  FocusNode get _primaryFocus {
    final app = AppScope.read(context);
    if (app.trakt.account == null) return _connectFocus;
    return app.active == null ? _disconnectFocus : _profileFocus;
  }

  bool _autofocus(FocusNode? node) =>
      node != null && TvMode.of(context) && node == _primaryFocus;

  String? _message(Object? error) => switch (error) {
    null => null,
    TraktFailure.denied => '你拒绝了 Trakt 授权。',
    TraktFailure.expired => '授权码已过期，请重新连接。',
    TraktFailure.unauthorized => 'Trakt 授权已失效，请断开后重新连接。',
    TraktFailure.storage => '无法保存 Trakt 设置，请检查设备存储。',
    _ => '暂时无法连接 Trakt，请稍后重试。',
  };

  Future<void> _connect() async {
    if (_login != null || _saving) return;
    final trakt = AppScope.read(context).trakt;
    final scope = RequestScope();
    bool current() => mounted && scope == _login;
    setState(() {
      _login = scope;
      _feedback = null;
    });
    _focus(_cancelFocus);
    try {
      await trakt.connect(
        clientId: _client.text,
        scope: scope,
        onCode: (code) {
          if (current() && !scope.cancelled) {
            setState(() => _code = code);
            _focus(_cancelFocus);
          }
        },
      );
    } catch (error) {
      if (current() && !scope.cancelled && error is! Cancelled) {
        _feedback = _message(error);
      }
    } finally {
      if (current()) {
        setState(() {
          _login = null;
          _code = null;
        });
        _focus(_primaryFocus);
      }
    }
  }

  Future<void> _open(TraktDeviceCode code) async {
    try {
      await Clipboard.setData(ClipboardData(text: code.code));
      if (!mounted || _code != code) return;
      final opened = await _device.invokeMethod<bool>(
        'openTraktActivation',
        code.verificationUrl.toString(),
      );
      if (opened == true) return;
    } catch (_) {
      // The displayed link and user code also work in another browser.
    }
    if (mounted && _code == code) {
      setState(() => _feedback = '请手动打开上方网址并输入授权码。');
    }
  }

  Future<void> _save(Future<void> Function() write) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _feedback = null;
    });
    try {
      await write();
    } catch (error) {
      if (error is! Cancelled) _feedback = _message(error);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _disconnect(TraktCoordinator trakt) async {
    if (_saving) return;
    final confirm = await showDialog<bool>(
      context: context,
      animationStyle: TvMode.animationStyleOf(context),
      builder: (dialog) => GlassConfirmation(
        title: Text(dialog.tr('断开 Trakt 连接')),
        content: Text(dialog.tr('将清除此设备上所有服务器账号的 Trakt 设置和待同步记录。已上传的观看记录会保留。')),
        actions: [
          TextButton(
            autofocus: TvMode.of(dialog),
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(dialog.tr('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(dialog.tr('断开连接')),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (confirm != true) {
      _focus(_disconnectFocus);
      return;
    }
    await _save(() async {
      if (!await trakt.disconnect()) {
        _feedback = '本机已断开。请前往 Trakt 账号设置撤销授权。';
      }
    });
    if (mounted) {
      _focus(trakt.account == null ? _connectFocus : _disconnectFocus);
    }
  }

  Future<void> _sync(TraktCoordinator trakt) async {
    if (_saving || _syncing) return;
    setState(() {
      _feedback = null;
      _syncing = true;
    });
    try {
      await trakt.sync();
    } catch (_) {
      // The coordinator exposes the error for this profile only.
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Widget _group(List<Widget> controls, {Widget? header}) => SettingsGroup(
    divided: true,
    children: [
      ?header,
      for (final control in controls)
        Focus(
          canRequestFocus: false,
          child: TvFocusHighlight(radius: 16, child: control),
        ),
    ],
  );

  Widget _note(String text) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
    child: Text(
      text,
      style: Theme.of(context).textTheme.bodyMedium
          ?.copyWith(color: secondaryText(context)),
    ),
  );

  Widget _clientField() {
    final field = TextField(
      controller: _client,
      autocorrect: false,
      enableIMEPersonalizedLearning: false,
      decoration: const InputDecoration(labelText: 'Trakt Client ID'),
      onSubmitted: (_) => _connect(),
    );
    return TvMode.of(context)
        ? TvKeyboardTarget(
            label: 'Trakt Client ID',
            controller: _client,
            onSubmitted: (_) => _focus(_connectFocus),
            child: field,
          )
        : field;
  }

  Widget _action(
    String id,
    String title,
    VoidCallback onTap, {
    IconData? icon,
    FocusNode? focus,
    Widget? subtitle,
  }) => ListTile(
    key: ValueKey('trakt-$id'),
    focusNode: focus,
    autofocus: _autofocus(focus),
    leading: icon == null ? null : Icon(icon),
    title: Text(context.tr(title)),
    subtitle: subtitle,
    onTap: onTap,
  );

  Widget _toggle(
    String id,
    String title,
    String subtitle,
    bool value,
    Future<void> Function(bool) update, {
    FocusNode? focus,
  }) => SwitchListTile.adaptive(
    key: ValueKey('trakt-$id'),
    focusNode: focus,
    autofocus: _autofocus(focus),
    title: Text(context.tr(title)),
    subtitle: Text(subtitle),
    value: value,
    onChanged: (next) => _save(() => update(next)),
  );

  List<Widget> _connectPrompt(String? profile) => [
    _note(
      context.tr(
        '授权后，Jellume 会读取你的 Trakt 用户名和账号 ID。同步时，Jellume 会向 Trakt 发送匹配影片的公开编号、播放进度和观看时间，并读取进度与近期观看记录。不会上传媒体文件或服务器登录信息。',
      ),
    ),
    if (profile != null)
      _note(context.tr('仅为 {0} 开启。其他服务器账号需要单独开启。', [profile])),
    if (traktClientId.isEmpty) _clientField(),
    _group([
      _action(
        'connect',
        '连接 Trakt',
        _connect,
        icon: CupertinoIcons.link,
        focus: _connectFocus,
      ),
    ]),
  ];

  List<Widget> _authorizing(TraktCoordinator trakt) {
    final code = _code;
    return [
      if (code != null)
        _Activation(code: code, now: trakt.api.now)
      else
        InlineStatus(StatusKind.loading, context.tr('正在获取授权码')),
      const SizedBox(height: 12),
      _group([
        if (code != null && !TvMode.isTelevision(context))
          _action(
            'open',
            '复制授权码并打开 Trakt',
            () => _open(code),
            icon: CupertinoIcons.arrow_up_right_square,
          ),
        _action('cancel', '取消', () => _login?.cancel(), focus: _cancelFocus),
      ]),
    ];
  }

  Widget? _syncSubtitle(TraktCoordinator trakt) {
    final pending = trakt.pending;
    if (pending > 0) return Text(context.tr('有 {0} 条观看进度待同步', [pending]));
    final last = trakt.lastSync?.toLocal();
    if (last == null) return null;
    final date = MaterialLocalizations.of(context).formatShortDate(last);
    final time = TimeOfDay.fromDateTime(last).format(context);
    return Text(context.tr('上次同步 {0}', ['$date $time']));
  }

  List<Widget> _connected(
    TraktCoordinator trakt,
    TraktAccount account,
    String? profile,
  ) => [
    _group(
      [
        if (profile != null)
          _toggle(
            'profile',
            '为当前服务器账号开启同步',
            profile,
            trakt.enabled,
            (value) => trakt.configure(enabled: value),
            focus: _profileFocus,
          ),
        if (trakt.enabled) ...[
          _toggle(
            'record',
            '向 Trakt 记录观看进度',
            context.tr('播放、暂停和结束时更新进度，符合条件的影片会记为已看。'),
            trakt.record,
            (value) => trakt.configure(record: value),
          ),
          _toggle(
            'resume',
            '从 Trakt 续播',
            context.tr('在首页和播放前核对进度，无法判断时由你选择。'),
            trakt.resume,
            (value) => trakt.configure(resume: value),
          ),
        ],
      ],
      header: ListTile(
        leading: const Icon(CupertinoIcons.person_crop_circle),
        title: Text(account.username.isEmpty ? 'Trakt' : account.username),
        subtitle: Text(context.tr('已连接 Trakt')),
      ),
    ),
    if (profile == null) _note(context.tr('添加媒体服务器后，可为该账号开启同步。')),
    const SizedBox(height: 16),
    _group([
      if (trakt.record || trakt.resume)
        _action(
          'sync',
          _syncing ? '正在同步' : '立即同步',
          () => _sync(trakt),
          icon: CupertinoIcons.arrow_clockwise,
          subtitle: _syncSubtitle(trakt),
        ),
      _action(
        'disconnect',
        '断开 Trakt 连接',
        () => _disconnect(trakt),
        icon: CupertinoIcons.link,
        focus: _disconnectFocus,
      ),
    ]),
  ];

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final trakt = app.trakt;
    final server = app.active;
    final profile = server == null
        ? null
        : [
            server.name,
            if (server.userName.isNotEmpty) server.userName,
          ].join(' · ');
    final problem =
        _feedback ??
        _message(
          trakt.api.requiresLogin ? TraktFailure.unauthorized : trakt.lastError,
        );

    return PopScope(
      onPopInvokedWithResult: (popped, _) {
        if (popped) _login?.cancel();
      },
      child: SettingsRoutePage(
        title: 'Trakt',
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 28),
        sliver: SliverToBoxAdapter(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (trakt.account case final account?)
                ..._connected(trakt, account, profile)
              else if (_login != null)
                ..._authorizing(trakt)
              else
                ..._connectPrompt(profile),
              if (problem != null)
                InlineStatus(StatusKind.error, context.tr(problem)),
              _note(
                'Jellume uses Trakt but is not endorsed or certified by Trakt.',
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Activation extends StatefulWidget {
  const _Activation({required this.code, required this.now});
  final TraktDeviceCode code;
  final DateTime Function() now;

  @override
  State<_Activation> createState() => _ActivationState();
}

class _ActivationState extends State<_Activation> {
  late final Timer _timer;
  late final _qr = LinkQr(widget.code.verificationUrl.toString());

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final code = widget.code;
    final remaining = code.expiresAt
        .difference(widget.now())
        .inSeconds
        .clamp(0, 86400);
    final tv = TvMode.isTelevision(context);
    final style = Theme.of(context).textTheme;
    final instructions = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          context.tr(tv ? '用手机扫码或打开下方网址，输入授权码。' : '打开下方网址，输入授权码后返回 Jellume。'),
        ),
        const SizedBox(height: 8),
        Text(code.verificationUrl.toString(), style: style.titleMedium),
        const SizedBox(height: 8),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            code.code,
            style: style.headlineLarge?.copyWith(
              fontWeight: FontWeight.w700,
              letterSpacing: 4,
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          context.tr('授权码将在 {0} 后过期', [
            '${remaining ~/ 60}:${(remaining % 60).toString().padLeft(2, '0')}',
          ]),
        ),
      ],
    );
    return SettingsGroup(
      padding: const EdgeInsets.all(20),
      children: [
        if (tv)
          LayoutBuilder(
            builder: (context, size) {
              final qr = RepaintBoundary(
                child: CustomPaint(
                  key: const ValueKey('trakt-qr'),
                  painter: _qr,
                  size: const Size.square(170),
                ),
              );
              return size.maxWidth < 420
                  ? Column(
                      children: [qr, const SizedBox(height: 12), instructions],
                    )
                  : Row(
                      children: [
                        qr,
                        const SizedBox(width: 20),
                        Expanded(child: instructions),
                      ],
                    );
            },
          )
        else
          instructions,
      ],
    );
  }
}
