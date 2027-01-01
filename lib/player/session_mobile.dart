part of 'session.dart';

extension _MobilePlayback on PlaybackSession {
  bool _tvOriginal(Json media) =>
      _tvBuffer != null &&
      AndroidTvBuffer.applies(
        media,
        transcode: transcode,
        audio: item.data['MediaType'] == 'Audio',
      );

  Future<void> _scheduleMobileOpen(
    int? maxBitrate,
    String? sourceId,
    Duration? position, {
    String? audioChoice,
    bool play = true,
    bool usePreset = false,
  }) {
    _mobileRequest = (
      bitrate: maxBitrate,
      sourceId: sourceId,
      position: position,
      usePreset: usePreset,
    );
    _videoRecoveryTimer?.cancel();
    _iosDolby?.native.cancelOpening();
    _openScope.cancel();
    // A remembered server subtitle can still be blocking the opening queue.
    _cancelSubtitleSelection();
    final work = _openScope = _PlaybackScope();
    resetCaptions();
    importedCaptions.clear();
    _syncSources.clear();
    final generation = ++_generation;
    return _queueOpen(
      generation,
      () => _openMobile(work, generation, audioChoice: audioChoice, play: play),
    );
  }

  Future<void> _openMobile(
    _PlaybackScope scope,
    int generation, {
    required String? audioChoice,
    required bool play,
  }) async {
    bool current() => _isCurrentOpen(generation);
    // Another open can replace the retry parameters at the first await.
    final request = _mobileRequest;
    final timing = _timing;
    try {
      timing.enter(PlaybackPhase.retire);
      await _retireMobileRoute(opening: true, audioChoice: audioChoice);
      if (!current()) return;
      final api = app.api(server);
      final candidate = request.sourceId ?? requestedSource;
      final selectedId = candidate?.isEmpty == true ? null : candidate;
      if (app.reports != null &&
          (selectedId != null || item.sources.length == 1)) {
        _diagnostic.requestedSource(
          _findPlaybackSource(item.sources, selectedId),
        );
      }
      timing.enter(PlaybackPhase.quality);
      final maxBitrate = request.usePreset
          ? await _allowedPresetBitrate(api, scope, current)
          : request.bitrate;
      scope.check();
      if (!current()) return;
      if (bitrate != maxBitrate) {
        bitrate = maxBitrate;
        _notifyPlaybackChanged();
        if (!current()) return;
      }
      _diagnostic.requestedTranscode = maxBitrate != null;
      _diagnostic.requestedBitrate = maxBitrate;
      timing.enter(PlaybackPhase.negotiation);
      final result = await scope.playbackInfo(
        maxBitrate,
        _diagnostic,
        (work) => _requestMobilePlaybackInfo(api, work, selectedId, maxBitrate),
      );
      if (!current()) {
        await _discardPlaybackInfo(
          api,
          string(result['PlaySessionId']),
          maxBitrate != null,
        );
        return;
      }
      scope.check();
      timing.enter(PlaybackPhase.source);
      final media = await _bindMobileSource(
        api,
        result,
        selectedId,
        maxBitrate,
      );
      if (!current()) return;
      final resume = request.position ?? _initialPosition(media.source);
      if (await _tryExternalPlayback(api, media, resume, generation)) {
        return;
      }
      if (!current()) return;
      final url = await _prepareMobileMedia(
        scope,
        generation,
        media,
        audioChoice,
      );
      if (url == null || !current()) return;
      _mobileOpened = true;
      final initial = request.position == null;
      final native =
          audioChoice == null &&
          (await _tryIosDolby(
                scope,
                generation,
                url,
                resume,
                play: play,
                initial: initial,
              ) ||
              await _tryAndroidDolby(
                scope,
                generation,
                url,
                resume,
                play: play,
                initial: initial,
              ));
      if (!current()) return;
      if (!native) {
        await _activateTvMpv(scope, media.source);
        if (!current()) return;
        _listenForDecoderFailures(generation, url);
        await _openMedia(
          url,
          resume,
          play: play,
          initial: initial,
          work: scope,
        );
      }
      await _restoreOpenTiming(current);
      if (!current()) return;
      ready = true;
      loading = false;
      _audioPending = audioChoice == null && _iosDolby == null;
      _subtitlePending = true;
      timing.enter(PlaybackPhase.tracks);
      await applyTrackPreferences();
      if (!current()) return;
      await _subtitleVisibility.sync();
      if (!current()) return;
      timing.enter(PlaybackPhase.playback);
      _reportStarted();
      _notifyPlaybackChanged();
    } catch (e, stack) {
      if (current() && !scope.cancelled) {
        _diagnostic.stack = stack;
        _cacheSpeedMonitor.reset();
        error = _originalRelay?.strmError ?? e;
        _startLog?.dispose(failed: true);
        loading = false;
        _notifyPlaybackChanged();
      }
    }
  }

  Future<void> _retireMobileRoute({
    bool opening = false,
    String? audioChoice,
  }) async {
    await _decoderLogs?.cancel();
    _decoderLogs = null;
    _errorTimer?.cancel();
    _reporter?.pauseTimer();
    await _tvBuffer?.retire();
    _cacheSpeedMonitor.reset();
    final previous = reportBody();
    final started = ready, encoded = transcode;
    _originalRelay?.close();
    _originalRelay = null;
    _dolby = null;
    _mobileAudioChoice = audioChoice;
    transcode = false;
    playSessionId = null;
    _cancelSubtitleSelection();
    _tvPendingSubtitle = null;
    selectedServerSubtitle = null;
    serverSubtitleIndices.clear();
    loading = opening;
    _leavePlayback();
    error = null;
    if (opening && _sameAccount) _notifyPlaybackChanged();
    try {
      if (_mobileOpened || started || encoded) {
        _mobileOpened = false;
        await _stopAndFinishReport(previous, encoded);
      }
    } finally {
      if (_androidDolby != null || _iosDolby != null) {
        final rate = player.state.rate;
        await _releaseIosDolby();
        await _releaseAndroidDolby();
        if (!closed && _defaultPlayer.state.rate != rate) {
          await _defaultPlayer.setRate(rate);
        }
        if (!closed) _notifyPlaybackChanged();
      }
    }
  }

  Future<Json> _requestMobilePlaybackInfo(
    MediaApi api,
    RequestScope scope,
    String? selectedId,
    int? maxBitrate,
  ) async {
    final options = <String, dynamic>{
      ...playbackQualityOptions(maxBitrate),
      'UserId': server.userId,
      'MediaSourceId': ?selectedId,
      if (maxBitrate != null)
        'AudioStreamIndex': ?_preferredAudioIndex(
          _findPlaybackSource(item.sources, selectedId),
        ),
      'SubtitleStreamIndex': -1,
    };
    final response = await api.post(
      '/Items/${Uri.encodeComponent(item.id)}/PlaybackInfo',
      params: server.protocol == 'emby' ? options : const {},
      body: {
        ...options,
        'DeviceProfile': {
          'Name': 'Jellume mpv Mobile',
          'MaxStreamingBitrate': options['MaxStreamingBitrate'],
          'MaxStaticBitrate': 2147483647,
          'DirectPlayProfiles': originalPlayProfiles,
          'TranscodingProfiles': [
            if (maxBitrate != null)
              {
                'Container': 'ts',
                'Type': 'Video',
                'VideoCodec': 'h264',
                'AudioCodec': 'aac,mp3',
                'Protocol': 'hls',
                'Context': 'Streaming',
                'MaxAudioChannels': '6',
              },
          ],
          'SubtitleProfiles': mobileSubtitleProfiles(
            directPlay: maxBitrate == null,
          ),
        },
      },
      scope: scope,
    );
    final result = object(response);
    if (scope.cancelled) {
      await _discardPlaybackInfo(
        api,
        string(result['PlaySessionId']),
        maxBitrate != null,
      );
      throw const Cancelled();
    }
    return result;
  }

  Future<({Json source, Uri uri})> _bindMobileSource(
    MediaApi api,
    Json result,
    String? selectedId,
    int? maxBitrate,
  ) async {
    final candidates = objects(result['MediaSources']);
    final selected = _findPlaybackSource(candidates, selectedId);
    if (app.reports != null || _startLog != null) {
      _diagnostic.negotiationResponse(result, selectedId);
    }
    final sessionId = string(result['PlaySessionId']);
    final encoded = maxBitrate != null;
    if (selected == null ||
        (encoded &&
            (selected['SupportsTranscoding'] != true ||
                sessionId.trim().isEmpty ||
                string(selected['TranscodingUrl']).isEmpty))) {
      await _discardPlaybackInfo(api, sessionId, encoded);
      if (selected == null) throw const FormatException('服务器没有返回可用的媒体版本');
      throw const FormatException('服务器无法提供所选码率，请检查转码权限');
    }
    // Retain the encoder ID for cleanup even if resolving its URL fails.
    source = selected;
    _diagnostic.backend = PlaybackBackend.mpv;
    playSessionId = sessionId;
    transcode = encoded;
    final uri = encoded
        ? api.resolveMedia(string(selected['TranscodingUrl']))
        : originalPlaybackUri(api, item.id, selected, sessionId);
    return (source: selected, uri: uri);
  }

  Future<Uri?> _prepareMobileMedia(
    RequestScope scope,
    int generation,
    ({Json source, Uri uri}) media,
    String? audioChoice,
  ) async {
    bool current() => _isCurrentOpen(generation);
    final selected = media.source;
    final timing = _timing..enter(PlaybackPhase.playerSetup);
    await player.setVolume(100);
    if (!current()) return null;
    timing.enter(PlaybackPhase.cache);
    if (!await _configureCache(generation)) return null;
    if (_tvBuffer case final buffer?) {
      final enabled = _tvOriginal(selected);
      _diagnostic.initialPrebuffer = enabled;
      int? seconds;
      if (enabled) {
        final fields = (_probe?._environment ?? _tvEnvironment)?.fields;
        seconds = AndroidTvBuffer.aheadSeconds(
          selected,
          _cacheLease!.plan,
          fields ?? const {},
        );
      }
      await buffer.configure(seconds);
      if (!current()) return null;
    }
    timing.enter(PlaybackPhase.subtitles);
    await _subtitleVisibility.prepare();
    if (!current()) return null;
    if (!_tvOriginal(selected)) _cacheSpeedMonitor.start();
    // Pin the track before loadfile. If mpv already ended the previous
    // item after the decoder failure, setting aid on that item is too late.
    if (audioChoice != null) {
      await player.setAudioTrack(AudioTrack(audioChoice, null, null));
      if (!current()) return null;
    }
    if (_tvOriginal(selected) || _tvSurface != null) {
      timing.enter(PlaybackPhase.surface);
      final plan = transcode || _tvSurface == null
          ? null
          : tvSurfacePlan(selected, androidTvDisplay!);
      _diagnostic.surfaceRequested = plan != null;
      await _tvSurface?.prepare(
        plan,
        scope,
        deferOutput: audioChoice == null && _androidDolbyCandidate(selected),
      );
      if (!current()) return null;
    }
    final dolby =
        androidTvDisplay != null &&
            app.supportsDirectMediaCodec &&
            app.flag('preferHwDecode') &&
            canProbeProfile7(selected, transcode: transcode)
        ? MatroskaDolbyVision()
        : null;
    final url = await _serveMedia(media.uri, selected, dolbyVision: dolby);
    if (!current()) return null;
    if (dolby != null) {
      _dolby = (stream: dolby, url: url);
      dolby.onInvalid = (mode) {
        if (dolby.mode == mode && current()) {
          unawaited(
            _changeDolbyVision(
              generation,
              dolby,
              dolby.next ?? DolbyVisionMode.original,
              manual: false,
            ),
          );
        }
      };
    }
    final backend = player.platform;
    if (backend is NativePlayer) {
      timing.enter(PlaybackPhase.decoder);
      await _configureMobileDecoder(backend, current, audioChoice);
    }
    return url;
  }

  Future<void> _activateTvMpv(RequestScope scope, Json media) async {
    if (!_tvOriginal(media)) return;
    await _tvSurface?.activate(scope);
    scope.check();
    final output = _video?.player;
    if (_tvSurface?.active != true && output is AndroidTvVideoOutput) {
      final size = tvVideoSize(media, androidTvDisplay!);
      if (size != null) await output.prepareTexture(size);
    }
  }

  Future<void> _configureMobileDecoder(
    NativePlayer backend,
    bool Function() current,
    String? audioChoice,
  ) async {
    // Read the effective platform policy after media_kit has applied its
    // device checks, including Android's emulator override.
    _originalHwdec ??= await backend.getProperty('hwdec');
    if (!current()) return;
    _diagnostic.decoder =
        _mobileHardwareEnabled && !(_softwareRetry && audioChoice != null)
        ? DecoderMode.hardwareRequested
        : DecoderMode.software;
    if ((app.reports != null || _startLog != null) &&
        !_observingDecoder &&
        _mobileHardwareEnabled) {
      try {
        await backend.observeProperty('hwdec-current', (mode) async {
          if (closed ||
              !_mobileOpened ||
              _diagnostic.backend != PlaybackBackend.mpv) {
            return;
          }
          _diagnostic.observeDecoder(mode);
        });
        _observingDecoder = true;
      } catch (_) {
        // The requested policy is still useful on older native backends.
      }
      if (!current()) return;
    }
    // A TrueHD recovery is still the same playback attempt.
    if (_softwareRetry && audioChoice == null) {
      await backend.setProperty('hwdec', _originalHwdec!);
      if (!current()) return;
      await backend.setProperty('vid', 'auto');
      _softwareRetry = false;
      if (!current()) return;
    }
    if (_mobileHardwareEnabled) {
      await backend.setProperty(mobileSoftwareFallbackOption, 'yes');
      if (!current()) return;
    }
    // Restore media_kit's default when switching back to server HLS.
    await backend.setProperty(
      'network-timeout',
      transcode ? '5' : '${MediaRelay.playerTimeoutSeconds}',
    );
  }

  Future<int?> _allowedPresetBitrate(
    MediaApi api,
    RequestScope scope,
    bool Function() current,
  ) async {
    if (item.data['MediaType'] == 'Audio') return null;
    // Keep the same network choice for retries and version changes.
    final preset = await (_presetBitrate ??= defaultPlaybackBitrate(
      app.settings,
    ));
    scope.check();
    if (preset == null || !current()) return null;
    try {
      final allowed = await api
          .allowsVideoTranscoding(scope)
          .timeout(const Duration(seconds: 4));
      if (current() && app.reports != null) {
        _diagnostic.bitratePreset(preset, allowed: allowed);
      }
      return allowed ? preset : null;
    } catch (error) {
      scope.check();
      if (current() && app.reports != null) {
        _diagnostic.bitratePreset(preset, error: error);
      }
      return null;
    }
  }

  bool get _mobileHardwareEnabled =>
      _originalHwdec != null &&
      _originalHwdec!.isNotEmpty &&
      _originalHwdec != 'no';

  void _listenForDecoderFailures(int generation, Uri url) {
    _decoderLogs = player.stream.log.listen((event) {
      if (!_isCurrentOpen(generation)) return;
      if (app.reports != null) _diagnostic.observeLog(event);
      // media_kit forwards cplayer errors, but omits the fatal level from
      // its error stream. Apply the same grace period to terminal formats.
      if (event.level == 'fatal' && isUnplayableMedia(event)) {
        _onDecoderError('mpv: no playable stream');
        return;
      }
      final outputFailure =
          (app.reports != null || _tvSurface?.active == true) &&
          isVideoOutputFailure(event);
      if ((isVideoDecoderError(event) || outputFailure) &&
          (_mobileHardwareEnabled || app.reports != null) &&
          item.data['MediaType'] != 'Audio') {
        _diagnostic.videoFailure = true;
        _diagnostic.outputFailure |= outputFailure;
        _probe?.playerError();
        if (_videoRecoveryTimer?.isActive == true) return;
        // Give libmpv's in-place software fallback priority. Serialize a
        // terminal retry with stop, audio recovery and source changes.
        _videoRecoveryTimer = Timer(const Duration(milliseconds: 400), () {
          if (!_isCurrentOpen(generation)) return;
          _opening = _opening.then((_) => _recoverVideo(generation, url));
        });
      }
      // A corrupt individual packet or a transient audio-device error does
      // not establish that the selected audio decoder failed to initialize.
      final decoderFailed =
          (event.level == 'error' || event.level == 'fatal') &&
          event.prefix == 'ad' &&
          event.text.contains('Failed to initialize a decoder for codec');
      if (!decoderFailed && !isAudioOutputFailure(event)) return;
      final trueHd =
          decoderFailed &&
          _usesSourceTracks &&
          event.text.contains("codec 'truehd'");
      if (trueHd || app.reports != null) {
        _probe?.playerError();
        unawaited(_checkAudioFailure(generation, _audioChoiceRevision, trueHd));
      }
    });
  }

  Future<void> _changeDolbyVision(
    int generation,
    MatroskaDolbyVision stream,
    DolbyVisionMode mode, {
    required bool manual,
  }) {
    final revision = stream.revision;
    return _opening = _opening.then((_) async {
      final source = _dolby;
      if (!_isCurrentOpen(generation) ||
          source == null ||
          source.stream != stream ||
          stream.revision != revision ||
          !stream.supported) {
        return;
      }
      await _recoverVideo(
        generation,
        source.url,
        requested: (mode: mode, manual: manual),
      );
    });
  }

  Future<void> _recoverVideo(
    int generation,
    Uri url, {
    ({DolbyVisionMode mode, bool manual})? requested,
    DolbyFailure? fromAndroid,
  }) async {
    bool current() => ready && _isCurrentOpen(generation);
    final native = _defaultPlayer.platform;
    if (!current() ||
        native is! NativePlayer ||
        (player.state.completed && (requested == null || requested.manual)) ||
        _originalRelay?.upstreamFailure != null) {
      return;
    }
    try {
      final surface = _tvSurface;
      if (surface != null && surface.active && !surface.attached) return;
      if (fromAndroid == null && requested == null) {
        final idle = await native.getProperty('idle-active') == 'yes';
        if (!current()) return;
        final vid = await native.getProperty('vid');
        if (!current()) return;
        // mpv may have recovered internally. Never reload solely for a log.
        if (!idle && vid != 'no') {
          await _observeVideoFallback(native, current);
          return;
        }
      }
      final dolby = _dolby?.stream;
      final retry = fromAndroid != null
          ? VideoRetry.media3
          : VideoRetry.choose(
              hardwareEnabled: _mobileHardwareEnabled,
              triedSoftware: _softwareRetry,
              directSurface: surface?.active == true,
              outputFailure: _diagnostic.outputFailure,
              next: dolby?.next,
              requested: requested,
            );
      if (retry == null) {
        // A rejected software track can leave audio playing indefinitely.
        // Position changes from audio must not dismiss this terminal error.
        error = const FormatException('视频解码或媒体连接失败，请重试或更换媒体版本');
        _errorTimer?.cancel();
        return;
      }
      if (_syncWrite != null) {
        await _syncWrite;
        if (!current()) return;
      }
      // Finish identifying a submitted file before mpv discards its ID.
      if (_subtitleAdd != null) {
        await _subtitleAdd;
        if (!current()) return;
      }
      final state = player.state;
      final checkpoint = lastPosition;
      final audioRevision = _audioChoiceRevision;
      final subtitleRevision = _subtitleWriteRevision;
      bool subtitleCurrent() =>
          current() && subtitleRevision == _subtitleWriteRevision;
      final cached = _syncSources[state.track.subtitle.id];
      _beginVideoRetry(retry);
      _timing.enter(PlaybackPhase.recovery);
      if (captions == null) cancelSync();
      if (retry == VideoRetry.software) {
        _softwareRetry = true;
        _diagnostic.decoder = DecoderMode.software;
        await native.setProperty('hwdec', 'no');
        if (!current()) return;
      }
      // mpv marks a rejected track as unusable until the file is reloaded.
      _timing.retirePlayer();
      _probe?.resetDecoder();
      await player.stop();
      if (!current()) return;
      final hadDolby = _androidDolby != null;
      if (hadDolby) {
        await _releaseAndroidDolby();
        if (!current()) return;
        if (fromAndroid != null) _resumeMpv(fromAndroid);
        _notifyPlaybackChanged();
        if (!current()) return;
      }
      // Only the active file survives a reload. All mpv track IDs are local
      // to the previous load, including IDs for corrected subtitles.
      serverSubtitleIndices.clear();
      _syncSources.clear();
      if (subtitleCurrent()) selectedServerSubtitle = null;
      if (retry.dolby case final change?) {
        dolby!.select(change);
        await _originalRelay?.syncDolbyVision();
        if (!current()) return;
        error = null;
      } else if (retry == VideoRetry.texture) {
        await surface!.useTexture(TextureReason.decoderRetry);
        if (!current()) return;
      }
      var opened = false;
      if (retry.dolby != null &&
          retry.dolby != DolbyVisionMode.hdr10 &&
          _androidDolbyCandidate(source!)) {
        await _decoderLogs?.cancel();
        _decoderLogs = null;
        if (!current()) return;
        await surface?.reserveForDolby();
        if (!current()) return;
        opened = await _tryAndroidDolby(
          _openScope,
          generation,
          url,
          checkpoint,
          play: state.playing,
          initial: false,
          allowProfileConversion: false,
        );
        if (!current()) return;
      }
      // Reuse the existing relay or HLS session. The server must not see a
      // second negotiation, a bitrate change or duplicate start reports.
      if (!opened) {
        _diagnostic.backend = PlaybackBackend.mpv;
        if (_decoderLogs == null) _listenForDecoderFailures(generation, url);
        await _activateTvMpv(_openScope, source!);
        if (!current()) return;
        await native.setProperty('vid', 'auto');
        if (!current()) return;
        await _tvBuffer?.restart();
        if (!current()) return;
        _timing.openingPlayer();
      }
      await reopenVideo(
        player,
        _playbackMedia(url, checkpoint),
        state,
        current: current,
        alreadyOpened: opened,
        audioCurrent: () => audioRevision == _audioChoiceRevision,
        subtitleCurrent: subtitleCurrent,
        subtitleFile: cached?.activeFile,
        setSubtitle: cached == null
            ? (track) => _applySubtitleTrack(track, current: subtitleCurrent)
            : (track) => _reattachSubtitle(track, cached, subtitleCurrent),
      );
      if (!current()) return;
      if (!opened) _timing.openedPlayer();
      await _restoreSubtitleDelay();
      if (!current()) return;
      await _subtitleVisibility.sync();
      if (current()) _timing.enter(PlaybackPhase.playback);
    } catch (_, stack) {
      if (current()) {
        _diagnostic.stack = stack;
        error = const _DecoderFailure();
      }
    } finally {
      if (current() &&
          (_diagnostic.recovering ||
              _diagnostic.hasFallback ||
              error != null)) {
        _diagnostic.recovering = false;
        _probe?.health?.recovery(_timing.now, false);
        _notifyPlaybackChanged();
      }
    }
  }

  Future<void> _observeVideoFallback(
    NativePlayer native,
    bool Function() current,
  ) async {
    _diagnostic.outputFailure = false;
    if (app.reports == null || !_mobileHardwareEnabled || _softwareRetry) {
      return;
    }
    final mode = await native
        .getProperty('hwdec-current')
        .catchError((Object _) => '');
    if (current() && mode == 'no' && (player.state.width ?? 0) > 0) {
      _diagnostic.observeDecoder(mode, fallback: true);
    }
  }

  void _beginVideoRetry(VideoRetry retry) {
    _diagnostic.recovering = true;
    if (_originalRelay case final relay? when app.reports != null) {
      _diagnostic.observeRelay(relay);
    }
    _probe?.health?.recovery(_timing.now, true);
    if (retry == VideoRetry.texture) {
      _diagnostic.textureRetries++;
      _diagnostic.recordFallback(PlaybackRecovery.texture);
    }
    _diagnostic.outputFailure = false;
    _videoRecoveryTimer?.cancel();
    _errorTimer?.cancel();
    _recordDiagnostic(retry.log);
    if (retry.fallback case final fallback?) {
      if (retry.dolby != null) _diagnostic.videoFailure = true;
      _diagnostic.recordFallback(fallback);
    }
  }

  Future<void> _checkAudioFailure(
    int generation,
    int revision,
    bool trueHd,
  ) async {
    bool current() =>
        !closed &&
        ready &&
        generation == _generation &&
        revision == _audioChoiceRevision;
    try {
      await _opening;
      if (!current()) return;
      final choice = _mobileAudioChoice ?? player.state.track.audio.id;
      final recovery = trueHd
          ? TrueHdRecovery.forTrack(
              source!,
              choice,
              explicit:
                  _mobileAudioChoice != null && _mobileAudioChoice != 'auto',
            )
          : null;
      if (recovery == null) {
        if (app.reports == null || _mobileAudioChoice == 'no') return;
        // mpv can choose a different decoder. Check PCM output after it has
        // settled, even when the video clock is still advancing normally.
        await Future<void>.delayed(const Duration(milliseconds: 400));
        if (!current() || player.state.completed) return;
      }
      final native = player.platform;
      if (native is! NativePlayer) return;
      final output = await native
          .getProperty('audio-out-params/samplerate')
          .catchError((Object _) => 'unknown');
      if (output.isNotEmpty || !current()) return;
      if (recovery == null) {
        _diagnostic.missingAudio = true;
        _captureFailure();
        _notifyPlaybackChanged();
        return;
      }
      _audioChoiceRevision++;
      _diagnostic.audioFailure = true;
      if (recovery.alternateTrack == null) {
        throw const FormatException('当前设备无法解码所选 TrueHD 音轨，请更换音轨或手动选择固定码率');
      }
      if (_originalRelay case final relay?) _diagnostic.observeRelay(relay);
      _diagnostic.recordFallback(
        PlaybackRecovery.alternateAudio,
        source: source,
        audioTrackId: choice,
      );
      await _scheduleMobileOpen(
        null,
        string(source!['Id']),
        lastPosition,
        audioChoice: recovery.alternateTrack,
        play: player.state.playing,
      );
    } catch (failure, stack) {
      if (!closed && generation == _generation) {
        _diagnostic.stack = stack;
        error = failure;
        _notifyPlaybackChanged();
      }
    }
  }

  Future<bool> _configureCache(int generation) async {
    final current = _cacheLease;
    final reusable =
        current != null &&
        (!current.plan.onDisk ||
            (current.directory != null && await current.directory!.exists()));
    if (!_isCurrentOpen(generation)) return false;
    PlayerCacheLease lease;
    if (reusable) {
      lease = current;
    } else {
      final prepared = await _cacheStorage.prepare(
        forwardMB: _forwardCacheMB,
        backMB: _backCacheMB,
      );
      if (!_isCurrentOpen(generation)) {
        await prepared.release();
        return false;
      }
      _cacheLease = prepared;
      if (current != null) await current.release();
      lease = prepared;
    }
    await applyPlayerCachePlan(player, lease.plan);
    return _isCurrentOpen(generation);
  }

  /// When enabled, gives the external player first choice of Dolby Vision
  /// originals. If launch fails, the caller tries native playback or mpv.
  Future<bool> _tryExternalPlayback(
    MediaApi api,
    ({Json source, Uri uri}) media,
    Duration resume,
    int generation,
  ) async {
    if (!externalPlayerSupported ||
        !app.flag(externalPlayerSetting) ||
        transcode ||
        item.data['MediaType'] == 'Audio' ||
        !isDolbyVisionSource(media.source)) {
      return false;
    }
    bool current() => _isCurrentOpen(generation);
    final subtitles = externalSubtitles(
      api.serverSubtitles(
        item.id,
        media.source,
        rule: app.text('externalSubtitleRule'),
        itemPath: string(item.data['Path']),
      ),
      preferredLanguage: app.text('preferredSubtitleLanguage'),
    );
    final selectedSubtitle = subtitles
        .where((subtitle) => subtitle.enabled)
        .firstOrNull;
    Json body(Duration position, {required bool paused}) => {
      'ItemId': item.id,
      'MediaSourceId': media.source['Id'],
      'PlaySessionId': playSessionId,
      'PositionTicks': position.inMicroseconds * 10,
      'IsPaused': paused,
      'CanSeek': true,
      'PlayMethod': 'DirectPlay',
      'AudioStreamIndex': null,
      'SubtitleStreamIndex': selectedSubtitle?.streamIndex ?? -1,
    };
    lastPosition = resume;
    _reporter = PlaybackReporter(api, recovery: ProgressRecovery(app))
      ..start(() => body(resume, paused: false));
    // No periodic progress while another app owns playback; the returned
    // position is reported once, on close.
    _reporter?.pauseTimer();
    _startTrakt();
    final ExternalPlaybackResult result;
    try {
      result = await launchExternalPlayer(
        uri: media.uri,
        title: item.localizedDisplayTitle(strings),
        resume: resume,
        headers: api.resourceHeaders(media.uri),
        subtitles: subtitles,
      );
    } on ExternalPlayerUnavailable {
      await _finishReport(body(resume, paused: true), false);
      if (current()) {
        externalPlayerNotice = '未找到外部播放器，已改用内置播放器';
        externalPlayerNoticeRevision++;
        _notifyPlaybackChanged();
      }
      return false;
    } catch (_) {
      await _finishReport(body(resume, paused: true), false);
      if (current()) {
        externalPlayerNotice = '外部播放器打开失败，已改用内置播放器';
        externalPlayerNoticeRevision++;
        _notifyPlaybackChanged();
      }
      return false;
    }
    final sourceTicks = number(media.source['RunTimeTicks']).toInt();
    final duration =
        result.duration ??
        (sourceTicks > 0
            ? Duration(microseconds: sourceTicks ~/ 10)
            : item.duration);
    final position = result.position;
    if (position != null) {
      lastPosition = duration > Duration.zero && position > duration
          ? duration
          : position;
      hasValidPosition = true;
      _lastDuration = duration;
      _retiredHistory = (
        position: lastPosition,
        duration: duration,
        completed: result.completed,
      );
      _trakt?.update(lastPosition, duration, playing: false);
    }
    await _finishReport(body(position ?? resume, paused: true), false);
    if (!current()) return true;
    loading = false;
    externalPlaybackFinished = true;
    _notifyPlaybackChanged();
    return true;
  }
}
