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

// Only the ID and occurrence identify a row. Its last position is a fallback
// for the remote when a search removes that row.
class _ChoiceKey extends ValueKey<(String, int)> {
  const _ChoiceKey(super.value, this.position);

  final int position;
}

class DanmakuMenu extends StatelessWidget {
  const DanmakuMenu({
    super.key,
    required this.controller,
    required this.appleTv,
  });

  final PlaybackDanmaku controller;
  final bool appleTv;
  static const _searchKey = ValueKey('danmaku-search');

  Future<Uint8List?> _pickFile() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['xml', 'json'],
      withData: true,
    );
    return result?.files.single.bytes;
  }

  void _revealTvFocus(BuildContext context) {
    if (!TvMode.of(context)) return;
    final focused = FocusManager.instance.primaryFocus?.context;
    if (focused == null ||
        !focused.mounted ||
        Scrollable.maybeOf(focused) != Scrollable.of(context)) {
      return;
    }
    Key? rowKey(BuildContext? row) =>
        row?.findAncestorWidgetOfExactType<ListTile>()?.key;
    final key = rowKey(focused);
    final count = controller.choices.length;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!context.mounted || ModalRoute.isCurrentOf(context) == false) return;
      final current = FocusManager.instance.primaryFocus;
      if (focused.mounted) {
        // Keyed results can move without triggering a focus change.
        if (current?.context == focused) {
          focused.findRenderObject()?.showOnScreen();
        }
        return;
      }
      if (key is! _ChoiceKey ||
          (current != null && current is! FocusScopeNode)) {
        return;
      }
      final group = Focus.maybeOf(
        context,
        scopeOk: true,
        createDependency: false,
      );
      final position = count == 0 ? null : key.position.clamp(0, count - 1);
      final target = group?.traversalDescendants.where((node) {
        final candidate = rowKey(node.context);
        return position == null
            ? candidate == _searchKey
            : candidate is _ChoiceKey && candidate.position == position;
      }).firstOrNull;
      if (target != null) tvRequestFocus(target, alignment: .5);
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
        Key choiceKey(Json choice, int position) {
          final id = string(choice['id']);
          final occurrence = occurrences[id] ?? 0;
          occurrences[id] = occurrence + 1;
          return _ChoiceKey((id, occurrence), position);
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
              key: _searchKey,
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
            for (final (position, choice) in controller.choices.indexed)
              ListTile(
                key: choiceKey(choice, position),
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
