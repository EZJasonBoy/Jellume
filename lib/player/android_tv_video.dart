import 'dart:async';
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
  AndroidTvVideoOutput(
    Player player,
    Size display, {
    AndroidTvSurface? surface,
    this.openingOriginal,
  }) : super(platformPlayer: player.platform!) {
    stream = _outputStream(player.stream, display, surface);
  }

  @override
  late final PlayerStream stream;

  final bool Function()? openingOriginal;
  bool _firstAttachment = true;
  final _sizeHint = StreamController<VideoParams>.broadcast(sync: true);
  Completer<void>? _preparing;

  // Switching mpv from vo=null to the GPU after the first decoded frame can
  // cause its own seek. Size only the texture, before loading the media. A
  // later decoder size always takes precedence over server dimensions.
  Future<void> prepareTexture(Size size) async {
    if (!_firstAttachment || !_sizeHint.hasListener || _preparing != null) {
      return;
    }
    final ready = _preparing = Completer<void>();
    try {
      _sizeHint.add(
        VideoParams(dw: size.width.toInt(), dh: size.height.toInt(), rotate: 0),
      );
      await ready.future.timeout(
        const Duration(milliseconds: 250),
        onTimeout: () {},
      );
    } finally {
      _preparing = null;
    }
  }

  // The Android texture controller seeks to the current position on every
  // surface attachment. On the very first attachment mpv is already opening
  // that position. Seeking again can discard the first GET and reload cues.
  // Explicit seeks go to the session's own Player, never through this wrapper.
  @override
  Future<void> seek(Duration duration) async {
    if (_firstAttachment) {
      _firstAttachment = false;
      if (_preparing case final ready?) {
        ready.complete();
        return;
      }
      if (openingOriginal?.call() == true && duration == state.position) return;
    }
    await super.seek(duration);
  }

  Stream<VideoParams> _dimensions(Stream<VideoParams> source) =>
      Stream.multi((events) {
        final hints = _sizeHint.stream.listen(events.addSync);
        final decoded = source.listen(
          events.addSync,
          onError: events.addErrorSync,
          onDone: events.closeSync,
        );
        events.onCancel = () async {
          await hints.cancel();
          await decoded.cancel();
        };
      }, isBroadcast: true);

  PlayerStream _outputStream(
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
    _dimensions(s.videoParams)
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
