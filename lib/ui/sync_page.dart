import 'package:flutter/foundation.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/strings.dart';
import '../core/api.dart';
import '../core/models.dart';
import '../core/network_policy.dart';
import '../core/state.dart';
import '../sync/server_sync.dart';
import '../sync/cloud_backup.dart';
import '../sync/backup_coordinator.dart';
import 'components.dart';
import 'http_confirmation.dart';
import 'servers.dart';
import 'settings_material.dart';
import 'theme.dart';
import 'tv_mode.dart';

part 'sync_preview.dart';

extension on BackupProvider {
  String get label => switch (this) {
    BackupProvider.iCloud => 'iCloud',
    BackupProvider.googleDrive => 'Google Drive',
    BackupProvider.webDav => 'WebDAV',
  };
}

enum _SyncAction {
  upload('预览并上传', CupertinoIcons.cloud_upload),
  restore('预览并恢复', CupertinoIcons.cloud_download);

  const _SyncAction(this.label, this.icon);
  final String label;
  final IconData icon;
}

class _SyncOperation {
  _SyncOperation(this.action, this.provider);
  final _SyncAction action;
  final BackupProvider provider;
  final checks = RequestScope();
  BackupStore? store;
  bool saving = false;
  bool get upload => action == _SyncAction.upload;

  void close() {
    checks.cancel();
    store?.close();
    store = null;
  }
}

class _SyncFeedback {
  _SyncFeedback(
    this.kind,
    String key, {
    this.failures = const {},
    this.pendingHttp = const [],
  }) : message = AppMessage(key).resolve,
       selectionFailed = false;
  _SyncFeedback.error(Object error, {this.selectionFailed = false})
    : kind = StatusKind.error,
      message = error is PersistenceError
          ? AppMessage(error.message).resolve
          : ((strings) => readableError(error, strings)),
      failures = const {},
      pendingHttp = const [];

  static final cancelled = _SyncFeedback(StatusKind.info, '已取消同步');
  final StatusKind kind;
  final bool selectionFailed;
  final String Function(AppStrings) message;
  final Map<Server, Object> failures;
  final List<Server> pendingHttp;
}

class SyncPage extends StatefulWidget {
  const SyncPage({super.key});
  @override
  State<SyncPage> createState() => _SyncPageState();
}

class _SyncPageState extends State<SyncPage> {
  final _titleScroll = ScrollController();
  final directory = TextEditingController(),
      user = TextEditingController(),
      password = TextEditingController(),
      passphrase = TextEditingController();
  final actionFocus = {
    for (final action in _SyncAction.values) action: FocusNode(),
  };
  List<BackupProvider> providers = const [];
  late BackupProvider provider;
  int _providerRevision = 0;
  bool? iosDriveAvailable;
  bool hidePassword = true, hidePassphrase = true;
  _SyncOperation? operation;
  _SyncFeedback? status;
  bool get busy => operation != null;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (providers.isNotEmpty) return;
    providers = backupProviders(
      defaultTargetPlatform,
      web: kIsWeb,
      appleTv: TvMode.isAppleTv(context),
    );
    final saved = AppScope.read(context).preferences.backupLocation(providers);
    provider = saved.provider;
    directory.text = saved.directory;
    user.text = saved.user;
    // The TV keyboard writes to the controllers directly. Cursor movement
    // also notifies listeners, so compare the text before clearing a password.
    var location = (directory.text, user.text);
    void locationChanged() {
      final next = (directory.text, user.text);
      if (next == location) return;
      location = next;
      password.clear();
    }

    directory.addListener(locationChanged);
    user.addListener(locationChanged);
    if (providers.contains(BackupProvider.iCloud) &&
        providers.contains(BackupProvider.googleDrive)) {
      checkDriveConfiguration();
    }
  }

  Future<void> checkDriveConfiguration() async {
    bool configured;
    try {
      configured = await iosDriveConfigured();
    } catch (_) {
      configured = false;
    }
    if (!mounted) return;
    setState(() {
      iosDriveAvailable = configured;
      if (!configured && provider == BackupProvider.googleDrive) {
        provider = BackupProvider.iCloud;
      }
    });
  }

  bool isCurrent(_SyncOperation work) =>
      mounted && operation == work && ModalRoute.isCurrentOf(context) != false;

  Future<String?> chooseVersion(
    _SyncOperation work,
    List<DriveVersion> versions,
  ) async {
    if (!isCurrent(work)) return null;
    final material = MaterialLocalizations.of(context);
    String label(DriveVersion version) {
      final local = version.created.toLocal();
      final time = material.formatTimeOfDay(TimeOfDay.fromDateTime(local));
      return '${material.formatFullDate(local)} · $time';
    }

    return showDialog<String>(
      context: context,
      animationStyle: TvMode.animationStyleOf(context),
      builder: (ctx) => SimpleDialog(
        title: Text(ctx.tr('选择要恢复的备份')),
        children: [
          for (final version in versions)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
              child: GlassActionButton(
                autofocus: TvMode.of(ctx) && version == versions.first,
                onPressed: () => Navigator.pop(ctx, version.id),
                label: Text(label(version), textAlign: TextAlign.center),
              ),
            ),
        ],
      ),
    );
  }

  BackupStore openStore(_SyncOperation work) => switch (work.provider) {
    BackupProvider.iCloud => ICloudBackup(),
    BackupProvider.googleDrive => GoogleDriveBackup(
      chooseVersion: work.upload
          ? null
          : (versions) => chooseVersion(work, versions),
    ),
    BackupProvider.webDav => WebDavBackup(
      syncAddress(directory.text),
      user.text,
      password.text,
    ),
  };

  Future<void> checkHttp(
    AppState app,
    String destinations, {
    String warning = httpWarning,
  }) async {
    if (destinations.isNotEmpty &&
        app.flag(networkSetting) &&
        !await confirmHttp(context, destinations, warning: warning)) {
      throw const Cancelled();
    }
  }

  Future<void> prepareLocation(
    AppState app,
    BackupProvider selected,
    BackupStore store,
  ) async {
    final dav = store is WebDavBackup
        ? (directory: directory.text.trim(), user: store.user)
        : null;
    if (store is WebDavBackup && store.address.scheme == 'http') {
      await checkHttp(app, store.address.origin, warning: davHttpWarning);
    }
    await app.preferences.saveBackupLocation(
      provider: selected,
      webDav: dav,
      check: store.check,
    );
  }

  void showProgress(_SyncOperation work, String key) {
    if (!isCurrent(work)) throw const Cancelled();
    setState(() => status = _SyncFeedback(StatusKind.loading, key));
  }

  Future<void> sync(_SyncAction action) async {
    if (busy) return;
    _providerRevision++;
    final work = _SyncOperation(action, provider);
    setState(() {
      operation = work;
      status = null;
    });
    _SyncFeedback result;
    try {
      result = await previewAndApply(work);
    } on Cancelled {
      result = _SyncFeedback.cancelled;
    } catch (error) {
      result = _SyncFeedback.error(error);
    }
    finish(work, result);
  }

  Future<_SyncFeedback> previewAndApply(_SyncOperation work) async {
    final secret = passphrase.text;
    if (secret.length < 10) {
      throw const FormatException('加密口令至少 10 个字符');
    }
    final app = AppScope.read(context);
    final store = openStore(work);
    work.store = store;
    final coordinator = BackupCoordinator(app, store);
    await prepareLocation(app, work.provider, store);
    showProgress(work, '正在读取云端配置…');
    final preview = await coordinator.preview(work.upload, secret);
    if (!mounted || !isCurrent(work)) throw const Cancelled();
    setState(() => status = _SyncFeedback(StatusKind.info, '配置已读取，请确认预览'));
    final accepted = await _confirmPreview(
      context,
      preview,
      provider: work.provider,
      account: store.account,
      supportsProxy: app.supportsNetworkProxy,
    );
    if (accepted != true || !isCurrent(work)) throw const Cancelled();

    void beginSaving() {
      if (!isCurrent(work)) throw const Cancelled();
      setState(() => work.saving = true);
    }

    switch (preview) {
      case UploadPreview():
        showProgress(work, '正在加密并上传…');
        await coordinator.upload(preview, secret, beginSaving);
        return _SyncFeedback(StatusKind.success, '加密配置已上传');
      case RestorePreview():
        await checkHttp(app, preview.httpDestinations);
        showProgress(work, '正在验证媒体库登录…');
        final failures = await coordinator.restore(
          preview,
          work.checks,
          beginSaving,
        );
        final includesSettings =
            preview.settings.included ||
            preview.ai != null ||
            preview.proxy != null;
        final pending = preview.pendingHttp.toList();
        return _SyncFeedback(
          failures.isEmpty && pending.isEmpty
              ? StatusKind.success
              : StatusKind.info,
          includesSettings ? '服务器连接和设置已恢复' : '服务器连接已恢复',
          failures: failures,
          pendingHttp: pending,
        );
    }
  }

  void finish(_SyncOperation work, _SyncFeedback result) {
    if (!mounted || operation != work) return;
    work.close();
    setState(() {
      operation = null;
      status = result;
    });
    if (!TvMode.of(context)) return;
    final node = actionFocus[work.action]!;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || busy || ModalRoute.of(context)?.isCurrent != true) return;
      if (node.context != null && node.canRequestFocus) {
        FocusTraversalPolicy.defaultTraversalRequestFocusCallback(node);
      }
    });
  }

  @override
  void dispose() {
    _titleScroll.dispose();
    for (final node in actionFocus.values) {
      node.dispose();
    }
    operation?.close();
    directory.dispose();
    user.dispose();
    password.clear();
    password.dispose();
    passphrase.clear();
    passphrase.dispose();
    super.dispose();
  }

  Widget backupField(
    TextEditingController controller,
    String label, {
    String? hint,
    TextInputType? keyboardType,
    bool hidden = false,
    VoidCallback? toggle,
  }) {
    final tv = TvMode.of(context);
    final visibility = toggle == null
        ? null
        : GlassNavigationButton(
            child: IconButton(
              tooltip: hidden ? context.tr('显示密码') : context.tr('隐藏密码'),
              icon: Icon(
                hidden ? CupertinoIcons.eye : CupertinoIcons.eye_slash,
              ),
              onPressed: busy ? null : toggle,
            ),
          );
    final field = TextField(
      controller: controller,
      enabled: !busy,
      obscureText: hidden,
      autocorrect: toggle == null,
      enableSuggestions: toggle == null,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        suffixIcon: tv || visibility == null
            ? null
            : Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(0, 4, 4, 4),
                child: visibility,
              ),
      ),
    );
    if (!tv) return field;
    final target = TvKeyboardTarget(
      label: label,
      controller: controller,
      keyboardType: keyboardType,
      obscureText: hidden,
      sensitive: toggle != null,
      enabled: !busy,
      child: field,
    );
    if (visibility == null) return target;
    return Row(
      spacing: 8,
      children: [
        Expanded(child: target),
        visibility,
      ],
    );
  }

  Widget failedCheck(Server server, Object failure) {
    final expired = failure is ApiException && failure.status == 401;
    return ListTile(
      title: Text('${server.name} · ${server.userName}'),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            expired
                ? context.tr('登录凭据已失效（HTTP 401）')
                : context.tr('未能验证媒体库：{0}', [
                    failure is ApiException
                        ? 'HTTP ${failure.status}'
                        : readableError(failure, context.strings),
                  ]),
          ),
          if (expired)
            Builder(
              builder: (trigger) => GlassActionButton(
                onPressed: () => ServerForm.show(
                  context,
                  existing: server,
                  loginAsNewDevice: true,
                  trigger: trigger,
                ),
                label: Text(context.tr('登录为本机设备')),
              ),
            ),
        ],
      ),
    );
  }

  bool available(BackupProvider item) =>
      item != BackupProvider.googleDrive ||
      !providers.contains(BackupProvider.iCloud) ||
      iosDriveAvailable == true;

  Future<void> selectProvider(BackupProvider item) async {
    if (busy || !available(item)) return;
    final revision = ++_providerRevision;
    final changed = provider != item;
    if (changed || status?.selectionFailed == true) {
      setState(() {
        if (changed && provider == BackupProvider.webDav) password.clear();
        provider = item;
        status = null;
      });
    }
    try {
      // A previous page may still be saving a different provider. Only the
      // write queue can tell whether a reselection is redundant.
      await AppScope.read(context).preferences
          .saveBackupLocation(provider: item);
    } on PersistenceError catch (error) {
      if (mounted && revision == _providerRevision && provider == item) {
        setState(
          () => status = _SyncFeedback.error(error, selectionFailed: true),
        );
      }
    }
  }

  List<Widget> locationControls() => [
    Text(
      context.tr('备份位置'),
      style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
    ),
    const SizedBox(height: 12),
    Wrap(
      spacing: 8,
      runSpacing: 4,
      children: [
        for (final item in providers)
          Semantics(
            selected: provider == item,
            child: GlassActionButton(
              autofocus: TvMode.of(context) && provider == item,
              label: Text(item.label),
              icon: provider == item
                  ? const Icon(CupertinoIcons.checkmark, size: 17)
                  : null,
              onPressed: busy || !available(item)
                  ? null
                  : () => selectProvider(item),
            ),
          ),
      ],
    ),
    if (iosDriveAvailable == false) Text(context.tr('Google Drive 授权配置不可用')),
    const SizedBox(height: 12),
    Text(
      context.tr(
        provider == BackupProvider.webDav
            ? '与桌面客户端共用加密格式，并备份全部应用设置。目录须已存在；公网使用 HTTPS。密码和加密口令只保留在当前页面。'
            : '服务器连接、登录令牌和应用设置会先在本机加密。换机恢复需要同一云账号和加密口令。',
      ),
      style: TextStyle(
        fontSize: 13,
        height: 1.7,
        color: secondaryText(context),
      ),
    ),
  ];

  List<Widget> get fields => [
    if (provider == BackupProvider.webDav) ...[
      backupField(
        directory,
        context.tr('WebDAV 目录'),
        hint: 'https://dav.example.com/folder',
        keyboardType: TextInputType.url,
      ),
      const SizedBox(height: 16),
      backupField(user, context.tr('WebDAV 账号')),
      const SizedBox(height: 16),
      backupField(
        password,
        context.tr('WebDAV 密码'),
        hidden: hidePassword,
        toggle: () => setState(() => hidePassword = !hidePassword),
      ),
      const SizedBox(height: 16),
    ],
    backupField(
      passphrase,
      context.tr('加密口令（至少 10 字符）'),
      hidden: hidePassphrase,
      toggle: () => setState(() => hidePassphrase = !hidePassphrase),
    ),
  ];

  Iterable<Widget> connectionNotices(_SyncFeedback result) sync* {
    if (result.failures.isEmpty && result.pendingHttp.isEmpty) return;
    final servers = AppScope.of(context).servers.toSet();
    for (final server in result.pendingHttp) {
      if (!servers.contains(server)) continue;
      yield ListTile(
        title: Text('${server.name} · ${context.tr('HTTP 待确认')}'),
        subtitle: Text(context.tr(mediaHttpConsentMessage)),
      );
    }
    for (final entry in result.failures.entries) {
      if (!servers.contains(entry.key)) continue;
      yield failedCheck(entry.key, entry.value);
    }
  }

  List<Widget> get feedback => [
    if (operation case final work? when !work.saving) ...[
      const SizedBox(height: 16),
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: GlassActionButton(
          autofocus:
              TvMode.of(context) && ModalRoute.isCurrentOf(context) == true,
          onPressed: () {
            // Saving can start before the next frame removes this button.
            if (!work.saving) finish(work, _SyncFeedback.cancelled);
          },
          label: Text(context.tr('取消')),
        ),
      ),
    ],
    if (status case final result?) ...[
      Padding(
        padding: const EdgeInsets.only(top: 18),
        child: InlineStatus(result.kind, result.message(context.strings)),
      ),
      ...connectionNotices(result),
    ],
  ];

  Widget previewActions({required bool wide}) {
    Widget label(_SyncAction action) {
      final text = Text(context.tr(action.label));
      if (!wide) return text;
      return Row(
        spacing: 12,
        children: [
          Expanded(child: text),
          Icon(action.icon),
        ],
      );
    }

    final buttons = [
      for (final action in _SyncAction.values)
        ConstrainedBox(
          constraints: BoxConstraints(minHeight: wide ? 56 : 0),
          child: GlassActionButton(
            focusNode: actionFocus[action],
            onPressed: busy || !available(provider) ? null : () => sync(action),
            label: label(action),
          ),
        ),
    ];
    return wide
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: buttons,
          )
        : Wrap(spacing: 12, runSpacing: 10, children: buttons);
  }

  Widget compactPage() => SettingsRoutePage(
    title: context.tr('云端备份'),
    padding: const EdgeInsets.all(20),
    sliver: SliverList.list(
      children: [
        ...locationControls(),
        const SizedBox(height: 20),
        SettingsGroup(padding: const EdgeInsets.all(16), children: fields),
        const SizedBox(height: 22),
        previewActions(wide: false),
        ...feedback,
      ],
    ),
  );

  Widget widePage(double width) {
    final sidebar = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FadingRailTitle(
          scroll: _titleScroll,
          child: Semantics(
            header: true,
            child: Text(
              context.tr('云端备份'),
              style: Theme.of(context).textTheme.headlineLarge,
            ),
          ),
        ),
        const SizedBox(height: 24),
        ...locationControls(),
      ],
    );
    final form = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ...fields,
        const SizedBox(height: 16),
        previewActions(wide: true),
        ...feedback,
      ],
    );
    return Scaffold(
      body: Ambient(
        settingsBackground: true,
        child: SafeArea(
          child: Center(
            child: SizedBox(
              width: width,
              child: Padding(
                padding: EdgeInsets.fromLTRB(width * .05, 38, width * .05, 0),
                child: SingleChildScrollView(
                  controller: _titleScroll,
                  padding: const EdgeInsets.fromLTRB(4, 4, 4, 28),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(flex: 2, child: sidebar),
                      SizedBox(width: width * .04),
                      Expanded(flex: 3, child: form),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!TvMode.of(context)) return compactPage();
    return LayoutBuilder(
      builder: (context, constraints) {
        final width =
            (constraints.maxWidth - MediaQuery.paddingOf(context).horizontal)
                .clamp(0.0, 1440.0);
        final scaledFont = MediaQuery.textScalerOf(context).scale(16);
        return width >= 760 && width >= 32 * scaledFont
            ? widePage(width)
            : compactPage();
      },
    );
  }
}
