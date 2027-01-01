import 'models.dart';
import 'tvos_media_compatibility.dart';

String _field(Json stream, String key) =>
    string(stream[key]).trim().toLowerCase();

/// A server description only authorizes a probe. An MKV must also pass
/// the native muxer's video, audio, index and RPU checks.
bool iosDolbySource(Json source) {
  if (source['LiveStreamId'] != null ||
      source['IsInfiniteStream'] == true ||
      !const {
        'mkv',
        'matroska',
        'mp4',
        'm4v',
        'mov',
      }.contains(_field(source, 'Container').split(',').first.trim())) {
    return false;
  }
  final videos = objects(source['MediaStreams'])
      .where((s) => s['Type'] == 'Video' && s['IsAttachedPic'] != true);
  if (videos.length != 1) return false;
  final video = videos.single;
  final codec = _field(video, 'Codec');
  if (video['IsExternal'] == true ||
      !const {
        'hevc',
        'h265',
        'h.265',
        'dvhe',
        'dvh1',
        'hvc1',
        'hev1',
      }.contains(codec) ||
      number(video['Rotation']) != 0 ||
      number(video['Width']) > 4096 ||
      number(video['Height']) > 2160 ||
      number(video['BitDepth']) > 10 ||
      number(video['RealFrameRate']) > 60) {
    return false;
  }
  return (num.tryParse('${video['DvProfile']}') ?? 0) > 0 ||
      codec == 'dvhe' ||
      codec == 'dvh1' ||
      ['VideoRangeType', 'VideoRange', 'ExtendedVideoType'].any((key) {
        final tag = _field(video, key).replaceAll(' ', '');
        return tag.startsWith('dovi') || tag.startsWith('dolbyvision');
      });
}

/// Audio IDs remain the one-based embedded ordinals used by mobile mpv.
/// FFmpeg and the server address the same tracks by absolute stream index.
class IosDolbyPlan {
  const IosDolbyPlan._(this.hls, this.audio, this.audioIndex);
  final bool hls;
  final List<Json> audio;
  final int? audioIndex;

  String get audioId => audioIndex == null
      ? 'no'
      : '${audio.indexWhere((s) => s['Index'] == audioIndex) + 1}';

  static IosDolbyPlan? select(
    Json source,
    Json? capabilities, {
    required bool hardware,
    required bool transcode,
    String? audioId,
    int? preferredIndex,
    String? language,
  }) {
    if (!hardware || transcode || !iosDolbySource(source)) return null;
    final caps = TvDecoderCapabilities(capabilities);
    if (!caps.hevc || !caps.dolbyVision || caps.value['dolbyHls'] != true) {
      return null;
    }
    final audio = objects(source['MediaStreams'])
        .where((s) => s['Type'] == 'Audio' && s['IsExternal'] != true)
        .toList();
    if (audio.any((s) => s['Index'] is! int || (s['Index'] as int) < 0) ||
        audio.map((s) => s['Index']).toSet().length != audio.length) {
      return null;
    }
    if (audioId == 'no') return null;
    final ordinal = int.tryParse(audioId ?? '');
    final pinned = ordinal != null && ordinal > 0
        ? (audio.elementAtOrNull(ordinal - 1)?['Index'] as int?)
        : null;
    final media = TvMediaCompatibility(
      source,
      caps,
      pinned ?? preferredIndex,
      language,
      allowDolbyHls: true,
    );
    if (media.chosenAudio?['IsExternal'] == true) return null;
    if (media.dolbyHls) return IosDolbyPlan._(true, audio, media.audioIndex);

    // Leave MP4s with track selection or embedded subtitles on mpv. The
    // native direct path cannot expose those tracks by MKV stream index.
    if (!const {
          'mp4',
          'm4v',
          'mov',
        }.contains(_field(source, 'Container').split(',').first.trim()) ||
        media.audio.length > 1 ||
        media.convertsAudio ||
        media.streams.any(
          (s) => s['Type'] == 'Subtitle' && s['IsExternal'] != true,
        )) {
      return null;
    }
    final profile = num.tryParse('${media.video?['DvProfile']}') ?? 0;
    final compat =
        num.tryParse('${media.video?['DvBlSignalCompatibilityId']}') ?? 0;
    if (profile != 0 && profile != 5 && !(profile >= 8 && profile < 9) ||
        media.video?['ElPresentFlag'] == 1 ||
        media.range.contains('withel') ||
        !const {0, 1, 4}.contains(compat)) {
      return null;
    }
    return IosDolbyPlan._(false, audio, media.audioIndex);
  }
}
