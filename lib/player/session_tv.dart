part of 'session.dart';

extension _TvPlayback on PlaybackSession {
  void _tvDiagnostic(String message) {
    if (closed) return;
    diagnostics.add(message);
    if (diagnostics.length > 20) diagnostics.removeAt(0);
    debugPrint('Jellume tvOS: $message');
  }

  // Snapshot the relay before teardown. Never attach a URL or raw native log.
  ({bool retry, Object? cause}) _tvFailure(
    Object? failure,
    TvPlaybackPlan plan,
  ) {
    if (_originalRelay case final relay?) {
      // Decoder recovery can renegotiate a signed URL, but must keep the
      // route selected by the first decoder for this playback attempt.
      _tvStrmRoute ??= relay.pinnedStrmRoute;
      _diagnostic.observeRelay(relay);
      if (relay.strmError case final error?) {
        return (retry: false, cause: error);
      }
    }
    if (plan.stage != TvPlaybackStage.local || failure is! TvLocalFailure) {
      return (retry: false, cause: failure);
    }
    _diagnostic.localFailure = failure;
    final tv = appleTvPlayer!;
    final relay = _originalRelay;
    final detail = [
      failure.diagnostic,
      tv.decoder,
      if (relay != null && relay.upstreamStatus != 'none') relay.upstreamStatus,
    ].join(' · ');
    _tvDiagnostic('$detail ${relay?.diagnostic ?? ""}');
    final transport = relay?.upstreamFailure;
    if (tv.preferHardware &&
        tv.decoder != 'software' &&
        failure.videoFailure &&
        transport == null) {
      _tvDiagnostic('retry local video with software decoding');
      _diagnostic.recordFallback(PlaybackRecovery.software);
      return (retry: true, cause: null);
    }
    _tvFailureDetail = detail;
    return (retry: false, cause: transport ?? failure);
  }

  Future<void> _scheduleTvOpen({
    int? maxBitrate,
    String? sourceId,
    Duration? position,
    TvPlaybackStage? minimumStage = TvPlaybackStage.direct,
    int? audioIndex,
    Object? terminalCause,
    bool softwareOnly = false,
  }) {
    if (closed) return Future.value();
    if (minimumStage == TvPlaybackStage.direct) _tvStrmRoute = null;
    if (terminalCause == null) _tvFailureDetail = null;
    resetCaptions();
    importedCaptions.clear();
    final generation = ++_generation;
    appleTvPlayer?.cancelOpening();
    _tvScope?.cancel();
    final work = _tvScope = RequestScope();
    final target = sourceId ?? (source?['Id'] as String?) ?? requestedSource;
    _tvRequestedSource = target;
    _tvRequestedBitrate = maxBitrate;
    final sameSource = source != null && target == source?['Id'];
    if (!sameSource) _syncSources.clear();
    final known = sameSource
        ? source
        : item.sources
              .where((s) => target == null || s['Id'] == target)
              .firstOrNull;
    final resume =
        position ?? (sameSource ? lastPosition : _initialPosition(known));
    final remembered = app.flag('rememberAudioTrack')
        ? app.preferences.getString('audio/${server.id}/${known?['Id']}')
        : null;
    final selectedAudio =
        audioIndex ??
        (sameSource ? _tvAudioIndex : null) ??
        (remembered?.startsWith('server:') == true
            ? int.tryParse(remembered!.substring(7))
            : null) ??
        _preferredAudioIndex(known);
    final subtitle = sameSource ? _tvSubtitle : null;
    final subIndex = sameSource ? selectedServerSubtitle : null;
    final pendingSub = sameSource ? _tvPendingSubtitle : null;
    final shouldPlay = source == null || appleTvPlayer!.playbackRequested;
    bool current() => !closed && _generation == generation;
    ready = false;
    loading = true;
    error = null;
    _reporter?.pauseTimer();
    _subtitleScope?.cancel();
    _subtitleGeneration++;
    _notifyPlaybackChanged();
    return _opening = _opening.then((_) async {
      if (_syncWrite != null) await _syncWrite;
      if (!current()) return;
      try {
        await _retireTvRoute();
        if (!current()) return;
        final capabilities = await (_tvCapabilities ??= appleTvPlayer!
            .capabilities());
        var stage = minimumStage;
        var metadata = known;
        var preferredAudio = selectedAudio;
        var pinned = target;
        while (stage != null && current()) {
          final plan = await negotiateTvPlayback(
            api: app.api(server),
            itemId: item.id,
            scope: work,
            sourceId: pinned,
            knownSource: metadata,
            capabilities: capabilities,
            maxBitrate: maxBitrate,
            preferredAudioIndex: preferredAudio,
            preferredAudioLanguage: app.text('preferredAudioLanguage'),
            minimumStage: stage,
          );
          if (!current()) {
            // Retire any fixed-bitrate session that became stale during negotiation.
            await _finishReport({
              'PlaySessionId': plan.playSessionId,
            }, plan.requiresEncodingCleanup);
            return;
          }
          _tvPlan = plan;
          source = metadata = plan.source;
          pinned = plan.source['Id'] as String?;
          playSessionId = plan.playSessionId;
          transcode = plan.playMethod == 'Transcode';
          bitrate = maxBitrate;
          _tvAudioIndex = preferredAudio = plan.audioIndex;
          _tvSubtitle = subtitle;
          selectedServerSubtitle = subIndex;
          serverSubtitleIndices.clear();
          lastPosition = resume;
          final tv = appleTvPlayer!;
          _diagnostic.backend = plan.stage == TvPlaybackStage.local
              ? PlaybackBackend.mpv
              : PlaybackBackend.avPlayer;
          _diagnostic.decoder = plan.stage != TvPlaybackStage.local
              ? DecoderMode.unknown
              : softwareOnly || !app.flag('preferHwDecode')
              ? DecoderMode.software
              : DecoderMode.hardwareRequested;
          _diagnostic.relayStatus = null;
          tv.onDecoder = (mode, fallback) {
            if (!current() || !identical(_tvPlan, plan)) return;
            _diagnostic.observeDecoder(mode, fallback: fallback);
          };
          tv.onDiagnostic = (message) {
            if (current()) _tvDiagnostic('${plan.stage.name} $message');
          };
          tv.onTerminalError = (cause) {
            if (!current() || !identical(_tvPlan, plan)) return;
            final decision = _tvFailure(cause, plan);
            if (decision.cause == null && plan.nextStage != null) {
              _diagnostic.recordFallback(PlaybackRecovery.avPlayerToMpv);
            }
            unawaited(
              _scheduleTvOpen(
                sourceId: pinned,
                maxBitrate: maxBitrate,
                position: lastPosition,
                minimumStage: decision.retry
                    ? TvPlaybackStage.local
                    : (decision.cause == null ? plan.nextStage : null),
                softwareOnly: decision.retry,
                terminalCause: decision.cause,
                audioIndex: _tvAudioIndex,
              ),
            );
          };
          _tvDiagnostic(plan.diagnostic);
          try {
            await _openTvPlayer(
              plan,
              resume,
              shouldPlay,
              current,
              softwareOnly,
              initial: position == null && !sameSource,
              work: work,
            );
          } catch (failure) {
            if (!current()) {
              await _retireTvRoute();
              return;
            }
            final decision = _tvFailure(failure, plan);
            final strmError = _originalRelay?.strmError;
            await _retireTvRoute();
            if (strmError != null) throw strmError;
            if (decision.retry) {
              softwareOnly = true;
              stage = TvPlaybackStage.local;
              continue;
            }
            if (!identical(decision.cause, failure)) throw decision.cause!;
            if (failure is Cancelled ||
                failure is ApiException ||
                failure is SocketException ||
                failure is TimeoutException) {
              rethrow;
            }
            stage = plan.nextStage;
            if (stage == null) rethrow;
            _diagnostic.recordFallback(PlaybackRecovery.avPlayerToMpv);
            continue;
          }
          if (!current()) return;
          await _restoreRate();
          if (!current()) return;
          await _restoreSubtitleDelay();
          if (!current()) return;
          ready = true;
          _lastDuration = player.state.duration;
          loading = false;
          _reportStarted();
          _audioPending = false;
          await _restoreTvSubtitle(subtitle, subIndex, pendingSub, current);
          if (current()) _notifyPlaybackChanged();
          return;
        }
        if (current()) throw terminalCause ?? const _DecoderFailure();
      } catch (e, stack) {
        if (current()) {
          _diagnostic.stack = stack;
          error = e;
          loading = false;
          _notifyPlaybackChanged();
        }
      }
    });
  }

  Future<void> _openTvPlayer(
    TvPlaybackPlan plan,
    Duration resume,
    bool shouldPlay,
    bool Function() current,
    bool softwareOnly, {
    required bool initial,
    required RequestScope work,
  }) async {
    final streams = objects(plan.source['MediaStreams'])
        .where((s) => s['Type'] == 'Audio');
    final local = plan.stage == TvPlaybackStage.local;
    appleTvPlayer!.useLocalDecoder = local;
    appleTvPlayer!.preferHardware = !softwareOnly && app.flag('preferHwDecode');
    TvDiskCache? cache;
    if (local) {
      final forward = PlayerCachePolicy.clampMB(
        app.value(tvForwardCacheSetting).round(),
      );
      final back = PlayerCachePolicy.clampMB(
        app.value(tvBackCacheSetting).round(),
      );
      appleTvPlayer!.forwardCacheMiB = forward.clamp(1, TvDiskCache.ramForward);
      appleTvPlayer!.backCacheMiB = back.clamp(1, TvDiskCache.ramBack);
      cache = await TvDiskCache.prepare(forward, back);
      if (!current()) {
        await cache?.close();
        return;
      }
    }
    final directAudio =
        local || (plan.stage == TvPlaybackStage.direct && streams.length > 1)
        ? plan.audioIndex
        : null;
    final url = await _serveMedia(plan.uri, plan.source, cache: cache);
    if (!current()) return;
    await _openMedia(
      url,
      resume,
      play: shouldPlay && directAudio == null,
      initial: initial,
      work: work,
    );
    if (directAudio == null || !current()) return;
    var selected = directAudio;
    final key = 'audio/${server.id}/${plan.source['Id']}';
    final saved = app.flag('rememberAudioTrack')
        ? app.preferences.getString(key)
        : null;
    if (!local && saved?.startsWith('av:') == true) {
      // Older releases persisted AV selection ordinals. Only migrate a legacy
      // choice when this direct asset independently identifies its source stream.
      for (final stream in streams.where(tvSupportsNativeAudio)) {
        final index = stream['Index'];
        if (index is int &&
            _directAudioTrack(plan.source, index)?.id == saved) {
          selected = index;
          break;
        }
      }
    }
    final track = local
        ? appleTvPlayer!.localAudioTracks[selected]
        : _directAudioTrack(plan.source, selected);
    if (track == null) {
      _tvDiagnostic('source audio track could not be mapped to a local track');
      throw const _DecoderFailure();
    }
    await player.setAudioTrack(track);
    if (!current()) return;
    _tvAudioIndex = selected;
    if (saved == track.id) {
      await app.preferences.setString(key, 'server:$selected');
    }
    if (shouldPlay && current()) await player.play();
  }

  Future<void> _restoreTvSubtitle(
    SubtitleTrack? cached,
    int? index,
    ServerSubtitle? pending,
    bool Function() current,
  ) async {
    _subtitlePending = cached == null && pending == null;
    if (_subtitlePending) {
      await applyTrackPreferences();
      return;
    }
    if (pending == null && cached != null) {
      try {
        await player.setSubtitleTrack(cached);
        if (current() && index != null) {
          serverSubtitleIndices[cached.id] = index;
        }
        return;
      } catch (_) {
        if (!current()) return;
      }
    }
    // Rebind by source index if the temporary file was evicted or the first
    // download was still in flight at the time of the decoder failure.
    final replacement = serverSubtitles
        .where(
          (s) => s.index != null
              ? s.index == (pending?.index ?? index)
              : s.uri == pending?.uri,
        )
        .firstOrNull;
    if (replacement != null) {
      try {
        await selectServerSubtitle(replacement, restoring: true);
        return;
      } catch (_) {
        if (!current()) return;
      }
    }
    _tvSubtitle = null;
    _tvPendingSubtitle = null;
    selectedServerSubtitle = null;
    _tvDiagnostic('subtitle restore failed');
  }

  AudioTrack? _directAudioTrack(Json source, int index) {
    final streams = objects(source['MediaStreams'])
        .where((s) => s['Type'] == 'Audio' && s['IsExternal'] != true)
        .toList();
    final sourceStream = streams.where((s) => s['Index'] == index).firstOrNull;
    if (sourceStream == null) return null;
    final native = player.state.tracks.audio.where(
      (t) => t.id.startsWith('av:'),
    );
    final title = string(sourceStream['Title']).trim().toLowerCase();
    if (title.isNotEmpty) {
      final candidates = native.where(
        (t) => t.title?.trim().toLowerCase() == title,
      );
      if (candidates.length == 1 &&
          streams
                  .where(
                    (s) => string(s['Title']).trim().toLowerCase() == title,
                  )
                  .length ==
              1) {
        return candidates.single;
      }
    }
    final language = tvAudioLanguage(sourceStream['Language'] as String?);
    if (language.isEmpty ||
        streams
                .where(
                  (s) => tvAudioLanguage(s['Language'] as String?) == language,
                )
                .length !=
            1) {
      return null;
    }
    final candidates = native.where(
      (t) => tvAudioLanguage(t.language) == language,
    );
    return candidates.length == 1 ? candidates.single : null;
  }

  Future<void> _retireTvRoute() async {
    final plan = _tvPlan;
    if (plan == null) return;
    final body = reportBody();
    _originalRelay?.close();
    _originalRelay = null;
    _tvPlan = null;
    appleTvPlayer!.onTerminalError = null;
    appleTvPlayer!.onDecoder = null;
    try {
      await player.stop();
    } finally {
      await _finishReport(body, plan.requiresEncodingCleanup);
    }
  }
}
