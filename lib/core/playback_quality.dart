import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'api.dart';
import 'models.dart';
import 'network_policy.dart';

const fixedPlaybackBitrates = [
  80000000,
  40000000,
  20000000,
  10000000,
  5000000,
  2000000,
];

bool supportsDefaultPlaybackBitrate({required bool television}) =>
    !television &&
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS);

const _networkChannel = MethodChannel('app.altriayu.jellume/playback_network');

Future<int?> defaultPlaybackBitrate(Json settings) async {
  final wifi = settings[defaultWifiBitrateSetting];
  final cellular = settings[defaultCellularBitrateSetting];
  if (!fixedPlaybackBitrates.contains(wifi) &&
      !fixedPlaybackBitrates.contains(cellular)) {
    return null;
  }
  try {
    final connection = await _networkChannel.invokeMethod<Object?>(
      'activeTransport',
    );
    final bitrate = switch (connection) {
      'wifi' => wifi,
      'cellular' => cellular,
      _ => null,
    };
    return bitrate is int && fixedPlaybackBitrates.contains(bitrate)
        ? bitrate
        : null;
  } on MissingPluginException {
    return null;
  } on PlatformException {
    return null;
  }
}

/// A missing limit always means original media, including during recovery.
Json playbackQualityOptions(int? bitrate) {
  if (bitrate != null && !fixedPlaybackBitrates.contains(bitrate)) {
    throw ArgumentError.value(bitrate, 'bitrate');
  }
  return {
    'IsPlayback': true,
    'EnableDirectPlay': bitrate == null,
    'EnableDirectStream': false,
    'EnableTranscoding': bitrate != null,
    'AllowVideoStreamCopy': bitrate == null,
    'AllowAudioStreamCopy': bitrate == null,
    'MaxStreamingBitrate': bitrate ?? 2147483647,
  };
}

const originalPlayProfiles = [
  {'Type': 'Video'},
  {'Type': 'Audio'},
];

Uri originalPlaybackUri(
  MediaApi api,
  String itemId,
  Json source,
  String sessionId,
) {
  if (string(source['Id']).isEmpty || source['SupportsDirectPlay'] == false) {
    throw const FormatException('服务器未提供可直接播放的原片，请更换媒体版本或手动选择固定码率');
  }
  checkHttpPolicy(api.base, approvedServer: api.approvedHttpServer);
  // Both DirectStreamUrl and TranscodingUrl can identify dynamic media.
  // Bind the static request to the exact version selected in PlaybackInfo.
  return api.url('/Videos/${Uri.encodeComponent(itemId)}/stream', {
    'Static': true,
    'MediaSourceId': source['Id'],
    'PlaySessionId': sessionId,
    'DeviceId': api.server.deviceId,
    'api_key': api.server.token,
  });
}
