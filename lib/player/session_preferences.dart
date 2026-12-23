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

  TrackSelection get _trackSelection => TrackSelection(
    source,
    player.state.tracks,
    usesSourceTracks: _usesSourceTracks,
    serverSubtitleIndices: serverSubtitleIndices,
    serverSubtitles: () => serverSubtitles,
  );

  String get _audioKey => 'audio/${server.id}/${source?['Id']}';
  String get _subtitleKey => 'subtitle/${server.id}/${source?['Id']}';

  String? get _savedAudioId => app.flag('rememberAudioTrack')
      ? app.preferences.getString(_audioKey)
      : null;

  TrackFeatures? get _preferredAudio =>
      app.flag('rememberAudioTrack') ? _preferences?.audio : null;

  int? _preferredAudioIndex(Json? media) {
    return _preferredAudio?.match(
          TrackSelection.indexedAudio(media),
          (s) => TrackFeatures(null, null, stream: s),
        )?['Index']
        as int?;
  }

  Future<void> _rememberServerSubtitle(ServerSubtitle track) =>
      _rememberSubtitle(track.preference, () => _serverFeatures(track));

  Future<void> _rememberSubtitle(
    String? id,
    TrackFeatures? Function() features,
  ) async {
    if (!_sameAccount || !app.flag('rememberSubtitle')) return;
    final current = _subtitleGuard();
    if (hasSeason) await _series!.saveSubtitle(features());
    if (id == null || !current()) return;
    await app.preferences.setString(_subtitleKey, id);
  }

  TrackFeatures Function(ServerSubtitle) get _serverFeatures =>
      _trackSelection.serverFeatures;

  SeasonCaptions? get savedCaptions => remembersSeasonSubtitles
      ? _series!.captions(textSources.map(_serverFeatures).toList())
      : null;

  Future<void> _restoreCaptions(SeasonCaptions preset) async {
    final current = _subtitleGuard();
    try {
      final ai = preset.choices.any((c) => c.target != null);
      if (ai && !preset.authorized) return;
      final store = AiSettings(app);
      final saved = ai ? preset.service(await store.load()) : null;
      final service = saved == null ? null : store.authorized(saved);
      if (ai && (service == null || preset.consentId != service.consentId) ||
          !remembersSeasonSubtitles ||
          !current() ||
          _captionLoad != null ||
          captions != null) {
        return;
      }
      if (ai) {
        final latest = savedCaptions;
        if (latest == null ||
            !latest.authorized ||
            latest.consentId != preset.consentId ||
            latest.serviceId != preset.serviceId ||
            !listEquals(latest.choices, preset.choices)) {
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

  Future<bool> _restoreSeasonSubtitles(TrackSelection tracks) async {
    final prefs = _series!;
    final SubtitleChoice? choice;
    if (prefs.subtitlesOff) {
      choice = NativeSubtitleChoice(SubtitleTrack.no());
    } else if (prefs.subtitle case final saved?) {
      choice = tracks.matchSeasonSubtitle(saved);
    } else {
      final preset = savedCaptions;
      if (preset == null ||
          preset.choices.any((c) => c.target != null) && !preset.authorized) {
        return false;
      }
      _subtitlePending = false;
      unawaited(_restoreCaptions(preset));
      return true;
    }
    if (choice == null) return false;
    await _applySubtitleChoice(choice);
    return true;
  }
}
