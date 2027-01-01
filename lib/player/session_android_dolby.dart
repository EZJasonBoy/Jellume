part of 'session.dart';

extension _AndroidDolbyPlayback on PlaybackSession {
  bool _androidDolbyCandidate(Json media, {bool checkHardware = true}) =>
      !kIsWeb &&
      Platform.isAndroid &&
      appleTvPlayer == null &&
      item.data['MediaType'] != 'Audio' &&
      androidDolbyCandidate(
        media,
        hardware: !checkHardware || app.flag('preferHwDecode'),
        transcode: transcode,
        television: androidTvDisplay != null,
        directMediaCodec:
            !checkHardware ||
            (app.supportsDirectMediaCodec &&
                app.flag('preferDirectMediaCodec')),
      );

  /// Try one native open against the same guarded relay. A platform view
  /// belongs to this generation alone, including while waiting for a frame.
  Future<bool> _tryAndroidDolby(
    _PlaybackScope work,
    int generation,
    Uri url,
    Duration resume, {
    required bool play,
    required bool initial,
    bool allowProfileConversion = true,
  }) async {
    final media = source;
    if (media == null ||
        !_androidDolbyCandidate(media) ||
        !_mobileHardwareEnabled ||
        !await supportsDolbyDisplay()) {
      return false;
    }
    work.check();
    if (!_isCurrentOpen(generation)) throw const Cancelled();

    final rate = _defaultPlayer.state.rate;
    late final AndroidDolbyPlayer native;
    native = AndroidDolbyPlayer(
      configuration: _defaultPlayer.platform!.configuration,
      source: media,
      tvSize: androidTvDisplay == null
          ? null
          : tvVideoSize(media, androidTvDisplay!),
      scope: work,
      bufferBytes: _cacheLease!.plan.forwardBytes,
      onFailure: (reason) {
        // Track selection may fail while preferences are still being applied.
        // Wait for that write and serialize with source switches and teardown.
        _opening = _opening.then((_) async {
          if (!ready ||
              !_isCurrentOpen(generation) ||
              native != _androidDolby) {
            return;
          }
          final network = _originalRelay?.upstreamFailure;
          if (reason == DolbyFailure.network || network != null) {
            error =
                _originalRelay?.strmError ?? network ?? const _DecoderFailure();
            await native.stop();
            if (_isCurrentOpen(generation)) _notifyPlaybackChanged();
            return;
          }
          await _recoverVideo(generation, url, fromAndroid: reason);
        });
      },
    );
    _androidDolby = native;
    _diagnostic.backend = PlaybackBackend.media3;
    _diagnostic.decoder = DecoderMode.hardwareRequested;
    if (_originalRelay?.metrics case final stats? when _tvBuffer == null) {
      _cacheSpeedMonitor.reset();
      _cacheSpeedMonitor.startRelay(
        () => (bytes: stats.bytes.input, atMs: stats.sampledAtMs),
      );
    }
    _listenToPlayer();
    _notifyPlaybackChanged();
    try {
      await _openMedia(url, resume, play: play, initial: initial, work: work);
      if (!_isCurrentOpen(generation)) throw const Cancelled();
      await _tvBuffer?.retire();
      work.check();
      _diagnostic.observeDecoder('mediacodec');
      _recordDiagnostic(
        'Media3 Dolby Vision profile=${native.profile} firstFrame=true',
      );
      if (rate != native.state.rate) await native.setRate(rate);
      return true;
    } catch (_) {
      final reason = native.failure ?? DolbyFailure.open;
      await _releaseAndroidDolby();
      if (!_isCurrentOpen(generation) || work.cancelled) {
        throw const Cancelled();
      }
      _notifyPlaybackChanged();
      work.check();
      final network = _originalRelay?.upstreamFailure;
      if (network != null || reason == DolbyFailure.network) {
        throw _originalRelay?.strmError ?? network ?? const _DecoderFailure();
      }
      final stream = _dolby?.stream;
      if (allowProfileConversion &&
          stream?.next == DolbyVisionMode.profile81 &&
          (reason == DolbyFailure.video || reason == DolbyFailure.decode)) {
        // A TV may have a Profile 8 decoder but no Profile 7 decoder. Only
        // convert a validated dual-layer Matroska track, once per open.
        stream!.select(DolbyVisionMode.profile81);
        await _originalRelay!.syncDolbyVision();
        work.check();
        if (!_isCurrentOpen(generation)) throw const Cancelled();
        const message = 'JellumeVideo tvProfile=7 retry=8.1';
        _recordDiagnostic(message);
        debugPrintSynchronously(message);
        return _tryAndroidDolby(
          work,
          generation,
          url,
          resume,
          play: play,
          initial: initial,
          allowProfileConversion: false,
        );
      }
      // An unsupported track on a DV display is ordinary capability
      // negotiation. Don't prompt the user for a crash report on exit.
      if (reason != DolbyFailure.video &&
          reason != DolbyFailure.format &&
          reason != DolbyFailure.audio) {
        _diagnostic.recordFallback(PlaybackRecovery.media3ToMpv);
      }
      _resumeMpv(reason);
      return false;
    }
  }

  void _resumeMpv(DolbyFailure reason) {
    _diagnostic.backend = PlaybackBackend.mpv;
    _diagnostic.decoder = DecoderMode.hardwareRequested;
    if (_tvBuffer == null) {
      _cacheSpeedMonitor.reset();
      _cacheSpeedMonitor.start();
    }
    final message = 'JellumeVideo backend=mpv fallback=${reason.name}';
    _recordDiagnostic(message);
    debugPrintSynchronously(message);
  }

  Future<void> _releaseAndroidDolby() async {
    final native = _androidDolby;
    if (native == null) return;
    _androidDolby = null;
    await native.dispose();
  }
}
