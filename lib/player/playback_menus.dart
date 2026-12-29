import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';

import '../core/api.dart';
import '../core/models.dart';
import '../core/xunlei_subtitles.dart';
import '../core/playback_quality.dart';
import '../l10n/strings.dart';
import '../ui/components.dart';
import '../ui/tv_mode.dart';
import 'caption_panel.dart';
import 'session.dart';
import 'subtitle_search.dart';
import 'subtitle_sync_dialog.dart';
import 'subtitle_timing.dart';

typedef _MenuChoice<T> = ({T value, String title, String? subtitle});

class PlaybackMenus {
  final BuildContext context;
  final PlaybackSession session;
  final Future<void> Function(String, List<Widget>, [BuildContext?]) menu;
  final bool Function() isCurrent;
  final Future<void> Function(BuildContext) openTiming;
  MediaItem get item => session.item;
  PlaybackMenus(
    this.context,
    this.session,
    this.menu,
    this.isCurrent,
    this.openTiming,
  );

  Widget _choice(
    String title, {
    Key? key,
    String? subtitle,
    required bool selected,
    required VoidCallback? onTap,
  }) => ListTile(
    key: key,
    title: Text(title),
    subtitle: subtitle == null ? null : Text(subtitle),
    trailing: selected ? const Icon(CupertinoIcons.checkmark) : null,
    onTap: onTap,
  );

  String _trackTitle(
    BuildContext context,
    String id,
    String? name, {
    required bool audio,
  }) => switch (id) {
    'auto' => context.tr('自动选择'),
    'no' => context.tr(audio ? '关闭音频' : '关闭字幕'),
    _ => name ?? context.tr(audio ? '音轨 {0}' : '字幕 {0}', [id]),
  };

  void _selectionMenu<T>(
    String title,
    BuildContext? trigger, {
    required List<_MenuChoice<T>> Function(BuildContext) choices,
    required bool Function(T) selected,
    required Future<void> Function(T) select,
    bool waitForTracks = false,
  }) {
    var displayed = <_MenuChoice<T>>[];
    ({int generation, int checked})? previous;
    var rows = const Column(mainAxisSize: MainAxisSize.min);

    bool waitingForDecoder() {
      if (session.recoveringVideo) return true;
      if (!waitForTracks) return false;
      // mpv can accept open() before it publishes the first track list.
      final state = session.player.state;
      return !state.completed && state.tracks == const Tracks();
    }

    Widget build(BuildContext sheet, Widget? _) {
      // An in-place mpv retry keeps the generation and ready flag but can
      // briefly expose only Auto and Disable. Keep the focused row mounted.
      if (!_currentSession(session) ||
          (previous != null && (!session.ready || waitingForDecoder()))) {
        return rows;
      }
      final options = choices(sheet);
      final state = (
        generation: session.mediaGeneration,
        checked: options.indexWhere((option) => selected(option.value)),
      );
      final sameOptions = listEquals(displayed, options);
      if (sameOptions && state == previous) return rows;
      if (!sameOptions) _keepChoiceVisible(sheet, displayed, options);

      final current = _mediaGuard(session);
      void choose(int index) {
        if (!current() ||
            waitingForDecoder() ||
            !identical(displayed, options) ||
            !sheet.mounted ||
            ModalRoute.of(sheet)?.isCurrent != true) {
          return;
        }
        // The track list may have changed before the next frame.
        final live = choices(sheet).elementAtOrNull(index);
        if (live == null || live != options[index]) return;
        _applyChoice(live.value, select, current);
        Navigator.pop(sheet);
      }

      displayed = options;
      previous = state;
      return rows = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (index, option) in options.indexed)
            _choice(
              option.title,
              key: ValueKey(option),
              subtitle: option.subtitle,
              selected: state.checked == index,
              onTap: () => choose(index),
            ),
        ],
      );
    }

    menu(title, [
      ListenableBuilder(listenable: session, builder: build),
    ], trigger);
  }

  Future<void> _applyChoice<T>(
    T value,
    Future<void> Function(T) select,
    bool Function() current,
  ) async {
    try {
      await select(value);
    } catch (error) {
      if (context.mounted && current()) {
        toast(context, readableError(error, context.strings));
      }
    }
  }

  // A replacement row must cancel an in-flight tap, but TV focus follows
  // the track ID even if the decoder updates its title or language.
  void _keepChoiceVisible<T>(
    BuildContext sheet,
    List<_MenuChoice<T>> before,
    List<_MenuChoice<T>> after,
  ) {
    if (before.isEmpty || after.isEmpty || !TvMode.of(sheet)) return;
    final group = Focus.maybeOf(sheet, createDependency: false);
    if (group == null || !group.hasFocus) return;
    Key? rowKey(FocusNode? node) =>
        node?.context?.findAncestorWidgetOfExactType<ListTile>()?.key;
    final focused = rowKey(FocusManager.instance.primaryFocus);
    if (focused is! ValueKey<_MenuChoice<T>>) return;
    final index = before.indexOf(focused.value);
    if (index < 0) return;
    final match = after.indexWhere((row) => row.value == before[index].value);
    final target = ValueKey(
      after[match < 0 ? index.clamp(0, after.length - 1) : match],
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!sheet.mounted || ModalRoute.isCurrentOf(sheet) != true) return;
      final node = group.traversalDescendants
          .where((n) => rowKey(n) == target)
          .firstOrNull;
      if (node == null) return;
      final bounds = group.rect;
      if (!node.hasPrimaryFocus ||
          node.rect.top < bounds.top ||
          node.rect.bottom > bounds.bottom) {
        tvRequestFocus(node, alignment: .5);
      }
    });
  }

  void speeds([BuildContext? trigger]) => _selectionMenu<double>(
    context.tr('播放速度'),
    trigger,
    choices: (_) => [
      for (final rate in const [.5, .75, 1.0, 1.25, 1.5, 1.75, 2.0, 3.0])
        (value: rate, title: '$rate×', subtitle: null),
    ],
    selected: (rate) => session.player.state.rate == rate,
    select: session.selectRate,
  );

  void audio([BuildContext? trigger]) => _selectionMenu<AudioTrack>(
    context.tr('音轨'),
    trigger,
    waitForTracks: session.androidTvDisplay != null,
    choices: (sheet) => [
      for (final track in session.audioTracks)
        (
          value: track,
          title: _trackTitle(
            sheet,
            track.id,
            track.title ?? track.language,
            audio: true,
          ),
          subtitle: track.language,
        ),
    ],
    selected: (track) => session.audioTrackId == track.id,
    select: session.selectAudio,
  );

  // A selection can outlive the sheet that started it. A reopened list must
  // unlock on completion even when the session itself emits no change.
  final _subtitleLoading = ValueNotifier(false);
  bool get subtitleLoading => _subtitleLoading.value;
  set subtitleLoading(bool value) => _subtitleLoading.value = value;
  Object? subtitleError;

  void subtitles([BuildContext? trigger]) {
    subtitleError = null;
    menu(context.tr('字幕'), [
      ListenableBuilder(
        listenable: Listenable.merge([session, _subtitleLoading]),
        builder: (_, _) => StatefulBuilder(builder: _subtitleOptions),
      ),
    ], trigger);
  }

  Widget _subtitleOptions(BuildContext sheet, StateSetter update) {
    final s = session;
    final captions = s.captions;
    final translation = sheet.tr('AI 字幕翻译');
    final ready = !subtitleLoading && s.ready && !s.closed;
    return Column(
      children: [
        ListTile(
          leading: const Icon(Icons.translate),
          title: Text(translation),
          subtitle: Text(
            captions == null
                ? sheet.tr('主字幕与副字幕')
                : captionStatus(sheet, captions),
          ),
          onTap: subtitleLoading
              ? null
              : () => menu(translation, [CaptionPanel(session: s)], sheet),
        ),
        Builder(
          builder: (trigger) => ListTile(
            leading: const Icon(CupertinoIcons.search),
            title: Text(sheet.tr('搜索字幕')),
            onTap: subtitleLoading
                ? null
                : () => _searchSubtitles(sheet, update, trigger),
          ),
        ),
        ListTile(
          leading: const Icon(Icons.timer_outlined),
          title: Text(sheet.tr('字幕时间轴校准')),
          subtitle: Text(subtitleTimingLabel(sheet, s.subtitleDelayMs)),
          onTap: ready ? () => openTiming(sheet) : null,
        ),
        if (subtitleLoading) const LinearProgressIndicator(),
        if (subtitleError case final error?)
          Padding(
            padding: const EdgeInsets.all(16),
            child: Semantics(
              liveRegion: true,
              child: Text(
                readableError(error, sheet.strings),
                style: const TextStyle(color: Colors.redAccent),
              ),
            ),
          ),
        ..._subtitleTracks(sheet, update, ready: ready),
        if (s.appleTvPlayer == null)
          ListTile(
            title: Text(sheet.tr('导入字幕文件')),
            leading: const Icon(CupertinoIcons.folder),
            onTap: ready ? () => _importLocal(sheet, update) : null,
          ),
      ],
    );
  }

  Iterable<Widget> _subtitleTracks(
    BuildContext sheet,
    StateSetter update, {
    required bool ready,
  }) sync* {
    final s = session;
    final state = s.player.state;
    final nativeId = s.captions == null ? state.track.subtitle.id : null;
    final serverIndex = s.selectedServerSubtitle;
    VoidCallback? choose(Future<void> Function() select) =>
        ready ? () => chooseSubtitle(sheet, update, s, select) : null;

    for (final track in state.tracks.subtitle) {
      if (s.serverSubtitleIndices.containsKey(track.id)) continue;
      final embedded = s.embeddedSubtitleStream(track);
      final display = string(embedded?['DisplayTitle']);
      yield _choice(
        _trackTitle(
          sheet,
          track.id,
          display.isNotEmpty ? display : track.title ?? track.language,
          audio: false,
        ),
        subtitle: embedded == null ? track.language : sheet.tr('内嵌字幕'),
        selected: nativeId == track.id,
        onTap: choose(() => s.selectSubtitle(track)),
      );
    }
    for (final stream in s.serverSubtitles) {
      yield _choice(
        stream.title.isEmpty ? sheet.tr('字幕') : stream.title,
        subtitle: sheet.tr(switch (stream.isExternal) {
          true => '服务器外挂字幕',
          false => '内嵌字幕',
          null => '服务器字幕',
        }),
        selected: serverIndex != null && serverIndex == stream.index,
        onTap: choose(() => s.selectServerSubtitle(stream)),
      );
    }
  }

  bool _currentSession(PlaybackSession s) =>
      context.mounted &&
      isCurrent() &&
      !s.closed &&
      s.server.sameLogin(s.app.active);

  bool Function() _mediaGuard(PlaybackSession s) {
    final generation = s.mediaGeneration;
    return () =>
        _currentSession(s) && s.ready && s.mediaGeneration == generation;
  }

  Future<void> _searchSubtitles(
    BuildContext sheet,
    StateSetter update,
    BuildContext trigger,
  ) async {
    final current = _mediaGuard(session);
    SubtitleDownload? selected;
    await menu(sheet.tr('搜索字幕'), [
      SubtitleSearch(
        initialQuery: subtitleQuery(item),
        isCurrent: current,
        onSelected: (result) => selected = result,
      ),
    ], trigger);
    final file = selected;
    if (file == null || !sheet.mounted || !current()) return;
    await chooseSubtitle(
      sheet,
      update,
      session,
      () => _importDownload(sheet, file, current),
    );
  }

  Future<void> _importLocal(BuildContext sheet, StateSetter update) async {
    final s = session;
    final current = _mediaGuard(s);
    // Android's MIME map can omit SUP. Filter the selected extension on TVs.
    const text = ['srt', 'ass', 'ssa', 'vtt'];
    final androidTv = s.androidTvDisplay != null;
    final FilePickerResult? file;
    try {
      file = await FilePicker.platform.pickFiles(
        type: androidTv ? FileType.any : FileType.custom,
        allowedExtensions: androidTv ? null : text,
      );
    } catch (_) {
      if (sheet.mounted && current() && ModalRoute.isCurrentOf(sheet) == true) {
        update(() {
          subtitleError = const FormatException('无法打开系统文件选择器，请尝试服务器外挂字幕');
        });
      }
      return;
    }
    if (file == null || !sheet.mounted || !current()) return;
    final picked = file.files.single;
    await chooseSubtitle(sheet, update, s, () async {
      final ext = picked.extension?.toLowerCase();
      final sup = androidTv && ext == 'sup';
      if (picked.path == null || (androidTv && !sup && !text.contains(ext))) {
        throw const FormatException('字幕加载失败，请重试');
      }
      final local = File(picked.path!);
      if (sup) {
        s.tvSurface?.registerSup(local);
      } else {
        s.importedCaptions[picked.name] = local;
      }
      await s.selectSubtitle(
        SubtitleTrack.uri(local.uri.toString(), title: picked.name),
      );
    });
  }

  Future<void> _importDownload(
    BuildContext sheetContext,
    SubtitleDownload file,
    bool Function() current,
  ) async {
    await session.importSubtitle(file.title, file.language, file.bytes);
    if (!file.autoSync ||
        !sheetContext.mounted ||
        !current() ||
        ModalRoute.isCurrentOf(sheetContext) != true) {
      return;
    }
    // Import replaces dual captions with one temporary track.
    final outcome = session.syncTargets.length == 1
        ? await showSubtitleSync(
            sheetContext,
            session,
            0,
            autoApplyWhile: current,
          )
        : SyncOutcome.skipped;
    if (sheetContext.mounted && current() && outcome != null) {
      toast(sheetContext, sheetContext.tr(outcome.message));
    }
  }

  Future<void> chooseSubtitle(
    BuildContext sheetContext,
    StateSetter updateSheet,
    PlaybackSession s,
    Future<void> Function() select,
  ) async {
    if (subtitleLoading || !sheetContext.mounted) return;
    final current = _mediaGuard(s);
    // Search and file selection can return after this sheet has been covered
    // or dismissed. Only the original route may start or finish the choice.
    final route = ModalRoute.of(sheetContext);
    if (!current() || route == null || !route.isCurrent) return;
    final navigator = Navigator.of(sheetContext);
    bool onSheet() => sheetContext.mounted && route.isCurrent;
    updateSheet(() {
      subtitleError = null;
      subtitleLoading = true;
    });
    try {
      await select();
      if (current() && onSheet()) navigator.pop();
    } catch (error) {
      if (!context.mounted || !current()) return;
      if (onSheet()) {
        updateSheet(() => subtitleError = error);
      } else {
        toast(context, readableError(error, context.strings));
      }
    } finally {
      subtitleLoading = false;
      if (sheetContext.mounted) updateSheet(() {});
    }
  }

  void chapters([BuildContext? trigger]) => menu(context.tr('章节'), [
    for (final chapter in item.chapters)
      ListTile(
        leading: SizedBox(
          width: 88,
          height: 50,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Artwork(
              url: chapter['ImageTag'] != null
                  ? session.app
                        .api(session.server)
                        .image(
                          item.id,
                          'Chapter',
                          index: item.chapters.indexOf(chapter),
                          tag: chapter['ImageTag'],
                          width: 180,
                        )
                  : session.app.api(session.server).artwork(item, 'Thumb'),
            ),
          ),
        ),
        title: Text(
          string(
            chapter['Name'],
            context.tr('章节 {0}', [item.chapters.indexOf(chapter) + 1]),
          ),
        ),
        subtitle: Text(
          clockTime(
            Duration(
              microseconds:
                  (chapter['StartPositionTicks'] as num? ?? 0).toInt() ~/ 10,
            ),
          ),
        ),
        onTap: () {
          session.seek(
            Duration(
              microseconds:
                  (chapter['StartPositionTicks'] as num? ?? 0).toInt() ~/ 10,
            ),
          );
          Navigator.pop(context);
        },
      ),
  ], trigger);
  void versions([BuildContext? trigger]) => menu(context.tr('媒体版本与码率'), [
    for (final source in item.sources)
      _choice(
        string(source['Name'], context.tr('原始版本')),
        selected: source['Id'] == session.source?['Id'],
        onTap: () {
          final position = session.player.state.position;
          session.selectSource(string(source['Id']), position);
          Navigator.pop(context);
        },
      ),
    const Divider(),
    for (final rate in [null, ...fixedPlaybackBitrates])
      _choice(
        rate == null
            ? context.tr('原画 · 直接播放')
            : context.tr('{0} Mbps · 服务器转码', [rate ~/ 1000000]),
        selected: session.bitrate == rate,
        onTap: () {
          session.open(
            maxBitrate: rate,
            sourceId: session.source?['Id'] as String?,
            position: session.player.state.position,
          );
          Navigator.pop(context);
        },
      ),
  ], trigger);
}
