part of 'session.dart';

/// A probe belongs to one queued open, including the wait for the old route.
/// The timing record belongs to the entire attempt, including fallback opens.
final class _PlaybackProbe {
  _PlaybackProbe(this.session, this.generation)
    : reports = session.app.reports!,
      timing = session._timing;

  final PlaybackSession session;
  final int generation;
  final ErrorReports reports;
  final PlaybackTiming timing;
  Timer? _timer;
  PlaybackHealth? health;
  bool _reading = false, _polling = false, _disposed = false;
  final _environment = AndroidPlaybackEnvironment();
  MpvMetrics? _mpv;
  int? _mpvAt, _readMs;
  final _missing = <String, int>{};
  bool get _current => !_disposed && session._isCurrentOpen(generation);
  bool get _tv =>
      session.androidTvDisplay != null &&
      session.appleTvPlayer == null &&
      reports.supportsStutterReports;

  void start() {
    if (Platform.isAndroid) unawaited(_refreshEnvironment());
    if (!_tv) return;
    reports.sampling.addListener(_samplingChanged);
    if (reports.sampling.value) _enable(fresh: !timing.opened);
  }

  void _samplingChanged() {
    _disable();
    if (_current && reports.sampling.value) _enable(fresh: false);
  }

  void _enable({required bool fresh}) {
    health = PlaybackHealth(
      start: fresh ? 0 : timing.now,
      resumed: !fresh,
      pendingReportedAt: fresh ? timing.preparation?.pendingReportedAt : null,
    );
    SchedulerBinding.instance.addTimingsCallback(_frames);
    _timer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => unawaited(_poll()),
    );
  }

  void _disable() {
    if (_timer == null) return;
    _timer!.cancel();
    _timer = null;
    health = null;
    resetDecoder();
    SchedulerBinding.instance.removeTimingsCallback(_frames);
  }

  void resetDecoder() {
    _mpv = null;
    _mpvAt = null;
    _missing.clear();
  }

  void dispose() {
    _disposed = true;
    _disable();
    if (_tv) reports.sampling.removeListener(_samplingChanged);
  }

  void _frames(List<FrameTiming> timings) {
    final observer = health;
    if (observer == null || !_visible) return;
    final hz = session.diagnosticView?.refreshHz ?? 0;
    final budget = hz >= 20 && hz <= 480 ? (1000000 / hz).round() : 16667;
    for (final frame in timings) {
      observer.frame(
        frame.buildDuration.inMicroseconds,
        frame.rasterDuration.inMicroseconds,
        budget,
      );
    }
  }

  bool get _visible =>
      _current &&
      session.diagnosticView?.visible != false &&
      session._remotePaused == null &&
      session.error == null &&
      (session.loading ||
          session.recoveringVideo ||
          !session.player.state.completed);

  Future<void> _refreshEnvironment({bool periodic = false}) =>
      _environment.refresh(() => timing.now, periodic: periodic);

  Future<MpvMetrics?> _readMpv(PlaybackHealth? observer) async {
    final native = session.player.platform;
    if (_reading || !timing.opened || native is! NativePlayer) return null;
    final revision = observer?.revision;
    final open = timing.opens;
    bool current() =>
        _current &&
        timing.opened &&
        timing.opens == open &&
        identical(observer, health) &&
        observer?.revision == revision;
    _reading = true;
    final started = timing.now;
    try {
      // _openMedia is reached only after the player/controller initialized.
      // Check the generation directly before each synchronous native read.
      final metrics = await MpvMetrics.read(
        (name) async {
          // Some builds never provide e.g. disk-cache or display-sync data.
          // Avoid repeated calls for missing properties during long playback.
          if (observer != null && started < (_missing[name] ?? 0)) return '';
          final value = await native.getProperty(
            name,
            waitForInitialization: false,
          );
          if (value.isEmpty &&
              timing.hasVideo &&
              !MpvMetrics.counters.containsKey(name) &&
              current()) {
            _missing[name] = started + 30000;
          }
          return value;
        },
        current: current,
        includeClocks: observer != null,
      );
      if (!current()) return null;
      _mpv = metrics;
      _mpvAt = timing.now;
      _readMs = _mpvAt! - started;
      if (metrics.hwdec case final mode?) {
        session._diagnostic.observeDecoder(mode);
      }
      return metrics;
    } catch (_) {
      return null;
    } finally {
      _reading = false;
    }
  }

  // A failure can still be previewed when automatic reporting is off. Read
  // once during the existing error grace period, never block the prompt.
  void playerError() {
    if (!_current || (_mpvAt != null && timing.now - _mpvAt! < 1000)) return;
    if (Platform.isAndroid) unawaited(_refreshEnvironment());
    unawaited(_readMpv(health));
  }

  Future<void> _poll() async {
    final observer = health;
    if (_polling || observer == null || !_current) return;
    final now = timing.now;
    if (!_visible) {
      observer.suspend(now);
      return;
    }
    bool active() =>
        _visible && identical(observer, health) && reports.sampling.value;
    _polling = true;
    try {
      final recovering = session.recoveringVideo;
      final loading = session.loading || !timing.opened;
      final revision = observer.revision;
      final read =
          !recovering &&
          timing.opened &&
          session.player.state.playing &&
          (_mpvAt == null || now - _mpvAt! >= 1800);
      final metrics = read ? await _readMpv(observer) : null;
      if (!active() || revision != observer.revision) return;
      final state = session.player.state;
      final surface = session.tvSurface;
      final streams = session.source?['MediaStreams'];
      final expectsVideo =
          session.item.data['MediaType'] != 'Audio' &&
          (timing.hasVideo ||
              session.item.data['MediaType'] == 'Video' ||
              (streams is List &&
                  streams.whereType<Map>().any(
                    (stream) =>
                        stream['Type'] == 'Video' &&
                        stream['IsExternal'] != true &&
                        stream['IsAttachedPic'] != true,
                  )));
      final symptom = observer.sample(
        now: timing.now,
        loading: loading,
        playing: state.playing,
        bufferingNow: state.buffering,
        firstProgress: timing.currentProgress,
        positionMs: state.position.inMilliseconds,
        rate: state.rate,
        recovering: recovering,
        videoPending:
            expectsVideo &&
            (!timing.hasVideo ||
                (surface != null && surface.active && !surface.attached) ||
                _mpv?.outputUnavailable == true),
        mpv: metrics,
        bufferAheadMs: state.buffer > Duration.zero && timing.opened
            ? (state.buffer - state.position).inMilliseconds
            : null,
        cacheKiBs: timing.opened ? session.cacheSpeed.value ~/ 1024 : null,
        phase: timing.phase,
        relay: session._diagnostic.backend == PlaybackBackend.negotiation
            ? null
            : session._originalRelay?.metrics,
      );
      if (symptom == null) {
        if (Platform.isAndroid && state.playing && !state.completed) {
          unawaited(_refreshEnvironment(periodic: true));
        }
        return;
      }
      final sampledRevision = observer.revision;
      bool eligible() =>
          active() &&
          observer.revision == sampledRevision &&
          (session.loading ||
              !timing.opened ||
              session.recoveringVideo ||
              session.player.state.playing);
      if (!eligible()) return;
      final diagnostic = session._diagnostic;
      if (diagnostic.backend != PlaybackBackend.negotiation &&
          session._originalRelay != null) {
        diagnostic.observeRelay(session._originalRelay!);
      }
      final snapshot = diagnostic.captureStutter(
        symptom: symptom,
        source: session.source,
        audioTrackId: session._mobileAudioChoice ?? session.audioTrackId,
        transcode: session.transcode,
        contexts: {...contexts(), 'stutter_window': observer.window},
      );
      if (Platform.isAndroid) await _refreshEnvironment();
      if (!eligible()) return;
      final report = snapshot.report(environment: _environment);
      unawaited(reports.sendStutter(report, current: eligible));
    } catch (_) {
      // Sampling, including malformed media metadata, must be best effort.
    } finally {
      _polling = false;
    }
  }

  Map<String, Map<String, Object>> contexts() {
    final s = session;
    final app = s.app;
    final view = s.diagnosticView;
    final display = s.androidTvDisplay;
    final proxy = app.networkProxy;
    final plan = s._cacheLease?.plan;
    final tv = s.appleTvPlayer;
    final surface = s.tvSurface;
    final dolby = s._dolby?.stream;
    return {
      if (_environment.fields.isNotEmpty)
        'android_playback': _environment.fields,
      if (_mpv case final mpv?)
        'mpv': {
          ...mpv.snapshot(),
          'age_ms': timing.now - _mpvAt!,
          'read_ms': ?_readMs,
        },
      if (timing.opened)
        'player_state': {
          ...playbackStateFields(s.player.state),
          'cache_kib_s': s.cacheSpeed.value ~/ 1024,
        },
      'playback_setup': {
        if (const {'jellyfin', 'emby'}.contains(s.server.protocol))
          'server_type': s.server.protocol,
        'server_https': s.server.address.startsWith('https://'),
        'proxy': proxy.blocked
            ? 'unavailable'
            : proxy.enabled
            ? proxy.type.name
            : 'off',
        'loading': s.loading,
        'ready': s.ready,
        'hardware_preferred': app.flag('preferHwDecode'),
        'recovering': s.recoveringVideo,
        if (s.androidDolby case final player?) ...{
          'output': 'surface',
          'dv_decoder_profile': ?player.profile,
        },
        if (tv != null) ...{
          'tv_route': ?s._diagnostic.tvStage?.name,
          'ram_forward_mib': tv.forwardCacheMiB,
          'ram_back_mib': tv.backCacheMiB,
        },
        if (display != null) ...{
          if (display.isFinite && !display.isEmpty) ...{
            'ui_width': display.width.round(),
            'ui_height': display.height.round(),
          },
          'skia_requested': app.flag('tvSkia'),
          'direct_supported': app.supportsDirectMediaCodec,
          'direct_requested': app.flag('preferDirectMediaCodec'),
          if (s.androidDolby == null)
            'output': surface?.active == true ? 'surface' : 'texture',
          'surface_attached':
              s.androidDolby?.profile != null || surface?.attached == true,
          'pgs_overlay': surface?.hasPgsOverlay == true,
          if (surface != null) ...{
            'texture_reason': ?surface.textureReason?.name,
            'surface_attachments': surface.attachments,
            'surface_losses': surface.losses,
          },
          'dv_probe': dolby != null,
          'dv_supported': dolby?.supported == true,
          'dv_mode': ?dolby?.mode.name,
        },
        if (view != null) ...{
          if (view.refreshHz > 0 && view.refreshHz <= 480)
            'refresh_hz': (view.refreshHz * 100).round() / 100,
          'controls': view.controls,
          'danmaku': view.danmaku,
          'danmaku_loading': view.danmakuLoading,
        },
        'translated_subtitles': s.captions != null,
        'subtitle_pending': s._subtitleScope != null || s._subtitlePending,
        'server_subtitle': s.selectedServerSubtitle != null,
        if (plan != null && timing.opened && s.androidDolby == null) ...{
          'disk_cache': plan.onDisk,
          'cache_reduced': plan.totalBytes < plan.requestedBytes,
          'forward_mib': plan.forwardBytes ~/ PlayerCachePolicy.bytesPerMB,
          'back_mib': plan.backBytes ~/ PlayerCachePolicy.bytesPerMB,
        },
      },
    };
  }
}
