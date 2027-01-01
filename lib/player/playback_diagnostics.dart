import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:http/http.dart' show ClientException;
import 'package:media_kit/media_kit.dart' show PlayerLog;

import '../core/diagnostic_report.dart';
import '../core/error_reports.dart';
import '../core/http_transport.dart';
import '../core/models.dart';
import '../core/network_diagnostics.dart';
import '../core/network_policy.dart';
import '../core/strm_playback.dart';
import '../core/tvos_playback.dart';
import 'apple_tv_player.dart';
import 'media_relay.dart';
import 'playback_fields.dart';
import 'playback_health.dart';
import 'playback_negotiation.dart';
import 'playback_timing.dart';
import 'player_error_history.dart';

enum PlaybackBackend { preparation, negotiation, mpv, avPlayer, media3 }

/// The device query is asynchronous. Keep the phase, transfer and error
/// evidence from the actual triggering tick, even if playback resumes.
final class StutterSnapshot {
  StutterSnapshot._(this._tags, this._contexts);
  final _at = DateTime.now().toUtc();
  final Map<String, String> _tags;
  final Map<String, Map<String, Object>> _contexts;

  DiagnosticReport report({AndroidPlaybackEnvironment? environment}) {
    final fields = environment?.fields;
    return DiagnosticReport.stutter(
      tags: _tags,
      occurredAt: _at,
      contexts: {
        ..._contexts,
        if (fields != null && fields.isNotEmpty) 'android_playback': fields,
      },
    );
  }
}

/// The episode lookup and player handover run before the next session owns
/// diagnostics. The previous item's relay, decoder and tracks do not belong
/// to a failure here. A resume conflict dialog is not an active phase.
extension PreparationReports on PlaybackPreparation {
  PlaybackDiagnostics _attempt(PlaybackPhase stage) =>
      PlaybackDiagnostics(preparation: this)
        ..backend = PlaybackBackend.preparation
        ..timing.phase = stage;

  DiagnosticReport? failureReport(
    String device,
    Object error,
    StackTrace stack,
  ) {
    final stage = phase;
    stop();
    if (stage == null || error is Cancelled) return null;
    return (_attempt(stage)..stack = stack).take(
      device: device,
      error: error,
      source: null,
      transcode: false,
      stopped: true,
    );
  }

  void Function()? watchStartup(
    ErrorReports reports, {
    required bool Function() current,
  }) {
    if (!reports.sampling.value) return null;
    var active = true;
    late final Timer timer;
    void cancel() {
      if (!active) return;
      active = false;
      timer.cancel();
      reports.sampling.removeListener(cancel);
    }

    bool eligible() => active && current() && reports.sampling.value;
    reports.sampling.addListener(cancel);
    timer = Timer(const Duration(seconds: 5), () {
      final stage = phase;
      if (stage == null || !eligible()) return;
      pendingReportedAt = elapsedMs;
      final report = _attempt(stage).stutter(
        symptom: PlaybackSymptom.startupPending,
        source: null,
        audioTrackId: null,
        transcode: false,
        contexts: {
          'stutter_window': {'signals': PlaybackSymptom.startupPending.name},
        },
      );
      unawaited(reports.sendStutter(report, current: eligible));
    });
    return cancel;
  }
}

enum DecoderMode {
  unknown,
  hardwareRequested,
  mediaCodec,
  videoToolbox,
  software,
}

enum PlaybackRecovery {
  avPlayerToMpv,
  media3ToMpv,
  texture,
  software,
  alternateAudio,
  profile81,
  hdr10,
}

/// One per user-initiated open. Internal retries enrich the same attempt.
/// Only allowlisted fields and aggregates cross the reporting boundary.
final class PlaybackDiagnostics {
  PlaybackDiagnostics({PlaybackPreparation? preparation})
    : timing = PlaybackTiming(preparation: preparation);

  final PlaybackTiming timing;
  PlaybackBackend backend = PlaybackBackend.negotiation;
  DecoderMode decoder = DecoderMode.unknown;
  final _recoveries = <PlaybackRecovery>{};
  DateTime? _firstFallback;
  bool get hasFallback => _recoveries.isNotEmpty;
  bool videoFailure = false, audioFailure = false;
  bool missingAudio = false;
  bool _interruptedEnd = false;
  bool outputFailure = false, recovering = false;
  bool _offeredRecovery = false, _offeredFailure = false;
  bool _offeredMissingAudio = false;
  TvLocalFailure? localFailure;
  TvPlaybackStage? tvStage;
  Map<String, Object>? _avPlayer, _requestedSource, _capabilities;
  StackTrace? stack;
  String? relayStatus;
  StrmRoute? _strmRoute;
  StrmFailure? _strmFailure;
  int? _strmHttp;
  String? _hwdec;
  int? _fallbackMs;
  Map<String, Object>? _relay;
  final _logs = PlayerErrorHistory();
  final _retries = <Map<String, Object>>[];
  int _errors = 0;
  int? _lastErrorAt;
  int _negotiations = 0;
  late PlaybackNegotiation _negotiation = PlaybackNegotiation(timing);
  ({
    DateTime at,
    PlaybackPhase phase,
    String? detail,
    Map<String, Object> logs,
    Map<String, Map<String, Object>> contexts,
  })?
  _fault;
  bool get captured => _fault != null;
  void capture(Map<String, Map<String, Object>> contexts) {
    _fault ??= (
      at: DateTime.now().toUtc(),
      phase: timing.phase,
      detail: _logs.recentDetail(timing.now),
      logs: _logs.snapshot(),
      contexts: {...contexts, 'playback_timing': timing.snapshot()},
    );
  }

  void clearCapture() => _fault = null;
  bool? requestedTranscode;
  int? requestedBitrate;
  Map<String, Object>? _preset;
  bool? surfaceRequested, initialPrebuffer;
  int textureRetries = 0, decoderChanges = 0;
  bool? resumeRequested;

  void bitratePreset(int bitrate, {bool? allowed, Object? error}) {
    _preset = {
      'preset_mbps': (bitrate / 1000000).round(),
      'preset_check': error != null
          ? 'failed'
          : allowed == true
          ? 'allowed'
          : 'denied',
      if (error != null) 'preset_error': _kind(error),
      if (error case ApiException(:final status)
          when status >= 100 && status <= 599)
        'preset_http': status,
    };
  }

  void requestedSource(Json? source) {
    if (source == null) return;
    final projected = playbackSourceFields(source, null);
    _requestedSource = {...projected.tags, ...projected.fields};
  }

  ResponseObserver get negotiationObserver => _negotiation.observer;
  int? get sourceMbps => _requestedSource?['source_mbps'] as int?;
  Map<String, Object> get negotiationFields =>
      _negotiation.snapshot(started: _negotiations > 0);
  void negotiationHeaders(int status) => _negotiation.headers(status);

  void beginNegotiation() {
    _negotiations++;
    if (_negotiations == 1) return;
    // A decoder fallback can fail before even receiving the second set of
    // headers. The old backend, HTTP status and player are now historical.
    timing.retirePlayer();
    clearCapture();
    _logs.restart();
    backend = PlaybackBackend.negotiation;
    decoder = DecoderMode.unknown;
    _hwdec = relayStatus = null;
    _relay = null;
    _negotiation = PlaybackNegotiation(timing);
    tvStage = null;
    localFailure = null;
    _strmRoute = null;
    resumeRequested = surfaceRequested = initialPrebuffer = null;
  }

  void negotiationResponse(Json result, String? selectedId) {
    final selected = _negotiation.response(
      result,
      selectedId,
      transcode: requestedTranscode == true,
    );
    if (selected != null) requestedSource(selected);
  }

  void transcodeRejected(TvTranscodeRejection reason) =>
      _negotiation.transcodeRejected(reason);

  void observeAvPlayer(Map<Object?, Object?> data) {
    final fields = avPlayerFields(data);
    if (fields.isNotEmpty) _avPlayer = fields;
  }

  void observeCapabilities(Json? data) {
    _capabilities = {
      'available': data != null,
      for (final key in ['hevcHardware', 'hdr10', 'hlg', 'dolbyVision'])
        if (data?[key] case final bool supported) key: supported,
    };
  }

  void playerError() {
    _errors++;
    _lastErrorAt = timing.now;
  }

  void observeLog(PlayerLog log) => _logs.observe(log, timing);

  void observeRelay(MediaRelay relay) {
    relayStatus = relay.upstreamStatus;
    _relay = relay.metrics?.snapshot();
    _strmRoute = relay.strmRoute;
    // Retain the initial direct failure across a tvOS decoder restart.
    _strmFailure ??= relay.strmFailure;
    _strmHttp ??= relay.strmHttpStatus;
  }

  // Some decoders announce EOF after a failed read. Require independent,
  // recent relay evidence and a large remaining interval on a finite item.
  // Use the times only for this check. Neither belongs in the payload.
  bool observeCompletion(
    MediaRelay relay, {
    required Duration duration,
    required Duration position,
    required bool live,
  }) {
    if (live ||
        recovering ||
        position <= Duration.zero ||
        timing.currentProgress == null) {
      return false;
    }
    final remaining = duration - position;
    if (remaining < const Duration(seconds: 30) || remaining * 10 < duration) {
      return false;
    }
    final status = relay.upstreamStatus;
    final http = status.startsWith('HTTP-')
        ? int.tryParse(status.substring(5))
        : null;
    if (!const {'timeout', 'socket', 'TLS', 'stream-error'}.contains(status) &&
        (http == null || http < 400 || http == 416)) {
      return false;
    }
    observeRelay(relay);
    if (_relay case {'issue_age_ms': final int age, 'issues': final List issues}
        when age <= 10000 && issues.lastOrNull?['method'] == 'GET') {
      _interruptedEnd = true;
      return true;
    }
    return false;
  }

  void recordFallback(
    PlaybackRecovery step, {
    Json? source,
    String? audioTrackId,
  }) {
    // Consent can arrive hours later, when the viewer pauses or exits.
    _firstFallback ??= DateTime.now().toUtc();
    _fallbackMs ??= timing.now;
    _recoveries.add(step);
    if (_retries.length == 5) _retries.removeAt(1);
    final local = localFailure;
    _retries.add({
      'at_ms': timing.now,
      'phase': (_fault?.phase ?? timing.phase).name,
      'step': step.name,
      'backend': backend.name,
      'decoder': decoder.name,
      'open': timing.opens,
      'negotiation': _negotiations,
      'audio': ?playbackSourceFields(source, audioTrackId).tags['audio'],
      'detail': ?_logs.recentDetail(timing.now),
      if (local != null && _stages.contains(local.stage)) 'stage': local.stage,
      if (local?.code case final code? when code >= -1000 && code <= 1000)
        'mpv': code,
      if (_relay case final relay?)
        for (final field in ['last_http', 'last_relay_http', 'last_error'])
          field: ?relay[field],
    });
  }

  static const _stages = {
    'create',
    'surface',
    'option',
    'init',
    'load',
    'video',
    'output',
    'audio',
    'format',
    'play',
    'control',
    'timeout',
    'open',
    'tracks',
  };

  void observeDecoder(String mode, {bool fallback = false}) {
    if (fallback && (mode == 'no' || mode == 'software')) {
      videoFailure = true;
      recordFallback(PlaybackRecovery.software);
    }
    if (const {
      'mediacodec',
      'mediacodec-copy',
      'videotoolbox',
      'videotoolbox-copy',
      'no',
      'software',
    }.contains(mode)) {
      if (_hwdec != null && _hwdec != mode) decoderChanges++;
      _hwdec = mode;
    }
    decoder = switch (mode) {
      'mediacodec' || 'mediacodec-copy' => DecoderMode.mediaCodec,
      'videotoolbox' || 'videotoolbox-copy' => DecoderMode.videoToolbox,
      'no' || 'software' => DecoderMode.software,
      _ => decoder,
    };
  }

  bool available(Object? error, {required bool stopped}) =>
      !recovering &&
      !_offeredFailure &&
      error is! Cancelled &&
      (error != null ||
          _interruptedEnd ||
          (missingAudio
              ? !_offeredMissingAudio
              : !_offeredRecovery && stopped && hasFallback));

  DiagnosticReport? take({
    required String device,
    required Object? error,
    required Json? source,
    String? audioTrackId,
    required bool transcode,
    required bool stopped,
    Map<String, Map<String, Object>> contexts = const {},
  }) {
    if (!available(error, stopped: stopped)) return null;
    // A later terminal failure may be unrelated to the earlier recovery.
    final recovered = error == null && !missingAudio && !_interruptedEnd;
    if (recovered) {
      _offeredRecovery = true;
    } else if (error == null && missingAudio && !_interruptedEnd) {
      _offeredMissingAudio = true;
    } else {
      _offeredFailure = true;
    }
    final local = localFailure;
    final status = relayStatus;
    final http = error is ApiException
        ? error.status
        : status != null && status.startsWith('HTTP-')
        ? int.tryParse(status.substring(5))
        : null;
    final detail = _fault == null
        ? _logs.recentDetail(timing.now)
        : _fault!.detail;
    final kind =
        _negotiation.parsing &&
            error is FormatException &&
            _kind(error) == 'format'
        ? 'invalidResponse'
        : _kind(error);
    final failure = switch (error) {
      _
          when recovered &&
              _recoveries.first == PlaybackRecovery.alternateAudio =>
        'audio',
      _ when recovered && _recoveries.first == PlaybackRecovery.avPlayerToMpv =>
        'avplayer',
      _ when recovered => 'video',
      ApiException() => 'http',
      TimeoutException() => 'timeout',
      TlsException() => 'tls',
      _ when status == 'TLS' => 'tls',
      _ when status == 'timeout' => 'timeout',
      _ when http != null && http >= 300 => 'http',
      SocketException() || HttpException() || ClientException() => 'connection',
      _ when kind == 'httpPolicy' => 'policy',
      _ when status == 'stream-error' && _relay?['last_error'] == 'playlist' =>
        'playlist',
      _ when status == 'stream-error' && _relay?['last_error'] == 'range' =>
        'range',
      _ when status == 'stream-error' && _relay?['last_error'] == 'policy' =>
        'policy',
      _ when status == 'socket' || status == 'stream-error' => 'connection',
      _ when backend == PlaybackBackend.negotiation => 'negotiation',
      _ when backend == PlaybackBackend.preparation => 'preparation',
      _ when local?.stage == 'timeout' => 'timeout',
      _
          when (error == null && missingAudio) ||
              local?.stage == 'audio' ||
              kind == 'trueHdUnavailable' =>
        'audio',
      _ when local?.stage == 'format' || detail == 'noPlayableStream' =>
        'format',
      _ when detail == 'audioDecoderInit' || detail == 'audioOutputInit' =>
        'audio',
      _ when detail == 'demux' => 'demux',
      _ when audioFailure && !hasFallback => 'audio',
      _
          when detail == 'videoDecoderInit' ||
              detail == 'videoDecode' ||
              detail == 'videoOutputInit' =>
        'video',
      _
          when (videoFailure && !hasFallback) ||
              outputFailure ||
              local?.videoFailure == true =>
        'video',
      _ when backend == PlaybackBackend.avPlayer => 'avplayer',
      _ => 'playback',
    };
    final media = playbackSourceFields(
      backend == PlaybackBackend.negotiation ? null : source,
      audioTrackId,
    );
    final report = DiagnosticReport.playback(
      device: device,
      recovered: recovered,
      occurredAt: recovered ? _firstFallback : _fault?.at,
      tags: {
        ..._tags(transcode),
        ...media.tags,
        'failure': failure,
        'error_kind': _interruptedEnd && error == null
            ? 'interruptedEnd'
            : kind,
        'network_detail': ?networkErrorDetail(error),
        'source_rejection': ?_negotiation.rejection,
        if (!recovered && _fault != null) 'phase': _fault!.phase.name,
        if (backend == PlaybackBackend.negotiation)
          'server_error': ?_negotiation.serverError,
        if (!recovered && backend == PlaybackBackend.mpv)
          'player_detail': ?detail,
        if (local != null && _stages.contains(local.stage))
          'stage': local.stage,
        if (outputFailure) 'stage': 'output',
        if (local?.code case final code? when code >= -1000 && code <= 1000)
          'mpv': '$code',
        if (http != null && http >= 100 && http <= 599) 'http': '$http',
      },
      contexts: {
        ..._contexts(media.fields, error: error),
        ...contexts,
        if (!recovered) ...?_fault?.contexts,
      },
      stack: stack,
    );
    // Video may keep advancing without audio. Leave a later terminal
    // failure eligible for a fresh snapshot and its own consent decision.
    if (error == null && missingAudio) clearCapture();
    return report;
  }

  DiagnosticReport stutter({
    required PlaybackSymptom symptom,
    required Json? source,
    required String? audioTrackId,
    required bool transcode,
    required Map<String, Map<String, Object>> contexts,
  }) => captureStutter(
    symptom: symptom,
    source: source,
    audioTrackId: audioTrackId,
    transcode: transcode,
    contexts: contexts,
  ).report();

  StutterSnapshot captureStutter({
    required PlaybackSymptom symptom,
    required Json? source,
    required String? audioTrackId,
    required bool transcode,
    required Map<String, Map<String, Object>> contexts,
  }) {
    final media = playbackSourceFields(
      backend == PlaybackBackend.negotiation ? null : source,
      audioTrackId,
    );
    final resolved = contexts['stutter_window']?['resolved_symptom'];
    return StutterSnapshot._(
      {
        ..._tags(transcode),
        ...media.tags,
        'symptom': symptom.name,
        if (resolved is String &&
            PlaybackSymptom.values.any((s) => s.name == resolved))
          'resolved_symptom': resolved,
      },
      {..._contexts(media.fields), ...contexts},
    );
  }

  Map<String, String> _tags(bool transcode) => {
    'phase': timing.phase.name,
    'backend': backend.name,
    'decoder': decoder.name,
    'hwdec': ?_hwdec,
    if (_relay?['issue_age_ms'] case final int age when age <= 10000)
      'relay_detail': ?_relay?['last_issue'] as String?,
    if (backend != PlaybackBackend.preparation)
      'delivery':
          transcode ||
              (backend == PlaybackBackend.negotiation &&
                  requestedTranscode == true)
          ? 'transcode'
          : 'original',
    if (_strmRoute case final route?) 'strm_route': route.name,
    if (_strmFailure case final failure?) 'strm_direct_failure': failure.name,
    if (_strmHttp case final code? when code >= 100 && code <= 599)
      'strm_direct_http': '$code',
    if (hasFallback) 'fallback': _recoveries.map((step) => step.name).join(','),
  };

  Map<String, Map<String, Object>> _contexts(
    Map<String, Object> source, {
    Object? error,
  }) => {
    'playback_timing': timing.snapshot(),
    if (backend == PlaybackBackend.negotiation)
      'requested_source': ?_requestedSource,
    'playback_errors': {
      'video': videoFailure,
      'output': outputFailure,
      'audio': audioFailure,
      'missing_audio': missingAudio,
      if (_interruptedEnd) 'interrupted_end': true,
      'player_errors': _errors,
      'last_player_error_at_ms': ?_lastErrorAt,
      ...(_fault?.logs ?? _logs.snapshot()),
      if (error case SocketException(osError: OSError(errorCode: final errno))
          when errno >= -255 && errno <= 255)
        'errno': errno,
    },
    if (source.isNotEmpty) 'media_source': source,
    'playback_attempt': {
      ...?_preset,
      'requested_transcode': ?requestedTranscode,
      if (requestedBitrate case final int rate
          when rate > 0 && rate <= 1000000000)
        'requested_mbps': (rate / 1000000).round(),
      'resume': ?resumeRequested,
      'negotiations': _negotiations,
      ...negotiationFields,
      if (_retries.isNotEmpty) 'retries': _retries.toList(),
      'surface_requested': ?surfaceRequested,
      'initial_prebuffer': ?initialPrebuffer,
      'texture_retries': textureRetries,
      'decoder_changes': decoderChanges,
      'fallback_at_ms': ?_fallbackMs,
    },
    'media_relay': ?_relay,
    'av_player': ?_avPlayer,
    'tv_capabilities': ?_capabilities,
  };

  static String _kind(Object? error) => switch (error) {
    null => 'none',
    ApiException() => 'http',
    TimeoutException() => 'timeout',
    HandshakeException() => 'handshake',
    TlsException() => 'tls',
    SocketException() => 'socket',
    HttpException() => 'httpStream',
    ClientException() => 'client',
    FileSystemException() => 'file',
    PlatformException() => 'platform',
    MissingPluginException() => 'plugin',
    TvLocalFailure() => 'tvLocal',
    FormatException(:final message) => switch (message) {
      httpPolicyMessage || mediaHttpConsentMessage => 'httpPolicy',
      '服务器没有返回可用的媒体版本' => 'missingSource',
      '服务器无法提供所选码率，请检查转码权限' => 'transcodeUnavailable',
      '服务器未提供可直接播放的原片，请更换媒体版本或手动选择固定码率' => 'directUnavailable',
      '视频解码或媒体连接失败，请重试或更换媒体版本' => 'player',
      '服务器响应过大' => 'responseSize',
      '媒体地址协议无效' => 'mediaUrl',
      '当前设备无法解码所选 TrueHD 音轨，请更换音轨或手动选择固定码率' => 'trueHdUnavailable',
      '服务器重定向过多' => 'redirect',
      'STRM 直链播放失败，请重试或在服务器菜单中改为自动' => 'strmDirect',
      '此 STRM 片源没有可安全使用的直链，请在服务器菜单中更改 STRM 播放方式' => 'strmUnavailable',
      '字幕加载失败，请重试' => 'subtitle',
      _ => 'format',
    },
    StateError() => 'state',
    ArgumentError() => 'argument',
    UnsupportedError() => 'unsupported',
    _ => 'other',
  };
}
