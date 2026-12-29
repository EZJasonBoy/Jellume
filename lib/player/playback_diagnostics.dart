import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:http/http.dart' show ClientException;
import 'package:media_kit/media_kit.dart' show PlayerLog;

import '../core/diagnostic_report.dart';
import '../core/http_transport.dart';
import '../core/models.dart';
import '../core/network_policy.dart';
import '../core/strm_playback.dart';
import '../core/tvos_media_compatibility.dart';
import 'apple_tv_player.dart';
import 'media_relay.dart';
import 'playback_fields.dart';
import 'playback_health.dart';
import 'playback_timing.dart';

enum PlaybackBackend { negotiation, mpv, avPlayer }

enum DecoderMode {
  unknown,
  hardwareRequested,
  mediaCodec,
  videoToolbox,
  software,
}

enum PlaybackRecovery {
  avPlayerToMpv,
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
  bool outputFailure = false, recovering = false;
  bool _offeredRecovery = false, _offeredFailure = false;
  TvLocalFailure? localFailure;
  TvPlaybackStage? tvStage;
  Map<String, Object>? _avPlayer, _requestedSource;
  StackTrace? stack;
  String? relayStatus;
  StrmRoute? _strmRoute;
  StrmFailure? _strmFailure;
  int? _strmHttp;
  String? _hwdec;
  int? _fallbackMs;
  Map<String, Object>? _relay;
  final _logCounts = <String, int>{};
  int _errors = 0;
  int? _lastErrorAt;
  String? _lastComponent;
  int? _negotiationStatus, _negotiationHeaders;
  int? versions;
  bool? selectedSourceFound, sessionReturned, transcodeOffered;
  bool? requestedTranscode;
  int? requestedBitrate;
  bool? surfaceRequested, initialPrebuffer;
  int textureRetries = 0, decoderChanges = 0;
  bool? resumeRequested;

  void requestedSource(Json? source) {
    if (source == null) return;
    final projected = playbackSourceFields(source, null);
    _requestedSource = {...projected.tags, ...projected.fields};
  }

  void negotiationHeaders(int status) {
    if (status >= 100 && status <= 599) _negotiationStatus = status;
    _negotiationHeaders = timing.now;
  }

  void observeAvPlayer(Map<Object?, Object?> data) {
    final fields = avPlayerFields(data);
    if (fields.isNotEmpty) _avPlayer = fields;
  }

  void playerError() {
    _errors++;
    _lastErrorAt = timing.now;
  }

  void observeLog(PlayerLog log) {
    if (log.level != 'error' && log.level != 'fatal') return;
    final component = switch (log.prefix.split('/').first) {
      'vd' => 'video_decoder',
      'ad' => 'audio_decoder',
      'vo' => 'video_output',
      'ao' => 'audio_output',
      'demux' || 'lavf' => 'demux',
      'stream' || 'network' => 'stream',
      'cplayer' => 'player',
      'ffmpeg' => switch (log.prefix) {
        'ffmpeg/video' => 'ffmpeg_video',
        'ffmpeg/audio' => 'ffmpeg_audio',
        _ => 'ffmpeg',
      },
      'sub' || 'osd' => 'subtitles',
      _ => 'other',
    };
    _lastComponent = component;
    _logCounts[component] = (_logCounts[component] ?? 0) + 1;
  }

  void observeRelay(MediaRelay relay) {
    relayStatus = relay.upstreamStatus;
    _relay = relay.metrics?.snapshot();
    _strmRoute = relay.strmRoute;
    // Retain the initial direct failure across a tvOS decoder restart.
    _strmFailure ??= relay.strmFailure;
    _strmHttp ??= relay.strmHttpStatus;
  }

  void recordFallback(PlaybackRecovery step) {
    // Consent can arrive hours later, when the viewer pauses or exits.
    _firstFallback ??= DateTime.now().toUtc();
    _fallbackMs ??= timing.now;
    _recoveries.add(step);
  }

  void observeDecoder(String mode, {bool fallback = false}) {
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
    if (fallback && decoder == DecoderMode.software) {
      videoFailure = true;
      recordFallback(PlaybackRecovery.software);
    }
  }

  bool available(Object? error, {required bool stopped}) =>
      !recovering &&
      !_offeredFailure &&
      error is! Cancelled &&
      (error != null ||
          missingAudio ||
          (!_offeredRecovery && stopped && hasFallback));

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
    final recovered = error == null && !missingAudio;
    if (recovered) {
      _offeredRecovery = true;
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
    final failure = switch (error) {
      ApiException() => 'http',
      TimeoutException() => 'timeout',
      TlsException() => 'tls',
      _ when status == 'TLS' => 'tls',
      _ when status == 'timeout' => 'timeout',
      _ when http != null && http >= 300 => 'http',
      SocketException() || HttpException() || ClientException() => 'connection',
      _ when status == 'socket' || status == 'stream-error' => 'connection',
      _ when backend == PlaybackBackend.negotiation => 'negotiation',
      _ when local?.stage == 'timeout' => 'timeout',
      _ when missingAudio || audioFailure || local?.stage == 'audio' => 'audio',
      _ when videoFailure || outputFailure || local?.videoFailure == true =>
        'video',
      _ when backend == PlaybackBackend.avPlayer => 'avplayer',
      _ => 'playback',
    };
    final media = playbackSourceFields(
      backend == PlaybackBackend.negotiation ? null : source,
      audioTrackId,
    );
    return DiagnosticReport.playback(
      device: device,
      recovered: recovered,
      occurredAt: recovered ? _firstFallback : null,
      tags: {
        ..._tags(transcode),
        ...media.tags,
        'failure': failure,
        'error_kind': _kind(error),
        if (local != null &&
            const {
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
            }.contains(local.stage))
          'stage': local.stage,
        if (outputFailure) 'stage': 'output',
        if (local?.code case final code? when code >= -1000 && code <= 1000)
          'mpv': '$code',
        if (http != null && http >= 100 && http <= 599) 'http': '$http',
      },
      contexts: {
        ..._contexts(media.fields, error: error),
        ...contexts,
      },
      stack: stack,
    );
  }

  DiagnosticReport stutter({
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
    return DiagnosticReport.stutter(
      tags: {..._tags(transcode), ...media.tags, 'symptom': symptom.name},
      contexts: {..._contexts(media.fields), ...contexts},
    );
  }

  Map<String, String> _tags(bool transcode) => {
    'phase': timing.phase.name,
    'backend': backend.name,
    'decoder': decoder.name,
    'hwdec': ?_hwdec,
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
      'player_errors': _errors,
      'last_player_error_at_ms': ?_lastErrorAt,
      'last_component': ?_lastComponent,
      if (error case SocketException(osError: OSError(errorCode: final errno))
          when errno >= -255 && errno <= 255)
        'errno': errno,
      for (final entry in _logCounts.entries)
        '${entry.key}_errors': entry.value,
    },
    if (source.isNotEmpty) 'media_source': source,
    'playback_attempt': {
      'requested_transcode': ?requestedTranscode,
      if (requestedBitrate case final int rate
          when rate > 0 && rate <= 1000000000)
        'requested_mbps': (rate / 1000000).round(),
      'resume': ?resumeRequested,
      'negotiation_http': ?_negotiationStatus,
      'negotiation_headers_at_ms': ?_negotiationHeaders,
      'versions': ?versions,
      'selected_source_found': ?selectedSourceFound,
      'session_returned': ?sessionReturned,
      'transcode_offered': ?transcodeOffered,
      'surface_requested': ?surfaceRequested,
      'initial_prebuffer': ?initialPrebuffer,
      'texture_retries': textureRetries,
      'decoder_changes': decoderChanges,
      'fallback_at_ms': ?_fallbackMs,
    },
    'media_relay': ?_relay,
    'av_player': ?_avPlayer,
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
      '字幕加载失败，请重试' => 'subtitle',
      _ => 'format',
    },
    StateError() => 'state',
    ArgumentError() => 'argument',
    UnsupportedError() => 'unsupported',
    _ => 'other',
  };
}
