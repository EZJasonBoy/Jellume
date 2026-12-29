part of 'sync_page.dart';

List<String> _previewDetails(
  AppStrings strings,
  BackupProvider provider,
  BackupPreview preview, {
  required bool supportsProxy,
}) => switch (preview) {
  UploadPreview() => [
    provider == BackupProvider.googleDrive
        ? strings.text('将新增一份备份，包含 {0} 个连接。', [preview.servers.length])
        : strings.text('将使用本机 {0} 个连接覆盖云端 {1} 个连接。', [
            preview.servers.length,
            preview.remoteCount,
          ]),
    strings.text('同时备份全部 {0} 项应用设置。', [preview.settings.length]),
    strings.text('将加密备份 {0} 个 AI 服务、密钥和目标语言。', [preview.ai.services.length]),
    if (supportsProxy) strings.text('将加密备份代理类型、地址和开关状态。'),
  ],
  RestorePreview(:final plan, :final settings, :final ai, :final proxy) => [
    strings.text('新增 {0} 个，更新 {1} 个，保留本机 {2} 个连接。', [
      plan.added,
      plan.updated,
      plan.retained,
    ]),
    if (!settings.included)
      strings.text('此备份不含应用设置，将保留本机设置。')
    else if (settings.changed == 0)
      strings.text('备份包含全部 {0} 项应用设置，与本机一致。', [settings.total])
    else
      strings.text('将恢复全部 {0} 项应用设置（其中 {1} 项与本机不同）。', [
        settings.total,
        settings.changed,
      ]),
    if (ai == null)
      strings.text('此备份不含 AI 配置，将保留本机 AI 配置。')
    else
      strings.text('将用备份中的 {0} 个 AI 服务及其密钥替换本机列表，并恢复目标语言。', [
        ai.services.length,
      ]),
    if (supportsProxy)
      switch (proxy) {
        null => strings.text('此备份不含代理设置，将保留本机配置。'),
        _ when proxy.enabled => strings.text('将恢复代理设置并启用 {0}。', [proxy.url]),
        _ => strings.text('将恢复代理设置并关闭代理。'),
      },
  ],
};

Future<bool?> _confirmPreview(
  BuildContext context,
  BackupPreview preview, {
  required BackupProvider provider,
  required String? account,
  required bool supportsProxy,
}) => showDialog<bool>(
  context: context,
  animationStyle: TvMode.animationStyleOf(context),
  barrierDismissible: false,
  builder: (context) => GlassConfirmation(
    title: Text(context.tr(preview is UploadPreview ? '确认上传？' : '确认恢复？')),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text([provider.label, ?account].join(' · ')),
        for (final (index, line) in _previewDetails(
          context.strings,
          provider,
          preview,
          supportsProxy: supportsProxy,
        ).indexed) ...[SizedBox(height: index == 0 ? 10 : 6), Text(line)],
        const SizedBox(height: 14),
        if (preview.hasBlockedHttp)
          Text(
            context.tr('HTTP 授权仅保存在本机。恢复后，请在服务器列表中逐一确认使用域名或公网 IP 的 HTTP 连接。'),
          ),
        for (final server in preview.servers)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              '${server.name} · ${server.label} · ${server.userName}\n${server.address}',
              style: const TextStyle(fontSize: 12),
            ),
          ),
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
