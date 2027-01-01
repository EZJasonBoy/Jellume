import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cryptography/dart.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../core/ai_service.dart';
import '../core/http_transport.dart';

class CaptionLine {
  final int start, end;
  final String text;
  const CaptionLine(this.start, this.end, this.text);
}

int? _milliseconds(String value) {
  final match = RegExp(r'^(?:(\d{1,3}):)?(\d{1,2}):(\d{2})[.,](\d{1,3})$')
      .firstMatch(value.trim());
  if (match == null) return null;
  return ((int.parse(match[1] ?? '0') * 60 + int.parse(match[2]!)) * 60 +
              int.parse(match[3]!)) *
          1000 +
      int.parse(match[4]!.padRight(3, '0'));
}

String plainCaptionText(String raw) => raw
    .replaceAll(RegExp(r'\{\\[^}]*\}|<[^>\n]*>'), '')
    .replaceAll(RegExp(r'\\[nN]'), '\n')
    .replaceAll(r'\h', ' ')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&amp;', '&')
    .trim();

List<CaptionLine> parseCaptions(String source) {
  final lines = <CaptionLine>[];
  void add(String from, String to, String raw) {
    final start = _milliseconds(from), end = _milliseconds(to);
    final text = plainCaptionText(raw);
    if (start != null && end != null && end > start && text.isNotEmpty) {
      if (lines.length >= 50000 || text.length > 4096) {
        throw const FormatException();
      }
      lines.add(CaptionLine(start, end, text));
    }
  }

  final normalized = source.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  if (RegExp(
    r'^\[Events\]\s*$',
    multiLine: true,
    caseSensitive: false,
  ).hasMatch(normalized)) {
    int start = 1, end = 2, body = 9;
    for (final line in const LineSplitter().convert(normalized)) {
      if (line.startsWith('Format:')) {
        final fields = line
            .substring(7)
            .toLowerCase()
            .split(',')
            .map((s) => s.trim())
            .toList();
        if (fields.contains('text') &&
            fields.contains('start') &&
            fields.contains('end')) {
          start = fields.indexOf('start');
          end = fields.indexOf('end');
          body = fields.indexOf('text');
        }
      }
      if (!line.startsWith('Dialogue:')) continue;
      final fields = line.substring(9).split(',');
      if (fields.length > max(body, max(start, end))) {
        add(fields[start], fields[end], fields.skip(body).join(','));
      }
    }
  } else {
    final timing = RegExp(r'^\s*(\S+)\s*-->\s*(\S+)');
    for (final block in normalized.split(RegExp(r'\n[ \t]*\n+'))) {
      final rows = block.trim().split('\n');
      for (var i = 0; i < min(rows.length, 2); i++) {
        final match = timing.firstMatch(rows[i]);
        if (match == null) continue;
        add(match[1]!, match[2]!, rows.skip(i + 1).join('\n'));
        break;
      }
    }
  }
  if (lines.isEmpty) throw const FormatException();
  return lines..sort((a, b) => a.start.compareTo(b.start));
}

String _stamp(int ms) {
  String digits(int n, int width) => n.toString().padLeft(width, '0');
  return '${digits(ms ~/ 3600000, 2)}:${digits(ms ~/ 60000 % 60, 2)}:${digits(ms ~/ 1000 % 60, 2)},${digits(ms % 1000, 3)}';
}

class CaptionTrack {
  final List<CaptionLine> originalLines;
  List<CaptionLine>? _adjusted;
  List<int>? _originalIndices;
  List<CaptionLine> get lines => _adjusted ?? originalLines;
  bool get adjusted => _adjusted != null;
  final String? target;
  final Map<int, String> translated;
  final List<int> _lastEnd = [];
  CaptionTrack(this.originalLines, this.target) : translated = {} {
    _index();
  }

  // Duplicate choices share translations (including batches still in flight)
  // but can display them at different times.
  CaptionTrack.separateTiming(CaptionTrack other)
    : originalLines = other.originalLines,
      target = other.target,
      translated = other.translated {
    _index();
  }

  void setTiming(int Function(int)? mapMs) {
    if (mapMs == null) {
      _adjusted = null;
      _originalIndices = null;
    } else {
      final cues = <(int, CaptionLine)>[];
      for (final (i, line) in originalLines.indexed) {
        final start = max(0, mapMs(line.start)), end = mapMs(line.end);
        if (end > start) cues.add((i, CaptionLine(start, end, line.text)));
      }
      if (cues.isEmpty) throw const FormatException();
      // Piecewise corrections can reorder cues. Translation batches and
      // cache entries always refer to their original ordinal.
      cues.sort((a, b) {
        final order = a.$2.start.compareTo(b.$2.start);
        return order == 0 ? a.$1.compareTo(b.$1) : order;
      });
      _adjusted = [for (final cue in cues) cue.$2];
      _originalIndices = [for (final cue in cues) cue.$1];
    }
    _index();
  }

  void _index() {
    _lastEnd.clear();
    for (final l in lines) {
      _lastEnd.add(max(_lastEnd.lastOrNull ?? 0, l.end));
    }
  }

  int firstAt(int time) {
    int low = 0, high = lines.length;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (_lastEnd[mid] <= time) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low;
  }

  String at(int time) => [
    for (int i = firstAt(time); i < lines.length && lines[i].start <= time; i++)
      if (lines[i].end > time)
        translated[_originalIndices?[i] ?? i] ?? lines[i].text,
  ].join('\n');
  String get srt => [
    for (final (i, line) in lines.indexed)
      '${i + 1}\n${_stamp(line.start)} --> ${_stamp(line.end)}\n${translated[_originalIndices?[i] ?? i] ?? line.text}\n',
  ].join('\n');
}

class TranslationCache {
  static Future<Directory> directory() async =>
      Directory('${(await getTemporaryDirectory()).path}/ai-captions-v1');
  static Future<int> size({bool clear = false}) async {
    final dir = await directory();
    var bytes = 0;
    if (await dir.exists()) {
      await for (final file in dir.list(followLinks: false)) {
        if (file is File) {
          bytes += await file.length();
          if (clear) await file.delete();
        }
      }
    }
    return bytes;
  }

  static String digest(Object data) => base64Url.encode(
    const DartSha256().hashSync(utf8.encode(jsonEncode(data))).bytes,
  );
  final Directory root;
  TranslationCache(this.root);
  Future<Map<int, String>?> read(String id, Iterable<int> ids) async {
    try {
      return validateTranslations(
        jsonDecode(await File('${root.path}/$id').readAsString()),
        ids,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> write(String id, Map<int, String> values) async {
    try {
      await root.create(recursive: true);
      final temp = File(
        '${root.path}/$id.${DateTime.now().microsecondsSinceEpoch}',
      );
      await temp.writeAsString(
        jsonEncode({for (final e in values.entries) e.key.toString(): e.value}),
      );
      await temp.rename('${root.path}/$id');
    } on FileSystemException {
      /* Playback can continue without a disk cache. */
    }
  }
}

class _Batch {
  final CaptionTrack track;
  final Map<int, String> input;
  final String id;
  _Batch(this.track, this.input, this.id);
}

// Stable batch boundaries allow a seek or a new session to reuse partial work.
class CaptionTranslation extends ChangeNotifier {
  final RequestScope scope = RequestScope();
  final List<CaptionTrack?> tracks;
  final int Function() position;
  final List<_Batch> _pending = [];
  final List<_Batch> _failed = [];
  Completer<void>? _resume;
  void setPaused(bool paused) {
    if (paused) {
      _resume ??= Completer<void>();
    } else {
      _resume?.complete();
      _resume = null;
    }
  }

  bool busy = false;
  bool get failed => _failed.isNotEmpty;
  Iterable<CaptionTrack> get _translationTracks sync* {
    final seen = <Map<int, String>>{};
    for (final track in tracks.nonNulls) {
      if (seen.add(track.translated)) yield track;
    }
  }

  int get done => _translationTracks.fold(0, (n, t) => n + t.translated.length);
  int get total => _translationTracks
      .where((t) => t.target != null)
      .fold(0, (n, t) => n + t.originalLines.length);
  CaptionTranslation(this.tracks, this.position);

  Future<void> run(
    AiService service,
    String account,
    TranslationCache? cache,
  ) async {
    if (busy || scope.cancelled || done == total) return;
    busy = true;
    if (_failed.isNotEmpty) {
      _pending.addAll(_failed);
      _failed.clear();
    } else {
      for (final track in _translationTracks.where((t) => t.target != null)) {
        final key = TranslationCache.digest([
          account,
          service.url,
          service.model,
          track.target,
          track.originalLines.map((e) => e.text).toList(),
        ]);
        for (int i = 0; i < track.originalLines.length;) {
          final first = i;
          final input = <int, String>{};
          int length = 0;
          while (i < track.originalLines.length &&
              input.length < 24 &&
              length < 3000) {
            length += track.originalLines[i].text.length;
            input[i] = track.originalLines[i].text;
            i++;
          }
          _pending.add(_Batch(track, input, '$key-$first'));
        }
      }
    }
    notifyListeners();
    // Restore all cached batches before waiting on a network request.
    if (cache != null) {
      for (final batch in _pending.toList()) {
        final hit = await cache.read(batch.id, batch.input.keys);
        if (scope.cancelled) return;
        if (hit != null) {
          batch.track.translated.addAll(hit);
          _pending.remove(batch);
        }
      }
      notifyListeners();
    }
    var failures = 0;
    while (_pending.isNotEmpty && !scope.cancelled) {
      while (_resume != null) {
        await _resume!.future;
      }
      if (scope.cancelled) return;
      final now = position();
      int distance(_Batch b) {
        final lines = b.track.originalLines;
        if (lines[b.input.keys.last].end <= now) return 1 << 50;
        return max(0, lines[b.input.keys.first].start - now);
      }

      final batch = _pending.reduce(
        (a, b) => distance(a) <= distance(b) ? a : b,
      );
      _pending.remove(batch);
      final start = batch.input.keys.first;
      for (int attempt = 0; attempt < 2; attempt++) {
        try {
          while (_resume != null) {
            await _resume!.future;
          }
          if (scope.cancelled) return;
          final output = await service.translate(
            batch.input,
            batch.track.target!,
            scope,
            context: [
              for (int i = max(0, start - 3); i < start; i++)
                batch.track.originalLines[i].text,
            ],
          );
          if (scope.cancelled) return;
          batch.track.translated.addAll(output);
          failures = 0;
          notifyListeners();
          await cache?.write(batch.id, output);
          break;
        } catch (error) {
          if (scope.cancelled) return;
          final permanent =
              error is Cancelled ||
              error is ApiException &&
                  error.status < 500 &&
                  error.status != 408;
          if (attempt == 1 || permanent) {
            _failed.add(batch);
            if (permanent || ++failures >= 2) {
              _failed.addAll(_pending);
              _pending.clear();
            }
            break;
          }
          await Future<void>.delayed(const Duration(seconds: 1));
          if (scope.cancelled) return;
        }
      }
    }
    busy = false;
    if (!scope.cancelled) notifyListeners();
  }

  @override
  void dispose() {
    setPaused(false);
    scope.cancel();
    super.dispose();
  }
}
