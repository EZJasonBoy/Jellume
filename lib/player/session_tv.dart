part of 'session.dart';

// Keep the playback checkpoint fixed across decoder retries. Only the
// negotiated source and audio selection are updated for the next attempt.
typedef _TvOpen = ({
  _PlaybackScope scope,
  bool Function() current,
  int? maxBitrate,
  Duration resume,
  bool initial,
  bool play,
  bool retryAac,
  SubtitleTrack? subtitle,
  int? subtitleIndex,
  ServerSubtitle? pendingSubtitle,
});

typedef _TvSelection = ({String? id, Json? source, int? audioIndex});

extension _TvPlayback on PlaybackSession {
  void _startTvSpeed(RelayStats stats) {
    // AVPlayer requests short bursts. Count only upstream media, excluding
    // local Dolby HLS responses and reads served from the mpv disk cache.
    final trace = Platform.environment['JELLUME_TV_ROUTE_TRACE'] == '1';
    var samples = 0;
    _cacheSpeedMonitor.startRelay(
      () => (bytes: stats.bytes.input, atMs: stats.sampledAtMs),
      window: const Duration(seconds: 3),
      onSample: (speed) {
        if (trace && speed > 0 && samples < 3) {
          samples++;
          debugPrint('JellumeDV cacheKiBs=${speed ~/ 1024}');
        }
      },
    );
  }

  void _tvDiagnostic(String message) {
    if (closed) return;
    final platform = appleTvPlayer == null ? 'iOS' : 'tvOS';
    debugPrint('Jellume $platform: ${_recordDiagnostic(message)}');
  }

  // Opt-in on a tethered development launch. Project only known media
  // fields, never the PlaybackInfo response or an arbitrary player message.
  void _traceTvRoute(TvPlaybackPlan plan, bool hardware) {
    if (Platform.environment['JELLUME_TV_ROUTE_TRACE'] != '1') return;
    final info = playbackSourceFields(plan.source, 'server:${plan.audioIndex}');
    try {
      stdout.writeln(
        'JellumeDV route=${plan.stage.index} hls=${plan.dolbyHls} '
        'hw=$hardware container=${info.tags['container'] ?? 'other'} '
        'video=${info.tags['video'] ?? 'other'} '
        'profile=${info.fields['dv_profile'] ?? 0} '
        'audio=${info.tags['audio'] ?? 'other'} '
        'tracks=${info.fields['audio_tracks'] ?? 0}',
      );
    } on IOException {
      // A detached console must not interrupt playback.
    }
  }

  // Snapshot the relay before teardown. Never attach a URL or raw native log.
  ({bool retry, Object? cause}) _tvFailure(
    Object? failure,
    TvPlaybackPlan plan,
  ) {
    _captureFailure();
    if (_originalRelay case final relay?) {
      // Decoder recovery can renegotiate a signed URL, but must keep the
      // route selected by the first decoder for this playback attempt.
      _tvStrmRoute ??= relay.pinnedStrmRoute;
      _diagnostic.observeRelay(relay);
      if (relay.strmError case final error?) {
        return (retry: false, cause: error);
      }
      if (relay.upstreamFailure case final Object error when plan.dolbyHls) {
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
    bool? play,
    TvPlaybackStage? minimumStage = TvPlaybackStage.direct,
    int? audioIndex,
    Object? terminalCause,
    bool softwareOnly = false,
    bool retryAac = false,
  }) {
    if (closed) return Future.value();
    if (minimumStage == TvPlaybackStage.direct && !retryAac) {
      _tvStrmRoute = null;
    }
    if (terminalCause == null) _tvFailureDetail = null;
    resetCaptions();
    importedCaptions.clear();
    final generation = ++_generation;
    appleTvPlayer?.cancelOpening();
    _openScope.cancel();
    final work = _openScope = _PlaybackScope();
    final target = sourceId ?? (source?['Id'] as String?) ?? requestedSource;
    final sameSource = source != null && target == source?['Id'];
    if (!sameSource) _syncSources.clear();
    final known = sameSource
        ? source
        : _findPlaybackSource(item.sources, target);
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
    final selection = (id: target, source: known, audioIndex: selectedAudio);
    final request = (
      scope: work,
      current: () => _isCurrentOpen(generation),
      maxBitrate: maxBitrate,
      resume: resume,
      initial: position == null && !sameSource,
      play: play ?? (source == null || appleTvPlayer!.playbackRequested),
      retryAac: retryAac,
      subtitle: sameSource ? _tvSubtitle : null,
      subtitleIndex: sameSource ? selectedServerSubtitle : null,
      pendingSubtitle: sameSource ? _tvPendingSubtitle : null,
    );
    // Keep retry intent independent of signed sources and decoder lifetime.
    _tvRequest = (
      sourceId: target,
      bitrate: maxBitrate,
      position: request.initial ? null : request.resume,
      play: request.play,
    );
    _leavePlayback();
    loading = true;
    error = null;
    _reporter?.pauseTimer();
    _cancelSubtitleSelection();
    _notifyPlaybackChanged();
    return _queueOpen(
      generation,
      () => _openTv(
        request,
        selection,
        minimumStage,
        softwareOnly,
        terminalCause,
      ),
    );
  }

  Future<void> _openTv(
    _TvOpen request,
    _TvSelection selection,
    TvPlaybackStage? stage,
    bool softwareOnly,
    Object? terminalCause,
  ) async {
    final current = request.current;
    final timing = _timing;
    try {
      timing.enter(PlaybackPhase.retire);
      await _retireTvRoute();
      if (!current()) return;
      timing.enter(PlaybackPhase.capabilities);
      final capabilities = await (_tvCapabilities ??= appleTvPlayer!
          .capabilities());
      if (!current()) return;
      if (app.reports != null) _diagnostic.observeCapabilities(capabilities);
      while (stage != null && current()) {
        final api = app.api(server);
        final minimum = stage;
        if (app.reports != null &&
            (selection.id != null || item.sources.length == 1)) {
          _diagnostic.requestedSource(selection.source);
        }
        _diagnostic.requestedTranscode = request.maxBitrate != null;
        _diagnostic.requestedBitrate = request.maxBitrate;
        timing.enter(PlaybackPhase.negotiation);
        final plan = await request.scope.playbackInfo(
          request.maxBitrate,
          _diagnostic,
          (work) => negotiateTvPlayback(
            api: api,
            itemId: item.id,
            scope: work,
            sourceId: selection.id,
            knownSource: selection.source,
            capabilities: capabilities,
            maxBitrate: request.maxBitrate,
            preferredAudioIndex: selection.audioIndex,
            preferredAudioLanguage: app.text('preferredAudioLanguage'),
            minimumStage: minimum,
            preferHardware: !softwareOnly && app.flag('preferHwDecode'),
            onPlaybackInfo: app.reports == null
                ? null
                : _diagnostic.negotiationResponse,
            onTranscodeRejection: _diagnostic.transcodeRejected,
            onDiscardEncoding: (id) => _discardPlaybackInfo(api, id, true),
          ),
        );
        if (!current()) {
          await _discardPlaybackInfo(
            api,
            plan.playSessionId,
            plan.requiresEncodingCleanup,
          );
          return;
        }
        final preferHardware = !softwareOnly && app.flag('preferHwDecode');
        selection = _bindTvPlan(plan, request, preferHardware);
        try {
          await _openTvPlayer(plan, request, preferHardware);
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
        await _restoreOpenTiming(current);
        if (!current()) return;
        ready = true;
        _lastDuration = player.state.duration;
        loading = false;
        _reportStarted();
        _audioPending = false;
        timing.enter(PlaybackPhase.tracks);
        await _restoreTvSubtitle(
          request.subtitle,
          request.subtitleIndex,
          request.pendingSubtitle,
          current,
        );
        if (current()) {
          timing.enter(PlaybackPhase.playback);
          _notifyPlaybackChanged();
        }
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
  }

  _TvSelection _bindTvPlan(
    TvPlaybackPlan plan,
    _TvOpen request,
    bool preferHardware,
  ) {
    _tvPlan = plan;
    source = plan.source;
    final pinned = plan.source['Id'] as String?;
    playSessionId = plan.playSessionId;
    transcode = plan.playMethod == 'Transcode';
    bitrate = request.maxBitrate;
    _tvAudioIndex = plan.audioIndex;
    _tvSubtitle = request.subtitle;
    _tvPendingSubtitle = request.pendingSubtitle;
    selectedServerSubtitle = request.subtitleIndex;
    serverSubtitleIndices.clear();
    lastPosition = request.resume;
    // Decoder retries share a generation but each has its own callbacks.
    bool active() => request.current() && identical(_tvPlan, plan);
    final tv = appleTvPlayer!;
    final local = plan.stage == TvPlaybackStage.local;
    _diagnostic.backend = local
        ? PlaybackBackend.mpv
        : PlaybackBackend.avPlayer;
    _diagnostic.decoder = !local
        ? DecoderMode.unknown
        : preferHardware
        ? DecoderMode.hardwareRequested
        : DecoderMode.software;
    _diagnostic.relayStatus = null;
    _diagnostic.tvStage = plan.stage;
    tv.onPlayerSnapshot = (data) {
      if (active() && app.reports != null) _diagnostic.observeAvPlayer(data);
    };
    tv.onDecoder = (mode, fallback) {
      if (!active()) return;
      _diagnostic.observeDecoder(mode, fallback: fallback);
    };
    tv.onDiagnostic = (message) {
      if (request.current()) _tvDiagnostic('${plan.stage.name} $message');
    };
    tv.onTerminalError = (cause) {
      if (!active()) return;
      final decision = _tvFailure(cause, plan);
      final retryAac =
          plan.dolbyHls &&
          decision.cause == null &&
          _tvDolby?.canRetryAudio == true;
      if (decision.cause == null && plan.nextStage != null && !retryAac) {
        _diagnostic.recordFallback(PlaybackRecovery.avPlayerToMpv);
      }
      unawaited(
        _scheduleTvOpen(
          sourceId: pinned,
          maxBitrate: request.maxBitrate,
          position: lastPosition,
          retryAac: retryAac,
          minimumStage: retryAac
              ? TvPlaybackStage.direct
              : decision.retry
              ? TvPlaybackStage.local
              : (decision.cause == null ? plan.nextStage : null),
          softwareOnly: decision.retry,
          terminalCause: decision.cause,
          audioIndex: _tvAudioIndex,
        ),
      );
    };
    _tvDiagnostic(plan.diagnostic);
    _traceTvRoute(plan, preferHardware);
    return (id: pinned, source: plan.source, audioIndex: plan.audioIndex);
  }

  Future<void> _openTvPlayer(
    TvPlaybackPlan plan,
    _TvOpen request,
    bool preferHardware,
  ) async {
    final current = request.current;
    final streams = objects(plan.source['MediaStreams'])
        .where((s) => s['Type'] == 'Audio');
    final local = plan.stage == TvPlaybackStage.local;
    appleTvPlayer!.useLocalDecoder = local;
    appleTvPlayer!.preferHardware = preferHardware;
    TvDiskCache? cache;
    if (local) {
      _timing.enter(PlaybackPhase.cache);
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
    if (plan.dolbyHls) {
      return _openAppleDolby(
        appleTvPlayer!,
        plan.source,
        url,
        audioIndex: plan.audioIndex,
        scope: request.scope,
        current: current,
        resume: request.resume,
        play: request.play,
        initial: request.initial,
        retryAac: request.retryAac,
      );
    }
    await _openMedia(
      url,
      request.resume,
      play: request.play && directAudio == null,
      initial: request.initial,
      work: request.scope,
    );
    if (directAudio == null || !current()) return;
    _timing.enter(PlaybackPhase.tracks);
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
    if (request.play && current()) await player.play();
  }

  Future<void> _openAppleDolby(
    AppleTvPlayer native,
    Json media,
    Uri relay, {
    required int? audioIndex,
    required RequestScope scope,
    required bool Function() current,
    required Duration resume,
    required bool play,
    required bool initial,
    required bool retryAac,
  }) async {
    for (final aac in [if (!retryAac) false, true]) {
      scope.check();
      if (!current()) throw const Cancelled();
      final hls = _tvDolby = TvDolbyHls(aac: aac);
      try {
        final url = await hls.open(
          relay,
          audioIndex: audioIndex,
          bitrate: number(media['Bitrate']).toInt(),
          scope: scope,
        );
        scope.check();
        if (!current()) throw const Cancelled();
        final config = hls.manifest!;
        _tvDiagnostic(
          'JellumeDV source=${config.profile} output=8.1 rpu=true audio=${config.audio} channels=${config.channels} rate=${config.audioRate}',
        );
        await _openMedia(
          url,
          resume,
          play: play,
          initial: initial,
          work: scope,
        );
        if (current()) {
          final subtitles = hls.subtitles;
          if (subtitles != null && subtitles.hasTracks) {
            final index = media['DefaultSubtitleStreamIndex'];
            native.bindEmbeddedSubtitles(
              subtitles,
              index is int ? index : null,
            );
          }
          _tvDiagnostic('JellumeDV avplayer=ready audio=${config.audio}');
        }
        return;
      } catch (e) {
        final retry = hls.canRetryAudio;
        final network =
            _originalRelay?.strmError ?? _originalRelay?.upstreamFailure;
        if (identical(_tvDolby, hls)) _tvDolby = null;
        await hls.close();
        if (!current() || scope.cancelled || e is Cancelled) {
          throw const Cancelled();
        }
        _tvDiagnostic(
          'JellumeDV failed=${hls.failure ?? 0} aac=$aac '
          'source=${_originalRelay?.upstreamStatus ?? 'none'}',
        );
        if (network != null) throw network;
        if (e is SocketException ||
            e is TimeoutException ||
            e is ApiException) {
          rethrow;
        }
        if (!retry) rethrow;
        await native.stop();
      }
    }
    throw const _DecoderFailure();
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
      final selected = _subtitleGuard();
      try {
        await player.setSubtitleTrack(cached);
        if (selected() && index != null && (cached.uri || cached.data)) {
          serverSubtitleIndices[cached.id] = index;
        }
        return;
      } catch (_) {
        if (!selected()) return;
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

  Future<void> _retireTvRoute() {
    final plan = _tvPlan;
    if (plan == null) return Future.value();
    _cacheSpeedMonitor.reset();
    final body = reportBody();
    final hls = _tvDolby;
    _tvDolby = null;
    _originalRelay?.close();
    _originalRelay = null;
    _tvPlan = null;
    appleTvPlayer!.onTerminalError = null;
    appleTvPlayer!.onDecoder = null;
    return Future.wait<void>([
      if (hls != null) hls.close(),
      _stopAndFinishReport(body, plan.requiresEncodingCleanup),
    ]).then((_) {});
  }
}
