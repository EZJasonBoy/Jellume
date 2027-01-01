import 'dart:io';

import 'package:media_kit/media_kit.dart';

import 'matroska_dolby_vision.dart';
import 'playback_diagnostics.dart';

final class VideoRetry {
  const VideoRetry._(this.log, {this.dolby, this.fallback});
  final String log;
  final DolbyVisionMode? dolby;
  final PlaybackRecovery? fallback;

  static const texture = VideoRetry._('mpv video retry with texture');
  static const media3 = VideoRetry._(
    'Android Dolby Vision retry with mpv',
    fallback: PlaybackRecovery.media3ToMpv,
  );
  static const software = VideoRetry._(
    'mpv video retry hwdec=no',
    fallback: PlaybackRecovery.software,
  );

  static VideoRetry? choose({
    required bool hardwareEnabled,
    required bool triedSoftware,
    required bool directSurface,
    required bool outputFailure,
    DolbyVisionMode? next,
    ({DolbyVisionMode mode, bool manual})? requested,
  }) {
    if (!hardwareEnabled || triedSoftware) return null;
    final mode = requested?.mode ?? (outputFailure ? null : next);
    if (mode == null) {
      // mediacodec_embed cannot present software frames. Give the texture
      // output a chance with hardware before switching to software.
      if (directSurface) return texture;
      return outputFailure ? null : software;
    }
    final fallback = switch (mode) {
      DolbyVisionMode.original => null,
      DolbyVisionMode.profile81 => PlaybackRecovery.profile81,
      DolbyVisionMode.hdr10 => PlaybackRecovery.hdr10,
    };
    return VideoRetry._(
      'mpv local video retry ${mode.name}',
      dolby: mode,
      fallback: requested?.manual == true ? null : fallback,
    );
  }
}

Future<void> reopenVideo(
  Player player,
  Media media,
  PlayerState previous, {
  required bool Function() current,
  bool alreadyOpened = false,
  bool Function()? audioCurrent,
  bool Function()? subtitleCurrent,
  File? subtitleFile,
  Future<void> Function(SubtitleTrack)? setSubtitle,
}) async {
  if (!current()) return;
  if (!alreadyOpened) {
    await player.open(media, play: previous.playing);
    if (!current()) return;
  }
  if (player.state.rate != previous.rate) {
    await player.setRate(previous.rate);
    if (!current()) return;
  }
  final audio = previous.track.audio;
  if (audio.id != 'auto' && (audioCurrent?.call() ?? true)) {
    await player.setAudioTrack(audio);
    if (!current()) return;
  }
  final sub = previous.track.subtitle;
  if (sub.id == 'auto' || subtitleCurrent?.call() == false) return;
  // mpv assigns new numeric IDs to external tracks on each load.
  final subtitle = subtitleFile == null
      ? sub
      : SubtitleTrack.uri(
          subtitleFile.uri.toString(),
          title: sub.title,
          language: sub.language,
        );
  if (!alreadyOpened && (subtitle.uri || subtitle.data)) {
    // sub-add requires a loaded file.
    for (var i = 0; i < 50; i++) {
      if (player.state.tracks.video.any((t) => int.tryParse(t.id) != null)) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
      if (!current() || subtitleCurrent?.call() == false) return;
    }
  }
  await (setSubtitle ?? player.setSubtitleTrack)(subtitle);
}
