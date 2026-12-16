import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr/qr.dart';

import '../core/api.dart';
import '../l10n/strings.dart';
import '../sync/trakt_api.dart';
import '../sync/trakt_coordinator.dart';
import 'components.dart';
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

  String _message(Object? error) => switch (error) {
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
          if (mounted && !scope.cancelled && scope == _login) {
            setState(() => _code = code);
            _focus(_cancelFocus);
          }
        },
      );
    } catch (error) {
      if (!scope.cancelled &&
          error is! Cancelled &&
          mounted &&
          scope == _login) {
        _feedback = _message(error);
      }
    } finally {
      if (mounted && scope == _login) {
        setState(() {
          _login = null;
          _code = null;
        });
        _focus(
          trakt.account == null
              ? _connectFocus
              : AppScope.read(context).active == null
              ? _disconnectFocus
              : _profileFocus,
        );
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

  Widget _row(Widget child) => Focus(
    canRequestFocus: false,
    child: TvFocusHighlight(radius: 16, child: child),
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
      enableSuggestions: false,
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

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final trakt = app.trakt;
    final account = trakt.account, server = app.active;
    final code = _code;
    final tv = TvMode.of(context);
    final profile = server == null
        ? null
        : [
            server.name,
            if (server.userName.isNotEmpty) server.userName,
          ].join(' · ');
    final last = trakt.lastSync?.toLocal();
    final problem =
        _feedback ??
        (trakt.api.requiresLogin
            ? _message(TraktFailure.unauthorized)
            : trakt.lastError == null
            ? null
            : _message(trakt.lastError));

    return PopScope(
      onPopInvokedWithResult: (popped, _) {
        if (popped) _login?.cancel();
      },
      child: GlassRoutePage(
        title: 'Trakt',
        settingsBackground: true,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 28),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (account == null && _login == null) ...[
                _note(
                  context.tr(
                    '连接后，Jellume 会向 Trakt 发送匹配影片的公开编号、播放进度和观看时间，并读取进度与近期观看记录。不会上传媒体文件或服务器登录信息。',
                  ),
                ),
                if (profile != null)
                  _note(context.tr('仅为 {0} 开启。其他服务器账号需要单独开启。', [profile])),
                if (traktClientId.isEmpty) _clientField(),
                SettingsGroup(
                  children: [
                    _row(
                      ListTile(
                        key: const ValueKey('trakt-connect'),
                        focusNode: _connectFocus,
                        autofocus: tv,
                        leading: const Icon(CupertinoIcons.link),
                        title: Text(context.tr('连接 Trakt')),
                        onTap: _connect,
                      ),
                    ),
                  ],
                ),
              ] else if (account == null) ...[
                if (code != null)
                  _Activation(code: code, now: trakt.api.now)
                else
                  InlineStatus(StatusKind.loading, context.tr('正在获取授权码')),
                const SizedBox(height: 12),
                SettingsGroup(
                  divided: true,
                  children: [
                    if (code != null && !TvMode.isTelevision(context))
                      _row(
                        ListTile(
                          key: const ValueKey('trakt-open'),
                          leading: const Icon(
                            CupertinoIcons.arrow_up_right_square,
                          ),
                          title: Text(context.tr('复制授权码并打开 Trakt')),
                          onTap: () => _open(code),
                        ),
                      ),
                    _row(
                      ListTile(
                        key: const ValueKey('trakt-cancel'),
                        focusNode: _cancelFocus,
                        title: Text(context.tr('取消')),
                        onTap: () => _login?.cancel(),
                      ),
                    ),
                  ],
                ),
              ] else ...[
                SettingsGroup(
                  divided: true,
                  children: [
                    ListTile(
                      leading: const Icon(CupertinoIcons.person_crop_circle),
                      title: Text(
                        account.username.isEmpty ? 'Trakt' : account.username,
                      ),
                      subtitle: Text(context.tr('已连接 Trakt')),
                    ),
                    if (profile != null)
                      _row(
                        SwitchListTile.adaptive(
                          key: const ValueKey('trakt-profile'),
                          focusNode: _profileFocus,
                          autofocus: tv,
                          title: Text(context.tr('为当前服务器账号开启同步')),
                          subtitle: Text(profile),
                          value: trakt.enabled,
                          onChanged: (value) =>
                              _save(() => trakt.configure(enabled: value)),
                        ),
                      ),
                    if (trakt.enabled) ...[
                      _row(
                        SwitchListTile.adaptive(
                          key: const ValueKey('trakt-record'),
                          value: trakt.record,
                          title: Text(context.tr('向 Trakt 记录观看进度')),
                          subtitle: Text(
                            context.tr('播放、暂停和结束时更新进度，符合条件的影片会记为已看。'),
                          ),
                          onChanged: (value) =>
                              _save(() => trakt.configure(record: value)),
                        ),
                      ),
                      _row(
                        SwitchListTile.adaptive(
                          key: const ValueKey('trakt-resume'),
                          value: trakt.resume,
                          title: Text(context.tr('从 Trakt 续播')),
                          subtitle: Text(context.tr('在首页和播放前核对进度，无法判断时由你选择。')),
                          onChanged: (value) =>
                              _save(() => trakt.configure(resume: value)),
                        ),
                      ),
                    ],
                  ],
                ),
                if (server == null) _note(context.tr('添加媒体服务器后，可为该账号开启同步。')),
                const SizedBox(height: 16),
                SettingsGroup(
                  divided: true,
                  children: [
                    if (trakt.record || trakt.resume)
                      _row(
                        ListTile(
                          key: const ValueKey('trakt-sync'),
                          leading: const Icon(CupertinoIcons.arrow_clockwise),
                          title: Text(context.tr(_syncing ? '正在同步' : '立即同步')),
                          subtitle: trakt.pending > 0
                              ? Text(
                                  context.tr('有 {0} 条观看进度待同步', [trakt.pending]),
                                )
                              : last == null
                              ? null
                              : Text(
                                  context.tr('上次同步 {0}', [
                                    '${MaterialLocalizations.of(context).formatShortDate(last)} ${TimeOfDay.fromDateTime(last).format(context)}',
                                  ]),
                                ),
                          onTap: () => _sync(trakt),
                        ),
                      ),
                    _row(
                      ListTile(
                        key: const ValueKey('trakt-disconnect'),
                        focusNode: _disconnectFocus,
                        autofocus: tv && server == null,
                        leading: const Icon(CupertinoIcons.link),
                        title: Text(context.tr('断开 Trakt 连接')),
                        onTap: () => _disconnect(trakt),
                      ),
                    ),
                  ],
                ),
              ],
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
  late final _qr = _ActivationQr(widget.code.verificationUrl.toString());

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

/// Encodes only Trakt's public activation URL. The user enters the short
/// verification code on Trakt, and the device code never leaves the client.
class _ActivationQr extends CustomPainter {
  _ActivationQr(String url)
    : image = QrImage(QrCode(payload: QrPayload.fromString(url)));
  final QrImage image;
  @override
  void paint(Canvas canvas, Size size) {
    final modules = image.moduleCount;
    final cell = size.shortestSide / (modules + 8);
    final paint = Paint()
      ..isAntiAlias = false
      ..color = Colors.white;
    canvas.drawRect(Offset.zero & size, paint);
    paint.color = Colors.black;
    for (var row = 0; row < modules; row++) {
      for (var col = 0; col < modules; col++) {
        if (image.isDark(row, col)) {
          canvas.drawRect(
            Rect.fromLTWH((col + 4) * cell, (row + 4) * cell, cell, cell),
            paint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(_ActivationQr oldDelegate) => image != oldDelegate.image;
}
