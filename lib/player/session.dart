import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart' show FrameTiming, SchedulerBinding;
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../core/ai_service.dart';
import '../core/api.dart';
import '../core/ios_dolby_playback.dart';
import '../core/skip_segments.dart';
import '../core/continuation.dart';
import '../core/diagnostic_report.dart';
import '../core/error_reports.dart';
import '../l10n/strings.dart';
import '../core/models.dart';
import '../core/playback_quality.dart';
import '../core/state.dart';
import '../core/strm_playback.dart';
import '../core/series_preferences.dart';
import '../core/subtitles.dart';
import '../core/tvos_playback.dart';
import '../core/truehd_audio.dart';
import '../sync/trakt_coordinator.dart';
import '../sync/trakt_progress.dart';
import 'android_dolby_player.dart';
import 'android_tv_buffer.dart';
import 'android_tv_start_log.dart';
import 'android_tv_surface.dart';
import 'android_tv_video.dart';
import 'apple_tv_player.dart';
import 'tvos_dolby_hls.dart';
import 'cache_speed.dart';
import 'external_player.dart';
import 'hardware_decoding.dart';
import 'matroska_dolby_vision.dart';
import 'media_relay.dart';
import 'native_subtitle.dart';
import 'mpv_metrics.dart';
import 'playback_diagnostics.dart';
import 'playback_fields.dart';
import 'playback_health.dart';
import 'playback_timing.dart';
import 'relay_metrics.dart';
import 'playback_reporter.dart';
import 'progress_recovery.dart';
import 'player_cache.dart';
import 'subtitle_sync/engine.dart';
import 'subtitle_sync/matcher.dart';
import 'subtitle_sync/rewriter.dart';
import 'track_selection.dart';
import 'translated_subtitles.dart';
import 'tv_disk_cache.dart';
import 'video_recovery.dart';

export '../core/series_preferences.dart' show CaptionChoice;

part 'session_diagnostics.dart';
part 'session_preferences.dart';
part 'session_opening.dart';
part 'session_mobile.dart';
part 'session_android_dolby.dart';
part 'session_ios_dolby.dart';
part 'session_tv.dart';
part 'session_captions.dart';
part 'session_sync.dart';

class _DecoderFailure extends FormatException {
  const _DecoderFailure() : super('视频解码或媒体连接失败，请重试或更换媒体版本');
}

class PlaybackSession extends ChangeNotifier {
  final _syncSources = <String, _SyncSource>{};
  List<({String title, int? index})> _captionSources = [];
  RequestScope? _syncScope;
  Json? _syncMedia;
  Future<void>? _syncWrite;
  @visibleForTesting
  var subtitleMatcher = matchSubtitle;

  List<String> get syncTargets => _targets.map((t) => t.label).toList();
  bool canUndoSync(int target) =>
      target >= 0 && (_targets.elementAtOrNull(target)?.adjusted ?? false);
  Future<SubtitleSyncPreview?> previewSync(
    int target, {
    bool allowAudio = true,
  }) => _preview(target, allowAudio);

  bool get _sameAccount => !closed && server.sameLogin(app.active);

  void _checkPlayingAccount() {
    if (closed || _sameAccount) return;
    app.removeListener(_checkPlayingAccount);
    final generation = _invalidatePlayback();
    _opening = _opening.then((_) => _retireChangedAccount(generation));
  }

  void _checkSyncAccount() {
    if (!_sameAccount) cancelSync();
  }

  void cancelSync() {
    _syncScope?.cancel();
    _syncScope = null;
    _syncMedia = null;
    app.removeListener(_checkSyncAccount);
  }

  Future<void> applySync(SubtitleSyncPreview preview) =>
      _changeSync(preview._target, preview);
  Future<void> undoSync(int target) async {
    if (target < 0) return;
    final selected = _targets.elementAtOrNull(target);
    if (selected == null || !selected.adjusted) return;
    await _changeSync(selected, null);
  }

  CaptionTranslation? captions;
  List<CaptionChoice> captionChoices = [];
  final Map<String, File> importedCaptions = {};
  RequestScope? _captionLoad;
  AiService? _captionService;
  TranslationCache? _captionCache;
  final ValueNotifier<int> progress = ValueNotifier(0);
  late final CacheSpeedMonitor _cacheSpeedMonitor;
  late final NativeSubtitleVisibility _subtitleVisibility;
  ValueListenable<int> get cacheSpeed => _cacheSpeedMonitor.bytesPerSecond;
  final AppStrings strings;
  final AppState app;
  final Server server;
  final MediaItem item;
  late final String? seasonKey = seasonSkipKey(server, item);
  late final Future<List<Json>> skipMarkers = app
      .api(server)
      .skipMarkers(item.id, scope);
  final String? requestedSource;
  final bool restart;
  final TraktPlan? traktPlan;
  TraktPlayback? _trakt;
  bool _unverifiedTraktResume = false;
  late final Player _defaultPlayer;
  AndroidDolbyPlayer? _androidDolby;
  AndroidDolbyPlayer? get androidDolby => _androidDolby;
  bool get showDolbyDecoder =>
      ready &&
      !closed &&
      error == null &&
      !recoveringVideo &&
      source != null &&
      _androidDolbyCandidate(source!, checkHardware: false);
  _IosDolbyOutput? _iosDolby;
  AppleTvPlayer? get applePlayer => appleTvPlayer ?? _iosDolby?.native;
  bool get showIosDolbyDecoder =>
      ready &&
      !closed &&
      error == null &&
      !recoveringVideo &&
      source != null &&
      _iosDolbyCandidate(source!) &&
      _tvDolby == null;
  Player get player =>
      _iosDolby?.output ?? _androidDolby?.output ?? _defaultPlayer;
  VideoController get video => _video!;
  VideoController? _video;
  final Size? androidTvDisplay;
  AndroidTvSurface? _tvSurface;
  AndroidTvSurface? get tvSurface => _tvSurface;
  late final AppleTvPlayer? appleTvPlayer;
  final AppleTvPlayer Function(PlayerConfiguration)? _applePlayerFactory;
  final RequestScope scope = RequestScope();
  _PlaybackScope _openScope = _PlaybackScope();
  bool _mobileOpened = false;
  Future<int?>? _presetBitrate;
  ({int? bitrate, String? sourceId, Duration? position, bool usePreset})
  _mobileRequest = (
    bitrate: null,
    sourceId: null,
    position: null,
    usePreset: false,
  );
  final List<StreamSubscription<dynamic>> subscriptions = [];
  PlaybackReporter? _reporter;
  Timer? _errorTimer;
  Duration? _errorPosition;
  final List<String> diagnostics = [];
  PlaybackDiagnostics _diagnostic = PlaybackDiagnostics();
  PlaybackTiming get _timing => _diagnostic.timing;
  _PlaybackProbe? _probe;
  AndroidTvStartLog? _startLog;
  AndroidPlaybackEnvironment? _tvEnvironment;
  ({
    bool visible,
    bool controls,
    bool danmaku,
    bool danmakuLoading,
    double refreshHz,
  })?
  diagnosticView;

  bool get _pausedForReport {
    final state = player.state;
    // A local tvOS item opens paused to select audio. Its first playing
    // state callback may arrive after play() has completed.
    return ready &&
        !state.playing &&
        !state.buffering &&
        (state.completed || applePlayer?.playbackRequested != true);
  }

  bool hasReport({bool leaving = false}) =>
      app.reports != null &&
      _sameAccount &&
      !loading &&
      (leaving || error != null || _videoRecoveryTimer?.isActive != true) &&
      _diagnostic.available(error, stopped: leaving || _pausedForReport);

  DiagnosticReport? takeReport({bool leaving = false}) {
    if (!hasReport(leaving: leaving)) return null;
    if (_originalRelay case final relay? when !_diagnostic.captured) {
      _diagnostic.observeRelay(relay);
    }
    return _diagnostic.take(
      device: app.reports!.device,
      error: error,
      source: source,
      audioTrackId: _mobileAudioChoice ?? audioTrackId,
      transcode: transcode,
      stopped: leaving || _pausedForReport,
      contexts: _diagnostic.captured
          ? const {}
          : _probe?.contexts() ?? const {},
    );
  }

  // The dialog may have to wait for the foreground or a menu to close.
  // Preserve the player state and phase before stop() destroys them.
  void _captureFailure() {
    if (app.reports == null || !_sameAccount || _diagnostic.captured) return;
    try {
      if (_originalRelay case final relay?) _diagnostic.observeRelay(relay);
      _diagnostic.capture(_probe?.contexts() ?? const {});
    } catch (_) {
      // A failing native player may already have disposed its state.
      _diagnostic.capture(const {});
    }
  }

  bool closed = false, ready = false, loading = true, transcode = false;
  // Set when an external player handled this item and has closed again;
  // the page then leaves playback so progress is shown on the detail page.
  bool externalPlaybackFinished = false;
  String? externalPlayerNotice;
  int externalPlayerNoticeRevision = 0;
  Object? _error;
  Object? get error => _error;
  set error(Object? value) {
    _error = value;
    if (value != null && value is! Cancelled) _captureFailure();
  }

  Json? source;
  String? playSessionId;
  int? bitrate;
  int _generation = 0;
  int get mediaGeneration => _generation;
  bool get recoveringVideo => _diagnostic.recovering;
  TvPlaybackPlan? _tvPlan;
  TvDolbyHls? _tvDolby;
  TvDolbyManifest? get appleTvDolby =>
      ready && !closed && error == null ? _tvDolby?.manifest : null;
  StrmRoute? _tvStrmRoute;
  String? _tvFailureDetail;
  String? get playbackFailureDetail => error == null ? null : _tvFailureDetail;
  MediaRelay? _originalRelay;
  ({MatroskaDolbyVision stream, Uri url})? _dolby;

  DolbyVisionMode? get dolbyVisionMode {
    final stream = _dolby?.stream;
    return ready &&
            _sameAccount &&
            stream != null &&
            stream.supported &&
            _mobileHardwareEnabled &&
            !_softwareRetry
        ? stream.mode
        : null;
  }

  Future<void> toggleDolbyVision() {
    final mode = dolbyVisionMode;
    if (mode == null || _diagnostic.recovering) return Future.value();
    return _changeDolbyVision(
      _generation,
      _dolby!.stream,
      mode == DolbyVisionMode.original
          ? DolbyVisionMode.profile81
          : DolbyVisionMode.original,
      manual: true,
    );
  }

  Future<Json?>? _tvCapabilities;
  int? _tvAudioIndex;
  ({int generation, Future<bool> pending})? _tvAudioWrite;
  Duration _lastDuration = Duration.zero;
  SubtitleTrack? _tvSubtitle;
  ServerSubtitle? _tvPendingSubtitle;
  ({String? sourceId, int? bitrate, Duration? position, bool play})? _tvRequest;
  Duration lastPosition = Duration.zero;
  bool hasValidPosition = false;
  ({Duration position, Duration duration, bool completed})? _retiredHistory;
  bool? _remotePaused;
  Future<void>? _stopJob;
  RequestScope? _subtitleScope;
  int _subtitleGeneration = 0;
  // Recovery follows player writes. A new download only supersedes requests.
  int _subtitleWriteRevision = 0;
  Future<void>? _subtitleAdd;
  late final _series = SeriesPreferences.forItem(app.preferences, server, item);
  bool get hasSeason => _preferences?.hasSeason == true;
  bool get remembersSeasonSubtitles =>
      hasSeason && app.flag('rememberSubtitle');

  Future<void> saveSeasonDelay() async {
    final generation = _generation;
    await _timingChanges;
    if (!ready || generation != _generation || !hasSeason) {
      throw const Cancelled();
    }
    if (!await _series!.saveDelay(_subtitleDelayMs)) {
      throw const FormatException();
    }
  }

  int _subtitleDelayMs = 0;
  int get subtitleDelayMs => _subtitleDelayMs;
  int get captionTimeMs =>
      player.state.position.inMilliseconds - _subtitleDelayMs;
  Future<void> _timingChanges = Future.value();

  // Keep rapid remote presses in order. Positive delay shows cues later.
  Future<void> adjustSubtitleDelay(int? deltaMs) {
    final generation = _generation;
    bool current() => !closed && ready && generation == _generation;
    final change = _timingChanges.then((_) async {
      if (!current()) return;
      final next = deltaMs == null ? 0 : _subtitleDelayMs + deltaMs;
      if (next == _subtitleDelayMs) return;
      await _writeSubtitleDelay(next);
      if (!current()) return;
      _subtitleDelayMs = next;
      progress.value++;
      notifyListeners();
    });
    _timingChanges = change.catchError((Object _) {});
    return change;
  }

  Future<void> _writeSubtitleDelay(int milliseconds) async {
    if (_androidDolby case final dolby?) {
      return dolby.setSubtitleDelay(milliseconds);
    }
    final tv = applePlayer;
    if (tv != null) {
      await tv.setSubtitleDelay(Duration(milliseconds: milliseconds));
      return;
    }
    final backend = player.platform;
    if (backend is! NativePlayer) throw const FormatException();
    await backend.setProperty('sub-delay', (milliseconds / 1000).toString());
  }

  Future<void> _restoreSubtitleDelay() async {
    if (_subtitleDelayMs == 0) return;
    final generation = _generation;
    try {
      await _writeSubtitleDelay(_subtitleDelayMs);
    } catch (_) {
      if (!closed && generation == _generation) _subtitleDelayMs = 0;
    }
  }

  StreamSubscription<PlayerLog>? _decoderLogs;
  bool _observingDecoder = false;
  Timer? _videoRecoveryTimer;
  String? _originalHwdec;
  bool _softwareRetry = false;
  String? _mobileAudioChoice;
  int _audioChoiceRevision = 0;
  bool _audioPending = false, _subtitlePending = false;
  Future<void> _opening = Future.value();
  int? selectedServerSubtitle;
  final _subtitleDirectories = <Directory>[];
  final serverSubtitleIndices = <String, int>{};
  final PlayerCacheStorage _cacheStorage;
  late final int _forwardCacheMB;
  late final int _backCacheMB;
  PlayerCacheLease? _cacheLease;
  AndroidTvBuffer? _tvBuffer;
  PlaybackSession({
    required this.app,
    required this.server,
    required this.item,
    this.requestedSource,
    this.restart = false,
    this.traktPlan,
    this.strings = AppStrings.source,
    PlayerCacheStorage? cacheStorage,
    VideoControllerConfiguration? videoConfiguration,
    this.androidTvDisplay,
    bool appleTv = false,
    AppleTvPlayer Function(PlayerConfiguration)? appleTvPlayerFactory,
  }) : _cacheStorage = cacheStorage ?? PlayerCacheStorage.instance,
       _applePlayerFactory = appleTvPlayerFactory {
    _subtitleDelayMs = _preferences?.delay ?? 0;
    _forwardCacheMB = app.value(forwardCacheSetting).round();
    _backCacheMB = app.value(backCacheSetting).round();
    final configuration = PlayerConfiguration(
      title: item.localizedDisplayTitle(strings),
      bufferSize: PlayerCachePolicy.initialBufferBytes(
        PlayerCachePolicy.totalMB(_forwardCacheMB, _backCacheMB),
      ),
    );
    appleTvPlayer = appleTv
        ? (appleTvPlayerFactory?.call(configuration) ??
              AppleTvPlayer(configuration: configuration))
        : null;
    _defaultPlayer = Player(
      configuration: configuration,
      platformPlayer: appleTvPlayer,
    );
    if (!appleTv) {
      _video = _createVideoOutput(
        videoConfiguration ?? playbackVideoConfiguration(app),
      );
    }
    if (androidTvDisplay != null &&
        !appleTv &&
        player.platform is NativePlayer) {
      final native = player.platform as NativePlayer;
      _tvBuffer = AndroidTvBuffer(
        read: native.getProperty,
        write: (key, value) =>
            native.setProperty(key, value, waitForInitialization: false),
      );
    }
    _cacheSpeedMonitor = CacheSpeedMonitor.forPlayer(player);
    _subtitleVisibility = NativeSubtitleVisibility.forPlayer(
      player,
      onCodec: _tvSurface?.selectSubtitle,
    );
    _listenToPlayer();
  }

  VideoController _createVideoOutput(VideoControllerConfiguration config) {
    final display = androidTvDisplay;
    final backend = player.platform;
    if (display != null &&
        app.supportsDirectMediaCodec &&
        config.hwdec == 'mediacodec,auto-safe' &&
        config.vo == null &&
        backend is NativePlayer) {
      _tvSurface = AndroidTvSurface(
        write: backend.setProperty,
        read: backend.getProperty,
        captionTime: () => captionTimeMs,
        restoreFrame: () async {
          if (closed || !ready || player.state.completed) return;
          await player.seek(player.state.position);
        },
      );
      progress.addListener(_tvSurface!.updateCaption);
    }
    return VideoController(
      display == null
          ? player
          : AndroidTvVideoOutput(
              player,
              display,
              surface: _tvSurface,
              openingOriginal: () =>
                  !closed &&
                  _diagnostic.initialPrebuffer == true &&
                  !_diagnostic.recovering &&
                  _timing.opened &&
                  _timing.currentProgress == null &&
                  player.state.playing,
            ),
      configuration: config,
    );
  }

  void _listenToPlayer() {
    final owner = player;
    final dolby = _androidDolby;
    final ios = _iosDolby;
    void listen<T>(Stream<T> stream, void Function(T) handle) {
      final sub = stream.listen((event) {
        if (!closed &&
            identical(owner, player) &&
            dolby?.scope.cancelled != true &&
            ios?.scope.cancelled != true) {
          handle(event);
        }
      });
      // One-file native players close their own streams on disposal.
      if (dolby == null && ios == null) subscriptions.add(sub);
    }

    final events = player.stream;
    listen(events.position, _onPosition);
    listen(events.duration, _onDuration);
    listen(events.playing, _onPlaying);
    listen(events.completed, _onCompleted);
    listen(events.error, _onDecoderError);
    listen(events.buffering, (active) {
      _updateRelayDemand();
      _timing.buffering(active && player.state.playing);
      _startLog?.buffering(active && player.state.playing);
      if (!active) _tvBuffer?.endWait();
      _probe?.health?.buffering(_timing.now, active && player.state.playing);
      notifyListeners();
    });
    if (app.reports != null || _tvBuffer != null) {
      listen(events.videoParams, (params) {
        if ((params.dw ?? 0) > 0 && !_timing.hasVideo) {
          _timing.video();
          if (_timing.hasVideo) _startLog?.videoReady();
        }
      });
      listen(events.audioParams, (params) {
        if ((params.sampleRate ?? 0) > 0) _timing.audio();
      });
    }
    // Buffer progress and the Apple TV clock only affect the timeline.
    listen(events.buffer, (_) {
      _updateRelayDemand();
      progress.value++;
    });
    if (applePlayer != null || dolby != null) {
      listen(events.rate, (_) => progress.value++);
    }
    listen(events.tracks, (_) {
      if (ready) {
        unawaited(applyTrackPreferences().catchError((Object _) {}));
        unawaited(_subtitleVisibility.sync().catchError((Object _) {}));
      }
      notifyListeners();
    });
  }

  void _updateRelayDemand() {
    if (_tvBuffer == null) return;
    final state = player.state;
    final ahead = state.buffer - state.position;
    var demand = TvRelayDemand.normal;
    if (state.playing &&
        !state.completed &&
        (state.buffering || state.buffer > Duration.zero)) {
      if (_timing.currentProgress != null &&
          (state.buffering || ahead < const Duration(seconds: 1))) {
        demand = TvRelayDemand.critical;
      } else if (state.buffering || ahead < const Duration(seconds: 2)) {
        demand = TvRelayDemand.lowBuffer;
      }
    }
    _originalRelay?.setDemand(demand);
  }

  void _onPosition(Duration position) {
    _updateRelayDemand();
    if (player.state.playing && !player.state.buffering) {
      _timing.position(position.inMilliseconds);
      if (_timing.currentProgress != null) {
        _tvBuffer?.advanced();
        _startLog?.advanced();
      }
      _probe?.health?.position(
        _timing.now,
        position.inMilliseconds,
        progressed: _timing.currentProgress != null,
      );
    }
    final duration = player.state.duration;
    if (ready &&
        _remotePaused == null &&
        duration > Duration.zero &&
        position > Duration.zero) {
      lastPosition = position;
      hasValidPosition = true;
      _lastDuration = duration;
      if (error is _DecoderFailure) {
        error = null;
        _diagnostic.clearCapture();
        notifyListeners();
      }
    }
    progress.value++;
  }

  void _onDuration(Duration duration) {
    if (ready &&
        _reporter != null &&
        _trakt == null &&
        traktPlan?.needsRuntime == true &&
        duration > Duration.zero &&
        !player.state.completed) {
      _startTrakt();
    }
    if (app.flag('skipSegmentButton')) notifyListeners();
  }

  void _onPlaying(bool playing) {
    _updateRelayDemand();
    _timing.playing(playing);
    if (!playing) {
      _startLog?.buffering(false);
      _tvBuffer?.endWait();
    }
    if (!playing && ready && !recoveringVideo) {
      _probe?.health?.suspend(_timing.now);
    }
    if (!playing) reportProgress();
    if (ready && _remotePaused == null && !player.state.completed) {
      _trakt?.update(lastPosition, _traktDuration, playing: playing);
    }
    notifyListeners();
  }

  void _onCompleted(bool done) {
    if (done) {
      final state = player.state;
      final relay = _originalRelay;
      if (ready &&
          _remotePaused == null &&
          error == null &&
          app.reports != null &&
          _sameAccount &&
          relay != null &&
          state.completed &&
          _diagnostic.observeCompletion(
            relay,
            duration: state.duration,
            position: state.position > lastPosition
                ? state.position
                : lastPosition,
            live:
                source?['IsInfiniteStream'] == true ||
                source?['LiveStreamId'] != null,
          )) {
        _captureFailure();
      }
      reportProgress();
      if (ready && _remotePaused == null && error == null) {
        _trakt?.finish(lastPosition, _traktDuration, completed: true);
      }
    }
    notifyListeners();
  }

  String _recordDiagnostic(String message) {
    final redacted = message.replaceAll(RegExp(r'https?://\S+'), '[media]');
    final safe = server.token.isEmpty
        ? redacted
        : redacted.replaceAll(server.token, '[credential]');
    diagnostics.add(safe);
    if (diagnostics.length > 20) diagnostics.removeAt(0);
    return safe;
  }

  void _onDecoderError(String message) {
    if (!_timing.opened || !_sameAccount) return;
    // libmpv can emit an error during hardware decoder fallback. Only a
    // stalled playback position after the grace period indicates failure.
    _recordDiagnostic(message);
    _diagnostic.playerError();
    _probe?.playerError();
    final position = player.state.position;
    // An error storm at a frozen clock must not postpone detection forever.
    if (_errorTimer?.isActive == true && _errorPosition == position) return;
    _errorPosition = position;
    final generation = _generation;
    _errorTimer?.cancel();
    _errorTimer = Timer(const Duration(seconds: 2), () {
      if (_isCurrentOpen(generation) &&
          error == null &&
          _timing.opened &&
          !player.state.completed &&
          player.state.position <= position &&
          (!ready || player.state.playing)) {
        error = _originalRelay?.strmError ?? const _DecoderFailure();
        loading = false;
        notifyListeners();
      }
    });
  }

  void _checkCaptionAccount() {
    if (!_sameAccount) {
      resetCaptions();
      if (!closed) notifyListeners();
    }
  }

  void _captionChanged() {
    if (!closed) notifyListeners();
  }

  void _notifyPlaybackChanged() => notifyListeners();

  Future<Uri> _serveMedia(
    Uri uri,
    Json media, {
    TvDiskCache? cache,
    MatroskaDolbyVision? dolbyVision,
  }) {
    final timing = _timing..enter(PlaybackPhase.relay);
    _originalRelay?.close();
    final api = app.api(server);
    // Mobile, Android TV and both Apple TV decoders enter here after selecting
    // the exact version. The original server URL stays bound to that session.
    final tvOriginal = _tvOriginal(media);
    final strm = transcode || server.protocol != 'emby'
        ? null
        : StrmPlayback.select(
            api,
            media,
            switch (_tvStrmRoute) {
              StrmRoute.server => StrmPlaybackMode.serverOnly,
              StrmRoute.direct => StrmPlaybackMode.directOnly,
              null => app.strmPlaybackMode(server),
            },
            knownStrm: _tvStrmRoute != null || _knownStrm(media),
            preferServerForRemote: tvOriginal,
          );
    final relay = _originalRelay = MediaRelay.local(
      api,
      uri,
      media,
      strm: strm,
      metrics:
          app.reports == null &&
              _startLog == null &&
              appleTvPlayer == null &&
              !tvOriginal &&
              !_iosDolbyCandidate(media) &&
              !_androidDolbyCandidate(media)
          ? null
          : RelayMetrics(() => timing.now, onOpening: _startLog?.opening),
      cache: cache,
      hls: transcode,
      inspectRange: tvOriginal ? null : _tvSurface?.pgs?.range,
      dolbyVision: dolbyVision,
    );
    _startLog?.relay = relay;
    if (appleTvPlayer != null) _startTvSpeed(relay.metrics!);
    if (tvOriginal) {
      final sourceBitrate = number(media['Bitrate']);
      _cacheSpeedMonitor.startRelay(
        () {
          final stats = relay.metrics!;
          return (bytes: stats.bytes.input, atMs: stats.sampledAtMs);
        },
        onSample: (speed) {
          if (closed || !identical(timing, _timing) || !timing.opened) return;
          final state = player.state;
          if (timing.currentProgress != null) {
            if (!state.buffering) {
              _startLog?.sampleClock(
                state.playing &&
                        !state.completed &&
                        !recoveringVideo &&
                        _remotePaused == null
                    ? state.position
                    : null,
              );
            }
            if (state.playing && state.buffering) {
              _tvBuffer?.recoverySample(
                remainingMs: (state.duration - state.position).inMilliseconds,
                bitrate: sourceBitrate,
                bytesPerSecond: speed,
              );
            }
            return;
          }
          _tvBuffer?.sample(
            elapsedMs: timing.now,
            videoReady: timing.hasVideo && state.playing,
            bitrate: sourceBitrate,
            bytesPerSecond: speed,
          );
        },
      );
      return relay.openForAndroidTv(captions: _tvSurface?.pgs);
    }
    return relay.open();
  }

  bool _knownStrm(Json media) {
    final id = media['Id'];
    final known = item.sources.where((s) => s['Id'] == id).firstOrNull;
    bool strm(Object? path) => string(path).toLowerCase().endsWith('.strm');
    return strm(known?['Path']) ||
        ((id == item.id || (known != null && item.sources.length == 1)) &&
            strm(item.data['Path']));
  }

  Future<void> open({
    int? maxBitrate,
    String? sourceId,
    Duration? position,
    bool useBitratePreset = false,
    PlaybackPreparation? preparation,
  }) {
    preparation?.navigation.stop();
    _diagnostic = PlaybackDiagnostics(preparation: preparation);
    if (appleTvPlayer != null) {
      return _scheduleTvOpen(
        maxBitrate: maxBitrate,
        sourceId: sourceId,
        position: position,
      );
    }
    return _scheduleMobileOpen(
      maxBitrate,
      sourceId,
      position,
      usePreset: useBitratePreset,
    );
  }

  Future<void> selectSource(String sourceId, Duration position) =>
      appleTvPlayer != null
      ? open(sourceId: sourceId, position: position)
      : open(
          maxBitrate: _mobileRequest.bitrate,
          sourceId: sourceId,
          position: position,
          useBitratePreset: _mobileRequest.usePreset,
        );

  Duration get _traktDuration {
    if (player.state.duration > Duration.zero) return player.state.duration;
    final ticks = number(source?['RunTimeTicks']).toInt();
    return ticks > 0 ? Duration(microseconds: ticks ~/ 10) : item.duration;
  }

  void _reportStarted() {
    _reporter = PlaybackReporter(
      app.api(server),
      recovery: ProgressRecovery(app),
    )..start(reportBody);
    _startTrakt();
  }

  void _startTrakt() {
    // If verification failed we played the server's older position. A late
    // duration must not let it overwrite the pause we were unable to apply.
    if (_unverifiedTraktResume) return;
    _trakt ??= app.trakt.begin(traktPlan, _traktDuration);
    _trakt?.update(lastPosition, _traktDuration, playing: player.state.playing);
  }

  Future<void> retry() {
    if (appleTvPlayer == null) {
      return open(
        sourceId: _mobileRequest.sourceId,
        maxBitrate: _mobileRequest.bitrate,
        position: hasValidPosition ? lastPosition : _mobileRequest.position,
        useBitratePreset: _mobileRequest.usePreset,
      );
    }
    _diagnostic = PlaybackDiagnostics();
    final request = _tvRequest;
    return _scheduleTvOpen(
      sourceId: request?.sourceId,
      maxBitrate: request?.bitrate,
      position: _tvPlan == null ? request?.position : null,
      play: _tvPlan == null ? request?.play : null,
    );
  }

  Future<void> applyTrackPreferences() async {
    if (!_sameAccount || (!_audioPending && !_subtitlePending)) return;
    final current = _subtitleGuard();
    final tracks = _trackSelection;
    final savedSubtitle = _subtitlePending
        ? app.preferences.getString(_subtitleKey)
        : null;
    if (_audioPending && tracks.hasAudio) {
      final choice = tracks.chooseAudio(
        pinnedId: _mobileAudioChoice ?? _savedAudioId,
        series: _preferredAudio,
        language: app.text('preferredAudioLanguage'),
      );
      _audioPending = false;
      if (choice != null) {
        final dolby = _androidDolby;
        if (dolby != null) {
          final applied = await dolby.restoreAudioTrack(choice.track);
          if (!current()) return;
          if (applied && choice.pinned) _mobileAudioChoice = choice.track.id;
        } else {
          if (choice.pinned) _mobileAudioChoice = choice.track.id;
          await player.setAudioTrack(choice.track);
        }
      }
    }

    bool pending() => _subtitlePending && current();
    if (!pending()) return;
    if (remembersSeasonSubtitles) {
      try {
        if (await _restoreSeasonSubtitles(tracks)) return;
      } catch (_) {
        return;
      }
      if (!pending()) return;
    }
    await _applySubtitleChoice(
      tracks.chooseSubtitle(
        saved: savedSubtitle,
        remember: app.flag('rememberSubtitle'),
        language: app.text('preferredSubtitleLanguage'),
        activeId: player.state.track.subtitle.id,
        remoteOrStrm: app
            .api(server)
            .isRemoteOrStrmJellyfinSource(source ?? {}),
        serverOnly: applePlayer != null && !_usesSourceTracks,
      ),
    );
  }

  Future<void> _applySubtitleChoice(SubtitleChoice choice) async {
    _subtitlePending = choice == UnchangedSubtitle.wait;
    switch (choice) {
      case UnchangedSubtitle():
        return;
      case NativeSubtitleChoice(:final track):
        await _applySubtitleTrack(track, current: _subtitleGuard());
      case ServerSubtitleChoice(:final track, :final background):
        // A failed download must not interrupt playback. Automatic sidecars
        // also must not delay startup or become a manual preference.
        final load = selectServerSubtitle(
          track,
          restoring: true,
        ).catchError((Object _) {});
        if (background) {
          unawaited(load);
        } else {
          await load;
        }
    }
  }

  bool _isKnownNonBitmapTrack(SubtitleTrack track) {
    if (track.id == 'no' || track.uri || track.data) return true;
    if (track.codec != null && track.codec!.trim().isNotEmpty) {
      return !isBitmapSubtitleCodec(track.codec);
    }
    return false;
  }

  void _cancelSubtitleSelection() {
    _subtitleScope?.cancel();
    _subtitleGeneration++;
  }

  bool Function()? _beginSubtitleSelection({bool overlay = false}) {
    if (!ready || !_sameAccount) return null;
    _timing.changeSubtitle();
    if (overlay) {
      cancelSync();
    } else {
      resetCaptions();
    }
    _subtitlePending = false;
    _cancelSubtitleSelection();
    return _subtitleGuard();
  }

  bool Function() _subtitleGuard() {
    final generation = _generation;
    final revision = _subtitleGeneration;
    return () =>
        generation == _generation &&
        revision == _subtitleGeneration &&
        _sameAccount;
  }

  Future<SubtitleTrack?> _applySubtitleTrack(
    SubtitleTrack track, {
    bool Function()? current,
  }) async {
    // Sync rollback can still restore the previous track after cancellation.
    bool valid() => current?.call() ?? !closed;
    if ((track.uri || track.data) && applePlayer == null) {
      return _attachSubtitleFile(track, valid);
    }
    if (!await _writeSubtitleTrack(track, valid)) return null;
    // The Apple TV adapter publishes the submitted URI directly.
    if (track.uri && !player.state.tracks.subtitle.contains(track)) return null;
    return track;
  }

  // A submitted command can still publish a track after the choice changes.
  Future<bool> _writeSubtitleTrack(
    SubtitleTrack track,
    bool Function() valid,
  ) async {
    if (_isKnownNonBitmapTrack(track)) {
      await _subtitleVisibility.hide();
      if (!valid()) return false;
    }
    await player.setSubtitleTrack(track);
    if (valid()) await _subtitleVisibility.sync();
    return true;
  }

  // A remux or transcode may omit tracks that exist in the original file.
  bool get _usesSourceTracks =>
      !transcode &&
      (applePlayer == null ||
          _tvPlan?.stage == TvPlaybackStage.local ||
          _tvDolby?.subtitles?.hasTracks == true);

  Json? embeddedSubtitleStream(SubtitleTrack track) =>
      _trackSelection.embeddedSubtitleStream(track);

  List<ServerSubtitle> get serverSubtitles => app
      .api(server)
      .serverSubtitles(
        item.id,
        source ?? {},
        itemPath: string(item.data['Path']),
        rule: app.text('externalSubtitleRule'),
        includeEmbedded: !_usesSourceTracks,
        extractEmbedded: _tvDolby != null && !_usesSourceTracks,
        supportedFormats: _tvDolby != null || _iosDolby != null
            ? const {'srt', 'vtt', 'ass', 'ssa'}
            : appleTvPlayer != null && !_usesSourceTracks
            ? const {'srt', 'vtt'}
            : null,
      );

  // HLS commonly contains only the chosen rendition. A Jellyfin stream index
  // identifies the same audio even when AVFoundation renumbers its options.
  List<AudioTrack> get audioTracks {
    if (appleTvPlayer == null) {
      return player.state.tracks.audio;
    }
    final streams = TrackSelection.indexedAudio(source);
    if (streams.isEmpty) return player.state.tracks.audio;
    return [
      for (final stream in streams)
        AudioTrack(
          'server:${stream['Index']}',
          stream['DisplayTitle'] as String? ?? stream['Title'] as String?,
          stream['Language'] as String?,
        ),
    ];
  }

  String get audioTrackId => appleTvPlayer != null && _tvAudioIndex != null
      ? 'server:$_tvAudioIndex'
      : player.state.track.audio.id;

  AudioTrack? _tvAudioOption(int index) {
    final plan = _tvPlan;
    // The local HLS rendition contains exactly one selected source track.
    // A different track has to be bound at the saved playback position.
    if (plan == null || plan.dolbyHls) return null;
    if (plan.stage == TvPlaybackStage.local) {
      return appleTvPlayer!.localAudioTracks[index];
    }
    if (plan.stage != TvPlaybackStage.direct) return null;
    final stream = _trackSelection.streamAt('Audio', index);
    return stream != null && tvSupportsNativeAudio(stream)
        ? _directAudioTrack(plan.source, index)
        : null;
  }

  Future<bool>? get _pendingTvAudio {
    final write = _tvAudioWrite;
    return write?.generation == _generation ? write?.pending : null;
  }

  Future<bool> _trySwitchTvAudio(int index, bool Function() current) async {
    // An unconfirmed write can still change the decoder, even when the user
    // has already switched back to the last confirmed index.
    final previous = _pendingTvAudio;
    if (previous == null && _tvAudioIndex == index) return true;

    Future<bool> write() async {
      await previous;
      if (!current()) return false;
      try {
        final option = _tvAudioOption(index);
        if (option == null) return false;
        await player.setAudioTrack(option);
        return true;
      } catch (_) {
        return false;
      }
    }

    final pending = write();
    _tvAudioWrite = (generation: _generation, pending: pending);
    final applied = await pending;
    if (identical(_tvAudioWrite?.pending, pending)) _tvAudioWrite = null;
    if (!applied || !current()) return false;
    _tvAudioIndex = index;
    reportProgress();
    return true;
  }

  Future<void> selectAudio(AudioTrack track) async {
    if (!ready || closed || (Platform.isIOS && recoveringVideo)) return;
    _timing.changeAudio();
    final revision = ++_audioChoiceRevision;
    final original = source?['Id'];
    var generation = _generation;
    bool current() =>
        revision == _audioChoiceRevision &&
        source?['Id'] == original &&
        _isCurrentOpen(generation);
    if (_iosDolby case final ios?) {
      if (!audioTracks.any((s) => s.id == track.id)) return;
      if (track.id != ios.plan.audioId) {
        await _reloadIosDolby(ios, audio: track);
        if (!current() || !ready || error != null) return;
      }
      _mobileAudioChoice = track.id;
    } else if (appleTvPlayer != null && track.id.startsWith('server:')) {
      final index = int.parse(track.id.substring(7));
      if (!await _trySwitchTvAudio(index, current)) {
        if (!current()) return;
        _diagnostic = PlaybackDiagnostics();
        // Only this choice's own renegotiation may carry it into a new open.
        final opening = _scheduleTvOpen(maxBitrate: bitrate, audioIndex: index);
        generation = _generation;
        await opening;
        if (!ready || _tvAudioIndex != index) return;
      }
    } else {
      error = null;
      _diagnostic.missingAudio = false;
      _diagnostic.clearCapture();
      _mobileAudioChoice = track.id;
      _audioPending = false;
      await player.setAudioTrack(track);
    }
    if (!current()) return;
    if (app.flag('rememberAudioTrack')) {
      await _preferences?.saveAudio(
        track.id == 'auto' || track.id == 'no'
            ? null
            : _trackSelection.audioFeatures(track),
      );
      if (!current()) return;
      await app.preferences.setString(_audioKey, track.id);
    }
    if (current()) notifyListeners();
  }

  Future<void> selectSubtitle(
    SubtitleTrack track, {
    bool overlay = false,
    bool restoring = false,
  }) async {
    final current = _beginSubtitleSelection(overlay: overlay);
    if (current == null) return;
    await _selectPlayerSubtitle(track, current, refresh: !restoring);
    if (!current()) return;
    if (!overlay && !restoring && !track.data && !track.uri) {
      await _rememberSubtitle(
        selectedServerSubtitle == null
            ? track.id
            : 'server:$selectedServerSubtitle',
        () => track.id == 'no' ? null : _trackSelection.nativeFeatures(track),
      );
    }
    if (current()) notifyListeners();
  }

  Future<void> _selectPlayerSubtitle(
    SubtitleTrack track,
    bool Function() current, {
    bool refresh = false,
  }) async {
    _subtitleWriteRevision++;
    if (_syncWrite != null) await _syncWrite;
    if (!current()) return;
    if (refresh &&
        app.supportsDirectMediaCodec &&
        _usesSourceTracks &&
        source?['IsInfiniteStream'] != true &&
        source?['LiveStreamId'] == null) {
      final state = player.state;
      final needsRefresh = await _subtitleVisibility.needsPausedRefresh(
        state,
        track,
      );
      if (!current()) return;
      if (needsRefresh &&
          !player.state.playing &&
          player.state.position == state.position) {
        // Avoid reporting a user-initiated seek.
        await player.seek(state.position);
        if (!current()) return;
      }
    }
    await _applySubtitleTrack(track, current: current);
    if (!current()) return;
    _tvPendingSubtitle = null;
    selectedServerSubtitle =
        serverSubtitleIndices[track.id] ??
        _tvDolby?.subtitles?.index(track.id) ??
        (_tvPlan?.stage == TvPlaybackStage.local
            ? _streamIndex('Subtitle', track.id)
            : null);
    if (appleTvPlayer != null) _tvSubtitle = track;
  }

  Future<void> selectServerSubtitle(
    ServerSubtitle subtitle, {
    bool restoring = false,
  }) async {
    final current = _beginSubtitleSelection();
    if (current == null) return;
    final cached = _cachedServerSubtitle(subtitle.index);
    if (cached != null) {
      await _selectPlayerSubtitle(cached, current);
      if (current()) notifyListeners();
    } else {
      if (applePlayer != null) _tvPendingSubtitle = subtitle;
      await _loadSubtitleFile(
        subtitle.title,
        subtitle.language,
        (work) => app.api(server).subtitleBytes(subtitle.uri, work),
        current,
        serverTrack: subtitle,
      );
    }
    if (!restoring && current() && selectedServerSubtitle == subtitle.index) {
      await _rememberServerSubtitle(subtitle);
    }
  }

  Future<void> importSubtitle(
    String title,
    String language,
    Uint8List bytes,
  ) async {
    final current = _beginSubtitleSelection();
    if (current == null) return;
    _tvPendingSubtitle = null;
    await _loadSubtitleFile(title, language, (_) async => bytes, current);
  }

  Future<(SubtitleTrack, File)> _installSubtitle(
    Uint8List bytes,
    String title,
    String language,
    bool Function() current,
  ) async {
    // Preserve the server's bytes so mpv can detect BOMs/encodings and ASS
    // styling, just as for a network subtitle. Never store the delivery URL.
    final directory = await Directory.systemTemp.createTemp(
      'jellume-subtitle-',
    );
    if (!current()) {
      await directory.delete(recursive: true);
      throw const Cancelled();
    }
    _subtitleDirectories.add(directory);
    final file = File('${directory.path}/subtitle');
    await file.writeAsBytes(bytes, flush: true);
    if (!current()) throw const Cancelled();
    if (bytes.length >= 13 && bytes[0] == 0x50 && bytes[1] == 0x47) {
      _tvSurface?.registerSup(file);
    }
    final track = SubtitleTrack.uri(
      file.uri.toString(),
      title: title,
      language: language,
    );
    _subtitleWriteRevision++;
    final added = await _applySubtitleTrack(track, current: current);
    if (!current()) throw const Cancelled();
    if (added == null) throw const FormatException('字幕加载失败，请重试');
    return (added, file);
  }

  Future<SubtitleTrack?> _attachSubtitleFile(
    SubtitleTrack track,
    bool Function() current,
  ) async {
    final previous = _subtitleAdd;
    final wait = RequestScope.linked([_openScope]);
    // Both completion and a source change release the next queued command.
    _subtitleAdd = wait.whenCancelled;
    bool valid() => !wait.cancelled && current();
    try {
      if (previous != null) await previous;
      if (!valid()) return null;
      final known = player.state.tracks.subtitle.map((t) => t.id).toSet();
      // A superseded command can still publish its ID. Keep later additions
      // queued until it returns and its track has had time to appear.
      final submitted = await Future.any([
        _writeSubtitleTrack(track, valid),
        wait.whenCancelled.then((_) => false),
      ]);
      if (!submitted || wait.cancelled) return null;
      // mpv may only log a failed sub-add. Bound the ID wait after submission.
      return await _confirmMpvSubtitle(
        track,
        known,
        wait,
      ).timeout(const Duration(seconds: 3), onTimeout: () => null);
    } on Cancelled {
      return null;
    } finally {
      if (identical(_subtitleAdd, wait.whenCancelled)) _subtitleAdd = null;
      wait.cancel();
    }
  }

  Future<SubtitleTrack?> _confirmMpvSubtitle(
    SubtitleTrack track,
    Set<String> known,
    RequestScope wait,
  ) async {
    final title = track.title ?? 'external'; // media_kit's sub-add default.
    while (!wait.cancelled) {
      final added = player.state.tracks.subtitle
          .where((t) => !known.contains(t.id) && t.title == title)
          .firstOrNull;
      if (added != null) return added;
      await wait.delay(const Duration(milliseconds: 100));
    }
    return null;
  }

  Future<void> _loadSubtitleFile(
    String name,
    String language,
    Future<Uint8List> Function(RequestScope) read,
    bool Function() selected, {
    ServerSubtitle? serverTrack,
  }) async {
    final work = _subtitleScope = RequestScope();
    bool current() => !work.cancelled && selected();
    try {
      final bytes = await read(work);
      if (!current()) return;
      if (bytes.isEmpty) throw const FormatException('字幕文件为空');
      final title = name.isEmpty
          ? 'Subtitle ${serverTrack?.index ?? ''}'
          : name;
      if (_syncWrite != null) await _syncWrite;
      if (!current()) return;
      final (added, file) = await _installSubtitle(
        bytes,
        title,
        language,
        current,
      );
      if (!current()) return;
      _rememberSyncSource(
        added,
        file,
        _SyncSource(added, file, serverTrack?.index),
      );
      if (serverTrack == null && !isBitmapSubtitleCodec(added.codec)) {
        importedCaptions[title] = file;
      }
      selectedServerSubtitle = serverTrack?.index;
      if (appleTvPlayer != null) _tvSubtitle = added;
    } catch (_) {
      if (!current()) return;
      rethrow;
    } finally {
      if (identical(_subtitleScope, work)) {
        _subtitleScope = null;
        if (current()) {
          _tvPendingSubtitle = null;
          notifyListeners();
        }
      }
    }
  }

  int? _streamIndex(String type, String trackId) {
    final index = _trackSelection.sourceStream(type, trackId)?['Index'];
    return index is int ? index : null;
  }

  Json reportBody() => {
    'ItemId': item.id,
    'MediaSourceId': source?['Id'],
    'PlaySessionId': playSessionId,
    'PositionTicks': lastPosition.inMicroseconds * 10,
    'IsPaused': _remotePaused ?? !player.state.playing,
    'CanSeek': true,
    'PlayMethod':
        _tvPlan?.playMethod ?? (transcode ? 'Transcode' : 'DirectPlay'),
    'AudioStreamIndex': appleTvPlayer == null
        ? (player.state.track.audio.id == 'no'
              ? null
              : _streamIndex('Audio', player.state.track.audio.id))
        : _tvAudioIndex,
    'SubtitleStreamIndex':
        selectedServerSubtitle ??
        _tvDolby?.subtitles?.index(player.state.track.subtitle.id) ??
        (_usesSourceTracks
            ? _streamIndex('Subtitle', player.state.track.subtitle.id)
            : -1),
  };

  void reportProgress() {
    if (ready && !closed) _reporter?.progress(reportBody());
  }

  Future<Duration> pauseForCast() async {
    await player.pause();
    final position = player.state.position;
    return position > Duration.zero ? position : lastPosition;
  }

  void recordRemotePosition(Duration position, {required bool paused}) {
    if (closed || !ready || position.isNegative) return;
    final duration = player.state.duration;
    if (duration > Duration.zero &&
        position > duration + const Duration(seconds: 2)) {
      return;
    }
    _remotePaused = paused;
    lastPosition = duration > Duration.zero && position > duration
        ? duration
        : position;
    hasValidPosition = true;
    _trakt?.update(lastPosition, _traktDuration, playing: !paused);
  }

  void releaseCastPosition() => _remotePaused = null;

  Future<void> returnFromCast() async {
    if (_remotePaused == null || closed) return;
    _remotePaused = true;
    try {
      await seek(lastPosition);
    } finally {
      releaseCastPosition();
    }
  }

  Future<void> seek(Duration position) async {
    if (closed || !ready || player.state.duration <= Duration.zero) return;
    final generation = _generation;
    final bounded = Duration(
      milliseconds: position.inMilliseconds.clamp(
        0,
        player.state.duration.inMilliseconds,
      ),
    );
    _errorTimer?.cancel();
    _timing.seek();
    if (player.state.playing) {
      _probe?.health?.seek(
        _timing.now,
        fromMs: player.state.position.inMilliseconds,
        targetMs: bounded.inMilliseconds,
      );
    }
    await player.seek(bounded);
    if (closed || generation != _generation) return;
    lastPosition = bounded;
    hasValidPosition = true;
    reportProgress();
  }

  Future<void> stop() => _stopJob ??= _stop();

  ({Duration position, Duration duration, bool completed}) get _history => (
    position: lastPosition,
    duration: player.state.duration > Duration.zero
        ? player.state.duration
        : _lastDuration,
    completed:
        ready &&
        _remotePaused == null &&
        player.state.completed &&
        error == null,
  );

  void _leavePlayback() {
    // A negotiation can update the requested position before a decoder is
    // ready. Until then keep the last position the viewer actually reached.
    if (ready) _retiredHistory = _history;
    ready = false;
  }

  void _finishHistory() {
    final history = ready ? _history : _retiredHistory ?? _history;
    _trakt?.finish(
      history.position,
      _traktDuration,
      completed: history.completed,
    );
    if (!history.completed && !hasValidPosition) return;
    app.updateUserData(server, item, {
      ...playbackHistoryPatch(
        position: history.position,
        duration: history.duration,
        completed: history.completed,
        watchedAt: DateTime.now(),
      ),
      if (traktPlan?.server.watched == true) 'Played': true,
    });
  }

  Future<void> _stop() async {
    if (closed) return;
    final body = reportBody();
    closed = true;
    _startLog?.dispose(failed: error != null);
    _probe?.dispose();
    app.removeListener(_checkPlayingAccount);
    resetCaptions();
    scope.cancel();
    _originalRelay?.close();
    _cancelSubtitleSelection();
    _generation++;
    _openScope.cancel();
    _videoRecoveryTimer?.cancel();
    applePlayer?.cancelOpening();
    _reporter?.pauseTimer();
    _errorTimer?.cancel();
    _finishHistory();
    try {
      await _decoderLogs?.cancel();
      for (final subscription in subscriptions) {
        await subscription.cancel();
      }
      await _opening;
      await _tvBuffer?.retire();
      await _cacheSpeedMonitor.stop();
      await _timingChanges;
      await _syncWrite;
      await _subtitleVisibility.stop();
      if (_defaultPlayer.platform case final NativePlayer native
          when _observingDecoder) {
        await native
            .unobserveProperty('hwdec-current')
            .catchError((Object _) {});
      }
      if (appleTvPlayer != null) await _retireTvRoute();
      try {
        await _releaseIosDolby();
        await _releaseAndroidDolby();
        await _tvSurface?.close();
      } finally {
        await _defaultPlayer.dispose();
      }
    } finally {
      for (final directory in _subtitleDirectories) {
        try {
          await directory.delete(recursive: true);
        } on FileSystemException {
          // The temporary subtitle directory may already have been evicted.
        }
      }
      _subtitleDirectories.clear();
      final cacheLease = _cacheLease;
      _cacheLease = null;
      if (cacheLease != null) {
        await cacheLease.release();
      }
      if (appleTvPlayer == null) await _finishReport(body, transcode);
    }
  }

  Future<void> _finishReport(Json body, bool encoded) {
    final reporter = _reporter;
    _reporter = null;
    if (reporter == null && !encoded) return Future.value();
    return (reporter ?? PlaybackReporter(app.api(server))).finish(
      body,
      encoded: encoded,
    );
  }

  @override
  void dispose() {
    stop();
    progress.dispose();
    _cacheSpeedMonitor.dispose();
    super.dispose();
  }
}
