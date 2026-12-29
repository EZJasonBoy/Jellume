import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../core/models.dart';
import '../core/state.dart';

// Metadata is only a prefilter. The client verifies the actual Matroska
// track and Dolby configuration before offering a compatibility retry.
bool canProbeProfile7(Json media, {required bool transcode}) {
  if (transcode ||
      media['LiveStreamId'] != null ||
      media['IsInfiniteStream'] == true ||
      !const {'mkv', 'matroska'}.contains(
        string(media['Container']).split(',').first.trim().toLowerCase(),
      )) {
    return false;
  }
  final video = objects(media['MediaStreams'])
      .where(
        (stream) => stream['Type'] == 'Video' && stream['IsExternal'] != true,
      )
      .firstOrNull;
  if (video == null) return false;
  final raw = video['DvProfile'];
  final profile = number(raw is String ? double.tryParse(raw) : raw);
  if (profile != 0 && (profile < 7 || profile >= 8)) return false;
  return const {
    'hevc',
    'h265',
    'h.265',
    'hev1',
    'hvc1',
    'dvhe',
    'dvh1',
  }.contains(string(video['Codec']).trim().toLowerCase());
}

Future<bool> detectDirectMediaCodecSupport({required bool androidTv}) async {
  if (!androidTv) return false;
  const video = MethodChannel('com.alexmercerind/media_kit_video');
  try {
    // Supplying hwdec bypasses media_kit_video's own emulator check.
    return await video.invokeMethod<bool>('Utils.IsEmulator') == false;
  } on MissingPluginException {
    return false;
  } on PlatformException {
    return false;
  }
}

VideoControllerConfiguration playbackVideoConfiguration(AppState app) {
  final hardware = app.flag('preferHwDecode');
  final preferDirect =
      hardware &&
      app.supportsDirectMediaCodec &&
      app.flag('preferDirectMediaCodec');
  return VideoControllerConfiguration(
    enableHardwareAcceleration: hardware,
    // NativeVideoController otherwise selects auto on iOS even when disabled.
    hwdec: !hardware ? 'no' : (preferDirect ? 'mediacodec,auto-safe' : null),
  );
}

/// Only decoder errors warrant probing the video track. mpv can recover
/// from a bad packet or switch to software before this check runs.
bool isVideoDecoderError(PlayerLog log) {
  if (log.level != 'error' && log.level != 'fatal') return false;
  if (log.prefix == 'vd' || log.prefix.startsWith('vd/')) return true;
  if (log.prefix == 'cplayer') {
    return log.text.contains('Failed to initialize video chain') ||
        log.text.contains('Could not initialize video chain');
  }
  if (log.prefix != 'ffmpeg/video') return false;
  final message = log.text.toLowerCase();
  return message.contains('mediacodec') || message.contains('videotoolbox');
}

// A failed output can drop the video track while audio keeps advancing.
// Ignore individual GPU backend errors while mpv tries another context.
bool isVideoOutputFailure(PlayerLog log) =>
    log.prefix == 'cplayer' &&
    log.level == 'fatal' &&
    (log.text.startsWith('Error opening/initializing the selected video_out') ||
        log.text.startsWith('Error opening/initializing the VO window'));

bool isAudioOutputFailure(PlayerLog log) =>
    (log.level == 'error' || log.level == 'fatal') &&
    (log.prefix == 'cplayer' || log.prefix == 'ao') &&
    (log.text.startsWith('Failed to initialize audio driver') ||
        log.text.startsWith('Could not open/initialize audio device') ||
        log.text.startsWith(
          'Error opening/initializing the selected audio_out',
        ));

bool isUnplayableMedia(PlayerLog log) =>
    (log.level == 'fatal' || log.level == 'error') &&
    log.prefix == 'cplayer' &&
    (log.text.startsWith('Failed to recognize file format') ||
        log.text.startsWith('No video or audio streams selected') ||
        log.text.startsWith('No video or audio streams found'));

/// The bundled Android and iOS mpv builds use the older option name.
const mobileSoftwareFallbackOption = 'vd-lavc-software-fallback';
