import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../core/ai_service.dart';
import '../core/api.dart';
import '../core/skip_segments.dart';
import '../core/continuation.dart';
import '../core/diagnostic_report.dart';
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
import 'android_tv_surface.dart';
import 'android_tv_video.dart';
import 'apple_tv_player.dart';
import 'cache_speed.dart';
import 'hardware_decoding.dart';
import 'matroska_dolby_vision.dart';
import 'media_relay.dart';
import 'native_subtitle.dart';
import 'playback_diagnostics.dart';
import 'playback_reporter.dart';
import 'progress_recovery.dart';
import 'player_cache.dart';
import 'subtitle_sync/engine.dart';
import 'subtitle_sync/matcher.dart';
import 'subtitle_sync/rewriter.dart';
import 'translated_subtitles.dart';
import 'tv_disk_cache.dart';

export '../core/series_preferences.dart' show CaptionChoice;

part 'session_preferences.dart';
part 'session_mobile.dart';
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
  late final Player player;
  VideoController get video => _video!;
  VideoController? _video;
  final Size? androidTvDisplay;
  AndroidTvSurface? _tvSurface;
  AndroidTvSurface? get tvSurface => _tvSurface;
  late final AppleTvPlayer? appleTvPlayer;
  final RequestScope scope = RequestScope();
  RequestScope _mobileScope = RequestScope();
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
  final List<String> diagnostics = [];
  PlaybackDiagnostics _diagnostic = PlaybackDiagnostics();

  bool get _pausedForReport {
    final state = player.state;
    // A local tvOS item opens paused to select audio. Its first playing
    // state callback may arrive after play() has completed.
    return ready &&
        !state.playing &&
        !state.buffering &&
        (state.completed || appleTvPlayer?.playbackRequested != true);
  }

  bool hasReport({bool leaving = false}) =>
      app.reports != null &&
      _sameAccount &&
      !loading &&
      (leaving || error != null || _videoRecoveryTimer?.isActive != true) &&
      _diagnostic.available(error, stopped: leaving || _pausedForReport);

  DiagnosticReport? takeReport({bool leaving = false}) {
    if (!hasReport(leaving: leaving)) return null;
    if (_originalRelay case final relay?) {
      _diagnostic.observeRelay(relay);
    }
    return _diagnostic.take(
      device: app.reports!.device,
      error: error,
      source: source,
      audioTrackId: _mobileAudioChoice ?? audioTrackId,
      transcode: transcode,
      stopped: leaving || _pausedForReport,
    );
  }

  bool closed = false, ready = false, loading = true, transcode = false;
  Object? error;
  Json? source;
  String? playSessionId;
  int? bitrate;
  int _generation = 0;
  int get mediaGeneration => _generation;
  TvPlaybackPlan? _tvPlan;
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

  RequestScope? _tvScope;
  Future<Json?>? _tvCapabilities;
  int? _tvAudioIndex;
  Duration _lastDuration = Duration.zero;
  SubtitleTrack? _tvSubtitle;
  ServerSubtitle? _tvPendingSubtitle;
  String? _tvRequestedSource;
  int? _tvRequestedBitrate;
  Duration lastPosition = Duration.zero;
  bool hasValidPosition = false;
  bool? _remotePaused;
  Future<void>? _stopJob;
  RequestScope? _subtitleScope;
  int _subtitleGeneration = 0;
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
    final tv = appleTvPlayer;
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
  }) : _cacheStorage = cacheStorage ?? PlayerCacheStorage.instance {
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
    player = Player(
      configuration: configuration,
      platformPlayer: appleTvPlayer,
    );
    if (!appleTv) {
      final config = videoConfiguration ?? playbackVideoConfiguration(app);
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
      _video = VideoController(
        display == null
            ? player
            : AndroidTvVideoOutput(player, display, surface: _tvSurface),
        configuration: config,
      );
    }
    _cacheSpeedMonitor = CacheSpeedMonitor.forPlayer(player);
    _subtitleVisibility = NativeSubtitleVisibility.forPlayer(
      player,
      onCodec: _tvSurface?.selectSubtitle,
    );
    subscriptions.add(
      player.stream.position.listen((position) {
        if (closed) return;
        if (ready &&
            _remotePaused == null &&
            player.state.duration > Duration.zero &&
            position > Duration.zero) {
          lastPosition = position;
          hasValidPosition = true;
          _lastDuration = player.state.duration;
          if (error is _DecoderFailure) {
            error = null;
            notifyListeners();
          }
        }
        progress.value++;
      }),
    );
    subscriptions.add(
      player.stream.duration.listen((duration) {
        if (!closed &&
            ready &&
            _reporter != null &&
            _trakt == null &&
            traktPlan?.needsRuntime == true &&
            duration > Duration.zero &&
            !player.state.completed) {
          _startTrakt();
        }
        if (!closed && app.flag('skipSegmentButton')) notifyListeners();
      }),
    );
    subscriptions.add(
      player.stream.completed.listen((done) {
        if (closed) return;
        if (done) {
          reportProgress();
          if (ready && _remotePaused == null && error == null) {
            _trakt?.finish(lastPosition, _traktDuration, completed: true);
          }
        }
        notifyListeners();
      }),
    );
    subscriptions.add(
      player.stream.playing.listen((playing) {
        if (!playing) reportProgress();
        if (ready &&
            !closed &&
            _remotePaused == null &&
            !player.state.completed) {
          _trakt?.update(lastPosition, _traktDuration, playing: playing);
        }
        if (!closed) notifyListeners();
      }),
    );
    subscriptions.add(
      player.stream.buffering.listen((_) {
        if (!closed) notifyListeners();
      }),
    );
    if (appleTvPlayer != null) {
      subscriptions.add(
        player.stream.rate.listen((_) {
          if (!closed) progress.value++;
        }),
      );
    }
    subscriptions.add(
      player.stream.buffer.listen((_) {
        if (!closed) progress.value++;
      }),
    );
    subscriptions.add(
      player.stream.tracks.listen((_) {
        if (closed) return;
        if (ready) {
          unawaited(applyTrackPreferences().catchError((Object _) {}));
          unawaited(_subtitleVisibility.sync().catchError((Object _) {}));
        }
        notifyListeners();
      }),
    );
    subscriptions.add(
      player.stream.error.listen((message) {
        if (closed) return;
        // libmpv can emit an error while falling back from a hardware decoder.
        // A log line alone is not evidence that playback has terminated.
        diagnostics.add(
          message
              .replaceAll(RegExp(r'https?://\S+'), '[media]')
              .replaceAll(
                server.token.isEmpty ? '\u0000' : server.token,
                '[credential]',
              ),
        );
        if (diagnostics.length > 20) diagnostics.removeAt(0);
        final position = player.state.position;
        final generation = _generation;
        _errorTimer?.cancel();
        _errorTimer = Timer(const Duration(seconds: 2), () {
          if (!closed &&
              generation == _generation &&
              !player.state.completed &&
              player.state.position <= position &&
              (!ready || player.state.playing)) {
            error = _originalRelay?.strmError ?? const _DecoderFailure();
            loading = false;
            notifyListeners();
          }
        });
      }),
    );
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
    _originalRelay?.close();
    final api = app.api(server);
    // Mobile, Android TV and both Apple TV decoders enter here after selecting
    // the exact version. The original server URL stays bound to that session.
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
          );
    final relay = _originalRelay = MediaRelay.local(
      api,
      uri,
      media,
      strm: strm,
      cache: cache,
      hls: transcode,
      inspectRange: _tvSurface?.pgs?.range,
      dolbyVision: dolbyVision,
    );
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
  }) {
    _diagnostic = PlaybackDiagnostics();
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
    start: start,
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
    await player.open(_playbackMedia(url, resume), play: play && !verify);
    work.check();
    lastPosition = resume;
    if (!verify) return;
    final duration = await _openingDuration(work);
    work.check();
    if (!_sameAccount) throw const Cancelled();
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

  Future<void> retry() => appleTvPlayer == null
      ? open(
          sourceId: _mobileRequest.sourceId,
          maxBitrate: _mobileRequest.bitrate,
          position: hasValidPosition ? lastPosition : _mobileRequest.position,
          useBitratePreset: _mobileRequest.usePreset,
        )
      : open(sourceId: _tvRequestedSource, maxBitrate: _tvRequestedBitrate);

  Future<void> applyTrackPreferences() async {
    if (!_sameAccount || (!_audioPending && !_subtitlePending)) return;
    final generation = _generation;
    final savedAudio = app.preferences.getString(
      'audio/${server.id}/${source?['Id']}',
    );
    final savedSub = app.preferences.getString(
      'subtitle/${server.id}/${source?['Id']}',
    );
    final audio = player.state.tracks.audio
        .where((t) => t.id != 'auto' && t.id != 'no')
        .toList();
    final subs = player.state.tracks.subtitle;
    final preferredAudio = app.text('preferredAudioLanguage');
    final pinnedAudio =
        _mobileAudioChoice ??
        (app.flag('rememberAudioTrack') ? savedAudio : null);
    final chosenAudio =
        audio.where((t) => t.id == pinnedAudio).firstOrNull ??
        _preferredAudio?.match(audio, _audioFeatures);
    final languageAudio = audio
        .where(
          (t) => '${t.language} ${t.title}'.toLowerCase().contains(
            preferredAudio.toLowerCase(),
          ),
        )
        .firstOrNull;
    if (_audioPending && audio.isNotEmpty) {
      _audioPending = false;
      if (chosenAudio != null ||
          (preferredAudio != 'auto' && languageAudio != null)) {
        if (chosenAudio != null) _mobileAudioChoice = chosenAudio.id;
        await player.setAudioTrack(chosenAudio ?? languageAudio!);
      }
    }
    if (!_subtitlePending || generation != _generation || closed) return;
    if (remembersSeasonSubtitles) {
      try {
        if (await _restoreSeasonSubtitles(subs)) return;
      } catch (_) {
        return;
      }
      if (!_subtitlePending || generation != _generation || !_sameAccount) {
        return;
      }
    }
    final remembered = app.flag('rememberSubtitle') ? savedSub : null;
    final language = app.text('preferredSubtitleLanguage');
    if ((remembered == null || remembered == 'auto') &&
        language != 'off' &&
        app.api(server).isRemoteOrStrmJellyfinSource(source ?? {})) {
      final selected = _automaticSidecar(language, subs);
      if (selected != null) {
        // Do not delay video startup or persist this as a manual selection.
        unawaited(
          selectServerSubtitle(selected, restoring: true)
              .catchError((Object _) {}),
        );
        return;
      }
    }
    if (appleTvPlayer != null && !_usesSourceTracks) {
      _subtitlePending = false;
      if (remembered == 'no' || language == 'off') return;
      final available = serverSubtitles;
      final selected =
          available
              .where(
                (subtitle) =>
                    subtitle.preference == remembered && remembered != null,
              )
              .firstOrNull ??
          (language == 'auto'
              ? null
              : available
                    .where(
                      (subtitle) => matchesSubtitleLanguage(
                        '${subtitle.language} ${subtitle.title}',
                        language,
                      ),
                    )
                    .firstOrNull);
      if (selected != null) {
        try {
          await selectServerSubtitle(selected, restoring: true);
        } catch (_) {
          // A failed subtitle load leaves the video available.
        }
      }
      return;
    }
    if (savedSub?.startsWith('server:') != true &&
        savedSub != 'no' &&
        app.text('preferredSubtitleLanguage') != 'off' &&
        !subs.any((s) => s.id != 'auto' && s.id != 'no')) {
      return;
    }
    if (app.flag('rememberSubtitle') && savedSub != null) {
      final delivered = serverSubtitles
          .where((s) => s.preference == savedSub)
          .firstOrNull;
      if (delivered != null) {
        _subtitlePending = false;
        // A subtitle failure must not turn otherwise working video into an error.
        try {
          await selectServerSubtitle(delivered, restoring: true);
        } catch (_) {}
        return;
      }
      // Older builds saved downloaded copies of embedded streams as server:N.
      final rememberedIndex = savedSub.startsWith('server:')
          ? int.tryParse(savedSub.substring(7))
          : null;
      final sub = subs
          .where(
            (t) =>
                t.id == savedSub ||
                (rememberedIndex != null &&
                    embeddedSubtitleStream(t)?['Index'] == rememberedIndex),
          )
          .firstOrNull;
      if (rememberedIndex != null && sub == null) return;
      _subtitlePending = false;
      if (sub != null) await _applySubtitleTrack(sub);
    } else if (app.text('preferredSubtitleLanguage') == 'off') {
      _subtitlePending = false;
      await _applySubtitleTrack(SubtitleTrack.no());
    } else {
      _subtitlePending = false;
      final preference = app.text('preferredSubtitleLanguage');
      final chosen = preference == 'auto'
          ? null
          : subs
                .where(
                  (track) =>
                      track.id != 'auto' &&
                      track.id != 'no' &&
                      matchesSubtitleLanguage(
                        _subtitleMatchLabel(track),
                        preference,
                      ),
                )
                .firstOrNull;
      if (chosen != null) await _applySubtitleTrack(chosen);
    }
  }

  ServerSubtitle? _automaticSidecar(
    String language,
    List<SubtitleTrack> tracks,
  ) {
    final active = player.state.track.subtitle.id;
    if (language == 'auto' && active != 'auto' && active != 'no') return null;
    if (language != 'auto' &&
        tracks.any(
          (track) =>
              track.id != 'auto' &&
              track.id != 'no' &&
              matchesSubtitleLanguage(_subtitleMatchLabel(track), language),
        )) {
      return null;
    }
    final index = source?['DefaultSubtitleStreamIndex'];
    ServerSubtitle? first, marked;
    for (final track in serverSubtitles) {
      if (track.isExternal != true) continue;
      final stream = _streamAt('Subtitle', track.index);
      if (stream?['IsTextSubtitleStream'] == false) continue;
      final label = '${track.language} ${track.title}';
      if (language != 'auto' && !matchesSubtitleLanguage(label, language)) {
        continue;
      }
      if (index != null && track.index == index) return track;
      if (stream?['IsDefault'] == true) marked ??= track;
      first ??= track;
    }
    return marked ?? first;
  }

  String _subtitleMatchLabel(SubtitleTrack track) {
    final embedded = embeddedSubtitleStream(track);
    return [
      track.language,
      track.title,
      embedded?['DisplayTitle'],
      embedded?['DisplayLanguage'],
      embedded?['Title'],
      embedded?['Language'],
    ].whereType<String>().join(' ');
  }

  bool _isKnownNonBitmapTrack(SubtitleTrack track) {
    if (track.id == 'no' || track.uri || track.data) return true;
    if (track.codec != null && track.codec!.trim().isNotEmpty) {
      return !isBitmapSubtitleCodec(track.codec);
    }
    return false;
  }

  Future<void> _applySubtitleTrack(SubtitleTrack track) async {
    if (_isKnownNonBitmapTrack(track)) {
      await _subtitleVisibility.hide();
      if (closed) return;
    }
    await player.setSubtitleTrack(track);
    if (closed) return;
    await _subtitleVisibility.sync();
  }

  // A remux or transcode may omit tracks that exist in the original file.
  bool get _usesSourceTracks =>
      !transcode &&
      (appleTvPlayer == null || _tvPlan?.stage == TvPlaybackStage.local);

  Json? embeddedSubtitleStream(SubtitleTrack track) {
    if (!_usesSourceTracks ||
        track.data ||
        track.uri ||
        serverSubtitleIndices.containsKey(track.id)) {
      return null;
    }
    final stream = _sourceStream('Subtitle', track.id);
    return stream?['IsExternal'] == false ? stream : null;
  }

  List<ServerSubtitle> get serverSubtitles => app
      .api(server)
      .serverSubtitles(
        item.id,
        source ?? {},
        itemPath: string(item.data['Path']),
        rule: app.text('externalSubtitleRule'),
        includeEmbedded: !_usesSourceTracks,
        supportedFormats: appleTvPlayer != null && !_usesSourceTracks
            ? const {'srt', 'vtt'}
            : null,
      );

  // HLS commonly contains only the chosen rendition. A Jellyfin stream index
  // identifies the same audio even when AVFoundation renumbers its options.
  List<AudioTrack> get audioTracks {
    if (appleTvPlayer == null) {
      return player.state.tracks.audio;
    }
    final streams = objects(source?['MediaStreams']).where(
      (s) =>
          s['Type'] == 'Audio' &&
          s['Index'] is int &&
          (appleTvPlayer != null || s['IsExternal'] != true),
    );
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

  Future<void> selectAudio(AudioTrack track) async {
    if (!ready || closed) return;
    final revision = ++_audioChoiceRevision;
    final original = source?['Id'];
    final key = 'audio/${server.id}/${source?['Id']}';
    if (appleTvPlayer != null && track.id.startsWith('server:')) {
      final index = int.parse(track.id.substring(7));
      if (_tvAudioIndex != index) {
        final generation = _generation;
        final plan = _tvPlan;
        final stream = objects(source?['MediaStreams'])
            .where((s) => s['Type'] == 'Audio' && s['Index'] == index)
            .firstOrNull;
        final option = plan?.stage == TvPlaybackStage.local
            ? appleTvPlayer!.localAudioTracks[index]
            : plan?.stage == TvPlaybackStage.direct &&
                  stream != null &&
                  tvSupportsNativeAudio(stream)
            ? _directAudioTrack(plan!.source, index)
            : null;
        if (option != null) {
          try {
            await player.setAudioTrack(option);
            if (closed || generation != _generation) return;
            _tvAudioIndex = index;
            reportProgress();
          } catch (_) {
            if (closed || generation != _generation) return;
          }
        }
        if (_tvAudioIndex != index) {
          _diagnostic = PlaybackDiagnostics();
          await _scheduleTvOpen(maxBitrate: bitrate, audioIndex: index);
        }
      }
      if (closed || !ready || _tvAudioIndex != index) return;
    } else {
      error = null;
      _diagnostic.missingAudio = false;
      _mobileAudioChoice = track.id;
      _audioPending = false;
      await player.setAudioTrack(track);
    }
    if (!_sameAccount ||
        revision != _audioChoiceRevision ||
        source?['Id'] != original) {
      return;
    }
    if (app.flag('rememberAudioTrack')) {
      await _preferences?.saveAudio(
        track.id == 'auto' || track.id == 'no' ? null : _audioFeatures(track),
      );
      if (!_sameAccount || revision != _audioChoiceRevision) return;
      await app.preferences.setString(key, track.id);
    }
    if (!closed) notifyListeners();
  }

  Future<void> selectSubtitle(
    SubtitleTrack track, {
    bool overlay = false,
    bool restoring = false,
  }) async {
    cancelSync();
    if (!overlay) resetCaptions();
    if (closed || !ready) return;
    _subtitlePending = false;
    _subtitleScope?.cancel();
    final generation = ++_subtitleGeneration;
    if (_syncWrite != null) await _syncWrite;
    if (closed || generation != _subtitleGeneration) return;
    if (!restoring &&
        app.supportsDirectMediaCodec &&
        _usesSourceTracks &&
        source?['IsInfiniteStream'] != true &&
        source?['LiveStreamId'] == null) {
      final state = player.state;
      final refresh = await _subtitleVisibility.needsPausedRefresh(
        state,
        track,
      );
      if (closed || generation != _subtitleGeneration || !_sameAccount) return;
      if (refresh &&
          !player.state.playing &&
          player.state.position == state.position) {
        // Avoid reporting a user-initiated seek.
        await player.seek(state.position);
        if (closed || generation != _subtitleGeneration || !_sameAccount) {
          return;
        }
      }
    }
    if (_isKnownNonBitmapTrack(track)) {
      await _subtitleVisibility.hide();
      if (closed || generation != _subtitleGeneration) return;
    }
    await player.setSubtitleTrack(track);
    if (closed || generation != _subtitleGeneration) return;
    await _subtitleVisibility.sync();
    if (closed || generation != _subtitleGeneration) return;
    _tvPendingSubtitle = null;
    selectedServerSubtitle =
        serverSubtitleIndices[track.id] ??
        (_tvPlan?.stage == TvPlaybackStage.local
            ? _streamIndex('Subtitle', track.id)
            : null);
    if (appleTvPlayer != null) _tvSubtitle = track;
    if (!_sameAccount) return;
    if (!overlay &&
        !restoring &&
        app.flag('rememberSubtitle') &&
        !track.data &&
        !track.uri) {
      if (hasSeason) {
        await _series!.saveSubtitle(
          track.id == 'no' ? null : _nativeFeatures(track),
        );
        if (!_sameAccount || generation != _subtitleGeneration) return;
      }
      await app.preferences.setString(
        'subtitle/${server.id}/${source?['Id']}',
        selectedServerSubtitle == null
            ? track.id
            : 'server:$selectedServerSubtitle',
      );
    }
    if (!closed) notifyListeners();
  }

  Future<void> selectServerSubtitle(
    ServerSubtitle subtitle, {
    bool restoring = false,
  }) async {
    resetCaptions();
    if (closed || !ready) return;
    _subtitlePending = false;
    final cached = subtitle.index == null
        ? null
        : player.state.tracks.subtitle
              .where((t) => serverSubtitleIndices[t.id] == subtitle.index)
              .firstOrNull;
    if (cached != null) {
      await selectSubtitle(cached, restoring: true);
      if (!restoring && selectedServerSubtitle == subtitle.index) {
        await _rememberServerSubtitle(subtitle);
      }
      return;
    }
    if (appleTvPlayer != null) _tvPendingSubtitle = subtitle;
    await _loadSubtitleFile(
      subtitle.title,
      subtitle.language,
      (work) => app.api(server).subtitleBytes(subtitle.uri, work),
      serverTrack: subtitle,
      restoring: restoring,
    );
  }

  Future<void> importSubtitle(
    String title,
    String language,
    Uint8List bytes,
  ) async {
    if (closed || !ready) return;
    resetCaptions();
    _subtitlePending = false;
    _tvPendingSubtitle = null;
    await _loadSubtitleFile(title, language, (_) async => bytes);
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
    final previous = player.state.tracks.subtitle.map((t) => t.id).toSet();

    await _subtitleVisibility.hide();
    if (!current()) throw const Cancelled();
    await player.setSubtitleTrack(
      SubtitleTrack.uri(file.uri.toString(), title: title, language: language),
    );
    if (!current()) throw const Cancelled();
    await _subtitleVisibility.sync();
    // media_kit logs a failed mpv sub-add without throwing. Confirm that mpv
    // really added a track before persisting or dismissing the picker.
    for (var attempt = 0; attempt < 30 && current(); attempt++) {
      final added = player.state.tracks.subtitle
          .where((t) => !previous.contains(t.id) && t.title == title)
          .firstOrNull;
      if (added != null) {
        return (added, file);
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    if (!current()) throw const Cancelled();
    throw const FormatException('字幕加载失败，请重试');
  }

  Future<void> _loadSubtitleFile(
    String name,
    String language,
    Future<Uint8List> Function(RequestScope) read, {
    ServerSubtitle? serverTrack,
    bool restoring = false,
  }) async {
    final account = app.active;
    _subtitleScope?.cancel();
    final work = _subtitleScope = RequestScope();
    final generation = ++_subtitleGeneration;
    final mediaGeneration = _generation;
    bool current() =>
        !closed &&
        account == app.active &&
        generation == _subtitleGeneration &&
        mediaGeneration == _generation &&
        !work.cancelled;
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
      if (serverTrack?.index != null) {
        serverSubtitleIndices[added.id] = serverTrack!.index!;
      }
      if (!restoring && serverTrack != null) {
        await _rememberServerSubtitle(serverTrack);
      }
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

  Json? _sourceStream(String type, String trackId) {
    final ordinal = int.tryParse(trackId);
    if (ordinal == null || ordinal < 1) return null;
    final streams = objects(source?['MediaStreams'])
        .where((s) => s['Type'] == type && s['IsExternal'] != true);
    return streams.elementAtOrNull(ordinal - 1);
  }

  int? _streamIndex(String type, String trackId) {
    final index = _sourceStream(type, trackId)?['Index'];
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
    await player.seek(bounded);
    if (closed || generation != _generation) return;
    lastPosition = bounded;
    hasValidPosition = true;
    reportProgress();
  }

  Future<void> stop() => _stopJob ??= _stop();

  Future<void> _stop() async {
    if (closed) return;
    final wasReady = ready;
    final body = reportBody();
    closed = true;
    resetCaptions();
    scope.cancel();
    _originalRelay?.close();
    _subtitleScope?.cancel();
    _subtitleGeneration++;
    _generation++;
    _mobileScope.cancel();
    _videoRecoveryTimer?.cancel();
    appleTvPlayer?.cancelOpening();
    _tvScope?.cancel();
    _reporter?.pauseTimer();
    _errorTimer?.cancel();
    final completed =
        wasReady &&
        _remotePaused == null &&
        player.state.completed &&
        error == null;
    _trakt?.finish(lastPosition, _traktDuration, completed: completed);
    if (completed ||
        (hasValidPosition && (wasReady || appleTvPlayer != null))) {
      final duration = player.state.duration > Duration.zero
          ? player.state.duration
          : _lastDuration;
      app.updateUserData(server, item, {
        ...playbackHistoryPatch(
          position: lastPosition,
          duration: duration,
          completed: completed,
          watchedAt: DateTime.now(),
        ),
        if (traktPlan?.server.watched == true) 'Played': true,
      });
    }
    try {
      await _decoderLogs?.cancel();
      for (final subscription in subscriptions) {
        await subscription.cancel();
      }
      await _opening;
      await _cacheSpeedMonitor.stop();
      await _timingChanges;
      await _syncWrite;
      await _subtitleVisibility.stop();
      if (player.platform case final NativePlayer native
          when _observingDecoder) {
        await native
            .unobserveProperty('hwdec-current')
            .catchError((Object _) {});
      }
      if (appleTvPlayer != null) await _retireTvRoute();
      try {
        await _tvSurface?.close();
      } finally {
        await player.dispose();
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
