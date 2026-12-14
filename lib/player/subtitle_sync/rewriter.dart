import 'dart:math';

final _clock = RegExp(
  r'^(-)?(?:(\d{1,6}):)?([0-5]?\d):([0-5]\d)([,.])(\d{1,3})$',
);
final _timing = RegExp(
  r'^([ \t]*)([-\d:.,]+)([ \t]*-->[ \t]*)([-\d:.,]+)(?=[ \t\r\n]|$)',
);
final _inline = RegExp(r'<((?:\d+:)?\d\d:\d\d\.\d\d\d)>');
final _metadata = RegExp(r'^(NOTE|STYLE|REGION)(\s|$)');
final _line = RegExp(r'[^\r\n]*(?:\r\n?|\n|$)');
final _events = RegExp(r'^\[events\]$', caseSensitive: false);
final _record = RegExp(
  r'^\s*(format|dialogue|comment)\s*:',
  caseSensitive: false,
);

int _read(String value) {
  final match = _clock.firstMatch(value.trim());
  if (match == null) throw const FormatException();
  final seconds =
      int.parse(match[2] ?? '0') * 3600 +
      int.parse(match[3]!) * 60 +
      int.parse(match[4]!);
  final ms = seconds * 1000 + int.parse(match[6]!.padRight(3, '0'));
  return match[1] == null ? ms : -ms;
}

String _write(String original, int ms, {bool ass = false}) {
  final token = original.trim();
  final match = _clock.firstMatch(token)!;
  String digits(int n, int width) => n.toString().padLeft(width, '0');
  final hours = ms ~/ 3600000;
  final prefix = match[2] == null && hours == 0
      ? ''
      : '${digits(hours, match[2]?.length ?? 2)}:';
  final fraction = digits(ms % 1000, 3).substring(0, ass ? 2 : 3);
  return original.replaceFirst(
    token,
    '$prefix${digits(ms ~/ 60000 % 60, 2)}:${digits(ms ~/ 1000 % 60, 2)}${match[5]}$fraction',
  );
}

/// Maps absolute times independently because a cue can span a sync boundary.
String rewriteSubtitle(String original, int Function(int) mapMs) {
  final bom = original.startsWith('\ufeff') ? '\ufeff' : '';
  final source = original.substring(bom.length);
  final lines = _line.allMatches(source).map((m) => m[0]!).toList();
  final first = source.trimLeft();
  final vtt = RegExp(r'^WEBVTT(?:\s|$)').hasMatch(first);
  final ass =
      !vtt &&
      (first.startsWith('[') || first.startsWith(';')) &&
      lines.any((line) => _events.hasMatch(line.trim()));
  final body = ass
      ? _rewriteEvents(lines, mapMs)
      : _rewriteBlocks(lines, mapMs, vtt);
  return bom + body;
}

String _rewriteBlocks(List<String> lines, int Function(int) mapMs, bool vtt) {
  final output = StringBuffer();
  var found = false;
  var header = vtt;
  for (var i = 0; i < lines.length;) {
    if (lines[i].trim().isEmpty) {
      output.write(lines[i++]);
      continue;
    }
    final begin = i;
    while (i < lines.length && lines[i].trim().isNotEmpty) {
      i++;
    }
    final label = lines[begin].trim();
    if (header ||
        (vtt &&
            _metadata.hasMatch(label) &&
            (label.startsWith('NOTE') ||
                begin + 1 == i ||
                !_timing.hasMatch(lines[begin + 1])))) {
      header = false;
      output.writeAll(lines.getRange(begin, i));
      continue;
    }
    final row = _timing.hasMatch(lines[begin]) ? begin : begin + 1;
    if (row >= i) throw const FormatException();
    final match = _timing.firstMatch(lines[row]);
    if (match == null) throw const FormatException();
    final from = _read(match[2]!), to = _read(match[4]!);
    if (to <= from) throw const FormatException();
    final start = max(0, mapMs(from)), end = mapMs(to);
    if (end <= start) continue;
    found = true;
    if (row != begin) output.write(lines[begin]);
    output.write(
      '${match[1]}${_write(match[2]!, start)}${match[3]}${_write(match[4]!, end)}',
    );
    output.write(lines[row].substring(match.end));
    var last = start;
    for (var j = row + 1; j < i; j++) {
      output.write(
        !vtt
            ? lines[j]
            : lines[j].replaceAllMapped(_inline, (m) {
                final time = mapMs(_read(m[1]!));
                if (time <= last || time >= end) return '';
                last = time;
                return '<${_write(m[1]!, time)}>';
              }),
      );
    }
  }
  if (!found) throw const FormatException();
  return output.toString();
}

int _centiseconds(int ms) => (ms / 10).round();

String _rewriteEvents(List<String> lines, int Function(int) mapMs) {
  var inEvents = false, found = false;
  var startIndex = 1, endIndex = 2, textIndex = 9;
  final output = StringBuffer();
  for (final line in lines) {
    final trimmed = line.trim();
    if (trimmed.startsWith('[') && trimmed.endsWith(']')) {
      inEvents = _events.hasMatch(trimmed);
    }
    final record = inEvents ? _record.firstMatch(line) : null;
    if (record == null) {
      output.write(line);
      continue;
    }
    final type = record[1]!.toLowerCase();
    final fields = line.substring(record.end).split(',');
    if (type == 'format') {
      final names = fields.map((s) => s.trim().toLowerCase()).toList();
      startIndex = names.indexOf('start');
      endIndex = names.indexOf('end');
      textIndex = names.indexOf('text');
      if (startIndex < 0 || endIndex < 0 || textIndex != names.length - 1) {
        throw const FormatException();
      }
      output.write(line);
      continue;
    }
    if (fields.length <= textIndex) throw const FormatException();
    final from = _read(fields[startIndex]), to = _read(fields[endIndex]);
    final start = max(0, mapMs(from)), end = mapMs(to);
    final roundedStart = _centiseconds(start) * 10;
    final roundedEnd = _centiseconds(end) * 10;
    if (roundedEnd <= roundedStart) continue;
    if (type == 'dialogue') found = true;
    fields[startIndex] = _write(fields[startIndex], roundedStart, ass: true);
    fields[endIndex] = _write(fields[endIndex], roundedEnd, ass: true);
    output.write(record[0]);
    output.writeAll(fields.take(textIndex), ',');
    output.write(',');
    output.write(
      _effects(fields.skip(textIndex).join(','), from, to, start, end, mapMs),
    );
  }
  if (!found) throw const FormatException();
  return output.toString();
}

final _override = RegExp(r'\{[^{}]*\}');
final _effect = RegExp(
  r'\\(kf|ko|kt|k|K)(\s*\d{1,9})'
  r'|\\(move|fad|fade)\(([^()]*)\)'
  r'|\\(t)\((\s*-?\d+\s*,\s*-?\d+\s*),',
);

String _effects(
  String text,
  int from,
  int to,
  int start,
  int end,
  int Function(int) mapMs,
) {
  final duration = end - start;
  int relative(int time) => (mapMs(time) - start).clamp(0, duration);
  // Karaoke durations accumulate across override blocks. Round boundaries,
  // not individual syllable lengths, to avoid drift.
  var cursor = from;
  var mappedCursor = 0;
  return text.replaceAllMapped(
    _override,
    (block) => block[0]!.replaceAllMapped(_effect, (m) {
      if (m[1] != null) {
        final absolute = m[1] == 'kt';
        final amount = m[2]!.trim();
        cursor = (absolute ? from : cursor) + int.parse(amount) * 10;
        final next = _centiseconds(relative(cursor));
        final value = absolute ? next : max(0, next - mappedCursor);
        mappedCursor = next;
        return m[0]!.replaceFirst(amount, value.toString());
      }
      final tag = m[3] ?? m[5]!;
      final arguments = m[4] ?? m[6]!;
      final fields = arguments.split(',');
      final first = switch ((tag, fields.length)) {
        ('move', 6) => 4,
        ('fade', 7) => 3,
        ('fad', 2) || ('t', 2) => 0,
        _ => -1,
      };
      if (first == -1) return m[0]!;
      for (var index = first; index < fields.length; index++) {
        final token = fields[index].trim();
        final value = int.tryParse(token);
        if (value == null) return m[0]!;
        final mapped = tag == 'fad' && index == 1
            ? duration - relative(to - value)
            : relative(from + value);
        fields[index] = fields[index].replaceFirst(token, mapped.toString());
      }
      return m[0]!.replaceFirst(arguments, fields.join(','));
    }),
  );
}
