import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';

import '../core/api.dart';
import '../core/models.dart';
import '../core/xunlei_subtitles.dart';
import '../core/playback_quality.dart';
import '../l10n/strings.dart';
import '../ui/components.dart';
import 'caption_panel.dart';
import 'session.dart';
import 'subtitle_search.dart';
import 'subtitle_sync_dialog.dart';
import 'subtitle_timing.dart';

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
    String? subtitle,
    required bool selected,
    required VoidCallback? onTap,
  }) => ListTile(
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

  VoidCallback _selectAndClose(Future<void> Function() select) {
    final current = _mediaGuard(session);
    return () {
      if (!current()) return;
      Future<void>.sync(select).catchError((Object error) {
        if (context.mounted && current()) {
          toast(context, readableError(error, context.strings));
        }
      });
      Navigator.pop(context);
    };
  }

  void speeds([BuildContext? trigger]) => menu(context.tr('播放速度'), [
    for (final rate in [.5, .75, 1.0, 1.25, 1.5, 1.75, 2.0, 3.0])
      _choice(
        '$rate×',
        selected: session.player.state.rate == rate,
        onTap: _selectAndClose(() => session.selectRate(rate)),
      ),
  ], trigger);

  void audio([BuildContext? trigger]) => menu(context.tr('音轨'), [
    for (final track in session.audioTracks)
      _choice(
        _trackTitle(
          context,
          track.id,
          track.title ?? track.language,
          audio: true,
        ),
        subtitle: track.language,
        selected: session.audioTrackId == track.id,
        onTap: _selectAndClose(() => session.selectAudio(track)),
      ),
  ], trigger);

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

  bool Function() _mediaGuard(PlaybackSession s, {bool requireReady = false}) {
    final account = s.app.active;
    final generation = s.mediaGeneration;
    return () =>
        context.mounted &&
        isCurrent() &&
        !s.closed &&
        (!requireReady || s.ready) &&
        s.app.active == account &&
        s.mediaGeneration == generation;
  }

  Future<void> _searchSubtitles(
    BuildContext sheet,
    StateSetter update,
    BuildContext trigger,
  ) async {
    final current = _mediaGuard(session, requireReady: true);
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
    final current = _mediaGuard(s, requireReady: true);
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
    final current = _mediaGuard(s, requireReady: true);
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
