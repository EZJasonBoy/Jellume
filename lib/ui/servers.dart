import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/strings.dart';
import '../core/api.dart';
import '../core/client_identity.dart';
import '../core/models.dart';
import '../core/network_policy.dart';
import '../core/state.dart';
import 'components.dart';
import 'disconnected_page.dart';
import 'http_confirmation.dart';
import 'theme.dart';
import 'tv_mode.dart';

Future<Server?> selectSavedServer(
  BuildContext context,
  AppState app,
  Server server,
) async {
  if (!app.servers.contains(server)) return null;
  if (server.needsHttpConsent && !canConfirmMediaHttp(server.address)) {
    await ServerForm.show(context, existing: server);
    return null;
  }
  if (server.needsHttpConsent) {
    final revision = app.revision;
    final previous = app.selectedServer?.id;
    try {
      final approved = await app.confirmSavedHttp(
        server,
        (origin) => confirmHttp(context, origin),
      );
      if (!context.mounted || !app.servers.contains(server)) return null;
      await app.restoreBackup(
        [for (final entry in app.servers) entry == server ? approved : entry],
        expectedRevision: revision,
        selection: (previous: previous, next: server.id),
      );
      return approved;
    } on Cancelled {
      return null;
    } on FormatException {
      return null; // A concurrent edit superseded this confirmation.
    }
  }
  await app.select(server);
  return server;
}

String serverSubtitle(
  BuildContext context,
  Server server, {
  bool showType = false,
}) => [
  if (server.isHttp)
    context.tr(server.needsHttpConsent ? 'HTTP 待确认' : 'HTTP 未加密'),
  if (showType) server.label,
  if (server.userName.isNotEmpty) server.userName,
].join(' · ');

class ServersPage extends StatelessWidget {
  final void Function(Server) open;
  final double bottomInset;
  const ServersPage({super.key, this.bottomInset = 0, required this.open});
  @override
  Widget build(BuildContext context) {
    final app = AppScope.select(context, (s) => (s.active, s.revision))!;
    if (app.servers.isEmpty) {
      return DisconnectedPage(
        tab: DisconnectedTab.servers,
        bottomInset: bottomInset,
        onAdd: ServerForm.show,
      );
    }
    final tv = TvMode.of(context);
    final list = ReorderableListView.builder(
      buildDefaultDragHandles: !tv,
      padding: tv
          ? EdgeInsets.only(bottom: bottomInset + 16)
          : EdgeInsets.fromLTRB(20, 4, 20, bottomInset + 12),
      itemCount: app.servers.length,
      onReorderItem: (from, to) => _reorderServer(context, app, from, to),
      footer: tv
          ? Align(
              alignment: AlignmentDirectional.centerStart,
              child: Builder(
                builder: (trigger) => OutlinedButton.icon(
                  onPressed: () => ServerForm.show(context, trigger: trigger),
                  icon: const Icon(CupertinoIcons.plus),
                  label: Text(context.tr('添加服务器')),
                ),
              ),
            )
          : null,
      itemBuilder: (context, index) {
        final server = app.servers[index];
        final menu = Builder(
          builder: (trigger) => IconButton(
            tooltip: context.tr('服务器操作'),
            icon: const Icon(CupertinoIcons.ellipsis),
            onPressed: () => serverMenu(context, app, server, trigger),
          ),
        );
        final tile = ListTile(
          autofocus: tv && index == 0,
          contentPadding: EdgeInsets.symmetric(
            horizontal: 20,
            vertical: tv ? 4 : 12,
          ),
          leading: tv ? null : ServerIcon(server.protocol),
          title: Text(
            server.name,
            maxLines: tv ? 2 : null,
            overflow: tv ? TextOverflow.ellipsis : null,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          subtitle: Padding(
            padding: EdgeInsets.only(top: tv ? 0 : 6),
            child: Text(
              serverSubtitle(context, server, showType: !tv),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          trailing: tv ? Text(server.label) : menu,
          onTap: () async {
            final Server? selected;
            try {
              selected = await selectSavedServer(context, app, server);
            } on PersistenceError {
              return; // The app displays the storage error.
            }
            if (context.mounted &&
                ModalRoute.isCurrentOf(context) == true &&
                selected != null &&
                identical(app.active, selected)) {
              open(selected);
            }
          },
        );
        return Padding(
          key: ValueKey(server.id),
          padding: EdgeInsets.only(bottom: tv ? 12 : 16),
          child: Glass(
            effect: GlassEffect.scrolling,
            accentSurface: true,
            radius: tv ? 16 : null,
            padding: EdgeInsets.zero,
            child: tv
                ? Row(
                    children: [
                      Expanded(child: tile),
                      menu,
                      const SizedBox(width: 8),
                    ],
                  )
                : tile,
          ),
        );
      },
    );
    if (!tv) {
      return Column(
        children: [
          serverPageTitle(context, app.servers.length, ServerForm.show),
          Expanded(child: list),
        ],
      );
    }

    final title = PageTitle(
      context.tr('服务器'),
      subtitle: context.tr('{0} 项', [app.servers.length]),
    );
    return LayoutBuilder(
      builder: (context, bounds) {
        final largeText = MediaQuery.textScalerOf(context).scale(16) / 16;
        if (bounds.maxWidth < 540 * largeText) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              title,
              Expanded(child: list),
            ],
          );
        }
        return Padding(
          padding: EdgeInsets.only(
            top: (bounds.maxHeight * .07).clamp(12.0, 52.0),
            right: (bounds.maxWidth * .04).clamp(16.0, 48.0),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: title),
              Expanded(flex: 2, child: list),
            ],
          ),
        );
      },
    );
  }
}

Future<void> _reorderServer(
  BuildContext context,
  AppState app,
  int from,
  int to,
) async {
  final next = [...app.servers];
  final server = next.removeAt(from);
  next.insert(to, server);
  try {
    await app.saveServers(next);
  } catch (_) {
    if (context.mounted) toast(context, context.tr('保存排序失败，请重试'));
  }
}

class ServerIcon extends StatelessWidget {
  final String protocol;
  const ServerIcon(this.protocol, {super.key});
  @override
  Widget build(BuildContext context) => Container(
    width: 48,
    height: 48,
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(16),
      gradient: LinearGradient(
        colors: protocol == 'emby'
            ? [const Color(0xff72ce7b), const Color(0xff22a760)]
            : [const Color(0xff9676e8), const Color(0xff42a5e9)],
      ),
    ),
    child: Icon(
      protocol == 'emby' ? CupertinoIcons.play_fill : CupertinoIcons.triangle,
      color: Colors.white,
      size: 27,
    ),
  );
}

Widget _serverAction(
  BuildContext context, {
  required Widget leading,
  required Widget title,
  required VoidCallback onTap,
  Widget? subtitle,
  Widget? trailing,
  bool autofocus = false,
}) {
  final tile = ListTile(
    autofocus: autofocus,
    leading: leading,
    title: title,
    subtitle: subtitle,
    trailing: trailing,
    onTap: onTap,
  );
  if (!TvMode.usesLightweightRendering(context)) return tile;
  return Focus(
    canRequestFocus: false,
    child: TvFocusHighlight(radius: 18, child: tile),
  );
}

Future<void> serverMenu(
  BuildContext context,
  AppState app,
  Server server,
  BuildContext trigger,
) {
  final tv = TvMode.of(context);
  final index = app.servers.indexWhere((entry) => entry.id == server.id);
  final origin = FocusManager.instance.primaryFocus;
  Future<void> move(int offset) async {
    Navigator.pop(context);
    final from = app.servers.indexWhere((entry) => entry.id == server.id);
    final to = from + offset;
    if (from >= 0 && to >= 0 && to < app.servers.length) {
      await _reorderServer(context, app, from, to);
    }
  }

  return sheet(
    context,
    SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SheetHeader(server.name),
          Builder(
            builder: (editTrigger) => _serverAction(
              editTrigger,
              autofocus: tv,
              leading: const Icon(CupertinoIcons.pencil),
              title: Text(context.tr('编辑服务器')),
              onTap: () {
                Navigator.pop(editTrigger);
                ServerForm.show(
                  context,
                  existing: server,
                  trigger: editTrigger,
                );
              },
            ),
          ),
          if (server.protocol == 'emby')
            _StrmPlaybackSetting(app: app, server: server),
          if (server.hasHttpException)
            _serverAction(
              context,
              leading: const Icon(CupertinoIcons.lock_shield),
              title: Text(context.tr('撤销 HTTP 授权')),
              subtitle: Text(context.tr('下次连接时需要重新确认。')),
              onTap: () async {
                Navigator.pop(context);
                if (!app.servers.contains(server)) return;
                try {
                  await app.saveServers([
                    for (final entry in app.servers)
                      if (entry == server) entry.revokeHttp() else entry,
                  ]);
                } on PersistenceError {
                  // The app displays the storage error.
                } on FormatException {
                  // A concurrent edit superseded this connection.
                }
              },
            ),
          _serverAction(
            context,
            leading: const Icon(CupertinoIcons.trash, color: Colors.red),
            title: Text(
              context.tr('删除连接'),
              style: TextStyle(color: Colors.red),
            ),
            onTap: () async {
              Navigator.pop(context);
              final confirmed = await showDialog<bool>(
                context: context,
                animationStyle: TvMode.animationStyleOf(context),
                barrierDismissible: false,
                builder: (context) => GlassConfirmation(
                  title: Text(context.tr('删除服务器连接？')),
                  content: Text(
                    context.tr('将从此设备移除「{0}」及其登录信息。服务器中的媒体会保留。', [server.name]),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(context, false),
                      child: Text(context.tr('取消')),
                    ),
                    TextButton(
                      onPressed: () => Navigator.pop(context, true),
                      child: Text(
                        context.tr('删除'),
                        style: TextStyle(color: Colors.red),
                      ),
                    ),
                  ],
                ),
              );
              if (confirmed == true) {
                try {
                  await app.saveServers(
                    app.servers.where((s) => s.id != server.id).toList(),
                  );
                  if (tv &&
                      app.servers.isNotEmpty &&
                      origin?.hasFocus == true) {
                    origin!.focusInDirection(TraversalDirection.down);
                  }
                } catch (_) {
                  if (context.mounted) toast(context, context.tr('删除失败，请重试'));
                }
              }
            },
          ),
          if (tv && index > 0)
            _serverAction(
              context,
              leading: const Icon(CupertinoIcons.arrow_up),
              title: Text(WidgetsLocalizations.of(context).reorderItemUp),
              onTap: () => move(-1),
            ),
          if (tv && index >= 0 && index < app.servers.length - 1)
            _serverAction(
              context,
              leading: const Icon(CupertinoIcons.arrow_down),
              title: Text(WidgetsLocalizations.of(context).reorderItemDown),
              onTap: () => move(1),
            ),
          const SizedBox(height: 18),
        ],
      ),
    ),
    trigger: trigger,
  );
}

class _StrmPlaybackSetting extends StatelessWidget {
  final AppState app;
  final Server server;
  const _StrmPlaybackSetting({required this.app, required this.server});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: app,
    builder: (context, _) {
      final value = app.strmPlaybackMode(server);
      final picker = GlassPicker<StrmPlaybackMode>(
        title: context.tr('STRM 播放方式'),
        value: value,
        options: {
          StrmPlaybackMode.auto: context.tr('自动'),
          StrmPlaybackMode.serverOnly: context.tr('仅服务器中转'),
          StrmPlaybackMode.directOnly: context.tr('仅直链'),
        },
        descriptions: {
          StrmPlaybackMode.auto:
              TvMode.isTelevision(context) && !TvMode.isAppleTv(context)
              ? context.tr('Emby 支持中转远程原片时优先通过服务器播放，否则尝试直链。直连时片源服务可见你的 IP 地址。')
              : context.tr('原画优先直连片源，起播失败时改由 Emby 中转。直连时片源服务可见你的 IP 地址。'),
          StrmPlaybackMode.serverOnly: context.tr(
            '始终通过 Emby 播放原画，适合仅服务器能访问的片源。',
          ),
          StrmPlaybackMode.directOnly: context.tr(
            '原画只用直链，失败时提示错误。片源服务可见你的 IP 地址。',
          ),
        },
        onChanged: (mode) async {
          try {
            await app.setStrmPlaybackMode(server, mode);
          } on PersistenceError {
            // The shared storage error is displayed by the app.
          }
        },
      );
      return _serverAction(
        context,
        leading: const Icon(CupertinoIcons.link),
        title: Text(picker.title),
        subtitle: Text(picker.options[value]!),
        trailing: const Icon(CupertinoIcons.chevron_right, size: 18),
        onTap: () => picker.open(context),
      );
    },
  );
}

class ServerForm extends StatefulWidget {
  final Server? existing;
  final bool loginAsNewDevice;
  static Future<void> show(
    BuildContext context, {
    Server? existing,
    bool loginAsNewDevice = false,
    BuildContext? trigger,
  }) async {
    final editor = ServerForm(
      existing: existing,
      loginAsNewDevice: loginAsNewDevice,
    );
    if (TvMode.of(context)) {
      await Navigator.of(context)
          .push<void>(MaterialPageRoute(builder: (_) => editor));
    } else {
      await sheet<void>(
        context,
        editor,
        trigger: trigger,
        effect: GlassEffect.panel,
      );
    }
  }

  const ServerForm({super.key, this.existing, this.loginAsNewDevice = false});
  @override
  State<ServerForm> createState() => _ServerFormState();
}

class _ServerFormState extends State<ServerForm> {
  final form = GlobalKey<FormState>();
  late final name = TextEditingController(text: widget.existing?.name);
  late final address = TextEditingController(text: widget.existing?.address);
  late final username = TextEditingController(text: widget.existing?.userName);
  final password = TextEditingController();
  final submitFocus = FocusNode();
  late String protocol = widget.existing?.protocol ?? 'jellyfin';
  bool busy = false, register = false, obscure = true;
  Object? error;
  final scope = RequestScope();
  @override
  void dispose() {
    scope.cancel();
    name.dispose();
    address.dispose();
    username.dispose();
    password.dispose();
    submitFocus.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    if (!form.currentState!.validate() || busy) return;
    final target = address.text;
    final app = AppScope.read(context);
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await app.connect(
        name: name.text,
        address: target,
        protocol: protocol,
        username: username.text.trim(),
        password: password.text,
        scope: scope,
        confirmHttp: (origin) async =>
            await confirmHttp(context, origin) &&
            mounted &&
            address.text == target &&
            ModalRoute.isCurrentOf(context) != false,
        existing: widget.existing,
        registerDevice: register || widget.loginAsNewDevice,
      );
      if (mounted && !scope.cancelled) Navigator.pop(context);
    } catch (e) {
      if (mounted && !scope.cancelled) {
        setState(() {
          error = e is Cancelled ? null : e;
          busy = false;
        });
        if (TvMode.of(context)) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && !busy) submitFocus.requestFocus();
          });
        }
      }
    }
  }

  Widget _field({
    required TextEditingController controller,
    required InputDecoration decoration,
    TextInputType? keyboardType,
    bool obscureText = false,
    FormFieldValidator<String>? validator,
    ValueChanged<String>? onSubmitted,
  }) {
    final tv = TvMode.of(context);
    final field = TextFormField(
      controller: controller,
      enabled: !busy,
      keyboardType: keyboardType,
      obscureText: obscureText,
      enableSuggestions: controller != password,
      autocorrect: controller != password &&
          keyboardType != TextInputType.url &&
          controller != username,
      decoration: decoration,
      autovalidateMode: controller == address && widget.existing?.blockedHttp == true
          ? AutovalidateMode.always
          : AutovalidateMode.disabled,
      validator: validator,
      onFieldSubmitted: onSubmitted,
    );
    if (!tv) return field;
    return TvKeyboardTarget(
      label: decoration.labelText!,
      controller: controller,
      enabled: !busy,
      keyboardType: keyboardType,
      obscureText: obscureText,
      sensitive: controller == password,
      child: field,
    );
  }

  String get _title =>
      widget.existing == null ? context.tr('添加服务器') : context.tr('编辑服务器');

  Widget _protocolSelector() => Row(
    children: [
      for (final entry in const {
        'jellyfin': 'Jellyfin',
        'emby': 'Emby',
      }.entries) ...[
        if (entry.key == 'emby') const SizedBox(width: 8),
        Expanded(
          child: GlassOptionButton(
            entry.value,
            selected: protocol == entry.key,
            autofocus: TvMode.of(context) && protocol == entry.key,
            onPressed: busy ? null : () => setState(() => protocol = entry.key),
          ),
        ),
      ],
    ],
  );

  String _loginNotice() {
    final identity =
        AppScope.select(context, (s) => s.settings)?.clientIdentity ??
        const ClientIdentity();
    return context.tr('使用 {0} {1} 连接。密码仅用于本次登录，不会保存。', [
      identity.client,
      identity.version,
    ]);
  }

  Widget _connectionFields() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _field(
        controller: name,
        decoration: InputDecoration(
          prefixIcon: const Icon(CupertinoIcons.tag, size: 19),
          labelText: context.tr('名称'),
          hintText: context.tr('我的媒体服务器'),
        ),
      ),
      const SizedBox(height: 18),
      _field(
        controller: address,
        keyboardType: TextInputType.url,
        decoration: InputDecoration(
          prefixIcon: const Icon(CupertinoIcons.link, size: 19),
          labelText: context.tr('服务器地址'),
          hintText: 'https://media.example.com',
          errorMaxLines: 5,
        ),
        validator: (s) {
          try {
            mediaServerAddress(s ?? '');
            return null;
          } on FormatException catch (e) {
            return context.tr(e.message);
          }
        },
      ),
      const SizedBox(height: 16),
      _field(
        controller: username,
        decoration: InputDecoration(
          prefixIcon: const Icon(CupertinoIcons.person, size: 19),
          labelText: context.tr('用户名'),
        ),
        validator: (s) =>
            s == null || s.trim().isEmpty ? context.tr('请输入用户名') : null,
      ),
      const SizedBox(height: 16),
      _field(
        controller: password,
        obscureText: obscure,
        decoration: InputDecoration(
          prefixIcon: const Icon(CupertinoIcons.lock, size: 19),
          labelText: context.tr('密码'),
          suffixIcon: TvMode.of(context)
              ? null
              : IconButton(
                  tooltip: obscure ? context.tr('显示密码') : context.tr('隐藏密码'),
                  icon: Icon(
                    obscure ? CupertinoIcons.eye : CupertinoIcons.eye_slash,
                  ),
                  onPressed: () => setState(() => obscure = !obscure),
                ),
        ),
        onSubmitted: (_) => submit(),
      ),
      if (widget.existing?.importedSession == true || widget.loginAsNewDevice)
        Text(context.tr('本次登录将为此设备创建独立会话。'))
      else if (widget.existing != null)
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          value: register,
          onChanged: busy ? null : (v) => setState(() => register = v!),
          title: Text(
            context.tr('重新登记此服务器的登录设备'),
            style: TextStyle(fontSize: 13),
          ),
        ),
      const SizedBox(height: 16),
      Text(
        _loginNotice(),
        style: TextStyle(
          color: secondaryText(context),
          fontSize: 12,
          height: 1.6,
        ),
      ),
      if (error != null)
        Padding(
          padding: const EdgeInsets.only(top: 16),
          child: Text(
            readableError(error!, context.strings),
            style: const TextStyle(color: Colors.red),
          ),
        ),
      const SizedBox(height: 22),
      if (TvMode.of(context))
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: _submitButton(),
        )
      else
        _submitButton(),
    ],
  );

  Widget _submitButton() => FilledButton(
    focusNode: submitFocus,
    onPressed: busy ? null : submit,
    child: busy && ModalRoute.isCurrentOf(context) != false
        ? const SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : Text(
            widget.existing == null
                ? context.tr('连接服务器')
                : context.tr('重新登录并保存'),
          ),
  );

  Widget _tvLayout() => Scaffold(
    body: Ambient(
      child: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1280),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final wide = constraints.maxWidth >= 600;
                final heading = Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Semantics(
                      header: true,
                      child: Text(
                        _title,
                        style: Theme.of(context).textTheme.headlineLarge,
                      ),
                    ),
                    const SizedBox(height: 20),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 320),
                      child: _protocolSelector(),
                    ),
                  ],
                );
                final panel = Glass(
                  effect: GlassEffect.surface,
                  child: _connectionFields(),
                );
                return SingleChildScrollView(
                  padding: EdgeInsets.symmetric(
                    horizontal: (constraints.maxWidth * .05).clamp(16.0, 64.0),
                    vertical: wide ? 28 : 16,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (wide)
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(flex: 2, child: heading),
                            const SizedBox(width: 32),
                            Expanded(flex: 3, child: panel),
                          ],
                        )
                      else ...[
                        heading,
                        const SizedBox(height: 20),
                        panel,
                      ],
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (TvMode.of(context)) {
      return Form(
        key: form,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) scope.cancel();
        },
        child: _tvLayout(),
      );
    }
    return SingleChildScrollView(
      child: Form(
        key: form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SheetHeader(_title),
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 0, 22, 22),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _protocolSelector(),
                  const SizedBox(height: 18),
                  _connectionFields(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
