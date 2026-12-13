import 'dart:convert';

import 'package:cryptography/dart.dart';

import 'api.dart';
import 'models.dart';

enum SegmentKind { intro, outro }

typedef SkipSegment = ({SegmentKind kind, int start, int end});

String? seasonSkipKey(Server server, MediaItem item) {
  if (item.type != 'Episode') return null;
  final season = string(item.data['SeasonId']);
  final index = item.data['ParentIndexNumber'];
  if (season.isEmpty && (item.seriesId.isEmpty || index is! int)) return null;
  final identity = jsonEncode([
    server.address,
    server.id,
    server.userId,
    if (season.isNotEmpty) season else ...[item.seriesId, index],
  ]);
  final hash = const DartSha256().hashSync(utf8.encode(identity));
  return 'seasonSkip.${base64Url.encode(hash.bytes)}';
}

int skipSeconds(Json settings, String? key, SegmentKind kind) {
  final value = object(settings[key])[kind.name];
  return value is int && value >= 0 && value <= 600 ? value : 0;
}

extension MediaSegmentsApi on MediaApi {
  Future<List<Json>> skipMarkers(String id, RequestScope scope) async {
    if (server.protocol == 'emby' || id.isEmpty) return const [];
    try {
      final result = await get(
        '/MediaSegments/${Uri.encodeComponent(id)}',
        scope: scope,
      ).timeout(const Duration(seconds: 4));
      scope.check();
      return objects(object(result)['Items']);
    } catch (_) {
      // Older servers may not provide the optional MediaSegments endpoint.
      return const [];
    }
  }
}

int? _milliseconds(Object? ticks) =>
    ticks is num && ticks.isFinite && ticks >= 0 && ticks < 9e18
    ? ticks ~/ 10000
    : null;

List<SkipSegment> resolveSegments(
  MediaItem item,
  List<Json> markers,
  int duration, {
  int intro = 0,
  int outro = 0,
}) {
  if (duration <= 0) return const [];
  final result = <SkipSegment>[];
  void add(SegmentKind kind, int? start, int? end) {
    if (start == null ||
        end == null ||
        start >= end ||
        end > duration ||
        end - start >= duration ||
        result.any((s) => s.kind == kind || start < s.end && end > s.start)) {
      return;
    }
    result.add((kind: kind, start: start, end: end));
  }

  for (final row in [...markers, ...objects(item.data['MediaSegments'])]) {
    final kind = switch (row['Type']) {
      'Intro' => SegmentKind.intro,
      'Outro' => SegmentKind.outro,
      _ => null,
    };
    if (kind != null) {
      add(
        kind,
        _milliseconds(row['StartTicks']),
        _milliseconds(row['EndTicks']),
      );
    }
  }

  final chapters = [
    for (final chapter in item.chapters)
      if (_milliseconds(chapter['StartPositionTicks']) case final int start
          when start < duration)
        (start: start, row: chapter),
  ]..sort((a, b) => a.start.compareTo(b.start));
  int? introStart;
  for (final chapter in chapters) {
    switch (chapter.row['MarkerType']) {
      case 'IntroStart':
        introStart = chapter.start;
      case 'IntroEnd':
        add(SegmentKind.intro, introStart, chapter.start);
      case 'CreditsStart':
        add(SegmentKind.outro, chapter.start, duration);
    }
  }
  for (final (index, chapter) in chapters.indexed) {
    final kind = switch (string(chapter.row['Name']).trim().toLowerCase()) {
      '片头' ||
      '片頭' ||
      '片头曲' ||
      '片頭曲' ||
      'intro' ||
      'opening' ||
      'op' ||
      'オープニング' => SegmentKind.intro,
      '片尾' ||
      '片尾曲' ||
      'outro' ||
      'credits' ||
      'end credits' ||
      'ending' ||
      'ed' ||
      'エンディング' => SegmentKind.outro,
      _ => null,
    };
    if (kind == null) continue;
    final next = index + 1 < chapters.length ? chapters[index + 1].start : null;
    add(
      kind,
      chapter.start,
      next ?? (kind == SegmentKind.outro ? duration : null),
    );
  }
  add(SegmentKind.intro, 0, intro * 1000);
  add(SegmentKind.outro, duration - outro * 1000, duration);
  return result;
}
