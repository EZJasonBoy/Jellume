import 'package:flutter/services.dart';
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
    hwdec: preferDirect ? 'mediacodec,auto-safe' : null,
  );
}
