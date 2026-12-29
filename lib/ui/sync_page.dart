import 'package:flutter/foundation.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/strings.dart';
import '../core/api.dart';
import '../core/models.dart';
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
  final uploadFocus = FocusNode(), restoreFocus = FocusNode();
  BackupStore? client;
  late final List<BackupProvider> providers;
  late BackupProvider provider;
  bool? iosDriveAvailable;

  String providerName(BackupProvider value) => switch (value) {
    BackupProvider.iCloud => 'iCloud',
    BackupProvider.googleDrive => 'Google Drive',
    BackupProvider.webDav => 'WebDAV',
  };

  RequestScope? checks;
  Map<Server, Object> failures = {};
  bool saving = false;
  bool uploading = false;
  bool initialized = false, busy = false;
  bool hidePassword = true, hidePassphrase = true;
  (StatusKind, String)? status;
  Object? error;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!initialized) {
      initialized = true;
      providers = backupProviders(
        defaultTargetPlatform,
        web: kIsWeb,
        appleTv: TvMode.isAppleTv(context),
      );
      final prefs = AppScope.of(context).preferences;
      final saved = prefs.getString('cloudBackup/provider');
      provider =
          providers.where((item) => item.name == saved).firstOrNull ??
          providers.first;
      directory.text = prefs.getString('webdav/directory') ?? '';
      user.text = prefs.getString('webdav/user') ?? '';
      if (providers.contains(BackupProvider.iCloud) &&
          providers.contains(BackupProvider.googleDrive)) {
        checkDriveConfiguration();
      }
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

  Future<String?> chooseVersion(List<DriveVersion> versions) async {
    if (!mounted ||
        client?.closed != false ||
        ModalRoute.of(context)?.isCurrent == false) {
      return null;
    }
    final material = MaterialLocalizations.of(context);
    return showDialog<String>(
      context: context,
      animationStyle: TvMode.animationStyleOf(context),
      builder: (ctx) => SimpleDialog(
        title: Text(context.tr('选择要恢复的备份')),
        children: [
          for (final version in versions)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
              child: GlassActionButton(
                autofocus: TvMode.of(ctx) && version == versions.first,
                onPressed: () => Navigator.pop(ctx, version.id),
                label: Text(
                  '${material.formatFullDate(version.created.toLocal())} · ${material.formatTimeOfDay(TimeOfDay.fromDateTime(version.created.toLocal()))}',
                  textAlign: TextAlign.center,
                ),
              ),
            ),
        ],
      ),
    );
  }

  BackupStore openStore(bool upload) => switch (provider) {
    BackupProvider.iCloud => ICloudBackup(),
    BackupProvider.googleDrive => GoogleDriveBackup(
      chooseVersion: upload ? null : chooseVersion,
    ),
    BackupProvider.webDav => WebDavBackup(
      syncAddress(directory.text),
      user.text,
      password.text,
    ),
  };

  Future<void> sync(bool upload) async {
    if (busy) return;
    final app = AppScope.of(context);
    BackupStore? operation;
    final secret = passphrase.text;
    setState(() {
      busy = true;
      uploading = upload;
      status = null;
      error = null;
      failures = {};
    });
    try {
      if (secret.length < 10) {
        throw const FormatException('加密口令至少 10 个字符');
      }
      final work = openStore(upload);
      operation = client = work;
      final coordinator = BackupCoordinator(app, work);
      if (work is WebDavBackup) {
        if (work.address.scheme == 'http' &&
            app.flag(networkSetting) &&
            !await confirmHttp(
              context,
              work.address.origin,
              warning: davHttpWarning,
            )) {
          throw const Cancelled();
        }
        work.check();
        await app.preferences.setString(
          'webdav/directory',
          directory.text.trim(),
        );
        await app.preferences.setString('webdav/user', work.user);
      }
      if (!mounted || work.closed) return;
      setState(() => status = (StatusKind.loading, '正在读取云端配置…'));
      final preview = await coordinator.preview(upload, secret);
      if (!mounted || work.closed) return;
      setState(() => status = (StatusKind.info, '配置已读取，请确认预览'));
      final confirm = await showDialog<bool>(
        context: context,
        animationStyle: TvMode.animationStyleOf(context),
        barrierDismissible: false,
        builder: (context) => GlassConfirmation(
          title: Text(upload ? context.tr('确认上传？') : context.tr('确认恢复？')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text([providerName(provider), ?work.account].join(' · ')),
              const SizedBox(height: 10),
              Text(
                preview is UploadPreview &&
                        provider == BackupProvider.googleDrive
                    ? context.tr('将新增一份备份，包含 {0} 个连接。', [
                        preview.servers.length,
                      ])
                    : preview is UploadPreview
                    ? context.tr('将使用本机 {0} 个连接覆盖云端 {1} 个连接。', [
                        preview.servers.length,
                        preview.remoteCount,
                      ])
                    : context.tr('新增 {0} 个，更新 {1} 个，保留本机 {2} 个连接。', [
                        (preview as RestorePreview).plan.added,
                        preview.plan.updated,
                        preview.plan.retained,
                      ]),
              ),
              const SizedBox(height: 6),
              Text(
                preview is UploadPreview
                    ? context.tr('同时备份全部 {0} 项应用设置。', [preview.settings.length])
                    : !(preview as RestorePreview).settings.included
                    ? context.tr('此备份不含应用设置，将保留本机设置。')
                    : preview.settings.changed == 0
                    ? context.tr('备份包含全部 {0} 项应用设置，与本机一致。', [
                        preview.settings.total,
                      ])
                    : context.tr('将恢复全部 {0} 项应用设置（其中 {1} 项与本机不同）。', [
                        preview.settings.total,
                        preview.settings.changed,
                      ]),
              ),
              const SizedBox(height: 6),
              Text(
                preview is UploadPreview
                    ? context.tr('将加密备份 {0} 个 AI 服务、密钥和目标语言。', [
                        preview.ai.services.length,
                      ])
                    : preview.ai == null
                    ? context.tr('此备份不含 AI 配置，将保留本机 AI 配置。')
                    : context.tr('将用备份中的 {0} 个 AI 服务及其密钥替换本机列表，并恢复目标语言。', [
                        preview.ai!.services.length,
                      ]),
              ),
              if (app.supportsNetworkProxy) ...[
                const SizedBox(height: 6),
                Text(
                  preview is UploadPreview
                      ? context.tr('将加密备份代理类型、地址和开关状态。')
                      : switch (preview.proxy) {
                          null => context.tr('此备份不含代理设置，将保留本机配置。'),
                          final proxy when proxy.enabled => context.tr(
                            '将恢复代理设置并启用 {0}。',
                            [proxy.url],
                          ),
                          _ => context.tr('将恢复代理设置并关闭代理。'),
                        },
                ),
              ],
              const SizedBox(height: 14),
              if (preview.hasBlockedHttp)
                Text(
                  context.tr(
                    'HTTP 授权仅保存在本机。恢复后，请在服务器列表中逐一确认使用域名或公网 IP 的 HTTP 连接。',
                  ),
                ),
              ...(preview.servers.map(
                (s) => Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    '${s.name} · ${s.label} · ${s.userName}\n${s.address}',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              )),
              const SizedBox(height: 10),
              Text(
                context.tr('配置包含登录令牌和应用设置，以加密形式保存。'),
                style: TextStyle(fontSize: 12, color: secondaryText(context)),
              ),
            ],
          ),
          actions: [
            GlassActionButton(
              autofocus: TvMode.of(context),
              onPressed: () => Navigator.pop(context, false),
              label: Text(context.tr('取消')),
            ),
            GlassActionButton(
              onPressed: () => Navigator.pop(context, true),
              label: Text(context.tr('确认')),
            ),
          ],
        ),
      );
      if (confirm != true || !mounted || work.closed) {
        if (mounted && identical(client, work)) {
          setState(() => status = (StatusKind.info, '已取消同步'));
        }
        return;
      }
      void beginSaving() => setState(() => saving = true);
      if (preview is UploadPreview) {
        setState(() => status = (StatusKind.loading, '正在加密并上传…'));
        await coordinator.upload(preview, secret, beginSaving);
      } else {
        final restore = preview as RestorePreview;
        final destinations = restore.httpDestinations;
        if (destinations.isNotEmpty &&
            app.flag(networkSetting) &&
            !await confirmHttp(context, destinations)) {
          throw const Cancelled();
        }
        if (!mounted || work.closed) return;
        setState(() => status = (StatusKind.loading, '正在验证媒体库登录…'));
        final scope = checks = RequestScope();
        final results = await coordinator.restore(
          restore,
          scope,
          beginSaving,
        );
        if (!mounted || work.closed) return;
        failures = results;
      }
      if (mounted && !work.closed) {
        setState(
          () => status = (
            failures.isEmpty ? StatusKind.success : StatusKind.info,
            upload
                ? '加密配置已上传'
                : preview is RestorePreview &&
                      (preview.settings.included ||
                          preview.ai != null ||
                          preview.proxy != null)
                ? '服务器连接和设置已恢复'
                : '服务器连接已恢复',
          ),
        );
      }
    } on Cancelled {
      if (mounted && identical(client, operation)) {
        setState(() => status = (StatusKind.info, '已取消同步'));
      }
    } catch (e) {
      if (mounted && identical(client, operation)) {
        setState(
          () => error = e is PersistenceError ? FormatException(e.message) : e,
        );
      }
    } finally {
      operation?.close();
      if (mounted && identical(client, operation)) {
        client = null;
        checks = null;
        setState(() {
          busy = false;
          saving = false;
        });
        restoreActionFocus(upload);
      }
    }
  }

  void restoreActionFocus(bool upload) {
    if (!TvMode.of(context)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || busy || ModalRoute.of(context)?.isCurrent != true) return;
      final node = upload ? uploadFocus : restoreFocus;
      if (node.context != null && node.canRequestFocus) {
        FocusTraversalPolicy.defaultTraversalRequestFocusCallback(node);
      }
    });
  }

  @override
  void dispose() {
    _titleScroll.dispose();
    uploadFocus.dispose();
    restoreFocus.dispose();
    checks?.cancel();
    client?.close();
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
      children: [
        Expanded(child: target),
        const SizedBox(width: 8),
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
              label: Text(providerName(item)),
              icon: provider == item
                  ? const Icon(CupertinoIcons.checkmark, size: 17)
                  : null,
              onPressed:
                  busy ||
                      (item == BackupProvider.googleDrive &&
                          providers.contains(BackupProvider.iCloud) &&
                          iosDriveAvailable != true)
                  ? null
                  : () async {
                      if (provider == item) return;
                      setState(() {
                        if (provider == BackupProvider.webDav) {
                          password.clear();
                        }
                        provider = item;
                        error = null;
                        status = null;
                        failures = {};
                      });
                      await AppScope.read(context).preferences
                          .setString('cloudBackup/provider', item.name);
                    },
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

  List<Widget> get feedback => [
    if (busy && !saving) ...[
      const SizedBox(height: 16),
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: GlassActionButton(
          autofocus:
              TvMode.of(context) && ModalRoute.isCurrentOf(context) == true,
          onPressed: () {
            checks?.cancel();
            checks = null;
            client?.close();
            client = null;
            setState(() {
              busy = false;
              status = (StatusKind.info, '已取消同步');
              error = null;
            });
            restoreActionFocus(uploading);
          },
          label: Text(context.tr('取消')),
        ),
      ),
    ],
    if (status != null || error != null)
      Padding(
        padding: const EdgeInsets.only(top: 18),
        child: InlineStatus(
          error != null ? StatusKind.error : status!.$1,
          error != null
              ? readableError(error!, context.strings)
              : context.tr(status!.$2),
        ),
      ),
    for (final entry in failures.entries)
      if (AppScope.of(context).servers.contains(entry.key))
        failedCheck(entry.key, entry.value),
  ];

  Widget previewAction(bool upload, {required bool wide}) {
    final label = Text(context.tr(upload ? '预览并上传' : '预览并恢复'));
    final child = wide
        ? Row(
            children: [
              Expanded(child: label),
              const SizedBox(width: 12),
              Icon(
                upload
                    ? CupertinoIcons.cloud_upload
                    : CupertinoIcons.cloud_download,
              ),
            ],
          )
        : label;
    final action = busy ? null : () => sync(upload);
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: wide ? 56 : 0),
      child: GlassActionButton(
        focusNode: upload ? uploadFocus : restoreFocus,
        onPressed: action,
        label: child,
      ),
    );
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
        Wrap(
          spacing: 12,
          runSpacing: 10,
          children: [
            previewAction(true, wide: false),
            previewAction(false, wide: false),
          ],
        ),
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
        previewAction(true, wide: true),
        const SizedBox(height: 12),
        previewAction(false, wide: true),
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
