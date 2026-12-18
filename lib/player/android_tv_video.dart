import 'dart:math' as math;
import 'dart:ui' show Size;

import 'package:media_kit/media_kit.dart';

import 'android_tv_surface.dart';

/// media_kit_video on Android sizes its GPU surface from dw/dh, ignoring
/// VideoControllerConfiguration.width/height. Flutter then composites that
/// texture into the UI layer, which can be 1080p even on a 4K panel.
///
/// Only the video controller sees the fitted dimensions. The session owns the
/// same native player and keeps the original decoder metadata and streams.
class AndroidTvVideoOutput extends Player {
  AndroidTvVideoOutput(Player player, Size display, {AndroidTvSurface? surface})
    : stream = _outputStream(player.stream, display, surface),
      super(platformPlayer: player.platform!);

  @override
  final PlayerStream stream;

  static PlayerStream _outputStream(
    PlayerStream s,
    Size display,
    AndroidTvSurface? surface,
  ) => PlayerStream(
    s.playlist,
    s.playing,
    s.completed,
    s.position,
    s.duration,
    s.volume,
    s.rate,
    s.pitch,
    s.buffering,
    s.bufferingPercentage,
    s.buffer,
    s.playlistMode,
    s.shuffle,
    s.audioParams,
    s.videoParams
        .where((_) => surface?.active != true)
        .map((params) => _fit(params, display)),
    s.audioBitrate,
    s.audioDevice,
    s.audioDevices,
    s.track,
    s.tracks,
    s.width,
    s.height,
    s.subtitle,
    s.log,
    s.error,
  );

  static VideoParams _fit(VideoParams params, Size display) {
    final width = params.dw ?? 0;
    final height = params.dh ?? 0;
    if (width <= 0 || height <= 0 || !display.isFinite || display.isEmpty) {
      return params;
    }
    // The Android controller applies rotation after reading dw and dh.
    final rotated = params.rotate == 90 || params.rotate == 270;
    final scale = math.min(
      display.width / (rotated ? height : width),
      display.height / (rotated ? width : height),
    );
    if (scale >= 1) return params;
    return VideoParams(
      dw: math.max(1, (width * scale).round()),
      dh: math.max(1, (height * scale).round()),
      rotate: params.rotate ?? 0,
      w: params.w,
      h: params.h,
      pixelformat: params.pixelformat,
      hwPixelformat: params.hwPixelformat,
      aspect: params.aspect,
      par: params.par,
      colormatrix: params.colormatrix,
      colorlevels: params.colorlevels,
      primaries: params.primaries,
      gamma: params.gamma,
      sigPeak: params.sigPeak,
      light: params.light,
      chromaLocation: params.chromaLocation,
      stereoIn: params.stereoIn,
      averageBpp: params.averageBpp,
      alpha: params.alpha,
    );
  }
}
