part of 'session.dart';

typedef _IosDolbyOutput = ({
  AppleTvPlayer native,
  Player output,
  IosDolbyPlan plan,
  _PlaybackScope scope,
  Uri relay,
});

extension _IosDolbyPlayback on PlaybackSession {
  bool _iosDolbyCandidate(Json media) =>
      !kIsWeb &&
      Platform.isIOS &&
      appleTvPlayer == null &&
      item.data['MediaType'] != 'Audio' &&
      !transcode &&
      iosDolbySource(media);

  Future<bool> _tryIosDolby(
    _PlaybackScope work,
    int generation,
    Uri url,
    Duration resume, {
    required bool play,
    required bool initial,
    String? audioId,
    bool retryAac = false,
  }) async {
    final media = source;
    if (media == null ||
        !_iosDolbyCandidate(media) ||
        !app.flag('preferHwDecode')) {
      return false;
    }
    final config = _defaultPlayer.platform!.configuration;
    final native =
        _applePlayerFactory?.call(config) ??
        AppleTvPlayer(configuration: config);
    // Read capabilities at each open. A display change can affect HDR.
    final plan = IosDolbyPlan.select(
      media,
      await native.capabilities(),
      hardware: app.flag('preferHwDecode'),
      transcode: transcode,
      audioId: audioId ?? _savedAudioId,
      preferredIndex: _preferredAudioIndex(media),
      language: app.text('preferredAudioLanguage'),
    );
    bool current() => !work.cancelled && _isCurrentOpen(generation);
    if (plan == null || !current()) {
      await native.dispose();
      if (!current()) throw const Cancelled();
      return false;
    }
    final owner = _iosDolby = (
      native: native,
      output: Player(configuration: config, platformPlayer: native),
      plan: plan,
      scope: work,
      relay: url,
    );
    bool active() => current() && _iosDolby == owner;
    native.onDiagnostic = (message) {
      if (active()) _recordDiagnostic(message);
    };
    native.onPlayerSnapshot = (snapshot) {
      if (active() && app.reports != null) {
        _diagnostic.observeAvPlayer(snapshot);
      }
    };
    native.onTerminalError = (cause) {
      if (active()) unawaited(_reloadIosDolby(owner, failure: cause));
    };
    _diagnostic.backend = PlaybackBackend.avPlayer;
    _diagnostic.decoder = DecoderMode.unknown;
    _cacheSpeedMonitor.reset();
    _startTvSpeed(_originalRelay!.metrics!);
    _listenToPlayer();
    _notifyPlaybackChanged();
    try {
      if (plan.hls) {
        await _openAppleDolby(
          native,
          media,
          url,
          audioIndex: plan.audioIndex,
          scope: work,
          current: active,
          resume: resume,
          play: play,
          initial: initial,
          retryAac: retryAac,
        );
      } else {
        await _openMedia(url, resume, play: play, initial: initial, work: work);
      }
      if (!active()) throw const Cancelled();
      native.bindMobileAudio([
        for (final (ordinal, stream) in plan.audio.indexed)
          AudioTrack(
            '${ordinal + 1}',
            stream['DisplayTitle'] as String? ?? stream['Title'] as String?,
            stream['Language'] as String?,
            codec: stream['Codec'] as String?,
          ),
      ], plan.audioId);
      return true;
    } catch (failure) {
      final upstream =
          _originalRelay?.strmError ?? _originalRelay?.upstreamFailure;
      await _releaseIosDolby();
      if (!current() || failure is Cancelled) throw const Cancelled();
      if (upstream != null) throw upstream;
      if (failure is ApiException ||
          failure is SocketException ||
          failure is TimeoutException) {
        rethrow;
      }
      _resumeIosMpv();
      return false;
    }
  }

  void _resumeIosMpv() {
    _diagnostic.backend = PlaybackBackend.mpv;
    _diagnostic.decoder = _mobileHardwareEnabled
        ? DecoderMode.hardwareRequested
        : DecoderMode.software;
    _diagnostic.recordFallback(PlaybackRecovery.avPlayerToMpv);
    _cacheSpeedMonitor.reset();
    _cacheSpeedMonitor.start();
    _notifyPlaybackChanged();
  }

  // Switch a one-track HLS rendition or recover a failed item without a
  // second PlaybackInfo request, login, server encode or playback report.
  Future<void> _reloadIosDolby(
    _IosDolbyOutput owner, {
    AudioTrack? audio,
    Object? failure,
  }) {
    final generation = _generation;
    bool current() => _isCurrentOpen(generation) && !owner.scope.cancelled;
    return _opening = _opening.then((_) async {
      if (!current() || !ready || owner != _iosDolby) return;
      try {
        await _syncWrite;
        await _subtitleAdd;
        if (!current() || owner != _iosDolby) return;
        final network =
            _originalRelay?.strmError ??
            _originalRelay?.upstreamFailure ??
            failure;
        if (network != null) throw network;
        final state = player.state;
        final checkpoint = lastPosition;
        final play = owner.native.playbackRequested;
        final choice = audio?.id ?? owner.plan.audioId;
        final retryAac = audio == null && _tvDolby?.canRetryAudio == true;
        // A slow sidecar download could otherwise finish while no controller
        // is attached. Rebind it only if the viewer has not made a new choice.
        final pending = _tvPendingSubtitle;
        if (pending != null) {
          _tvPendingSubtitle = null;
          _cancelSubtitleSelection();
        }
        final selected = _subtitleGuard();
        final subtitleRevision = _subtitleWriteRevision;
        bool subtitleCurrent() =>
            current() &&
            selected() &&
            subtitleRevision == _subtitleWriteRevision;
        _diagnostic.recovering = true;
        _timing.enter(PlaybackPhase.recovery);
        loading = true;
        _notifyPlaybackChanged();
        await _releaseIosDolby();
        if (!current()) return;
        final opened =
            (audio != null || retryAac) &&
            await _tryIosDolby(
              owner.scope,
              generation,
              owner.relay,
              checkpoint,
              play: play,
              initial: false,
              audioId: choice,
              retryAac: retryAac,
            );
        if (!current()) return;
        if (!opened) {
          if (_diagnostic.backend != PlaybackBackend.mpv) _resumeIosMpv();
          _listenForDecoderFailures(generation, owner.relay);
          await player.setAudioTrack(AudioTrack(choice, null, null));
          if (!current()) return;
          _timing.openingPlayer();
        }
        await reopenVideo(
          player,
          _playbackMedia(owner.relay, checkpoint),
          state.copyWith(playing: play),
          current: current,
          alreadyOpened: opened,
          audioCurrent: () => false,
          subtitleCurrent: subtitleCurrent,
          setSubtitle: (track) =>
              _applySubtitleTrack(track, current: subtitleCurrent),
        );
        if (!current()) return;
        if (!opened) _timing.openedPlayer();
        await _restoreSubtitleDelay();
        if (pending != null && subtitleCurrent()) {
          unawaited(
            selectServerSubtitle(
              pending,
              restoring: true,
            ).catchError((Object _) {}),
          );
        }
        if (!current()) return;
        _timing.enter(PlaybackPhase.playback);
        reportProgress();
      } catch (cause, stack) {
        if (!current()) return;
        _diagnostic.stack = stack;
        error =
            _originalRelay?.strmError ??
            _originalRelay?.upstreamFailure ??
            cause;
        _cacheSpeedMonitor.reset();
        await player.stop().catchError((Object _) {});
      } finally {
        if (current()) {
          loading = false;
          _diagnostic.recovering = false;
          _notifyPlaybackChanged();
        }
      }
    });
  }

  Future<void> _releaseIosDolby() async {
    final owner = _iosDolby;
    if (owner == null) return;
    _iosDolby = null;
    final hls = _tvDolby;
    _tvDolby = null;
    owner.native.onTerminalError = null;
    owner.native.onPlayerSnapshot = null;
    owner.native.onDiagnostic = null;
    await Future.wait<void>([
      owner.output.dispose(),
      if (hls != null) hls.close(),
    ]);
  }
}
