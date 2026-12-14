import 'api.dart';

extension SubtitleAudio on MediaApi {
  Uri staticAudioSource(String itemId, String sourceId) {
    final validId = RegExp(r'^[a-zA-Z0-9_-]{1,128}$');
    if (!const {'jellyfin', 'emby'}.contains(server.protocol) ||
        !validId.hasMatch(itemId) ||
        !validId.hasMatch(sourceId)) {
      throw const FormatException();
    }
    return url('/Videos/$itemId/stream', {
      'Static': true,
      'MediaSourceId': sourceId,
    });
  }
}
