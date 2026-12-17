part of 'session.dart';

extension SessionPreferences on PlaybackSession {
  bool get _sameAccount {
    final active = app.active;
    return !closed &&
        active?.id == server.id &&
        active?.address == server.address &&
        active?.userId == server.userId &&
        active?.token == server.token;
  }

  SeriesPreferences? get _preferences => _sameAccount ? _series : null;
  Future<void> selectRate(double rate) async {
    final generation = _generation;
    await player.setRate(rate);
    if (generation == _generation) await _preferences?.saveRate(rate);
  }

  Future<void> _restoreRate() async {
    final rate = _preferences?.rate;
    if (rate != null && player.state.rate != rate) {
      try {
        await player.setRate(rate);
      } catch (_) {
        // A backend without speed control can still play the episode.
      }
    }
  }

  Json? _streamAt(String type, int? index) => index == null
      ? null
      : objects(source?['MediaStreams'])
            .where((s) => s['Type'] == type && s['Index'] == index)
            .firstOrNull;

  TrackFeatures _audioFeatures(AudioTrack track) => TrackFeatures(
    track.language,
    track.title,
    stream: track.id.startsWith('server:')
        ? _streamAt('Audio', int.tryParse(track.id.substring(7)))
        : _usesSourceTracks
        ? _sourceStream('Audio', track.id)
        : null,
  );

  TrackFeatures? get _preferredAudio =>
      app.flag('rememberAudioTrack') ? _preferences?.audio : null;

  int? _preferredAudioIndex(Json? media) {
    final streams = objects(media?['MediaStreams'])
        .where((s) => s['Type'] == 'Audio' && s['Index'] is int);
    return _preferredAudio?.match(
          streams,
          (s) => TrackFeatures(null, null, stream: s),
        )?['Index']
        as int?;
  }

  Future<void> _rememberServerSubtitle(ServerSubtitle track) async {
    if (!_sameAccount || !app.flag('rememberSubtitle')) return;
    final revision = _subtitleGeneration;
    if (hasSeason) await _series!.saveSubtitle(_serverFeatures(track));
    if (!_sameAccount ||
        revision != _subtitleGeneration ||
        track.preference == null) {
      return;
    }
    await app.preferences.setString(
      'subtitle/${server.id}/${source?['Id']}',
      track.preference!,
    );
  }

  TrackFeatures _serverFeatures(ServerSubtitle track) => TrackFeatures(
    track.language,
    track.title,
    stream: _streamAt('Subtitle', track.index),
    external: track.isExternal,
  );

  TrackFeatures _nativeFeatures(SubtitleTrack track) => TrackFeatures(
    track.language,
    track.title,
    stream: embeddedSubtitleStream(track),
  );

  SeasonCaptions? get savedCaptions => remembersSeasonSubtitles
      ? _series!.captions(textSources.map(_serverFeatures).toList())
      : null;

  Future<void> _restoreCaptions(SeasonCaptions preset) async {
    final generation = _generation;
    final revision = _subtitleGeneration;
    try {
      final ai = preset.choices.any((c) => c.target != null);
      if (ai && !preset.authorized) return;
      final store = AiSettings(app);
      final saved = ai ? preset.service(await store.load()) : null;
      final service = saved == null ? null : store.authorized(saved);
      if (ai && (service == null || preset.consentId != service.consentId) ||
          !remembersSeasonSubtitles ||
          generation != _generation ||
          revision != _subtitleGeneration ||
          _captionLoad != null ||
          captions != null) {
        return;
      }
      if (ai) {
        final current = savedCaptions;
        if (current == null ||
            !current.authorized ||
            current.consentId != preset.consentId ||
            current.serviceId != preset.serviceId ||
            !listEquals(current.choices, preset.choices)) {
          return;
        }
      }
      await applyCaptions(
        preset.choices,
        service,
        RequestScope(),
        restoring: true,
      );
    } catch (_) {
      // A missing subtitle or unavailable service must not interrupt playback.
    }
  }

  Future<bool> _restoreSeasonSubtitles(List<SubtitleTrack> tracks) async {
    if (!remembersSeasonSubtitles) return false;
    final prefs = _series!;
    if (prefs.subtitlesOff) {
      _subtitlePending = false;
      await _applySubtitleTrack(SubtitleTrack.no());
      return true;
    }
    final saved = prefs.subtitle;
    if (saved == null) {
      final preset = savedCaptions;
      if (preset == null ||
          preset.choices.any((c) => c.target != null) && !preset.authorized) {
        return false;
      }
      _subtitlePending = false;
      unawaited(_restoreCaptions(preset));
      return true;
    }
    final options = <Object>[
      ...tracks.where(
        (t) => t.id != 'auto' && t.id != 'no' && !t.uri && !t.data,
      ),
      ...serverSubtitles,
    ];
    final choice = saved.match(
      options,
      (t) => t is ServerSubtitle
          ? _serverFeatures(t)
          : _nativeFeatures(t as SubtitleTrack),
    );
    if (choice == null) return false;
    _subtitlePending = false;
    if (choice is ServerSubtitle) {
      await selectServerSubtitle(choice, restoring: true);
    } else {
      await _applySubtitleTrack(choice as SubtitleTrack);
    }
    return true;
  }
}
