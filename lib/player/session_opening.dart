part of 'session.dart';

Json? _findPlaybackSource(Iterable<Json> sources, String? id) =>
    sources.where((s) => id == null || s['Id'] == id).firstOrNull;

// A fixed-bitrate POST can allocate an encoder before the client gets its ID.
// Cancel other work immediately, but give that response a bounded chance to
// arrive so even a superseded open can release the encoder.
final class _PlaybackScope extends RequestScope {
  void Function()? _expire;
  Timer? _deadline;

  Future<T> playbackInfo<T>(
    int? bitrate,
    PlaybackDiagnostics diagnostic,
    Future<T> Function(RequestScope) request,
  ) async {
    check();
    diagnostic.beginNegotiation();
    if (bitrate == null) {
      responseObserver = diagnostic.negotiationObserver;
      try {
        return await request(this);
      } finally {
        responseObserver = null;
      }
    }
    final work = RequestScope()
      ..responseObserver = diagnostic.negotiationObserver;
    final expired = Completer<T>();
    _expire = () {
      work.cancel();
      // A transport may ignore cancellation. Do not hold up the next open.
      expired.completeError(const Cancelled());
    };
    try {
      return await Future.any([request(work), expired.future]);
    } finally {
      _deadline?.cancel();
      _expire = null;
      work.cancel();
    }
  }

  @override
  void cancel() {
    if (cancelled) return;
    super.cancel();
    if (_expire case final expire?) {
      _deadline = Timer(const Duration(seconds: 1), expire);
    }
  }
}

// A late response can arrive after a new player has started. Its cleanup
// belongs to the original API, never to the current playback reporter.
Future<void> _discardPlaybackInfo(
  MediaApi api,
  String sessionId,
  bool encoded,
) async {
  if (!encoded || sessionId.trim().isEmpty) return;
  await PlaybackReporter(api)
      .finish({'PlaySessionId': sessionId}, encoded: true);
}

// Both backends serialize route changes with subtitle writes. Each backend
// snapshots its own state before stopping the player and retiring the report.
extension _PlaybackOpening on PlaybackSession {
  bool _isCurrentOpen(int generation) =>
      generation == _generation && _sameAccount;

  int _invalidatePlayback() {
    if (_tvPlan case final plan? when ready) {
      _tvRequest = (
        sourceId: plan.source['Id'] as String? ?? _tvRequest?.sourceId,
        bitrate: bitrate,
        position: lastPosition,
        play: appleTvPlayer!.playbackRequested,
      );
    }
    _startLog?.dispose();
    _probe?.dispose();
    _leavePlayback();
    _generation++;
    _audioChoiceRevision++;
    _reporter?.pauseTimer();
    _errorTimer?.cancel();
    _cancelSubtitleSelection();
    _openScope.cancel();
    applePlayer?.cancelOpening();
    return _generation;
  }

  Future<void> _queueOpen(int generation, Future<void> Function() start) {
    if (closed || generation != _generation) return Future.value();
    _startLog?.dispose();
    if (_tvBuffer != null && _sameAccount && player.platform is NativePlayer) {
      final native = player.platform as NativePlayer;
      // Query the device in parallel with PlaybackInfo. The optional report
      // probe already makes this call when available.
      if (app.reports == null) {
        final timing = _timing;
        final device = _tvEnvironment = AndroidPlaybackEnvironment();
        unawaited(device.refresh(() => timing.now));
      }
      _startLog = AndroidTvStartLog(
        _diagnostic,
        state: () => (
          playing: player.state.playing,
          buffering: player.state.buffering,
          surface:
              _androidDolby?.profile != null || _tvSurface?.attached == true,
          startupTargetMs: _tvBuffer!.startupTargetMs,
          kibPerSecond: cacheSpeed.value ~/ 1024,
        ),
        read: (name) => _androidDolby == null
            ? native.getProperty(name, waitForInitialization: false)
            : Future.value(''),
      )..start();
    }
    _probe?.dispose();
    if (app.reports != null && _sameAccount) {
      _probe = _PlaybackProbe(this, generation)..start();
    }
    app.removeListener(_checkPlayingAccount);
    int? invalidatedAt;
    void checkAccount() {
      if (closed || generation != _generation || _sameAccount) return;
      invalidatedAt = _invalidatePlayback();
    }

    // Invalidate a queued open even if the user switches back to this
    // account before the previous decoder has finished shutting down.
    app.addListener(checkAccount);
    checkAccount();
    return _opening = _opening
        .then((_) async {
          checkAccount();
          if (!_isCurrentOpen(generation)) return;
          if (_syncWrite != null) await _syncWrite;
          if (_isCurrentOpen(generation)) await start();
        })
        .whenComplete(() async {
          app.removeListener(checkAccount);
          checkAccount();
          if (invalidatedAt case final retired?) {
            await _retireChangedAccount(retired);
          } else if (_isCurrentOpen(generation) &&
              (ready || _mobileOpened || transcode || _tvPlan != null)) {
            app.addListener(_checkPlayingAccount);
          }
        });
  }

  Future<void> _retireChangedAccount(int generation) async {
    // A newer open or stop owns teardown if the generation changed again.
    if (closed || generation != _generation) return;
    try {
      if (appleTvPlayer != null) {
        loading = false;
        await _retireTvRoute();
      } else {
        await _retireMobileRoute();
      }
    } catch (_) {
      // A failed stop still finishes its report. Keep the queue usable.
    }
    // The old report needs the original IDs. Drop the signed source only
    // after the route has captured its final snapshot.
    source = null;
    playSessionId = null;
    transcode = false;
    if (closed || generation != _generation) return;
    loading = false;
    error = const Cancelled();
    _notifyPlaybackChanged();
  }

  Future<void> _restoreOpenTiming(bool Function() current) async {
    if (!current()) return;
    _timing.enter(PlaybackPhase.restore);
    await _restoreRate();
    if (current()) await _restoreSubtitleDelay();
  }

  Future<void> _stopAndFinishReport(Json body, bool encoded) async {
    try {
      await player.stop();
    } catch (_) {
      // Some backends leave buffered audio running if teardown fails.
      await player.pause().catchError((Object _) {});
      rethrow;
    } finally {
      await _finishReport(body, encoded);
    }
  }

  Duration _initialPosition(Json? selected) {
    if (restart || !app.flag('resumeFromLastPosition')) return Duration.zero;
    final plan = traktPlan;
    final runtime = number(selected?['RunTimeTicks']).toInt() ~/ 10000;
    if (plan != null &&
        app.trakt.isCurrent(plan) &&
        plan.source != TraktSource.incompatible &&
        !differentEdition(runtime, plan.server.runtimeMs)) {
      // An estimated Trakt position is only for the UI. Until the decoder
      // measures the file, preserve the server's absolute position.
      if (plan.needsRuntime) return plan.choose(TraktSource.server).position;
      return runtime > 0 && plan.source == TraktSource.trakt
          ? plan.remote!.position(Duration(milliseconds: runtime))
          : plan.position;
    }
    return Duration(
      microseconds: app.localItem(server, item).positionTicks ~/ 10,
    );
  }

  // The decoder receives only loopback URLs, including nested HLS playlists.
  Media _playbackMedia(Uri url, Duration start) => Media(
    url.toString(),
    // A zero start option forces a second seek after reading Matroska cues.
    start: start == Duration.zero && _tvOriginal(source ?? const {})
        ? null
        : start,
    httpHeaders: transcode ? {'User-Agent': app.api(server).userAgent} : null,
  );

  /// Resolve an estimated resume point once, while the first open is paused.
  /// Never seek an active player when a late duration or Trakt update arrives.
  Future<void> _openMedia(
    Uri url,
    Duration resume, {
    required bool play,
    required bool initial,
    required RequestScope work,
  }) async {
    final plan = traktPlan;
    final verify =
        initial &&
        !restart &&
        app.flag('resumeFromLastPosition') &&
        plan != null &&
        plan.needsRuntime &&
        plan.source == TraktSource.trakt &&
        app.trakt.isCurrent(plan);
    if (verify) _unverifiedTraktResume = true;
    _diagnostic.resumeRequested = resume > Duration.zero;
    final timing = _timing..enter(PlaybackPhase.open);
    await player.open(_playbackMedia(url, resume), play: play && !verify);
    work.check();
    timing.openedPlayer();
    lastPosition = resume;
    if (!verify) return;
    timing.enter(PlaybackPhase.resumeDuration);
    final duration = await _openingDuration(work);
    work.check();
    if (!_sameAccount) throw const Cancelled();
    timing.enter(PlaybackPhase.resumeSeek);
    final measured = plan.measured(duration);
    if (measured != null && await _seekBeforePlay(measured, work)) {
      lastPosition = measured.position;
      _unverifiedTraktResume = false;
    }
    work.check();
    if (!_sameAccount) throw const Cancelled();
    if (play) await player.play();
  }

  // mpv can publish the duration while it is still seeking to Media.start.
  // Completion of the seek command alone doesn't confirm the playback head
  // moved. Only start reporting the Trakt position after observing it.
  Future<bool> _seekBeforePlay(TraktPlan plan, RequestScope work) async {
    final backend = player.platform;
    final target = plan.position;
    final timer = Stopwatch()..start();
    var attempts = 0;
    var nextAttempt = Duration.zero;
    while (timer.elapsed < const Duration(seconds: 5)) {
      work.check();
      final seeking =
          backend is NativePlayer &&
          await backend.getProperty('seeking') == 'yes';
      work.check();
      if (!_sameAccount ||
          !app.trakt.isCurrent(plan) ||
          !app.flag('resumeFromLastPosition') ||
          player.state.playing) {
        return false;
      }
      if (!seeking) {
        final distance = (player.state.position - target).abs();
        if (distance < const Duration(seconds: 1)) return true;
        if (attempts < 2 && timer.elapsed >= nextAttempt) {
          await player.seek(target);
          attempts++;
          nextAttempt = timer.elapsed + const Duration(milliseconds: 500);
        }
      }
      await work.delay(const Duration(milliseconds: 40));
    }
    return false;
  }

  Future<Duration> _openingDuration(RequestScope work) async {
    if (player.state.duration > Duration.zero) return player.state.duration;
    final wait = RequestScope.linked([work]);
    final ready = Completer<Duration>();
    // Decoder fallback can emit a recoverable error before a valid duration.
    // Stop waiting only for a measurement, cancellation or the deadline.
    final lengths = player.stream.duration.listen((value) {
      if (value > Duration.zero && !ready.isCompleted) ready.complete(value);
    });
    try {
      return await Future.any([
        ready.future,
        wait
            .delay(const Duration(seconds: 8))
            .then((_) => player.state.duration),
      ]);
    } finally {
      wait.cancel();
      await lengths.cancel();
    }
  }
}
