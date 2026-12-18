import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/scheduler.dart';
import 'package:http/http.dart' as http;
import 'package:xml/xml.dart';

import '../core/api.dart';
import '../core/models.dart';
import '../core/network_policy.dart';
import '../core/network_proxy.dart';
import 'danmaku_text_cache.dart';

class DanmakuComment {
  final double time;
  final int mode, color;
  final String text;
  const DanmakuComment(this.time, this.mode, this.color, this.text);
}

Future<List<DanmakuComment>> parseBoundedDanmaku(String input) =>
    Isolate.run(() => _parseDanmaku(input));

Future<List<DanmakuComment>> parseDanmakuFile(Uint8List bytes) {
  if (bytes.length > 16 * 1024 * 1024) {
    throw const FormatException('弹幕文件不能超过 16 MB');
  }
  return Isolate.run(() => _parseDanmaku(utf8.decode(bytes)));
}

List<DanmakuComment> parseDanmaku(String input) {
  const limit = 16 * 1024 * 1024;
  if (input.length > limit ||
      (input.length > limit ~/ 3 && utf8.encode(input).length > limit)) {
    throw const FormatException('弹幕文件不能超过 16 MB');
  }
  return _parseDanmaku(input);
}

List<DanmakuComment> _parseDanmaku(String input) {
  final rows = <DanmakuComment>[];
  void add(String p, String text, bool json) {
    final fields = p.split(',');
    if (fields.length < (json ? 3 : 4)) return;
    final time = double.tryParse(fields[0]);
    final mode = int.tryParse(fields[1]);
    final color = int.tryParse(fields[json ? 2 : 3]);
    if (time == null ||
        !time.isFinite ||
        time < 0 ||
        ![1, 2, 3, 4, 5, 6].contains(mode) ||
        text.trim().isEmpty) {
      return;
    }
    if (rows.length >= 50000) throw const FormatException('弹幕数量不能超过 50000 条');
    rows.add(
      DanmakuComment(
        time,
        mode!,
        (color ?? 16777215).clamp(0, 16777215),
        text.characters.take(500).toString(),
      ),
    );
  }

  if (input.trimLeft().startsWith('<')) {
    final doc = XmlDocument.parse(input);
    if (doc.doctypeElement != null) {
      throw const FormatException('弹幕文件包含不支持的文档声明');
    }
    for (final node in doc.findAllElements('d')) {
      add(node.getAttribute('p') ?? '', node.innerText, false);
    }
  } else {
    final parsed = jsonDecode(input);
    final data = parsed is List
        ? parsed
        : object(parsed)['comments'] ?? object(parsed)['Comments'];
    if (data is! List) throw const FormatException('弹幕 JSON 格式无效');
    for (final row in data) {
      final r = object(row);
      add(string(r['p']), string(r['m']), true);
    }
  }
  rows.sort((a, b) => a.time.compareTo(b.time));
  return rows;
}

class DanmakuService {
  final http.Client _client = AppNetwork.client();
  bool closed = false;
  void close() {
    closed = true;
    _client.close();
  }

  Uri api(String input, String path, [Json params = const {}]) {
    final base = normalizeAddress(input);
    return base.replace(
      path:
          '${base.path.replaceAll(RegExp(r'/api/v2/?$', caseSensitive: false), '').replaceAll(RegExp(r'/+$'), '')}/api/v2/$path',
      queryParameters: {for (final e in params.entries) e.key: '${e.value}'},
    );
  }

  Future<String> request(Uri uri, {Json? body}) async {
    checkHttpPolicy(uri);
    final request = http.Request(body == null ? 'GET' : 'POST', uri)
      ..followRedirects = false;
    request.headers['Accept'] = 'application/json, application/xml';
    if (body != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode(body);
    }
    final response = await _client
        .send(request)
        .timeout(const Duration(seconds: 20));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode);
    }
    final bytes = <int>[];
    await for (final part in response.stream.timeout(
      const Duration(seconds: 20),
    )) {
      if (closed) throw const Cancelled();
      if (bytes.length + part.length > 16 * 1024 * 1024) {
        throw const FormatException('弹幕文件过大');
      }
      bytes.addAll(part);
    }
    return utf8.decode(bytes);
  }

  Future<List<Json>> search(String base, String keyword) async {
    final data = object(
      jsonDecode(
        await request(api(base, 'search/episodes', {'anime': keyword})),
      ),
    );
    if (data['success'] == false || data['Success'] == false) {
      throw const FormatException('弹幕搜索失败');
    }
    final rows = objects(data['animes'] ?? data['Animes']);
    return [
      for (final anime in rows)
        for (final episode in objects(anime['episodes'] ?? anime['Episodes']))
          {
            'id': '${episode['episodeId'] ?? episode['EpisodeId']}',
            'title': anime['animeTitle'] ?? anime['AnimeTitle'],
            'episode': episode['episodeTitle'] ?? episode['EpisodeTitle'],
          },
    ];
  }

  Future<Json?> match(String base, MediaItem item) async {
    if (item.isEpisode &&
        (item.data['IndexNumber'] is! num ||
            item.data['ParentIndexNumber'] is! num)) {
      return null;
    }
    final name =
        '${item.seriesName.isEmpty ? string(item.data['Name']) : item.seriesName}${item.year > 0 ? ' (${item.year})' : ''}${item.isEpisode ? ' S${number(item.data['ParentIndexNumber']).toInt().toString().padLeft(2, '0')}E${number(item.data['IndexNumber']).toInt().toString().padLeft(2, '0')}' : ''}';
    Json data;
    try {
      data = object(
        jsonDecode(
          await request(
            api(base, 'match'),
            body: {
              'fileName': name,
              'matchMode': 'fileNameOnly',
              if (item.duration.inSeconds > 0)
                'videoDuration': item.duration.inSeconds,
            },
          ),
        ),
      );
    } on ApiException catch (e) {
      if ([404, 405, 501].contains(e.status)) return null;
      rethrow;
    }
    final matches = objects(data['matches'] ?? data['Matches']);
    if ((data['isMatched'] ?? data['IsMatched']) != true ||
        matches.length != 1) {
      return null;
    }
    final match = matches.single;
    return {
      'id': '${match['episodeId'] ?? match['EpisodeId']}',
      'title': match['animeTitle'] ?? match['AnimeTitle'],
      'episode': match['episodeTitle'] ?? match['EpisodeTitle'],
    };
  }

  Future<List<DanmakuComment>> load(String base, String id) async =>
      parseBoundedDanmaku(
        await request(
          api(base, 'comment/${Uri.encodeComponent(id)}', {'format': 'xml'}),
        ),
      );
}

class DanmakuLayer extends StatefulWidget {
  final List<DanmakuComment> comments;
  final double time, duration, fontSize, area, opacity;
  // Zero keeps the layer driven directly by media position events.
  final double interpolationRate;
  const DanmakuLayer({
    this.interpolationRate = 0,
    super.key,
    required this.comments,
    required this.time,
    required this.duration,
    required this.fontSize,
    required this.area,
    required this.opacity,
  });
  @override
  State<DanmakuLayer> createState() => _DanmakuLayerState();
}

class _DanmakuLayerState extends State<DanmakuLayer>
    with SingleTickerProviderStateMixin {
  final displayTime = ValueNotifier<double>(0);
  late final _ticker = createTicker(_tick);
  Duration _sampleAt = Duration.zero;
  double _anchor = 0;
  double _correction = 0;

  // Allow one missed 250 ms mpv poll, then freeze until a new sample.
  static const _limit = Duration(milliseconds: 500);

  void _tick(Duration _) {
    final elapsed = SchedulerBinding.instance.currentFrameTimeStamp - _sampleAt;
    final seconds =
        elapsed.inMicroseconds.clamp(0, _limit.inMicroseconds) / 1e6;
    displayTime.value =
        _anchor +
        seconds * widget.interpolationRate +
        _correction * (1 - seconds / .25).clamp(0.0, 1.0);
    if (elapsed >= _limit) _ticker.stop();
  }

  void _sync(DanmakuLayer? old) {
    final rate = widget.interpolationRate;
    final sameTrack = identical(old?.comments, widget.comments);
    final continuing = sameTrack && old != null && old.interpolationRate > 0;
    // Buffer notifications can rebuild the layer without advancing playback.
    if (sameTrack &&
        old != null &&
        old.time == widget.time &&
        old.interpolationRate == rate) {
      return;
    }
    _sampleAt = SchedulerBinding.instance.currentFrameTimeStamp;
    _correction = 0;
    if (rate <= 0) {
      if (_ticker.isActive) _ticker.stop();
      if (!continuing || old.time != widget.time) {
        displayTime.value = widget.time;
      }
      return;
    }
    // Absorb small frame quantization errors over the next poll. Seek
    // discontinuities and track changes must take effect immediately.
    _anchor = sameTrack && old?.time == widget.time
        ? displayTime.value
        : widget.time;
    final error = displayTime.value - _anchor;
    // A decoder can report the seek target before it has decoded a frame.
    // Hold that target until playback actually advances.
    if (continuing && (widget.time < old.time || error.abs() > .5 * rate)) {
      if (_ticker.isActive) _ticker.stop();
      displayTime.value = widget.time;
      return;
    }
    if (continuing && _ticker.isActive && error.abs() < .1 * rate) {
      _correction = error;
    }
    displayTime.value = _anchor + _correction;
    if (!_ticker.isActive) _ticker.start();
  }

  @override
  void initState() {
    super.initState();
    _sync(null);
  }

  final textCache = DanmakuTextCache();
  final schedule = DanmakuSchedule();

  @override
  void didUpdateWidget(DanmakuLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync(oldWidget);
    if (!identical(oldWidget.comments, widget.comments)) textCache.clear();
  }

  @override
  void dispose() {
    _ticker.dispose();
    displayTime.dispose();
    textCache.clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    textCache.configure(
      fontSize: widget.fontSize,
      opacity: widget.opacity,
      pixelRatio: MediaQuery.devicePixelRatioOf(context),
    );
    return IgnorePointer(
      child: RepaintBoundary(
        child: ClipRect(
          child: CustomPaint(
            painter: _DanmakuPainter(
              widget.comments,
              displayTime,
              widget.duration,
              widget.fontSize,
              widget.area,
              widget.opacity,
              MediaQuery.devicePixelRatioOf(context),
              textCache,
              schedule,
            ),
            size: Size.infinite,
          ),
        ),
      ),
    );
  }
}

typedef DanmakuPlacement = ({DanmakuComment comment, int lane});

/// Extend assignments only when new comments become due. Seeking backwards
/// reuses the same decisions, including comments dropped on saturated lanes.
class DanmakuSchedule {
  (List<DanmakuComment>, double, int, double, double)? _layout;
  late List<List<double>> _fixed;
  late List<List<(double, double)?>> _rolling;
  final _placed = <DanmakuPlacement>[];
  int _next = 0;

  Iterable<DanmakuPlacement> visible({
    required List<DanmakuComment> comments,
    required double time,
    required double duration,
    required double widthAvailable,
    required double fontSize,
    required int lanes,
    required double Function(String, int) measure,
  }) sync* {
    final layout = (comments, duration, lanes, widthAvailable, fontSize);
    if (_layout != layout) {
      _layout = layout;
      _next = 0;
      _placed.clear();
      _fixed = List.generate(
        2,
        (_) => List.filled(lanes, double.negativeInfinity),
      );
      _rolling = List.generate(2, (_) => List.filled(lanes, null));
    }
    while (_next < comments.length && comments[_next].time <= time) {
      final comment = comments[_next++];
      final previous = _rolling[comment.mode == 6 ? 1 : 0];
      final occupied = _fixed[comment.mode == 4 ? 1 : 0];
      final width = comment.mode == 4 || comment.mode == 5
          ? 0.0
          : measure(comment.text, comment.color);
      final speed = (widthAvailable + width) / duration;
      var lane = -1;
      for (var l = 0; l < lanes; l++) {
        if (comment.mode == 4 || comment.mode == 5) {
          if (occupied[l] <= comment.time) {
            lane = l;
            break;
          }
          continue;
        }
        final p = previous[l];
        if (p == null || comment.time - p.$1 >= duration) {
          lane = l;
          break;
        }

        final previousSpeed = (widthAvailable + p.$2) / duration;
        final gap = previousSpeed * (comment.time - p.$1) - p.$2;
        if (gap >= 20 &&
            (speed <= previousSpeed ||
                gap >
                    (speed - previousSpeed) *
                        (duration - (comment.time - p.$1)))) {
          lane = l;
          break;
        }
      }
      if (lane < 0) {
        continue;
      }
      if (comment.mode == 4 || comment.mode == 5) {
        occupied[lane] = comment.time + duration;
      } else {
        previous[lane] = (comment.time, width);
      }
      _placed.add((comment: comment, lane: lane));
    }
    var lo = 0, hi = _placed.length;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (_placed[mid].comment.time < time - duration) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    for (
      var i = lo;
      i < _placed.length && _placed[i].comment.time <= time;
      i++
    ) {
      yield _placed[i];
    }
  }
}

class _DanmakuPainter extends CustomPainter {
  final List<DanmakuComment> comments;
  final ValueListenable<double> displayTime;
  final double duration, fontSize, area, opacity, pixelRatio;
  final DanmakuTextCache textCache;
  final DanmakuSchedule schedule;
  _DanmakuPainter(
    this.comments,
    this.displayTime,
    this.duration,
    this.fontSize,
    this.area,
    this.opacity,
    this.pixelRatio,
    this.textCache,
    this.schedule,
  ) : super(repaint: displayTime);
  @override
  void paint(Canvas canvas, Size size) {
    if (duration <= 0 || size.isEmpty) return;
    final time = displayTime.value;
    textCache.beginFrame();
    final laneHeight = fontSize * 1.5;
    final lanes = (size.height * area / laneHeight).floor().clamp(1, 40);
    for (final (:comment, :lane) in schedule.visible(
      comments: comments,
      time: time,
      duration: duration,
      lanes: lanes,
      widthAvailable: size.width,
      fontSize: fontSize,
      measure: textCache.widthOf,
    )) {
      final elapsed = time - comment.time;
      final width = textCache.widthOf(comment.text, comment.color);
      final speed = (size.width + width) / duration;
      final x = comment.mode == 4 || comment.mode == 5
          ? (size.width - width) / 2
          : comment.mode == 6
          ? -width + speed * elapsed
          : size.width - speed * elapsed;
      final y = comment.mode == 4
          ? size.height - (lane + 1) * laneHeight
          : lane * laneHeight + 12;
      textCache.paint(
        canvas,
        comment.text,
        comment.color,
        textCache.resolve(comment.text, comment.color),
        Offset(x, y),
      );
    }
  }

  @override
  bool shouldRepaint(_DanmakuPainter old) =>
      old.displayTime != displayTime ||
      old.comments != comments ||
      old.duration != duration ||
      old.fontSize != fontSize ||
      old.area != area ||
      old.pixelRatio != pixelRatio ||
      old.opacity != opacity;
}
