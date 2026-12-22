import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' show ClientException;

import '../core/diagnostic_report.dart';
import '../core/http_transport.dart';
import '../core/models.dart';
import '../core/strm_playback.dart';
import 'apple_tv_player.dart';
import 'media_relay.dart';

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
/// Raw player logs, error strings, item identities and URIs are never inputs.
final class PlaybackDiagnostics {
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
  StackTrace? stack;
  String? relayStatus;
  StrmRoute? _strmRoute;
  StrmFailure? _strmFailure;
  int? _strmHttp;

  void observeRelay(MediaRelay relay) {
    relayStatus = relay.upstreamStatus;
    _strmRoute = relay.strmRoute;
    // Retain the initial direct failure across a tvOS decoder restart.
    _strmFailure ??= relay.strmFailure;
    _strmHttp ??= relay.strmHttpStatus;
  }

  void recordFallback(PlaybackRecovery step) {
    // Consent can arrive hours later, when the viewer pauses or exits.
    _firstFallback ??= DateTime.now().toUtc();
    _recoveries.add(step);
  }

  void observeDecoder(String mode, {bool fallback = false}) {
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
      HandshakeException() => 'tls',
      _ when status == 'TLS' => 'tls',
      _ when status == 'timeout' => 'timeout',
      _ when http != null && http >= 300 => 'http',
      SocketException() || HttpException() || ClientException() => 'connection',
      _ when status == 'socket' || status == 'stream-error' => 'connection',
      _ when backend == PlaybackBackend.negotiation => 'negotiation',
      _ when local?.stage == 'timeout' => 'timeout',
      _ when missingAudio || audioFailure || local?.stage == 'audio' => 'audio',
      _ when videoFailure || local?.videoFailure == true => 'video',
      _ when backend == PlaybackBackend.avPlayer => 'avplayer',
      _ => 'playback',
    };
    final tags = {
      'failure': failure,
      'backend': backend.name,
      'decoder': decoder.name,
      'delivery': transcode ? 'transcode' : 'original',
      if (_strmRoute case final route?) 'strm_route': route.name,
      if (_strmFailure case final failure?) 'strm_direct_failure': failure.name,
      if (_strmHttp case final code? when code >= 100 && code <= 599)
        'strm_direct_http': '$code',
      if (hasFallback)
        'fallback': _recoveries.map((step) => step.name).join(','),
      if (local != null) 'stage': local.stage,
      if (outputFailure) 'stage': 'output',
      if (local?.code case final code?) 'mpv': '$code',
      if (http != null && http >= 100 && http <= 599) 'http': '$http',
      if (backend != PlaybackBackend.negotiation && source != null)
        ..._mediaTags(source, audioTrackId),
    };
    return DiagnosticReport.playback(
      device: device,
      recovered: recovered,
      occurredAt: recovered ? _firstFallback : null,
      tags: tags,
      stack: stack,
    );
  }

  static Map<String, String> _mediaTags(Json source, String? audioTrackId) {
    const formats = {
      'mp4',
      'm4v',
      'mkv',
      'mov',
      'avi',
      'mp3',
      'ts',
      'm2ts',
      'webm',
      'flv',
      'ogg',
      'flac',
      'wav',
      'm4a',
      'm3u8',
      'hls',
      'wmv',
      'asf',
      'mpeg',
      'mpg',
    };
    const codecs = {
      'av1',
      'h264',
      'avc',
      'hevc',
      'h265',
      'dvhe',
      'vp8',
      'vp9',
      'mpeg2video',
      'mpeg4',
      'vc1',
      'aac',
      'ac3',
      'eac3',
      'truehd',
      'dts',
      'flac',
      'mp3',
      'opus',
      'vorbis',
      'alac',
      'pcm',
      'pcm_s16le',
      'pcm_s24le',
    };
    final streams = objects(source['MediaStreams']);
    final video = streams.where((s) => s['Type'] == 'Video').firstOrNull;
    final audioTracks = streams.where((s) => s['Type'] == 'Audio');
    final ordinal = int.tryParse(audioTrackId ?? '');
    final audio = switch (audioTrackId) {
      'no' => null,
      String id when id.startsWith('server:') =>
        audioTracks.where((s) => 'server:${s['Index']}' == id).firstOrNull,
      _ when ordinal != null && ordinal > 0 =>
        audioTracks
            .where((s) => s['IsExternal'] != true)
            .elementAtOrNull(ordinal - 1),
      _ =>
        audioTracks.where((s) => s['IsDefault'] == true).firstOrNull ??
            audioTracks.firstOrNull,
    };
    final container = string(source['Container']).toLowerCase();
    final videoCodec = string(video?['Codec']).toLowerCase();
    final audioCodec = string(audio?['Codec']).toLowerCase();
    final range = string(video?['VideoRangeType']).toUpperCase();
    return {
      if (formats.contains(container)) 'container': container,
      if (codecs.contains(videoCodec)) 'video': videoCodec,
      if (codecs.contains(audioCodec)) 'audio': audioCodec,
      if (const {
        'SDR',
        'HDR',
        'HDR10',
        'HDR10PLUS',
        'HLG',
        'DOVI',
        'DOVIWITHHDR10',
        'DOVIWITHSDR',
      }.contains(range))
        'range': range,
      if (video?['Width'] case int w when w > 0 && w <= 32768)
        if (video?['Height'] case int h when h > 0 && h <= 32768)
          'resolution': '$w×$h',
      if (video?['BitDepth'] case int depth when depth > 0 && depth <= 16)
        'depth': '$depth',
    };
  }
}
