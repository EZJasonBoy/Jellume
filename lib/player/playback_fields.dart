import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import '../core/models.dart';

/// Only these literal values may be copied from server or decoder metadata.
/// In particular a track's id can itself be a signed URL or a subtitle.
String? _known(Object? value, Set<String> allowed) {
  if (value is! String || value.length > 48) return null;
  final key = value.trim().toLowerCase();
  return allowed.contains(key) ? key : null;
}

int? _bounded(Object? value, int max) =>
    value is int && value > 0 && value <= max ? value : null;

double? _fps(Object? raw) {
  final fps = number(raw);
  return fps > 0 && fps <= 480 ? (fps * 1000).round() / 1000 : null;
}

const _codecs = {
  'av1',
  'av01',
  'h264',
  'h.264',
  'avc',
  'avc1',
  'hevc',
  'h265',
  'h.265',
  'hvc1',
  'hev1',
  'dvhe',
  'dvh1',
  'vp8',
  'vp9',
  'vp09',
  'mpeg2video',
  'mpeg4',
  'vc1',
  'aac',
  'ac3',
  'eac3',
  'truehd',
  'dts',
  'dca',
  'flac',
  'mp3',
  'opus',
  'vorbis',
  'alac',
  'pcm',
  'pcm_s16le',
  'pcm_s24le',
};

/// The source can differ from the actual decoded format after transcoding.
({Map<String, String> tags, Map<String, Object> fields}) playbackSourceFields(
  Json? source,
  String? audioTrackId,
) {
  if (source == null) return (tags: const {}, fields: const {});
  final streams = source['MediaStreams'];
  final tracks = streams is List ? streams.whereType<Map>() : const <Map>[];
  final video = tracks
      .where((s) => s['Type'] == 'Video' && s['IsExternal'] != true)
      .firstOrNull;
  final audioTracks = tracks.where((s) => s['Type'] == 'Audio');
  final ordinal = int.tryParse(audioTrackId ?? '');
  final audio = switch (audioTrackId) {
    'no' => null,
    String id when id.startsWith('server:') =>
      audioTracks
          .where((s) => s['Index'] is int && 'server:${s['Index']}' == id)
          .firstOrNull,
    _ when ordinal != null && ordinal > 0 =>
      audioTracks
          .where((s) => s['IsExternal'] != true)
          .elementAtOrNull(ordinal - 1),
    _ =>
      audioTracks.where((s) => s['IsDefault'] == true).firstOrNull ??
          audioTracks.firstOrNull,
  };
  final container = string(source['Container']);
  final width = _bounded(video?['Width'], 32768);
  final height = _bounded(video?['Height'], 32768);
  final dv = video?['DvProfile'];
  final profile = number(
    dv is String && dv.length <= 5 ? double.tryParse(dv) : dv,
  );
  return (
    tags: {
      'container': ?_known(
        container.length <= 64 ? container.split(',').first : null,
        const {
          'mp4',
          'm4v',
          'mkv',
          'matroska',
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
          'strm',
        },
      ),
      'video': ?_known(video?['Codec'], _codecs),
      'audio': ?_known(audio?['Codec'], _codecs),
      'range': ?_known(video?['VideoRangeType'] ?? video?['VideoRange'], const {
        'sdr',
        'hdr',
        'hdr10',
        'hdr10plus',
        'hlg',
        'dovi',
        'doviwithhdr10',
        'doviwithsdr',
        'doviwithhlg',
        'doviwithhdr10plus',
      })?.toUpperCase(),
      if (width != null && height != null) 'resolution': '$width×$height',
      if (_bounded(video?['BitDepth'], 16) case final depth?) 'depth': '$depth',
    },
    fields: {
      for (final key in [
        'SupportsDirectPlay',
        'SupportsDirectStream',
        'SupportsTranscoding',
        'IsRemote',
        'RequiresOpening',
      ])
        if (source[key] case final bool value) key: value,
      'live':
          source['IsInfiniteStream'] == true || source['LiveStreamId'] != null,
      'audio_tracks': audioTracks.length,
      'subtitle_tracks': tracks.where((s) => s['Type'] == 'Subtitle').length,
      'video_tracks': tracks.where((s) => s['Type'] == 'Video').length,
      'average_fps': ?_fps(video?['AverageFrameRate']),
      'real_fps': ?_fps(video?['RealFrameRate']),
      if (video?['IsInterlaced'] case final bool flag) 'interlaced': flag,
      'video_profile': ?_known(video?['Profile'], const {
        'main',
        'main 10',
        'main10',
        'main 12',
        'baseline',
        'constrained baseline',
        'high',
        'high 10',
        'high 4:2:2',
        'high 4:4:4 predictive',
        'simple',
        'advanced simple',
        'advanced',
        'profile 0',
        'profile 2',
        'rext',
      }),
      'level': ?_bounded(video?['Level'], 255),
      if (profile >= 1 && profile <= 10) 'dv_profile': profile.toInt(),
      if (_bounded(source['Bitrate'], 2000000000) case final bits?)
        'source_mbps': (bits / 1000000).round(),
      if (_bounded(video?['BitRate'], 2000000000) case final bits?)
        'video_mbps': (bits / 1000000).round(),
      if (_bounded(audio?['BitRate'], 100000000) case final bits?)
        'audio_kbps': (bits / 10000).round() * 10,
      'audio_channels': ?_bounded(audio?['Channels'], 64),
      'audio_hz': ?_bounded(audio?['SampleRate'], 768000),
      'audio_depth': ?_bounded(audio?['BitDepth'], 64),
      'audio_profile': ?_known(audio?['Profile'], const {
        'lc',
        'he-aac',
        'he-aacv2',
        'dts-hd ma',
        'dts-hd hra',
        'dts',
        'dolby digital plus',
        'dolby atmos',
        'truehd atmos',
      }),
    },
  );
}

Map<String, Object> playbackStateFields(PlayerState state) {
  final video = state.track.video;
  final audio = state.track.audio;
  final sub = state.track.subtitle;
  final params = state.videoParams;
  final buffer = state.buffer - state.position;
  return {
    'playing': state.playing,
    'buffering': state.buffering,
    'completed': state.completed,
    'duration_known': state.duration > Duration.zero,
    if (state.rate.isFinite && state.rate > 0 && state.rate <= 10)
      'rate_percent': (state.rate * 100).round(),
    if (state.buffer > Duration.zero)
      'ahead_ms': buffer.inMilliseconds.clamp(0, 3600000),
    if (state.bufferingPercentage.isFinite)
      'buffer_percent': state.bufferingPercentage.clamp(0, 100).round(),
    'decoded_width': ?_bounded(params.dw ?? state.width, 32768),
    'decoded_height': ?_bounded(params.dh ?? state.height, 32768),
    'video_codec': ?_known(video.codec, _codecs),
    'track_fps': ?_fps(video.fps),
    'pixel_format': ?_known(params.pixelformat, const {
      'mediacodec',
      'videotoolbox',
      'nv12',
      'p010',
      'p010le',
      'yuv420p',
      'yuv420p10le',
      'yuv420p12le',
      'yuv422p',
      'yuv444p',
      'yuvj420p',
    }),
    'primaries': ?_known(params.primaries, const {
      'bt.709',
      'bt.2020',
      'display-p3',
      'bt.601-625',
      'bt.601-525',
    }),
    'transfer': ?_known(params.gamma, const {
      'pq',
      'hlg',
      'bt.1886',
      'srgb',
      'bt.709',
      'linear',
    }),
    'audio_codec': ?_known(audio.codec, _codecs),
    'pcm_hz': ?_bounded(state.audioParams.sampleRate, 768000),
    'pcm_channels': ?_bounded(state.audioParams.channelCount, 64),
    'audio_off': audio.id == 'no',
    'video_off': video.id == 'no',
    'subtitle': sub.id == 'no'
        ? 'off'
        : sub.id == 'auto'
        ? 'auto'
        : sub.uri || sub.data
        ? 'external'
        : 'embedded',
    'subtitle_codec': ?_known(sub.codec, const {
      'srt',
      'subrip',
      'ass',
      'ssa',
      'vtt',
      'webvtt',
      'mov_text',
      'pgs',
      'hdmv_pgs_subtitle',
      'pgssub',
      'dvd_subtitle',
      'dvb_subtitle',
    }),
  };
}

/// Project the existing tvOS snapshot before teardown. It also contains
/// playback positions, IDs and a track list, which must stay on the device.
Map<String, Object> avPlayerFields(Map<Object?, Object?> data) {
  const domains = {
    'AVFoundationErrorDomain',
    'NSOSStatusErrorDomain',
    'NSURLErrorDomain',
    'NSCocoaErrorDomain',
    'NSPOSIXErrorDomain',
    'CoreMediaErrorDomain',
    'CoreVideoErrorDomain',
    'VideoToolboxErrorDomain',
    'kCFErrorDomainCFNetwork',
    'HTTP',
    'HTTPErrorDomain',
  };
  final fields = <String, Object>{
    if (data['available'] case final bool value) 'available': value,
    for (final key in [
      'itemStatus',
      'playerStatus',
      'timeControlStatus',
      'assetTracksStatus',
    ])
      if (data[key] case final int value when value >= 0 && value <= 5)
        key: value,
  };
  for (final key in [
    'itemError',
    'playerError',
    'assetTracksError',
    'failedToPlayToEnd',
    'errorLog',
  ]) {
    final chain = data[key];
    if (chain is! List) continue;
    final codes = <String>[];
    for (final entry in chain.whereType<Map>().take(8)) {
      final domain = entry['domain'];
      final code = entry['code'];
      if (domain is String &&
          domains.contains(domain) &&
          code is int &&
          code.abs() <= 1000000) {
        codes.add('$domain/$code');
      }
    }
    if (codes.isNotEmpty) fields[key] = codes.join(',');
  }
  final log = data['accessLog'];
  final last = log is List ? log.lastOrNull : null;
  if (last is Map) {
    for (final key in ['requests', 'stalls', 'droppedFrames']) {
      if (last[key] case final int count when count >= 0 && count <= 1000000) {
        fields[key] = count;
      }
    }
    if (last['startupSeconds'] case final num seconds
        when seconds > 0 && seconds <= 3600) {
      fields['startup_ms'] = (seconds * 1000).round();
    }
    for (final key in ['observed', 'indicated']) {
      if (last['${key}Bps'] case final num rate
          when rate > 0 && rate <= 10000000000) {
        fields['${key}_mbps'] = (rate / 1000000).round();
      }
    }
  }
  return fields;
}

/// Revalidate platform replies in Dart too. Never forward an arbitrary map.
Map<String, Object> androidPlaybackFields(Map<Object?, Object?> values) => {
  'api': ?_bounded(values['api'], 100),
  'cores': ?_bounded(values['cores'], 64),
  if (values['bits'] case final int bits when bits == 32 || bits == 64)
    'bits': bits,
  for (final key in ['low_ram', 'low_memory', 'power_save', 'validated'])
    if (values[key] case final bool flag) key: flag,
  if (values['thermal'] case final int level when level >= 0 && level <= 6)
    'thermal': level,
  if (values['memory_free_pct'] case final int pct when pct >= 0 && pct <= 100)
    'memory_free_pct': pct ~/ 10 * 10,
  'ram_gib': ?_bounded(values['ram_gib'], 128),
  'link': ?_known(values['link'], const {
    'ethernet',
    'wifi',
    'cellular',
    'other',
    'offline',
    'unknown',
  }),
};

/// One instance per open. Do not send the process clock, even in a failure.
final class AndroidPlaybackEnvironment {
  int? _at, _cpu;
  bool _reading = false;
  Map<String, Object> _initial = const {};
  Map<String, Object> fields = const {};

  void update(Map<Object?, Object?> raw, int now) {
    final next = androidPlaybackFields(raw);
    if (next.isEmpty) return;
    if (_initial.isEmpty) _initial = next;
    final cpu = raw['cpuMs'];
    final previous = _cpu;
    final elapsed = now - (_at ?? now);
    fields = {
      ...next,
      for (final key in ['link', 'validated', 'memory_free_pct', 'thermal'])
        if (next.containsKey(key) && _initial[key] != next[key])
          'initial_$key': ?_initial[key],
      if (cpu is int &&
          previous != null &&
          cpu >= previous &&
          elapsed >= 250 &&
          elapsed <= 15000 &&
          cpu - previous <= 64 * elapsed) ...{
        // 100% is one fully occupied core. This measures the whole app.
        'process_cpu_pct': ((cpu - previous) * 10 / elapsed).round() * 10,
        'cpu_window_ms': elapsed,
      },
    };
    _cpu = cpu is int && cpu >= 0 ? cpu : null;
    _at = now;
  }

  Future<void> refresh(int Function() now, {bool periodic = false}) async {
    if (_reading || (periodic && _at != null && now() - _at! < 5000)) return;
    _reading = true;
    try {
      const device = MethodChannel('app.altriayu.jellume/device');
      final raw = await device
          .invokeMapMethod<Object?, Object?>('playbackEnvironment')
          .timeout(const Duration(milliseconds: 500));
      if (raw != null) update(raw, now());
    } catch (_) {
      // No platform channel or resource data on this build.
    } finally {
      _reading = false;
    }
  }
}
