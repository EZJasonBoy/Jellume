import 'dart:convert';
import 'dart:typed_data';

import 'package:media_kit/media_kit.dart' show SubtitleTrack;
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import '../core/ai_service.dart';
import '../core/api.dart';
import '../core/state.dart' show PersistenceError;
import '../l10n/strings.dart';
import '../ui/ai_settings.dart';
import '../ui/components.dart';
import '../ui/playback_glass.dart';
import '../ui/tv_mode.dart';
import 'controls_area.dart';
import 'session.dart';
import 'translated_subtitles.dart';

String captionStatus(BuildContext context, CaptionTranslation job) {
  if (job.total == 0) return context.tr('原文字幕');
  return context.tr(job.failed ? '翻译失败，已完成 {0}/{1}' : '已翻译 {0}/{1}', [
    job.done,
    job.total,
  ]);
}

class CaptionPanel extends StatefulWidget {
  final PlaybackSession session;
  const CaptionPanel({super.key, required this.session});
  @override
  State<CaptionPanel> createState() => _CaptionPanelState();
}

class _CaptionPanelState extends State<CaptionPanel> {
  PlaybackSession get s => widget.session;
  late final store = AiSettings(s.app);
  late final Object? source;
  late final options = <int, String>{
    -1: context.tr('关闭字幕'),
    for (final (i, t) in s.textSources.indexed)
      i: '${i + 1} · ${t.title.isEmpty ? t.language : t.title}',
    for (final (i, name) in s.importedCaptions.keys.indexed)
      i + s.textSources.length: name,
  };
  late final selected = <int>[];
  final targets = <String?>[];
  AiService? service;
  List<AiService> services = [];
  bool authorizeSeason = false;
  bool confirming = false;
  RequestScope? work;
  String? error;
  @override
  void initState() {
    super.initState();
    source = s.source;
    final index =
        s.selectedServerSubtitle ??
        s.embeddedSubtitleStream(s.player.state.track.subtitle)?['Index'];
    final current = index == null
        ? -1
        : s.textSources.indexWhere((t) => t.index == index);
    final initial = current >= 0
        ? current
        : s.importedCaptions.isNotEmpty
        ? s.textSources.length
        : 0;
    final preset = s.savedCaptions;
    for (int i = 0; i < 2; i++) {
      final choice = s.captionChoices.elementAtOrNull(i) ?? preset?.choices[i];
      selected.add(choice?.source ?? initial);
      targets.add(choice == null && i == 1 ? store.target : choice?.target);
    }
    load(initial: true);
  }

  Future<void> load({bool initial = false}) async {
    try {
      final available = await store.load();
      if (!mounted) return;
      final preset = initial ? s.savedCaptions : null;
      final remembered = preset?.service(available);
      setState(() {
        services = available;
        service = remembered ?? available.firstOrNull;
        authorizeSeason =
            remembered != null &&
            preset!.authorized &&
            preset.consentId != null &&
            preset.consentId == store.authorized(remembered)?.consentId;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        error = '无法读取服务配置';
        services = [];
        service = null;
        authorizeSeason = false;
      });
    }
  }

  @override
  void dispose() {
    work?.cancel();
    super.dispose();
  }

  Future<void> apply() async {
    if (work != null) return;
    final request = work = RequestScope();
    setState(() => error = null);
    try {
      if (s.source != source) throw const Cancelled();
      final choices = [
        for (int i = 0; i < 2; i++)
          (source: selected[i], target: selected[i] < 0 ? null : targets[i]),
      ];
      if (choices.every((v) => v.source < 0)) {
        await s.selectSubtitle(SubtitleTrack.no());
      } else {
        AiService? approved;
        if (choices.any((v) => v.target != null)) {
          final selectedService = service!;
          final account = s.app.active;
          approved = await store.authorize(selectedService, () async {
            setState(() => confirming = true);
            final allowed = await confirmAiTranslation(
              context,
              selectedService,
            );
            if (mounted) setState(() => confirming = false);
            return allowed &&
                mounted &&
                !request.cancelled &&
                s.source == source &&
                s.app.active == account;
          });
          if (approved == null ||
              !mounted ||
              s.source != source ||
              s.app.active != account) {
            return;
          }
          request.check();
        }
        await s.applyCaptions(
          choices,
          approved,
          request,
          authorizeSeason: authorizeSeason,
        );
      }
      if (mounted && ModalRoute.isCurrentOf(context) == true) {
        Navigator.pop(context);
      }
    } on Cancelled {
      return;
    } on PersistenceError {
      if (mounted) setState(() => error = '保存失败');
    } catch (_) {
      if (mounted) setState(() => error = '无法读取文本字幕，请更换字幕源后重试');
    } finally {
      if (mounted) setState(() => work = null);
    }
  }

  Future<void> export(BuildContext anchor, CaptionTrack track) async {
    final box = anchor.findRenderObject() as RenderBox;
    try {
      await SharePlus.instance.share(
        ShareParams(
          files: [
            XFile.fromData(
              Uint8List.fromList(utf8.encode(track.srt)),
              mimeType: 'application/x-subrip',
            ),
          ],
          fileNameOverrides: ['Jellume-${track.target}.srt'],
          sharePositionOrigin: box.localToGlobal(Offset.zero) & box.size,
        ),
      );
    } catch (_) {
      if (mounted) setState(() => error = '导出失败');
    }
  }

  Widget track(int i) {
    final target = targets[i];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
          child: Text(
            context.tr(i == 0 ? '显示为主字幕' : '显示为副字幕'),
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
        GlassPicker<int>(
          title: context.tr('源字幕'),
          options: options,
          value: selected[i],
          onChanged: (v) => setState(() => selected[i] = v),
        ),
        if (selected[i] >= 0) ...[
          SwitchListTile(
            title: Text(context.tr('AI 翻译')),
            value: target != null,
            onChanged: (v) =>
                setState(() => targets[i] = v ? store.target : null),
          ),
          if (target != null)
            GlassPicker<String>(
              title: context.tr('目标语言'),
              options: {for (final lang in translationLanguages) lang: lang},
              value: target,
              onChanged: (v) => setState(() => targets[i] = v),
            ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: s,
    builder: (context, _) {
      final job = s.captions;
      final ai = [0, 1].any((i) => selected[i] >= 0 && targets[i] != null);
      return PopScope(
        onPopInvokedWithResult: (popped, _) {
          if (popped) work?.cancel();
        },
        child: AbsorbPointer(
          absorbing: work != null,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (options.length == 1)
                ListTile(title: Text(context.tr('没有可提取的文本字幕')))
              else ...[
                track(0),
                const Divider(),
                track(1),
                if (ai && services.length > 1)
                  GlassPicker<AiService>(
                    title: context.tr('翻译服务'),
                    options: {
                      for (final entry in services)
                        entry: '${entry.name} · ${entry.model}',
                    },
                    value: service,
                    onChanged: (entry) => setState(() {
                      service = entry;
                      authorizeSeason = false;
                    }),
                  ),
                if (ai)
                  ListTile(
                    title: Text(context.tr('AI 配置')),
                    subtitle: Text(
                      service == null
                          ? context.tr('添加服务')
                          : '${service!.name} · ${service!.model}',
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: work != null
                        ? null
                        : () async {
                            await Navigator.push(
                              context,
                              MaterialPageRoute<void>(
                                builder: (_) => AiSettingsPage(app: s.app),
                              ),
                            );
                            if (mounted) await load();
                          },
                  ),
                if (ai)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Text(context.tr('应用后会把整条字幕分批发送给所选服务，可能产生费用。')),
                  ),
                if (ai &&
                    service != null &&
                    s.remembersSeasonSubtitles &&
                    selected.every((i) => i < s.textSources.length))
                  SwitchListTile(
                    title: Text(context.tr('允许本季自动翻译')),
                    subtitle: Text(
                      context.tr('应用后，播放本季其他集时将自动发送匹配的字幕给该服务，可能产生费用。'),
                    ),
                    value: authorizeSeason,
                    onChanged: work == null
                        ? (value) => setState(() => authorizeSeason = value)
                        : null,
                  ),
                if (error != null) ListTile(title: Text(context.tr(error!))),
                if (work != null && !confirming)
                  const LinearProgressIndicator(),
                TextButton(
                  onPressed:
                      work != null && !confirming || ai && service == null
                      ? null
                      : apply,
                  child: Text(context.tr('应用')),
                ),
              ],
              if (job != null) ...[
                ListTile(
                  title: Text(captionStatus(context, job)),
                  onTap: job.failed && !job.busy ? s.retryCaptions : null,
                  trailing: job.failed ? Text(context.tr('重试')) : null,
                ),
                if (!TvMode.isTelevision(context))
                  for (final (i, t) in job.tracks.indexed)
                    if (t != null &&
                        t.target != null &&
                        t.translated.length == t.lines.length)
                      Builder(
                        builder: (anchor) => TextButton(
                          onPressed: () => export(anchor, t),
                          child: Text(
                            context.tr(i == 0 ? '导出主字幕 SRT' : '导出副字幕 SRT'),
                          ),
                        ),
                      ),
              ],
            ],
          ),
        ),
      );
    },
  );
}

class CaptionOverlay extends StatelessWidget {
  final PlaybackSession session;
  final bool controls;
  final bool adjustingTiming;
  const CaptionOverlay({
    super.key,
    required this.session,
    required this.controls,
    required this.adjustingTiming,
  });

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: PlaybackControlsArea(
      child: LayoutBuilder(
        builder: (context, box) {
          final height = box.maxHeight;
          final scale = PlaybackBar.scaleOf(context);
          final size = (box.biggest.shortestSide * .051).clamp(15.0, 42.0);
          final edge = height * .05;
          // Leave space for both the title bar and the expanded transport panel.
          final top = controls ? (66 * scale).clamp(0.0, height * .27) : edge;
          final bottomInset = TvMode.isTelevision(context) ? 96 * scale : 122.0;
          final bottom = controls && !adjustingTiming
              ? bottomInset.clamp(0.0, height * .40)
              : edge;
          return Padding(
            padding: EdgeInsets.fromLTRB(12, top, 12, bottom),
            child: ListenableBuilder(
              listenable: session.progress,
              builder: (context, _) {
                final tracks =
                    session.captions?.tracks ??
                    [session.androidDolby?.externalCaptions];
                final time = session.captionTimeMs;
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    for (final (i, track) in tracks.indexed)
                      if (track != null)
                        Align(
                          alignment: i == 0
                              ? Alignment.bottomCenter
                              : Alignment.topCenter,
                          child: Text(
                            track.at(time),
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: size,
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                              height: 1.2,
                              shadows: const [
                                Shadow(color: Colors.black, blurRadius: 4),
                                Shadow(
                                  color: Colors.black,
                                  offset: Offset(1, 2),
                                  blurRadius: 2,
                                ),
                              ],
                            ),
                          ),
                        ),
                  ],
                );
              },
            ),
          );
        },
      ),
    ),
  );
}
