import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../core/http_transport.dart';
import '../core/models.dart';
import '../core/xunlei_subtitles.dart';
import '../l10n/strings.dart';
import '../ui/tv_mode.dart';
import 'translated_subtitles.dart';

typedef SubtitleDownload = ({
  String title,
  String language,
  Uint8List bytes,
  bool autoSync,
});

Uint8List prepareOnlineSubtitle(({Uint8List bytes, bool appleTv}) input) {
  final text = utf8.decode(input.bytes);
  final ass = RegExp(
    r'^\s*\[(Script Info|Events)\]',
    caseSensitive: false,
  ).hasMatch(text);
  if (!ass &&
      !RegExp(r'^\s*(?:\d+\s+)?\d+:\d\d:\d\d[.,]\d+\s*-->').hasMatch(text)) {
    throw const FormatException();
  }
  final lines = parseCaptions(text);
  // AVPlayer needs numbered SubRip cues. Keep ASS styling on mpv.
  if (input.appleTv) return utf8.encode(CaptionTrack(lines, null).srt);
  return input.bytes;
}

class SubtitleSearch extends StatefulWidget {
  const SubtitleSearch({
    super.key,
    required this.initialQuery,
    required this.isCurrent,
    required this.onSelected,
    this.service,
  });
  final String initialQuery;
  final bool Function() isCurrent;
  final ValueChanged<SubtitleDownload> onSelected;
  final XunleiSubtitles? service;
  @override
  State<SubtitleSearch> createState() => _SubtitleSearchState();
}

class _SubtitleSearchState extends State<SubtitleSearch> {
  late final query = TextEditingController(text: widget.initialQuery);
  late final service = widget.service ?? XunleiSubtitles();
  RequestScope? work;
  List<SubtitleRelease>? results;
  Uri? downloading;
  String? error;
  int limit = 12;
  bool autoSync = false;

  void cancel() {
    work?.cancel();
    work = null;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (ModalRoute.isCurrentOf(context) == false) cancel();
  }

  @override
  void dispose() {
    cancel();
    service.close();
    query.dispose();
    super.dispose();
  }

  void edit(String _) => setState(() {
    cancel();
    results = null;
    downloading = null;
    error = null;
  });

  Future<void> run(Future<void> Function(RequestScope) action) async {
    cancel();
    final scope = RequestScope();
    setState(() {
      work = scope;
      error = null;
    });
    try {
      await action(scope);
    } catch (_) {
      if (!scope.cancelled && mounted && widget.isCurrent()) {
        error = context.tr('字幕请求失败，请重试或更换版本');
      }
    } finally {
      if (mounted && work == scope) setState(() => work = null);
    }
  }

  void search() {
    final term = query.text.trim();
    if (term.isEmpty) return;
    if (!TvMode.of(context)) FocusManager.instance.primaryFocus?.unfocus();
    edit(term);
    limit = 12;
    run((scope) async {
      final list = await service.search(term, scope);
      scope.check();
      if (widget.isCurrent()) results = list;
    });
  }

  String label(String language) => switch (language) {
    '简体' => context.tr('简体中文'),
    '繁体' => context.tr('繁体中文'),
    '英文' || '英语' => context.tr('英文'),
    '日语' || '日文' => context.tr('日语'),
    _ => language,
  };

  String description(SubtitleRelease release) => [
    ...release.languages.map(label),
    release.format,
    if (release.duration > Duration.zero) clockTime(release.duration),
  ].join(' · ');

  void download(SubtitleRelease release) {
    if (work != null && downloading == release.uri) return;
    downloading = release.uri;
    final appleTv = TvMode.isAppleTv(context);
    run((scope) async {
      final bytes = await compute(prepareOnlineSubtitle, (
        bytes: await service.download(release, scope),
        appleTv: appleTv,
      ));
      scope.check();
      if (!mounted ||
          !widget.isCurrent() ||
          ModalRoute.isCurrentOf(context) != true) {
        return;
      }
      widget.onSelected((
        bytes: bytes,
        autoSync: autoSync,
        language: switch (release.languages.firstOrNull) {
          '简体' => 'zh-CN',
          '繁体' => 'zh-TW',
          '英文' || '英语' => 'en',
          '日语' || '日文' => 'ja',
          _ => 'und',
        },
        title: [
          description(release),
          if (release.title.isNotEmpty) release.title,
        ].join(' · '),
      ));
      Navigator.pop(context);
    });
  }

  @override
  Widget build(BuildContext context) {
    final tv = TvMode.of(context);
    final hint = context.tr('片名或剧名与季集号');
    final field = TextField(
      controller: query,
      textInputAction: TextInputAction.search,
      decoration: InputDecoration(hintText: hint),
      onChanged: edit,
      onSubmitted: (_) => search(),
    );
    final status = Column(
      children: [
        if (work != null) const LinearProgressIndicator(),
        if (error != null) Semantics(liveRegion: true, child: Text(error!)),
      ],
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            context.tr('搜索时，Jellume 会将搜索词发送给迅雷。请仅下载和使用你有权使用的字幕。字幕仅用于本次播放。'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
          Row(
            children: [
              Expanded(
                child: tv
                    ? TvKeyboardTarget(
                        label: hint,
                        controller: query,
                        onSubmitted: edit,
                        child: field,
                      )
                    : field,
              ),
              IconButton(
                tooltip: context.tr('搜索'),
                icon: const Icon(Icons.search),
                onPressed: query.text.trim().isEmpty ? null : search,
              ),
            ],
          ),
          SwitchListTile(
            key: const ValueKey('subtitle-sync-download'),
            contentPadding: EdgeInsets.zero,
            title: Text(context.tr('下载后自动校准')),
            subtitle: Text(context.tr('仅在匹配度高时应用，可在字幕时间轴中撤销')),
            value: autoSync,
            onChanged: (value) => setState(() => autoSync = value),
          ),
          if (downloading == null) status,
          if (results?.isEmpty == true)
            Text(context.tr('未找到字幕，请换用中文或英文片名，或加上季集号')),
          for (final release
              in results?.take(limit) ?? <SubtitleRelease>[]) ...[
            ListTile(
              key: ValueKey(release.uri),
              contentPadding: EdgeInsets.zero,
              title: Text(description(release)),
              subtitle: release.title.isEmpty
                  ? null
                  : Text(
                      release.title,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                    ),
              trailing: const Icon(Icons.download_outlined),
              onTap: () => download(release),
            ),
            if (downloading == release.uri) status,
          ],
          if ((results?.length ?? 0) > limit)
            TextButton(
              onPressed: () => setState(() => limit += 12),
              child: Text(context.tr('加载更多')),
            ),
        ],
      ),
    );
  }
}
