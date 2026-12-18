import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../core/state.dart';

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
    return log.text.contains('Failed to initialize video chain');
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

/// The bundled Android and iOS mpv builds use the older option name.
const mobileSoftwareFallbackOption = 'vd-lavc-software-fallback';
