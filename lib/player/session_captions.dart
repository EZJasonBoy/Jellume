part of 'session.dart';

extension SessionCaptions on PlaybackSession {
  List<ServerSubtitle> get textSources => app
      .api(server)
      .serverSubtitles(
        item.id,
        source ?? {},
        itemPath: string(item.data['Path']),
        rule: app.text('externalSubtitleRule'),
        includeEmbedded: true,
        extractEmbedded: true,
        supportedFormats: const {'srt', 'vtt', 'ass', 'ssa'},
      );

  void resetCaptions() {
    cancelSync();
    _captionLoad?.cancel();
    _captionLoad = null;
    captions?.removeListener(_captionChanged);
    captions?.dispose();
    captions = null;
    captionChoices = [];
    _captionSources = [];
    _captionService = null;
    _captionCache = null;
    app.removeListener(_checkCaptionAccount);
  }

  void retryCaptions() {
    final service = _captionService, job = captions;
    if (job != null && service != null) {
      unawaited(
        job.run(service, app.api(server).artworkAccount, _captionCache),
      );
    }
  }

  Future<void> applyCaptions(
    List<CaptionChoice> choices,
    AiService? service,
    RequestScope work, {
    bool restoring = false,
    bool authorizeSeason = false,
  }) async {
    if (!ready || !_sameAccount) throw const Cancelled();
    if (choices.length != 2 ||
        service == null && choices.any((choice) => choice.target != null)) {
      throw const FormatException();
    }
    cancelSync();
    _captionLoad?.cancel();
    _captionLoad = work;
    final sources = textSources;
    final local = importedCaptions.values.toList();
    final loaded = <int, List<CaptionLine>>{};
    final generation = _generation;
    final account = app.active;
    void check() {
      work.check();
      if (closed ||
          !ready ||
          generation != _generation ||
          !_sameAccount ||
          app.active != account) {
        throw const Cancelled();
      }
    }

    check();
    for (final choice in choices) {
      final i = choice.source;
      if (i < 0 || loaded.containsKey(i)) continue;
      if (i >= sources.length &&
          await local[i - sources.length].length() > 16 * 1024 * 1024) {
        throw const FormatException();
      }
      final bytes = i < sources.length
          ? await app.api(server).subtitleBytes(sources[i].uri, work)
          : await local[i - sources.length].readAsBytes();
      check();
      loaded[i] = await compute(parseCaptions, utf8.decode(bytes));
      check();
    }
    if (loaded.isEmpty) throw const FormatException();
    TranslationCache? cache;
    if (service != null) {
      try {
        cache = TranslationCache(await TranslationCache.directory());
      } catch (_) {
        /* Cache is optional. */
      }
    }
    check();
    await selectSubtitle(SubtitleTrack.no(), overlay: true);
    check();
    _captionLoad = null;
    resetCaptions();
    _tvSubtitle = null;
    captionChoices = choices;
    _captionSources = [
      for (final track in sources) (title: track.title, index: track.index),
      for (final title in importedCaptions.keys) (title: title, index: null),
    ];
    _captionService = service;
    _captionCache = cache;
    final tracks = <CaptionChoice, CaptionTrack>{};
    captions = CaptionTranslation([
      for (final choice in choices)
        choice.source < 0
            ? null
            : tracks.putIfAbsent(
                choice,
                () => CaptionTrack(loaded[choice.source]!, choice.target),
              ),
    ], () => captionTimeMs);
    app.addListener(_checkCaptionAccount);
    captions!.addListener(_captionChanged);
    _notifyPlaybackChanged();
    if (!restoring && remembersSeasonSubtitles) {
      await _series!.saveCaptions(
        choices,
        sources.map(_serverFeatures).toList(),
        service,
        authorize: authorizeSeason,
      );
      if (!_sameAccount ||
          generation != _generation ||
          captionChoices != choices) {
        return;
      }
    }
    retryCaptions();
  }
}
