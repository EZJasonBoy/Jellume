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
    final work = _mobileScope = RequestScope();
    resetCaptions();
    importedCaptions.clear();
    _syncSources.clear();
    final generation = ++_generation;
    return _opening = _opening.then((_) async {
      if (_syncWrite != null) await _syncWrite;
      if (closed || generation != _generation) return;
      await _open(
        work,
        generation,
        maxBitrate,
        sourceId,
        position,
        audioChoice,
        play,
        usePreset,
      );
    });
  }

  Future<void> _open(
    RequestScope scope,
    int generation,
    int? requestedBitrate,
    String? sourceId,
    Duration? position,
    String? audioChoice,
    bool play,
    bool usePreset,
  ) async {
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
    _subtitleScope?.cancel();
    _subtitleGeneration++;
    selectedServerSubtitle = null;
    serverSubtitleIndices.clear();
    loading = true;
    error = null;
    ready = false;
    _notifyPlaybackChanged();
    final api = app.api(server);
    final candidate = sourceId ?? requestedSource;
    final selectedId = candidate == null || candidate.isEmpty
        ? null
        : candidate;
    try {
      if (_mobileOpened || started || encoded) {
        _mobileOpened = false;
        try {
          await player.stop();
        } finally {
          await _finishReport(previous, encoded);
        }
        if (closed || generation != _generation) return;
      }
      final maxBitrate = usePreset
          ? await _allowedPresetBitrate(api, scope)
          : requestedBitrate;
      scope.check();
      if (closed || generation != _generation) return;
      if (bitrate != maxBitrate) {
        bitrate = maxBitrate;
        _notifyPlaybackChanged();
      }
      final options = <String, dynamic>{
        ...playbackQualityOptions(maxBitrate),
        'UserId': server.userId,
        'MediaSourceId': ?selectedId,
        if (maxBitrate != null)
          'AudioStreamIndex': ?_preferredAudioIndex(
            item.sources
                .where((s) => selectedId == null || s['Id'] == selectedId)
                .firstOrNull,
          ),
        'SubtitleStreamIndex': -1,
      };
      final result = object(
        await api.post(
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
        ),
      );
      scope.check();
      if (closed || generation != _generation) return;
      final sources = objects(result['MediaSources']);
      final selected = sources
          .where((s) => selectedId == null || s['Id'] == selectedId)
          .firstOrNull;
      if (selected == null) throw const FormatException('服务器没有返回可用的媒体版本');
      if (maxBitrate != null &&
          (selected['SupportsTranscoding'] != true ||
              string(result['PlaySessionId']).isEmpty ||
              string(selected['TranscodingUrl']).isEmpty)) {
        throw const FormatException('服务器无法提供所选码率，请检查转码权限');
      }
      source = selected;
      _diagnostic.backend = PlaybackBackend.mpv;
      playSessionId = string(result['PlaySessionId']);
      transcode = maxBitrate != null;
      final mediaUri = transcode
          ? api.resolveMedia(string(selected['TranscodingUrl']))
          : originalPlaybackUri(api, item.id, selected, playSessionId!);
      final resume = position ?? _initialPosition(selected);
      await player.setVolume(100);
      if (closed || generation != _generation) return;
      if (!await _configureCache(generation)) return;
      await _subtitleVisibility.prepare();
      if (closed || generation != _generation) return;
      _cacheSpeedMonitor.start();
      // Pin the track before loadfile. If mpv already ended the previous
      // item after the decoder failure, setting aid on that item is too late.
      if (audioChoice != null) {
        await player.setAudioTrack(AudioTrack(audioChoice, null, null));
        if (closed || generation != _generation) return;
      }
      if (_tvSurface case final surface?) {
        await surface.prepare(
          transcode ? null : tvSurfacePlan(selected, androidTvDisplay!),
          scope,
        );
        if (closed || generation != _generation || !_sameAccount) return;
      }
      final dolby =
          androidTvDisplay != null &&
              app.supportsDirectMediaCodec &&
              app.flag('preferHwDecode') &&
              canProbeProfile7(selected, transcode: transcode)
          ? MatroskaDolbyVision()
          : null;
      final url = await _serveMedia(mediaUri, selected, dolbyVision: dolby);
      if (closed || generation != _generation) return;
      if (dolby != null) {
        _dolby = (stream: dolby, url: url);
        dolby.onInvalid = (mode) {
          if (dolby.mode == mode && generation == _generation && !closed) {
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
        // Read the effective platform policy after media_kit has applied its
        // device checks, including Android's emulator override.
        _originalHwdec ??= await backend.getProperty('hwdec');
        if (closed || generation != _generation) return;
        _diagnostic.decoder =
            _mobileHardwareEnabled && !(_softwareRetry && audioChoice != null)
            ? DecoderMode.hardwareRequested
            : DecoderMode.software;
        if (app.reports != null &&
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
          if (closed || generation != _generation) return;
        }
        // A TrueHD recovery is still the same playback attempt.
        if (_softwareRetry && audioChoice == null) {
          await backend.setProperty('hwdec', _originalHwdec!);
          if (closed || generation != _generation) return;
          await backend.setProperty('vid', 'auto');
          _softwareRetry = false;
          if (closed || generation != _generation) return;
        }
        if (_mobileHardwareEnabled) {
          await backend.setProperty(mobileSoftwareFallbackOption, 'yes');
          if (closed || generation != _generation) return;
        }
        // Restore media_kit's default when switching back to server HLS.
        await backend.setProperty(
          'network-timeout',
          transcode ? '5' : '${MediaRelay.playerTimeoutSeconds}',
        );
        if (closed || generation != _generation) return;
      }
      _listenForDecoderFailures(generation, url);
      _mobileOpened = true;
      await _openMedia(
        url,
        resume,
        play: play,
        initial: position == null,
        work: scope,
      );
      if (closed || generation != _generation) {
        return;
      }
      await _restoreRate();
      if (closed || generation != _generation) return;
      await _restoreSubtitleDelay();
      if (closed || generation != _generation) return;
      ready = true;
      loading = false;
      _audioPending = audioChoice == null;
      _subtitlePending = true;
      await applyTrackPreferences();
      if (closed || generation != _generation) return;
      await _subtitleVisibility.sync();
      if (closed || generation != _generation) return;
      _reportStarted();
      _notifyPlaybackChanged();
    } catch (e, stack) {
      if (!closed && !scope.cancelled && generation == _generation) {
        _diagnostic.stack = stack;
        _cacheSpeedMonitor.reset();
        error = _originalRelay?.strmError ?? e;
        loading = false;
        _notifyPlaybackChanged();
      }
    }
  }

  Future<int?> _allowedPresetBitrate(MediaApi api, RequestScope scope) async {
    if (item.data['MediaType'] == 'Audio') return null;
    // Keep the same network choice for retries and version changes.
    final preset = await (_presetBitrate ??= defaultPlaybackBitrate(
      app.settings,
    ));
    scope.check();
    if (preset == null) return null;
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
      if (closed || generation != _generation) return;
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
          if (closed || generation != _generation) return;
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
      if (!_sameAccount ||
          generation != _generation ||
          source == null ||
          source.stream != stream ||
          stream.revision != revision ||
          !stream.supported) {
        return;
      }
      await _recoverVideo(
        generation,
        source.url,
        requested: mode,
        manual: manual,
      );
    });
  }

  Future<void> _recoverVideo(
    int generation,
    Uri url, {
    DolbyVisionMode? requested,
    bool manual = false,
  }) async {
    bool current() => _sameAccount && ready && generation == _generation;
    final native = player.platform;
    if (!current() ||
        native is! NativePlayer ||
        (player.state.completed && (requested == null || manual)) ||
        _originalRelay?.upstreamFailure != null) {
      return;
    }
    try {
      final surface = _tvSurface;
      if (surface != null && surface.active && !surface.attached) return;
      final idle = await native.getProperty('idle-active') == 'yes';
      final vid = await native.getProperty('vid');
      // A selected video is still running, including when mpv recovered
      // internally. Never reload solely because of an error log.
      if (!current()) return;
      if (requested == null && !idle && vid != 'no') {
        _diagnostic.outputFailure = false;
        if (app.reports != null && _mobileHardwareEnabled && !_softwareRetry) {
          final mode = await native
              .getProperty('hwdec-current')
              .catchError((Object _) => '');
          if (!current()) return;
          if (mode == 'no' && (player.state.width ?? 0) > 0) {
            _diagnostic.observeDecoder(mode, fallback: true);
          }
        }
        return;
      }
      // Keep the original URL, video surface and hardware decoder policy.
      // Only the client-side representation of the same GETs changes.
      final dolby = _dolby?.stream;
      final change =
          requested ?? (_diagnostic.outputFailure ? null : dolby?.next);
      final retryTexture = change == null && surface?.active == true;
      if (_softwareRetry ||
          !_mobileHardwareEnabled ||
          (change == null && _diagnostic.outputFailure && !retryTexture)) {
        // A rejected software track can leave audio playing indefinitely.
        // Position changes from audio must not dismiss this terminal error.
        error = const FormatException('视频解码或媒体连接失败，请重试或更换媒体版本');
        _errorTimer?.cancel();
        return;
      }
      final state = player.state;
      final checkpoint = lastPosition;
      _diagnostic.recovering = true;
      _videoRecoveryTimer?.cancel();
      _errorTimer?.cancel();
      if (diagnostics.length >= 20) diagnostics.removeAt(0);
      if (change != null) {
        diagnostics.add('mpv local video retry ${change.name}');
        if (!manual && change != DolbyVisionMode.original) {
          _diagnostic.videoFailure = true;
          _diagnostic.recordFallback(
            change == DolbyVisionMode.profile81
                ? PlaybackRecovery.profile81
                : PlaybackRecovery.hdr10,
          );
        }
        _diagnostic.outputFailure = false;
      } else if (retryTexture) {
        // mediacodec_embed cannot present software frames. Let the normal GPU
        // output try both hardware and software on the same media relay.
        diagnostics.add('mpv video retry with texture');
        _diagnostic.outputFailure = false;
      } else {
        _softwareRetry = true;
        _diagnostic.decoder = DecoderMode.software;
        _diagnostic.recordFallback(PlaybackRecovery.software);
        diagnostics.add('mpv video retry hwdec=no');
        await native.setProperty('hwdec', 'no');
        if (!current()) return;
      }
      // mpv marks a rejected track as unusable until the file is reloaded.
      await player.stop();
      if (!current()) return;
      if (change != null) {
        dolby!.select(change);
        error = null;
      }
      if (retryTexture) {
        await surface!.useTexture();
        if (!current()) return;
      }
      await native.setProperty('vid', 'auto');
      if (!current()) return;
      // Reuse the existing relay or HLS session. The server must not see a
      // second negotiation, a bitrate change or duplicate start reports.
      final sub = state.track.subtitle;
      final cached = _syncSources[sub.id];
      final file = cached?.correction?.$2 ?? cached?.file;
      await player.open(_playbackMedia(url, checkpoint), play: state.playing);
      if (!current()) return;
      if (state.rate != 1 && player.state.rate != state.rate) {
        await player.setRate(state.rate);
        if (!current()) return;
      }
      if (state.track.audio.id != 'auto') {
        await player.setAudioTrack(state.track.audio);
        if (!current()) return;
      }
      if (sub.id != 'auto') {
        // sub-add requires a loaded file. A previous external subtitle's
        // numeric ID cannot be reused across reloads.
        if (file != null || sub.uri || sub.data) {
          for (var i = 0; i < 50 && current(); i++) {
            if (player.state.tracks.video.any(
              (t) => int.tryParse(t.id) != null,
            )) {
              break;
            }
            await Future<void>.delayed(const Duration(milliseconds: 100));
          }
          if (!current()) return;
        }
        await player.setSubtitleTrack(
          file == null
              ? sub
              : SubtitleTrack.uri(
                  file.uri.toString(),
                  title: sub.title,
                  language: sub.language,
                ),
        );
        if (!current()) return;
      }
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
    if (closed || generation != _generation) return false;
    PlayerCacheLease lease;
    if (reusable) {
      lease = current;
    } else {
      final prepared = await _cacheStorage.prepare(
        forwardMB: _forwardCacheMB,
        backMB: _backCacheMB,
      );
      if (closed || generation != _generation) {
        await prepared.release();
        return false;
      }
      _cacheLease = prepared;
      if (current != null) await current.release();
      lease = prepared;
    }
    await applyPlayerCachePlan(player, lease.plan);
    return !closed && generation == _generation;
  }
}
