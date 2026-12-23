import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../core/api.dart';
import '../core/library_poster_export.dart';
import '../core/models.dart';
import '../core/state.dart';
import '../core/presentation.dart';
import '../l10n/strings.dart';
import 'page_visibility.dart';
import '../export/poster_renderer.dart';
import 'components.dart';
import 'tv_mode.dart';
import 'theme.dart';

class LibraryPosterExportPage extends StatefulWidget {
  final Server server;
  final MediaItem library;
  final PosterRenderer Function(AppStrings) createRenderer;
  const LibraryPosterExportPage({
    super.key,
    required this.server,
    required this.library,
    this.createRenderer = PosterRenderer.new,
  });
  @override
  State<LibraryPosterExportPage> createState() =>
      _LibraryPosterExportPageState();
}

class _LibraryPosterExportPageState extends State<LibraryPosterExportPage>
    with PageVisibility<LibraryPosterExportPage> {
  final _scroll = ScrollController();
  final _shareAllFocus = FocusNode();
  RequestScope? _scope;
  _ExportFiles? _files;
  AppState? _app;
  bool _busy = false, _validAccount = true;
  bool _reading = false, _countKnown = false;
  String _countText = '${PosterRenderer.defaultItemsPerFile}';
  late final _countController = TextEditingController(text: _countText);
  bool _allInOne = false;
  PosterExportFormat _format = PosterExportFormat.jpeg;
  bool get _canEdit =>
      mounted && !_busy && _validAccount && _files?.inUse != true;
  int get _itemsPerFile =>
      _allInOne ? (_total > 0 ? _total : 1) : (int.tryParse(_countText) ?? 0);
  int _loaded = 0, _completed = 0, _total = 0, _missing = 0;
  String? _error;
  bool _cancelled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (TvMode.isAppleTv(context)) return;
    final app = AppScope.of(context);
    if (_app != app) {
      _app?.removeListener(_accountChanged);
      _app = app;
      app.addListener(_accountChanged);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _export(countOnly: true);
      });
    }
  }

  void _accountChanged() {
    final server = _app?.active;
    final valid =
        server?.id == widget.server.id &&
        server?.userId == widget.server.userId &&
        server?.address == widget.server.address &&
        server?.token == widget.server.token;
    if (valid || !_validAccount) return;
    _scope?.cancel();
    _discardResult();
    if (mounted) {
      setState(() {
        _validAccount = false;
        _cancelled = false;
        _error = context.tr('账号已改变，请返回影视库重新导出');
      });
    }
  }

  @override
  void visibilityChanged(bool active) {
    if (!active && _busy) _scope?.cancel();
  }

  void _discardResult() {
    unawaited(_files?.discard());
    _files = null;
  }

  void _editOptions(VoidCallback change) {
    // An enabled control can still fire before the next frame disables it.
    if (!_canEdit) return;
    setState(() {
      change();
      _discardResult();
    });
  }

  void _setCount(String value, {bool preset = false}) {
    if (!mounted) return;
    if (preset || !_allInOne) {
      _editOptions(() {
        _allInOne = false;
        _countText = value;
      });
    }
    // Both keyboards write to the controller before notifying this page.
    if (_countController.text != _countText) _countController.text = _countText;
  }

  Future<void> _export({bool countOnly = false}) async {
    if (!_canEdit || !isPageActive) return;
    if (!countOnly && _itemsPerFile <= 0) return;
    _discardResult();
    final scope = RequestScope();
    _scope = scope;
    final api = _app!.api(widget.server), strings = context.strings;
    setState(() {
      _busy = true;
      _reading = true;
      _error = null;
      _cancelled = false;
      _loaded = _completed = _missing = 0;
    });
    try {
      final items = await loadLibraryPosters(
        api,
        widget.library,
        scope,
        onProgress: (count) {
          if (mounted && !scope.cancelled) setState(() => _loaded = count);
        },
      );
      scope.check();
      setState(() {
        _total = items.length;
        _countKnown = true;
        _reading = false;
      });
      if (countOnly) return;
      if (items.isEmpty) throw const FormatException('影视库中没有可导出的影视资源');
      final result = await widget
          .createRenderer(strings)
          .export(
            api: api,
            title: widget.library.localizedName(strings),
            items: items,
            scope: scope,
            itemsPerFile: _itemsPerFile,
            format: _format,
            onProgress: (completed, missing) {
              if (mounted && !scope.cancelled) {
                setState(() {
                  _completed = completed;
                  _missing = missing;
                });
              }
            },
          );
      final files = _ExportFiles(result);
      if (!mounted || scope.cancelled || !_validAccount) {
        await files.discard();
        throw const Cancelled();
      }
      _showResult(files);
    } catch (error) {
      if (mounted && _validAccount) {
        setState(() {
          _cancelled = scope.cancelled;
          _error = scope.cancelled
              ? strings.text('导出已取消，可重新开始')
              : error is FileSystemException
              ? strings.text('无法写入长图，请检查剩余存储空间后重试')
              : readableError(error, strings);
        });
      }
    } finally {
      scope.cancel();
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showResult(_ExportFiles files) {
    setState(() => _files = files);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !isPageActive ||
          !identical(_files, files) ||
          !_scroll.hasClients) {
        return;
      }
      if (TvMode.of(context)) {
        _scroll.jumpTo(0);
        FocusTraversalPolicy.defaultTraversalRequestFocusCallback(
          _shareAllFocus,
        );
      } else if (MediaQuery.disableAnimationsOf(context)) {
        _scroll.jumpTo(0);
      } else {
        _scroll.animateTo(
          0,
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _share(BuildContext anchor, List<PosterExportFile> entries) =>
      _runFileAction('无法打开分享，请尝试保存图片', (files) async {
        final box = anchor.findRenderObject() as RenderBox;
        final response = await SharePlus.instance.share(
          ShareParams(
            files: [
              for (final entry in entries)
                XFile(entry.file.path, mimeType: entry.format.mimeType),
            ],
            sharePositionOrigin: box.localToGlobal(Offset.zero) & box.size,
          ),
        );
        if (response.status != ShareResultStatus.dismissed) {
          await files.markShared();
        }
        return null;
      });

  Future<void> _save(PosterExportFile entry) =>
      _runFileAction('保存失败，请检查剩余存储空间后重试', (_) async {
        final saved =
            await const MethodChannel('app.altriayu.jellume/poster_export')
                .invokeMethod<bool>('save', {
                  'path': entry.file.path,
                  'mime': entry.format.mimeType,
                });
        return saved == true ? '图片已保存' : null;
      });

  Future<void> _runFileAction(
    String failure,
    Future<String?> Function(_ExportFiles) action,
  ) async {
    final files = _files;
    if (files == null || !_canEdit) return;
    final trigger = TvMode.of(context)
        ? FocusManager.instance.primaryFocus
        : null;
    setState(() => files.inUse = true);
    String? message;
    try {
      message = await action(files);
    } catch (_) {
      message = failure;
    } finally {
      files.inUse = false;
    }
    if (!mounted || !identical(_files, files)) {
      await files.discard();
      return;
    }
    setState(() {});
    if (message != null) _message(context.tr(message));
    if (trigger == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !identical(_files, files) ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      if (trigger.context != null && trigger.canRequestFocus) {
        trigger.requestFocus();
      }
    });
  }

  void _message(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  @override
  void dispose() {
    _scope?.cancel();
    _scroll.dispose();
    _shareAllFocus.dispose();
    _countController.dispose();
    _app?.removeListener(_accountChanged);
    _discardResult();
    super.dispose();
  }

  Widget _contentGroup() => _ExportGroup(
    title: context.tr('导出内容'),
    tvDisclosure: true,
    autofocus: true,
    children: [
      Text(
        widget.library.localizedName(context.strings),
        style: Theme.of(context).textTheme.titleMedium,
      ),
      Text(context.tr('导出整个影视库，每部剧集使用一张海报。')),
      Wrap(
        spacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            _countKnown
                ? context.tr('影视库总部数：{0} 部', [_total])
                : _busy
                ? context.tr('正在统计影视库总部数…')
                : context.tr('尚未统计'),
            style: Theme.of(context).textTheme.titleMedium,
          ),
          IconButton(
            tooltip: context.tr('重新统计'),
            onPressed: _canEdit ? () => _export(countOnly: true) : null,
            icon: const Icon(CupertinoIcons.arrow_clockwise),
          ),
        ],
      ),

      if (!TvMode.of(context)) ..._status(),
    ],
  );

  List<Widget> _status() => [
    if (_error != null)
      InlineStatus(_cancelled ? StatusKind.info : StatusKind.error, _error!),
    if (_busy)
      InlineStatus(
        StatusKind.loading,
        _reading
            ? context.tr('正在读取影视库 · 已找到 {0} 部', [_loaded])
            : context.tr('正在生成长图 · {0}/{1} 部', [_completed, _total]),
        progress: _reading || _total == 0 ? null : _completed / _total,
      ),
  ];

  Widget _resultGroup(PosterExportResult result) => _ExportGroup(
    title: context.tr('导出结果'),
    children: [
      InlineStatus(
        StatusKind.success,
        context.tr('已生成 {0} 张长图 · 共 {1} 部', [
          result.files.length,
          result.count,
        ]),
      ),
      Text(
        context.tr('图片总大小：{0}', [
          formatSize(
            result.files
                .fold<int>(0, (sum, file) => sum + file.bytes)
                .toDouble(),
          ),
        ]),
      ),
      if (_missing > 0)
        InlineStatus(
          StatusKind.info,
          context.tr('{0} 部海报缺失或下载失败，已保留片名占位；可重新生成以重试。', [_missing]),
        ),
      Builder(
        builder: (anchor) => OutlinedButton.icon(
          focusNode: TvMode.of(context) ? _shareAllFocus : null,
          onPressed: _canEdit ? () => _share(anchor, result.files) : null,
          icon: const Icon(CupertinoIcons.share),
          label: Text(context.tr('分享全部')),
        ),
      ),
    ],
  );

  Widget _formatGroup() => _ExportGroup(
    title: context.tr('图片格式'),
    tvDisclosure: true,
    summary: _format.name.toUpperCase(),
    children: [
      Wrap(
        spacing: 8,
        runSpacing: 4,
        children: [
          for (final format in PosterExportFormat.values)
            GlassOptionButton(
              context.tr(
                format == PosterExportFormat.jpeg ? 'JPEG（推荐）' : 'PNG（较大）',
              ),
              selected: _format == format,
              onPressed: _canEdit
                  ? () => _editOptions(() => _format = format)
                  : null,
            ),
        ],
      ),
    ],
  );

  Widget _countField() {
    final enabled = _canEdit && !_allInOne;
    final label = context.tr('每张长图包含');
    final formatters = [FilteringTextInputFormatter.digitsOnly];
    final field = TextField(
      key: const ValueKey('poster-count'),
      controller: _countController,
      enabled: enabled,
      keyboardType: TextInputType.number,
      textInputAction: TextInputAction.done,
      onTapOutside: (_) => FocusScope.of(context).unfocus(),
      inputFormatters: formatters,
      decoration: InputDecoration(
        labelText: label,
        suffixText: context.tr('部'),
        errorText: _itemsPerFile <= 0 ? context.tr('请输入大于 0 的整数') : null,
      ),
      onChanged: _setCount,
    );
    if (!TvMode.of(context)) return field;
    return TvKeyboardTarget(
      label: label,
      controller: _countController,
      enabled: enabled,
      keyboardType: TextInputType.number,
      inputFormatters: formatters,
      onSubmitted: _setCount,
      child: field,
    );
  }

  Widget _splitGroup() => _ExportGroup(
    title: context.tr('拆分方式'),
    tvDisclosure: true,
    summary: _allInOne ? context.tr('整库一张') : context.tr('{0} 部', [_countText]),
    children: [
      _countField(),
      Wrap(
        spacing: 8,
        runSpacing: 4,
        children: [
          for (final count in [18, 30, 60])
            GlassOptionButton(
              context.tr('{0} 部', [count]),
              selected: !_allInOne && _itemsPerFile == count,
              onPressed: _canEdit
                  ? () => _setCount('$count', preset: true)
                  : null,
            ),
          GlassOptionButton(
            context.tr('整库一张'),
            selected: _allInOne,
            onPressed: _canEdit
                ? () => _editOptions(() => _allInOne = !_allInOne)
                : null,
          ),
        ],
      ),

      if (_countKnown && _itemsPerFile > 0)
        Text(context.tr('预计生成 {0} 张长图', [(_total / _itemsPerFile).ceil()])),
      if (_countKnown &&
          _format == PosterExportFormat.jpeg &&
          _itemsPerFile > 0 &&
          PosterRenderer.heightForItems(
                _total < _itemsPerFile ? _total : _itemsPerFile,
              ) >
              65535)
        Text(context.tr('所选长图超过 JPEG 高度范围，将使用 PNG 保留完整尺寸。')),
    ],
  );

  List<Widget> _noteLines() => [
    Text(context.tr('长图宽 2160 像素，每行 3 张海报。JPEG 质量为 90。')),
    Text(context.tr('海报按比例缩放至最多 720 像素宽。')),
    Text(context.tr('清晰度取决于服务器原图。图片较大，分享时建议选择原图。')),
    if (_countKnown && _itemsPerFile > 0)
      Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Text(
          context.tr('预计生成 {0} 张长图 · 最大 {1} × {2} 像素', [
            (_total / _itemsPerFile).ceil(),
            PosterRenderer.width,
            PosterRenderer.heightForItems(
              _total < _itemsPerFile ? _total : _itemsPerFile,
            ),
          ]),
        ),
      ),
    if (_itemsPerFile > 18)
      Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(context.tr('长图高度随部数增加，单张海报不缩小。部分看图或分享应用可能缩小显示，建议发送原图或文件。')),
      ),
  ];

  List<Widget> _resultSlivers(PosterExportResult result) {
    final previewRows = <(int, PosterExportFile, PosterExportPreview?)>[
      for (var i = 0; i < result.files.length; i++) ...[
        (i, result.files[i], null),
        for (final preview in result.files[i].previews)
          (i, result.files[i], preview),
      ],
    ];
    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
          child: _resultGroup(result),
        ),
      ),
      SliverList.builder(
        itemCount: previewRows.length,
        itemBuilder: (context, rowIndex) {
          final (index, entry, preview) = previewRows[rowIndex];
          if (preview != null) {
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: AspectRatio(
                aspectRatio: preview.width / preview.height,
                child: Image.file(
                  preview.file,
                  fit: BoxFit.fill,
                  cacheWidth: 720,
                  errorBuilder: (_, _, _) => Center(
                    child: InlineStatus(
                      StatusKind.error,
                      context.tr('预览加载失败，请尝试保存图片'),
                    ),
                  ),
                ),
              ),
            );
          }
          return Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
            child: Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  context.tr('第 {0} 张 · {1}–{2}', [
                    index + 1,
                    entry.first,
                    entry.last,
                  ]),
                ),
                Builder(
                  builder: (anchor) => TextButton.icon(
                    onPressed: _canEdit ? () => _share(anchor, [entry]) : null,
                    icon: const Icon(CupertinoIcons.share),
                    label: Text(context.tr('分享')),
                  ),
                ),
                TextButton.icon(
                  onPressed: _canEdit ? () => _save(entry) : null,
                  icon: const Icon(CupertinoIcons.arrow_down_to_line),
                  label: Text(context.tr('保存图片')),
                ),
              ],
            ),
          );
        },
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final result = _files?.result;
    if (TvMode.isAppleTv(context)) {
      return GlassRoutePage.withPinnedBackButton(
        child: Center(child: Text(context.tr('此构建暂不可用'))),
      );
    }
    if (TvMode.of(context)) return _tvPage(result);
    return GlassRoutePage(
      title: context.tr('导出海报长图'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: CustomScrollView(
              controller: _scroll,
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              slivers: [
                if (result != null) ..._resultSlivers(result),
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  sliver: SliverList.list(
                    children: [
                      _contentGroup(),
                      _formatGroup(),
                      _splitGroup(),
                      Glass(
                        effect: GlassEffect.panel,
                        padding: EdgeInsets.zero,
                        child: ExpansionTile(
                          title: Text(context.tr('导出说明')),
                          expandedCrossAxisAlignment:
                              CrossAxisAlignment.stretch,
                          childrenPadding: const EdgeInsets.fromLTRB(
                            16,
                            0,
                            16,
                            12,
                          ),
                          children: _noteLines(),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
            child: _exportButton(),
          ),
        ],
      ),
    );
  }

  Widget _exportButton() => FilledButton.icon(
    onPressed: _busy
        ? () => _scope?.cancel()
        : _canEdit && (!_countKnown || (_total > 0 && _itemsPerFile > 0))
        ? () => _export(countOnly: !_countKnown)
        : null,
    icon: Icon(_busy ? CupertinoIcons.xmark : CupertinoIcons.photo),
    label: Text(
      context.tr(
        _busy
            ? '取消'
            : !_countKnown
            ? '重新读取'
            : _files == null
            ? '开始导出'
            : '重新生成',
      ),
    ),
  );

  Widget _tvPage(PosterExportResult? result) {
    final theme = Theme.of(context);
    final width = MediaQuery.sizeOf(context).width;
    final inset = (width * .045).clamp(16.0, 72.0);
    return Scaffold(
      body: Ambient(
        child: SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(inset, 12, inset, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 12),
                Expanded(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        flex: 2,
                        child: CustomScrollView(
                          controller: _scroll,
                          slivers: [
                            SliverToBoxAdapter(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                spacing: 12,
                                children: [
                                  Semantics(
                                    header: true,
                                    namesRoute: true,
                                    child: Text(
                                      context.tr('导出海报长图'),
                                      style: theme.textTheme.headlineLarge,
                                    ),
                                  ),
                                  Text(
                                    widget.library.localizedName(
                                      context.strings,
                                    ),
                                    style: theme.textTheme.titleLarge?.copyWith(
                                      color: secondaryText(context),
                                    ),
                                  ),
                                  ..._status(),
                                ],
                              ),
                            ),
                            if (result != null) ..._resultSlivers(result),
                          ],
                        ),
                      ),
                      SizedBox(width: inset * .6),
                      Expanded(
                        flex: 3,
                        child: SingleChildScrollView(
                          primary: false,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              _contentGroup(),
                              _formatGroup(),
                              _splitGroup(),
                              _ExportGroup(
                                title: context.tr('导出说明'),
                                tvDisclosure: true,
                                children: _noteLines(),
                              ),
                              Align(
                                alignment: AlignmentDirectional.centerStart,
                                child: _exportButton(),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ExportFiles {
  _ExportFiles(this.result);

  final PosterExportResult result;
  bool _shared = false;
  bool inUse = false;

  Future<void> markShared() async {
    // A recipient can keep reading even if writing the marker fails.
    _shared = true;
    await File('${result.directory.path}/.shared').writeAsBytes(const []);
  }

  Future<void> discard() async {
    if (_shared || inUse) return;
    try {
      await result.delete();
    } on FileSystemException {
      // The OS may have removed the temporary directory already.
    }
  }
}

class _ExportGroup extends StatefulWidget {
  final String title;
  final List<Widget> children;
  final bool tvDisclosure, autofocus;
  final String? summary;
  const _ExportGroup({
    required this.title,
    required this.children,
    this.tvDisclosure = false,
    this.autofocus = false,
    this.summary,
  });

  @override
  State<_ExportGroup> createState() => _ExportGroupState();
}

class _ExportGroupState extends State<_ExportGroup> {
  bool expanded = false;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: widget.tvDisclosure && TvMode.of(context)
        ? Glass(
            effect: GlassEffect.panel,
            radius: 16,
            padding: EdgeInsets.zero,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(
                  expanded: expanded,
                  child: TextButton(
                    autofocus: widget.autofocus,
                    onPressed: () => setState(() => expanded = !expanded),
                    style: TextButton.styleFrom(
                      alignment: AlignmentDirectional.centerStart,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 14,
                      ),
                      minimumSize: const Size(0, 56),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Text(
                            widget.title,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        ),
                        if (widget.summary != null)
                          Flexible(
                            child: Text(
                              widget.summary!,
                              textAlign: TextAlign.end,
                            ),
                          ),
                        const SizedBox(width: 8),
                        Icon(
                          expanded
                              ? CupertinoIcons.chevron_up
                              : CupertinoIcons.chevron_down,
                          size: 18,
                        ),
                      ],
                    ),
                  ),
                ),
                if (expanded)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 4, 18, 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 8,
                      children: widget.children,
                    ),
                  ),
              ],
            ),
          )
        : Glass(
            effect: GlassEffect.panel,
            padding: const EdgeInsets.all(16),
            child: Column(
              spacing: 8,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    widget.title,
                    style: Theme.of(context).textTheme.titleMedium
                        ?.copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
                ...widget.children,
              ],
            ),
          ),
  );
}
