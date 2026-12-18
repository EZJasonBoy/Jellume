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
  void speeds([BuildContext? trigger]) => menu(context.tr('播放速度'), [
    for (final rate in [.5, .75, 1.0, 1.25, 1.5, 1.75, 2.0, 3.0])
      ListTile(
        title: Text('$rate×'),
        trailing: session.player.state.rate == rate
            ? const Icon(CupertinoIcons.checkmark)
            : null,
        onTap: () {
          session.selectRate(rate).catchError((Object error) {
            if (context.mounted && isCurrent()) {
              toast(context, readableError(error, context.strings));
            }
          });
          Navigator.pop(context);
        },
      ),
  ], trigger);
  void audio([BuildContext? trigger]) => menu(
    context.tr('音轨'),
    session.audioTracks
        .map(
          (track) => ListTile(
            title: Text(
              track.id == 'auto'
                  ? context.tr('自动选择')
                  : track.id == 'no'
                  ? context.tr('关闭音频')
                  : track.title ??
                        track.language ??
                        context.tr('音轨 {0}', [track.id]),
            ),
            subtitle: track.language == null ? null : Text(track.language!),
            trailing: session.audioTrackId == track.id
                ? const Icon(CupertinoIcons.checkmark)
                : null,
            onTap: () {
              session.selectAudio(track).catchError((Object error) {
                if (context.mounted && isCurrent()) {
                  toast(context, readableError(error, context.strings));
                }
              });
              Navigator.pop(context);
            },
          ),
        )
        .toList(),
    trigger,
  );
  void subtitles([BuildContext? trigger]) {
    final s = session;
    subtitleError = null;
    menu(context.tr('字幕'), [
      StatefulBuilder(
        builder: (sheetContext, updateSheet) => ListenableBuilder(
          listenable: s,
          builder: (context, _) => Column(
            children: [
              ListTile(
                leading: const Icon(Icons.translate),
                title: Text(context.tr('AI 字幕翻译')),
                subtitle: Text(
                  s.captions == null
                      ? context.tr('主字幕与副字幕')
                      : captionStatus(context, s.captions!),
                ),
                onTap: subtitleLoading
                    ? null
                    : () => menu(context.tr('AI 字幕翻译'), [
                        CaptionPanel(session: s),
                      ], sheetContext),
              ),
              Builder(
                builder: (trigger) => ListTile(
                  leading: const Icon(CupertinoIcons.search),
                  title: Text(context.tr('搜索字幕')),
                  onTap: subtitleLoading
                      ? null
                      : () async {
                          final account = s.app.active;
                          final generation = s.mediaGeneration;
                          bool current() =>
                              isCurrent() &&
                              !s.closed &&
                              s.ready &&
                              s.app.active == account &&
                              generation == s.mediaGeneration;
                          SubtitleDownload? selected;
                          await menu(context.tr('搜索字幕'), [
                            SubtitleSearch(
                              initialQuery: subtitleQuery(item),
                              isCurrent: current,
                              onSelected: (result) => selected = result,
                            ),
                          ], trigger);
                          final file = selected;
                          if (file == null ||
                              !sheetContext.mounted ||
                              !current() ||
                              ModalRoute.isCurrentOf(sheetContext) != true) {
                            return;
                          }
                          await chooseSubtitle(
                            sheetContext,
                            updateSheet,
                            s,
                            () => _importDownload(sheetContext, file, current),
                          );
                        },
                ),
              ),
              ListTile(
                leading: const Icon(Icons.timer_outlined),
                title: Text(context.tr('字幕时间轴校准')),
                subtitle: Text(subtitleTimingLabel(context, s.subtitleDelayMs)),
                onTap: subtitleLoading || !s.ready
                    ? null
                    : () => openTiming(sheetContext),
              ),
              if (subtitleLoading) const LinearProgressIndicator(),
              if (subtitleError != null)
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      readableError(subtitleError!, context.strings),
                      style: const TextStyle(color: Colors.redAccent),
                    ),
                  ),
                ),
              ...s.player.state.tracks.subtitle
                  .where(
                    (track) => !s.serverSubtitleIndices.containsKey(track.id),
                  )
                  .map((track) {
                    final embedded = s.embeddedSubtitleStream(track);
                    final displayTitle = string(embedded?['DisplayTitle']);
                    return ListTile(
                      title: Text(
                        track.id == 'auto'
                            ? context.tr('自动选择')
                            : track.id == 'no'
                            ? context.tr('关闭字幕')
                            : displayTitle.isNotEmpty
                            ? displayTitle
                            : track.title ??
                                  track.language ??
                                  context.tr('字幕 {0}', [track.id]),
                      ),
                      subtitle: embedded != null
                          ? Text(context.tr('内嵌字幕'))
                          : track.language == null
                          ? null
                          : Text(track.language!),
                      trailing:
                          s.captions == null &&
                              s.player.state.track.subtitle.id == track.id
                          ? const Icon(CupertinoIcons.checkmark)
                          : null,
                      onTap: subtitleLoading
                          ? null
                          : () => chooseSubtitle(
                              sheetContext,
                              updateSheet,
                              s,
                              () => s.selectSubtitle(track),
                            ),
                    );
                  }),
              for (final stream in s.serverSubtitles)
                ListTile(
                  title: Text(
                    stream.title.isEmpty ? context.tr('字幕') : stream.title,
                  ),
                  subtitle: Text(
                    context.tr(switch (stream.isExternal) {
                      true => '服务器外挂字幕',
                      false => '内嵌字幕',
                      null => '服务器字幕',
                    }),
                  ),
                  trailing:
                      s.selectedServerSubtitle != null &&
                          s.selectedServerSubtitle == stream.index
                      ? const Icon(CupertinoIcons.checkmark)
                      : null,
                  onTap: subtitleLoading
                      ? null
                      : () => chooseSubtitle(
                          sheetContext,
                          updateSheet,
                          s,
                          () => s.selectServerSubtitle(stream),
                        ),
                ),
              if (s.appleTvPlayer == null)
                ListTile(
                  title: Text(context.tr('导入字幕文件')),
                  leading: const Icon(CupertinoIcons.folder),
                  onTap: subtitleLoading || !s.ready
                      ? null
                      : () => _importLocal(sheetContext, updateSheet),
                ),
            ],
          ),
        ),
      ),
    ], trigger);
  }

  Future<void> _importLocal(BuildContext sheet, StateSetter update) async {
    final s = session;
    final account = s.app.active;
    final generation = s.mediaGeneration;
    final route = ModalRoute.of(sheet);
    bool current() =>
        sheet.mounted &&
        route?.isCurrent == true &&
        isCurrent() &&
        !s.closed &&
        s.ready &&
        s.app.active == account &&
        s.mediaGeneration == generation;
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
      if (current()) {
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

  bool subtitleLoading = false;
  Object? subtitleError;
  Future<void> chooseSubtitle(
    BuildContext sheetContext,
    StateSetter updateSheet,
    PlaybackSession s,
    Future<void> Function() select,
  ) async {
    if (subtitleLoading || s.closed || !isCurrent()) return;
    updateSheet(() {
      subtitleLoading = true;
      subtitleError = null;
    });
    // Keep the exact sheet route: a late response must never pop the player or
    // a newer menu if the user already dismissed the subtitle list.
    final navigator = Navigator.of(sheetContext);
    final route = ModalRoute.of(sheetContext);
    try {
      await select();
      if (context.mounted &&
          isCurrent() &&
          !s.closed &&
          route?.isCurrent == true) {
        navigator.pop();
      }
    } catch (error) {
      if (context.mounted && isCurrent() && !s.closed) {
        if (sheetContext.mounted && route?.isCurrent == true) {
          updateSheet(() => subtitleError = error);
        } else {
          toast(context, readableError(error, context.strings));
        }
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
      ListTile(
        title: Text(string(source['Name'], context.tr('原始版本'))),
        trailing: source['Id'] == session.source?['Id']
            ? const Icon(CupertinoIcons.checkmark)
            : null,
        onTap: () {
          final position = session.player.state.position;
          session.selectSource(string(source['Id']), position);
          Navigator.pop(context);
        },
      ),
    const Divider(),
    for (final rate in [null, ...fixedPlaybackBitrates])
      ListTile(
        title: Text(
          rate == null
              ? context.tr('原画 · 直接播放')
              : context.tr('{0} Mbps · 服务器转码', [rate ~/ 1000000]),
        ),
        trailing: session.bitrate == rate
            ? const Icon(CupertinoIcons.checkmark)
            : null,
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
