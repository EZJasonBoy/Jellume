part of 'session.dart';

extension _MobilePlayback on PlaybackSession {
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
    _mobileScope.cancel();
    // A remembered server subtitle can still be blocking the opening queue.
    _cancelSubtitleSelection();
    final work = _mobileScope = RequestScope();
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
    RequestScope scope,
    int generation, {
    required String? audioChoice,
    required bool play,
  }) async {
    bool current() => _isCurrentOpen(generation);
    // Another open can replace the retry parameters at the first await.
    final request = _mobileRequest;
    try {
      await _retireMobileRoute(opening: true, audioChoice: audioChoice);
      if (!current()) return;
      final api = app.api(server);
      final candidate = request.sourceId ?? requestedSource;
      final selectedId = candidate?.isEmpty == true ? null : candidate;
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
      final result = object(
        await _requestMobilePlaybackInfo(api, scope, selectedId, maxBitrate),
      );
      if (!current()) {
        await _discardPlaybackInfo(
          string(result['PlaySessionId']),
          maxBitrate != null,
        );
        return;
      }
      scope.check();
      final media = _bindMobileSource(api, result, selectedId, maxBitrate);
      final resume = request.position ?? _initialPosition(media.source);
      final url = await _prepareMobileMedia(
        scope,
        generation,
        media,
        audioChoice,
      );
      if (url == null || !current()) return;
      _listenForDecoderFailures(generation, url);
      _mobileOpened = true;
      await _openMedia(
        url,
        resume,
        play: play,
        initial: request.position == null,
        work: scope,
      );
      await _restoreOpenTiming(current);
      if (!current()) return;
      ready = true;
      loading = false;
      _audioPending = audioChoice == null;
      _subtitlePending = true;
      await applyTrackPreferences();
      if (!current()) return;
      await _subtitleVisibility.sync();
      if (!current()) return;
      _reportStarted();
      _notifyPlaybackChanged();
    } catch (e, stack) {
      if (current() && !scope.cancelled) {
        _diagnostic.stack = stack;
        _cacheSpeedMonitor.reset();
        error = _originalRelay?.strmError ?? e;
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
    selectedServerSubtitle = null;
    serverSubtitleIndices.clear();
    loading = opening;
    error = null;
    ready = false;
    if (opening && _sameAccount) _notifyPlaybackChanged();
    if (_mobileOpened || started || encoded) {
      _mobileOpened = false;
      await _stopAndFinishReport(previous, encoded);
    }
  }

  Future<Object?> _requestMobilePlaybackInfo(
    MediaApi api,
    RequestScope scope,
    String? selectedId,
    int? maxBitrate,
  ) {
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
    return api.post(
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
  }

  ({Json source, Uri uri}) _bindMobileSource(
    MediaApi api,
    Json result,
    String? selectedId,
    int? maxBitrate,
  ) {
    final selected = _findPlaybackSource(
      objects(result['MediaSources']),
      selectedId,
    );
    if (selected == null) throw const FormatException('服务器没有返回可用的媒体版本');
    final sessionId = string(result['PlaySessionId']);
    final encoded = maxBitrate != null;
    if (encoded &&
        (selected['SupportsTranscoding'] != true ||
            sessionId.isEmpty ||
            string(selected['TranscodingUrl']).isEmpty)) {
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
    await player.setVolume(100);
    if (!current()) return null;
    if (!await _configureCache(generation)) return null;
    await _subtitleVisibility.prepare();
    if (!current()) return null;
    _cacheSpeedMonitor.start();
    // Pin the track before loadfile. If mpv already ended the previous
    // item after the decoder failure, setting aid on that item is too late.
    if (audioChoice != null) {
      await player.setAudioTrack(AudioTrack(audioChoice, null, null));
      if (!current()) return null;
    }
    if (_tvSurface case final surface?) {
      await surface.prepare(
        transcode ? null : tvSurfacePlan(selected, androidTvDisplay!),
        scope,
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
      await _configureMobileDecoder(backend, current, audioChoice);
    }
    return url;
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
    if (app.reports != null && !_observingDecoder && _mobileHardwareEnabled) {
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
      return allowed ? preset : null;
    } catch (_) {
      scope.check();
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
      final outputFailure =
          (app.reports != null || _tvSurface?.active == true) &&
          isVideoOutputFailure(event);
      if ((isVideoDecoderError(event) || outputFailure) &&
          (_mobileHardwareEnabled || app.reports != null) &&
          item.data['MediaType'] != 'Audio') {
        _diagnostic.videoFailure = true;
        _diagnostic.outputFailure |= outputFailure;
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
      if ((event.level != 'error' && event.level != 'fatal') ||
          event.prefix != 'ad' ||
          !event.text.contains('Failed to initialize a decoder for codec')) {
        return;
      }
      final trueHd = _usesSourceTracks && event.text.contains("codec 'truehd'");
      if (trueHd || app.reports != null) {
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
  }) async {
    bool current() => ready && _isCurrentOpen(generation);
    final native = player.platform;
    if (!current() ||
        native is! NativePlayer ||
        (player.state.completed && (requested == null || requested.manual)) ||
        _originalRelay?.upstreamFailure != null) {
      return;
    }
    try {
      final surface = _tvSurface;
      if (surface != null && surface.active && !surface.attached) return;
      final idle = await native.getProperty('idle-active') == 'yes';
      if (!current()) return;
      final vid = await native.getProperty('vid');
      if (!current()) return;
      // A selected video is still running, including when mpv recovered
      // internally. Never reload solely because of an error log.
      if (requested == null && !idle && vid != 'no') {
        await _observeVideoFallback(native, current);
        return;
      }
      final dolby = _dolby?.stream;
      final retry = VideoRetry.choose(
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
      final state = player.state;
      final checkpoint = lastPosition;
      _beginVideoRetry(retry);
      if (retry == VideoRetry.software) {
        _softwareRetry = true;
        _diagnostic.decoder = DecoderMode.software;
        await native.setProperty('hwdec', 'no');
        if (!current()) return;
      }
      // mpv marks a rejected track as unusable until the file is reloaded.
      await player.stop();
      if (!current()) return;
      if (retry.dolby case final change?) {
        dolby!.select(change);
        error = null;
      } else if (retry == VideoRetry.texture) {
        await surface!.useTexture();
        if (!current()) return;
      }
      await native.setProperty('vid', 'auto');
      if (!current()) return;
      // Reuse the existing relay or HLS session. The server must not see a
      // second negotiation, a bitrate change or duplicate start reports.
      final cached = _syncSources[state.track.subtitle.id];
      await reopenVideo(
        player,
        _playbackMedia(url, checkpoint),
        state,
        current: current,
        subtitleFile: cached?.correction?.$2 ?? cached?.file,
      );
      if (!current()) return;
      await _restoreSubtitleDelay();
      if (!current()) return;
      await _subtitleVisibility.sync();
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
    _diagnostic.outputFailure = false;
    _videoRecoveryTimer?.cancel();
    _errorTimer?.cancel();
    if (diagnostics.length >= 20) diagnostics.removeAt(0);
    diagnostics.add(retry.log);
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
        _notifyPlaybackChanged();
        return;
      }
      _audioChoiceRevision++;
      _diagnostic.audioFailure = true;
      if (recovery.alternateTrack == null) {
        throw const FormatException('当前设备无法解码所选 TrueHD 音轨，请更换音轨或手动选择固定码率');
      }
      _diagnostic.recordFallback(PlaybackRecovery.alternateAudio);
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
}

@visibleForTesting
final class VideoRetry {
  const VideoRetry._(this.log, {this.dolby, this.fallback});
  final String log;
  final DolbyVisionMode? dolby;
  final PlaybackRecovery? fallback;

  static const texture = VideoRetry._('mpv video retry with texture');
  static const software = VideoRetry._(
    'mpv video retry hwdec=no',
    fallback: PlaybackRecovery.software,
  );

  static VideoRetry? choose({
    required bool hardwareEnabled,
    required bool triedSoftware,
    required bool directSurface,
    required bool outputFailure,
    DolbyVisionMode? next,
    ({DolbyVisionMode mode, bool manual})? requested,
  }) {
    if (!hardwareEnabled || triedSoftware) return null;
    final mode = requested?.mode ?? (outputFailure ? null : next);
    if (mode == null) {
      // mediacodec_embed cannot present software frames. Give the texture
      // output a chance with hardware before switching to software.
      if (directSurface) return texture;
      return outputFailure ? null : software;
    }
    final fallback = switch (mode) {
      DolbyVisionMode.original => null,
      DolbyVisionMode.profile81 => PlaybackRecovery.profile81,
      DolbyVisionMode.hdr10 => PlaybackRecovery.hdr10,
    };
    return VideoRetry._(
      'mpv local video retry ${mode.name}',
      dolby: mode,
      fallback: requested?.manual == true ? null : fallback,
    );
  }
}

@visibleForTesting
Future<void> reopenVideo(
  Player player,
  Media media,
  PlayerState previous, {
  required bool Function() current,
  File? subtitleFile,
}) async {
  if (!current()) return;
  await player.open(media, play: previous.playing);
  if (!current()) return;
  if (previous.rate != 1 && player.state.rate != previous.rate) {
    await player.setRate(previous.rate);
    if (!current()) return;
  }
  final audio = previous.track.audio;
  if (audio.id != 'auto') {
    await player.setAudioTrack(audio);
    if (!current()) return;
  }
  final sub = previous.track.subtitle;
  if (sub.id == 'auto') return;
  // mpv assigns new numeric IDs to external tracks on each load.
  final subtitle = subtitleFile == null
      ? sub
      : SubtitleTrack.uri(
          subtitleFile.uri.toString(),
          title: sub.title,
          language: sub.language,
        );
  if (subtitle.uri || subtitle.data) {
    // sub-add requires a loaded file.
    for (var i = 0; i < 50; i++) {
      if (player.state.tracks.video.any((t) => int.tryParse(t.id) != null)) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
      if (!current()) return;
    }
  }
  await player.setSubtitleTrack(subtitle);
}
