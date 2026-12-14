import 'dart:typed_data';

import 'package:uuid/uuid.dart';

import 'api.dart';
import 'http_transport.dart' show readHttpBytes;

const sampleRate = 8000;
const maxWaveHeader = 4096;

extension SubtitleAudio on MediaApi {
  Future<Uint8List> audioSample({
    required String itemId,
    required String sourceId,
    required int index,
    required int startMs,
    required int seconds,
    required RequestScope scope,
  }) {
    final validId = RegExp(r'^[a-zA-Z0-9_-]{1,128}$');
    if (!const {'jellyfin', 'emby'}.contains(server.protocol) ||
        !validId.hasMatch(itemId) ||
        !validId.hasMatch(sourceId) ||
        index < 0 ||
        startMs < 0 ||
        startMs > 86400000 ||
        seconds < 1 ||
        seconds > 45) {
      throw const FormatException();
    }
    // Both APIs expose a start time but no reliable end time. Never attach
    // these progressive requests to the player's actual transcode session.
    final uri = url('/Audio/$itemId/stream.wav', {
      'MediaSourceId': sourceId,
      'AudioStreamIndex': index,
      'PlaySessionId': const Uuid().v4().replaceAll('-', ''),
      'StartTimeTicks': startMs * 10000,
      'Static': false,
      'AllowAudioStreamCopy': false,
      'AudioCodec': 'pcm_s16le',
      'AudioChannels': 1,
      'MaxAudioChannels': 1,
      'AudioSampleRate': sampleRate,
    });
    return readHttpBytes(
      client,
      uri,
      headers: resourceHeaders(uri),
      scope: scope,
      redirects: false,
      requireOk: true,
      timeout: const Duration(seconds: 10),
      prefixOnly: true,
      limit: seconds * sampleRate * 2 + maxWaveHeader,
      sizeError: 'Audio sample',
      addressError: 'Audio sample',
    );
  }
}
