part of 'settings.dart';

const _direct = MethodChannel('app.altriayu.jellume/direct');

Future<void> _openGitHub(BuildContext context, {required bool release}) async {
  final url = release ? releasesUrl : repositoryUrl;
  try {
    final opened = release
        ? await _direct.invokeMethod<bool>('openRelease')
        : await _SettingsDetailState._device.invokeMethod<bool>(
            'openRepository',
          );
    if (opened == true) return;
  } on MissingPluginException {
    // Show a QR code on platforms without a browser.
  } on PlatformException {
    // The device rejected the external intent.
  }
  if (!context.mounted || ModalRoute.isCurrentOf(context) != true) return;
  await _showLinkQr(context, release ? '前往 GitHub 下载' : '查看仓库', url);
}

Future<void> _showLinkQr(BuildContext context, String title, String url) async {
  await showDialog<void>(
    context: context,
    builder: (context) => GlassConfirmation(
      title: Text(context.tr(title)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CustomPaint(size: const Size.square(200), painter: LinkQr(url)),
          const SizedBox(height: 12),
          TvMode.of(context) ? Text(url) : SelectableText(url),
        ],
      ),
      actions: [
        GlassActionButton(
          autofocus: true,
          onPressed: () => Navigator.pop(context),
          label: Text(context.tr('关闭')),
        ),
      ],
    ),
  );
}

class _UpdateDialog extends StatefulWidget {
  const _UpdateDialog({required this.info});
  final Future<Map<String, String>?> info;

  @override
  State<_UpdateDialog> createState() => _UpdateDialogState();
}

enum _Stage {
  checking,
  current,
  available,
  downloading,
  permission,
  installing,
  failed,
}

class _UpdateDialogState extends State<_UpdateDialog>
    with WidgetsBindingObserver {
  final service = DirectUpdate();
  var stage = _Stage.checking;
  String failure = '无法检查更新';
  late String current;
  late DirectRelease release;
  File? file;
  int percent = 0;
  bool waiting = false, handedOff = false;

  bool get active => mounted && ModalRoute.of(context)?.isCurrent == true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _check();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    service.close();
    if (!handedOff && stage != _Stage.downloading) _discard();
    super.dispose();
  }

  Future<void> _discard() async {
    try {
      await file?.delete();
    } on FileSystemException {
      // Already removed or evicted from the cache.
    }
  }

  Future<void> _check() async {
    try {
      final info = (await widget.info)!;
      if (!active) return;
      current = '${info['version']} (${info['build']})';
      final abis = await _direct.invokeListMethod<String>('abis');
      final result = await service.latest(int.parse(info['build']!), abis!);
      if (!active) return;
      if (result != null) release = result;
      setState(
        () => stage = result == null ? _Stage.current : _Stage.available,
      );
    } on UnsupportedError {
      _fail('设备不支持自动安装此版本');
    } catch (_) {
      _fail('无法检查更新');
    }
  }

  void _fail(String message) {
    service.close();
    if (!active) return;
    setState(() {
      stage = _Stage.failed;
      failure = message;
    });
  }

  Future<void> _download() async {
    setState(() => stage = _Stage.downloading);
    try {
      file = File((await _direct.invokeMethod<String>('newDownload'))!);
      if (!active) return;
      await service.download(release, file!, (value) {
        final next = (value * 100).floor();
        if (mounted && next != percent) setState(() => percent = next);
      });
      if (active) await _install();
    } catch (_) {
      _fail('无法下载或验证安装包');
    } finally {
      if (!handedOff && (!active || stage == _Stage.failed)) await _discard();
    }
  }

  Future<void> _authorize() async {
    if (waiting) return;
    waiting = true;
    try {
      final opened = await _direct.invokeMethod<bool>('requestInstall');
      if (opened != true) {
        waiting = false;
        _fail('请在系统设置中允许安装未知来源应用，然后重新检查更新。');
      }
    } catch (_) {
      waiting = false;
      _fail('无法启动安装程序');
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && waiting && active) {
      waiting = false;
      _install();
    }
  }

  Future<void> _install() async {
    setState(() => stage = _Stage.installing);
    try {
      final allowed = await _direct.invokeMethod<bool>('canInstall');
      if (!active) return;
      if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        waiting = true;
        return;
      }
      if (allowed != true) {
        setState(() => stage = _Stage.permission);
        return;
      }
      handedOff =
          await _direct.invokeMethod<bool>('install', {
            'path': file!.path,
            'build': release.build,
          }) ==
          true;
      if (!handedOff) {
        _fail('无法启动安装程序');
      } else if (mounted && active) {
        Navigator.pop(context);
      }
    } catch (_) {
      _fail('无法启动安装程序');
    }
  }

  @override
  Widget build(BuildContext context) {
    final content = switch (stage) {
      _Stage.checking => Text(context.tr('正在检查更新')),
      _Stage.current => Text(context.tr('已是最新版本')),
      _Stage.available => Text(
        [
          '$current → ${release.version} (${release.build})',
          '${(release.size / 1048576).toStringAsFixed(1)} MiB',
          if (release.notes.isNotEmpty) '\n${release.notes}',
        ].join('\n'),
      ),
      _Stage.downloading => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          LinearProgressIndicator(value: percent / 100),
          Text(percent == 100 ? context.tr('正在验证安装包') : '$percent%'),
        ],
      ),
      _Stage.installing => Text(context.tr('正在验证安装包')),
      _Stage.permission => Text(context.tr('请允许 Jellume 安装应用，然后返回继续。')),
      _Stage.failed => Text(context.tr(failure)),
    };
    return PopScope(
      canPop: stage != _Stage.installing,
      child: GlassConfirmation(
        title: Text(context.tr(stage == _Stage.available ? '发现新版本' : '检查更新')),
        content: content,
        actions: [
          if (stage != _Stage.installing)
            GlassActionButton(
              autofocus: true,
              onPressed: () => Navigator.pop(context),
              label: Text(
                context.tr(
                  stage == _Stage.current || stage == _Stage.failed
                      ? '关闭'
                      : '取消',
                ),
              ),
            ),
          if (stage == _Stage.available)
            GlassActionButton(
              onPressed: _download,
              label: Text(context.tr('下载并安装')),
            ),
          if (stage == _Stage.permission)
            GlassActionButton(
              onPressed: _authorize,
              label: Text(context.tr('前往设置授权')),
            ),
          if (stage == _Stage.failed || stage == _Stage.permission)
            GlassActionButton(
              onPressed: () => _openGitHub(context, release: true),
              label: Text(context.tr('前往 GitHub 下载')),
            ),
        ],
      ),
    );
  }
}
