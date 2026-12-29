import 'package:media_kit/media_kit.dart' show PlayerLog;

import 'hardware_decoding.dart';
import 'playback_timing.dart';

/// Project the message synchronously and discard it. A log can include signed
/// URLs, paths and track titles even when the prefix is a known mpv component.
final class PlayerErrorHistory {
  final _counts = <String, int>{};
  final _events = <Map<String, Object>>[];
  int _discarded = 0;
  String? _lastComponent;
  String? _detail;
  int? _detailAt;

  // A packet error from early playback is not evidence for a later failure.
  String? recentDetail(int now) =>
      _detailAt != null && now - _detailAt! <= 10000 ? _detail : null;

  void restart() {
    _detail = null;
    _detailAt = null;
  }

  void observe(PlayerLog log, PlaybackTiming timing) {
    if (log.level != 'error' && log.level != 'fatal') return;
    final component = switch (log.prefix.split('/').first) {
      'vd' => 'video_decoder',
      'ad' => 'audio_decoder',
      'vo' => 'video_output',
      'ao' => 'audio_output',
      'demux' || 'lavf' => 'demux',
      'stream' || 'network' || 'file' => 'stream',
      'cplayer' => 'player',
      'media_kit' => 'player_api',
      'ffmpeg' => switch (log.prefix) {
        'ffmpeg/video' => 'ffmpeg_video',
        'ffmpeg/audio' => 'ffmpeg_audio',
        'ffmpeg/demuxer' => 'demux',
        _ => 'ffmpeg',
      },
      'sub' || 'osd' => 'subtitles',
      _ => 'other',
    };
    _lastComponent = component;
    _counts[component] = (_counts[component] ?? 0) + 1;
    final now = timing.now;
    final detail = _classify(log, component);
    if (detail != null) {
      _detail = detail;
      _detailAt = now;
    }
    final last = _events.lastOrNull;
    if (last != null &&
        last['component'] == component &&
        last['detail'] == detail &&
        last['level'] == log.level &&
        last['phase'] == timing.phase.name &&
        last['open'] == timing.opens) {
      last['count'] = (last['count'] as int) + 1;
      last['last_at_ms'] = now;
      return;
    }
    // Retain the first cause even through a storm of follow-on failures.
    if (_events.length == 6) {
      _events.removeAt(1);
      _discarded++;
    }
    _events.add({
      'at_ms': now,
      'open': timing.opens,
      'phase': timing.phase.name,
      'component': component,
      'level': log.level,
      'detail': ?detail,
      'count': 1,
    });
  }

  Map<String, Object> snapshot() => {
    'last_component': ?_lastComponent,
    'last_detail': ?_detail,
    'detail_at_ms': ?_detailAt,
    for (final entry in _counts.entries) '${entry.key}_errors': entry.value,
    if (_discarded > 0) 'omitted_groups': _discarded,
    if (_events.isNotEmpty)
      'recent': [
        for (final event in _events) {...event},
      ],
  };

  static String? _classify(PlayerLog log, String component) {
    if (isVideoOutputFailure(log)) return 'videoOutputInit';
    final text = log.text;
    if (isUnplayableMedia(log)) return 'noPlayableStream';
    if (text.startsWith('Failed to initialize a decoder for codec')) {
      if (component == 'audio_decoder') return 'audioDecoderInit';
      if (component == 'video_decoder') return 'videoDecoderInit';
    }
    if (isAudioOutputFailure(log)) return 'audioOutputInit';
    if (isVideoDecoderError(log)) return 'videoDecode';
    if (component == 'audio_decoder') return 'audioDecode';
    if (component == 'audio_output') return 'audioOutput';
    if (component == 'video_output') return 'videoOutput';
    if (component == 'demux') return 'demux';
    if (component == 'ffmpeg_video') return 'videoPacket';
    if (component == 'ffmpeg_audio') return 'audioPacket';
    if (component == 'stream' ||
        (component == 'ffmpeg' && text.startsWith('tcp:'))) {
      return 'streamRead';
    }
    return null;
  }
}
