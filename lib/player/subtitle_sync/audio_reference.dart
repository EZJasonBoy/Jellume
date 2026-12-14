import 'dart:isolate';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../../core/api.dart';
import '../../core/models.dart';
import '../../core/subtitle_audio.dart';
import '../session.dart';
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
  bool Function() current,
) async {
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
      source['SupportsTranscoding'] == false) {
    return [];
  }
  // Jellyfin's progressive audio encoder may omit -map even when the API
  // accepts AudioStreamIndex. Never guess which track a multi-track file uses.
  final streams = objects(source['MediaStreams'])
      .where((s) => s['Type'] == 'Audio')
      .toList();
  if (streams.length != 1 || streams.single['IsExternal'] == true) return [];
  final index = streams.single['Index'];
  if (index is! int || !{'1', 'auto', 'server:$index'}.contains(track)) {
    return [];
  }

  final duration = ticks ~/ 10000;
  final seconds = min(45, duration ~/ 5000);
  final result = <(int, int)>[];
  final seen = <Uint8List>[];
  try {
    for (var i = 0; i < 4; i++) {
      scope.check();
      if (!current()) return [];
      final start = duration * (2 * i + 1) ~/ 8 - seconds * 500;
      final bytes = await api.audioSample(
        itemId: itemId,
        sourceId: id,
        index: index,
        startMs: start,
        seconds: seconds,
        scope: scope,
      );
      scope.check();
      if (!current()) return [];
      final samples = waveSamples(bytes, seconds);
      // Some proxies or servers ignore StartTimeTicks. Reusing such audio
      // would create plausible speech on the wrong absolute timeline.
      if (seen.any((previous) => listEquals(previous, samples))) return [];
      final intervals = await _analyse(samples, start);
      scope.check();
      if (!current()) return [];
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
  }
  return seen.length >= 2 && result.length >= 4 ? result : [];
}
