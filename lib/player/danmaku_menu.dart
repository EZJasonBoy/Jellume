import 'dart:typed_data';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../core/api.dart';
import '../core/models.dart';
import '../core/state.dart';
import '../l10n/strings.dart';
import '../ui/tv_mode.dart';
import 'playback_danmaku.dart';

class DanmakuMenu extends StatelessWidget {
  const DanmakuMenu({
    super.key,
    required this.controller,
    required this.appleTv,
  });

  final PlaybackDanmaku controller;
  final bool appleTv;

  Future<Uint8List?> _pickFile() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['xml', 'json'],
      withData: true,
    );
    return result?.files.single.bytes;
  }

  // Keyed results can move without triggering a focus change.
  void _revealTvFocus(BuildContext context) {
    if (!TvMode.of(context)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!context.mounted || ModalRoute.isCurrentOf(context) == false) return;
      final focused = FocusManager.instance.primaryFocus?.context;
      if (focused != null &&
          focused.mounted &&
          Scrollable.maybeOf(focused) == Scrollable.of(context)) {
        focused.findRenderObject()?.showOnScreen();
      }
    });
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    child: ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        _revealTvFocus(context);
        final selected = controller.selectedChoice;
        final occurrences = <String, int>{};
        Key choiceKey(Json choice) {
          final id = string(choice['id']);
          final index = occurrences[id] ?? 0;
          occurrences[id] = index + 1;
          return ValueKey((id, index));
        }

        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (controller.loading) const LinearProgressIndicator(),
            if (controller.error case final error?)
              Padding(
                padding: const EdgeInsets.all(20),
                child: Text(switch (error) {
                  ApiException(status: 404) => context.tr(
                    '服务器未提供此视频的弹幕，可导入 XML 或更换来源。',
                  ),
                  PersistenceError() => context.tr('设置保存失败'),
                  _ => readableError(error, context.strings),
                }),
              ),
            ListTile(
              title: Text(context.tr('{0} 条弹幕', [controller.comments.length])),
              subtitle: Text(
                selected == null
                    ? context.tr('服务器插件 / 当前导入')
                    : '${selected['episode']} · ${selected['title']}',
              ),
            ),
            ListTile(
              key: const ValueKey('danmaku-reload'),
              title: Text(context.tr('重新获取弹幕')),
              leading: const Icon(CupertinoIcons.arrow_clockwise),
              onTap: controller.load,
            ),
            ListTile(
              key: const ValueKey('danmaku-search'),
              title: Text(context.tr('搜索自定义 API 来源')),
              leading: const Icon(CupertinoIcons.search),
              onTap: () => controller.load(search: true),
            ),
            if (!appleTv)
              ListTile(
                key: const ValueKey('danmaku-import'),
                title: Text(context.tr('导入 XML 文件')),
                leading: const Icon(CupertinoIcons.folder),
                onTap: () => controller.importFile(
                  _pickFile,
                  menuCurrent: () =>
                      context.mounted &&
                      ModalRoute.isCurrentOf(context) == true,
                ),
              ),
            for (final choice in controller.choices)
              ListTile(
                key: choiceKey(choice),
                title: Text(string(choice['episode'])),
                subtitle: Text(string(choice['title'])),
                trailing: choice['id'] == selected?['id']
                    ? const Icon(CupertinoIcons.checkmark)
                    : null,
                onTap: () => controller.load(choice: choice),
              ),
          ],
        );
      },
    ),
  );
}
