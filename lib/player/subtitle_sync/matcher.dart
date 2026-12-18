import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import '../../core/api.dart';
import '../../core/models.dart';
import '../../core/subtitles.dart';
import '../session.dart';
import '../translated_subtitles.dart';
import 'audio_reference.dart';
import 'engine.dart';

typedef _Intervals = List<(int, int)>;
typedef _Match = ({SyncResult result, String referenceLabel});

final _partial = RegExp(
  r'\b(forced|signs|songs|commentary)\b|强制|強制|仅特效|僅特效|导评|導評',
  caseSensitive: false,
);

List<ServerSubtitle> _references(
  PlaybackSession session,
  Json source,
  int? excluded,
) {
  final api = session.app.api(session.server);
  final rule = session.app.text('externalSubtitleRule');
  final itemPath = string(session.item.data['Path']);
  final video = api.subtitleMatchingPath(session.item.id, source, itemPath);
  final streams = objects(source['MediaStreams']);
  final selfUrls = {
    for (final s in streams)
      if (excluded != null &&
          s['Index'] == excluded &&
          string(s['DeliveryUrl']).isNotEmpty)
        string(s['DeliveryUrl']),
  };
  final defaults = <ServerSubtitle>[],
      embedded = <ServerSubtitle>[],
      external = <ServerSubtitle>[];
  final seen = <int>{};
  final urls = <Uri>{};
  for (final stream in streams) {
    final index = stream['Index'];
    if (stream['Type'] != 'Subtitle' ||
        index is! int ||
        index < 0 ||
        index == excluded ||
        selfUrls.contains(stream['DeliveryUrl']) ||
        stream['IsForced'] == true ||
        stream['IsCommentary'] == true ||
        stream['IsTextSubtitleStream'] == false ||
        _partial.hasMatch('${stream['DisplayTitle']} ${stream['Title']}')) {
      continue;
    }

    final outside = stream['IsExternal'];
    final isDefault = stream['IsDefault'] == true;
    if (outside == true) {
      // Only trust a default or a sidecar belonging to this video.
      final path = string(stream['Path']);
      if (!isDefault &&
          (video.isEmpty ||
              path.isEmpty ||
              !matchesExternalSubtitleRule(
                video,
                path,
                'sameFolderSameName',
              ))) {
        continue;
      }
    } else if (outside != false ||
        (stream['SupportsExternalStream'] == false &&
            string(stream['DeliveryUrl']).isEmpty)) {
      continue;
    }
    try {
      // Resolve independently so a malformed delivery URL only skips one track.
      final track = api
          .serverSubtitles(
            session.item.id,
            {
              ...source,
              'MediaStreams': [stream],
            },
            itemPath: itemPath,
            rule: rule,
            includeEmbedded: true,
            extractEmbedded: true,
            supportedFormats: const {'srt', 'vtt', 'ass', 'ssa'},
          )
          .firstOrNull;
      if (track == null || !seen.add(index) || !urls.add(track.uri)) continue;
      if (outside == true) {
        external.add(track);
      } else if (isDefault) {
        defaults.add(track);
      } else {
        embedded.add(track);
      }
    } on FormatException {
      continue;
    }
  }
  return [
    ...[...defaults, ...embedded].take(3),
    ...external.take(2),
  ];
}

Future<({SyncResult result, String referenceLabel})?> matchSubtitle(
  PlaybackSession session,
  List<(int, int)> target,
  int? excludedServerIndex,
  RequestScope scope, {
  required bool allowAudio,
}) async {
  scope.check();
  if (target.isEmpty) return null;
  final source = session.source;
  final account = session.app.active;
  void check() {
    scope.check();
    if (account?.id != session.server.id ||
        account?.userId != session.server.userId ||
        account?.address != session.server.address ||
        account?.token != session.server.token ||
        session.closed ||
        !identical(source, session.source) ||
        session.app.active != account) {
      throw const Cancelled();
    }
  }

  check();
  _Match? best;
  var bestEmbedded = false;
  var requests = 0;
  if (source != null) {
    for (final track in _references(session, source, excludedServerIndex)) {
      if (requests >= 4 || (track.isExternal == true && bestEmbedded)) {
        break;
      }
      check();
      requests++;
      try {
        final bytes = await session.app
            .api(session.server)
            .subtitleBytes(track.uri, scope);
        check();
        final result = await _align(target, check, bytes: bytes);
        check();
        if (result != null &&
            (best == null || result.confidence > best.result.confidence)) {
          final label = track.title.trim().isEmpty
              ? track.language.trim()
              : track.title.trim();
          best = (
            result: result,
            referenceLabel: label.isEmpty ? '#${track.index}' : label,
          );
          bestEmbedded = track.isExternal == false;
          if (result.confidence == 1) break;
        }
      } on Cancelled {
        rethrow;
      } on Exception {
        check();
      }
    }
  }
  if (best != null || !allowAudio) return best;
  try {
    final audio = await audioReference(session, scope);
    check();
    if (audio.isEmpty) return null;
    final result = await _align(target, check, audio: audio);
    check();
    return result == null ? null : (result: result, referenceLabel: '');
  } on Cancelled {
    rethrow;
  } on Exception {
    check();
    return null;
  }
}

typedef _Job = (SendPort, _Intervals, Uint8List?, _Intervals?);

void _worker(_Job job) {
  final (port, target, bytes, audio) = job;
  final reference =
      audio ??
      [
        for (final line in parseCaptions(utf8.decode(bytes!)))
          (line.start, line.end),
      ];
  Isolate.exit(
    port,
    alignSubtitles(reference, target, sparseReference: audio != null),
  );
}

Future<SyncResult?> _align(
  _Intervals target,
  void Function() check, {
  Uint8List? bytes,
  _Intervals? audio,
}) async {
  final port = ReceivePort();
  Isolate? worker;
  Timer? timer;
  try {
    worker = await Isolate.spawn(
      _worker,
      (port.sendPort, target, bytes, audio),
      onError: port.sendPort,
      onExit: port.sendPort,
      errorsAreFatal: true,
    );
    check();
    // RequestScope aborts HTTP directly but has no public cancellation listener.
    timer = Timer.periodic(const Duration(milliseconds: 50), (_) {
      try {
        check();
      } on Cancelled {
        port.sendPort.send(const Cancelled());
      }
    });
    final message = await port.first;
    if (message is Cancelled) throw message;
    return message is SyncResult ? message : null;
  } finally {
    timer?.cancel();
    worker?.kill(priority: Isolate.immediate);
    port.close();
  }
}
