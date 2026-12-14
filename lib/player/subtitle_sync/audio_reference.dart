import 'dart:async';
import 'dart:isolate';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../../core/api.dart';
import '../../core/models.dart';
import '../../core/subtitle_audio.dart';
import '../media_relay.dart';
import '../session.dart';
import 'local_pcm.dart';
import 'audio_activity.dart';

Future<List<(int, int)>> audioReference(
  PlaybackSession session,
  RequestScope scope,
) async {
  scope.check();
  final source = session.source;
  if (source == null || session.closed || !session.ready || session.transcode) {
    return [];
  }
  final generation = session.mediaGeneration;
  final track = session.audioTrackId;
  final server = session.server;
  bool current() {
    final active = session.app.active;
    return !session.closed &&
        session.ready &&
        !session.transcode &&
        session.mediaGeneration == generation &&
        identical(session.source, source) &&
        session.audioTrackId == track &&
        active?.id == server.id &&
        active?.address == server.address &&
        active?.userId == server.userId &&
        active?.token == server.token;
  }

  if (!current()) return [];
  return sampleReference(
    session.app.api(server),
    scope,
    session.item.id,
    source,
    track,
    current,
  );
}

// A separate isolate entry point avoids capturing the playback session.
Future<List<(int, int)>> _analyse(Uint8List samples, int start) =>
    Isolate.run(() => detectSpeech(samples, start));

@visibleForTesting
Future<List<(int, int)>> sampleReference(
  MediaApi api,
  RequestScope scope,
  String itemId,
  Json source,
  String track,
  bool Function() current, {
  Future<Uint8List> Function(Uri, int, int) decode = decodePcm,
}) async {
  scope.check();
  final ticks = source['RunTimeTicks'];
  final id = source['Id'];
  if (id is! String ||
      ticks is! int ||
      ticks < 600000000 ||
      ticks > 864000000000 ||
      source['Protocol'] != 'File' ||
      source['IsInfiniteStream'] == true ||
      source['RequiresOpening'] == true ||
      source['LiveStreamId'] != null ||
      source['SupportsDirectPlay'] == false ||
      !const {
        'mp4',
        'mkv',
        'mov',
        'm4v',
        'webm',
      }.contains(string(source['Container']).split(',').first.toLowerCase())) {
    return [];
  }
  // A server stream index does not identify an mpv audio track.
  final streams = objects(source['MediaStreams'])
      .where((s) => s['Type'] == 'Audio')
      .toList();
  if (streams.length != 1 || streams.single['IsExternal'] == true) return [];
  final index = streams.single['Index'];
  if (index is! int ||
      index < 0 ||
      !{'1', 'auto', 'server:$index'}.contains(track)) {
    return [];
  }

  final duration = ticks ~/ 10000;
  // Interleaved media consumes roughly the full video bitrate. Reserve
  // part of the budget for probing the container and seeking to keyframes.
  final bitrate = source['Bitrate'];
  final windows = bitrate is int && bitrate > 6000000 ? 2 : 4;
  final seconds = min(windows == 2 ? 20 : 24, duration ~/ 5000);
  final result = <(int, int)>[];
  final seen = <Uint8List>[];
  if (!current()) return [];
  MediaRelay? relay;
  Timer? guard;
  final clock = Stopwatch()..start();
  bool expired() =>
      clock.elapsed.inSeconds >= 30 || scope.cancelled || !current();
  try {
    final local = relay = MediaRelay.sampling(
      api,
      api.staticAudioSource(itemId, id),
      source,
    );
    final uri = await local.open();
    guard = Timer.periodic(const Duration(milliseconds: 100), (timer) {
      if (expired()) {
        timer.cancel();
        local.close();
      }
    });
    for (var i = 0; i < windows; i++) {
      scope.check();
      if (expired()) return [];
      final start = duration * (2 * i + 1) ~/ (2 * windows) - seconds * 500;
      final samples = await decode(uri, start, seconds);
      scope.check();
      if (expired() || samples.length != seconds * sampleRate * 2) return [];
      // Reject duplicate samples from a decoder that ignored the seek.
      if (seen.any((previous) => listEquals(previous, samples))) return [];
      final intervals = await _analyse(samples, start);
      scope.check();
      if (expired()) return [];
      if (intervals.isNotEmpty) {
        seen.add(samples);
        result.addAll(intervals);
      }
    }
  } on Cancelled {
    rethrow;
  } on Exception {
    scope.check();
    return [];
  } finally {
    guard?.cancel();
    relay?.close();
  }
  return seen.length >= 2 && result.length >= 4 ? result : [];
}
