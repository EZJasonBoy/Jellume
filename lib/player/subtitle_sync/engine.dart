// Adapted from FFsubsync (Copyright 2019 Stephen Macke, MIT).
// See LICENSE.ffsubsync for the full notice.
import 'dart:math';
import 'dart:typed_data';

part 'fft.dart';

typedef _Span = (int, int);
const _limit = 60000;
const _tick = 40;
const _radius = _limit ~/ _tick;

class SyncResult {
  final double scale;
  final int offsetMs;
  final double confidence;
  final List<(int, int, int)> _changes;

  const SyncResult({
    required this.scale,
    required this.offsetMs,
    required this.confidence,
  }) : _changes = const [];

  SyncResult._(this.scale, this.offsetMs, this.confidence, this._changes);

  int get segmentCount => 1 + _changes.length;

  int mapMs(int timeMs) {
    var shift = offsetMs;
    for (final (end, start, offset) in _changes) {
      if (timeMs <= end) break;
      // Compress or expand only the silent gap between adjacent cues.
      if (timeMs < start) {
        final a = (end * scale).round() + shift;
        final b = (start * scale).round() + offset;
        return a + ((b - a) * (timeMs - end) / (start - end)).round();
      }
      shift = offset;
    }
    return (timeMs * scale).round() + shift;
  }
}

// Reject pathological input before copying it. Never allocate by movie length.
List<_Span> _speech(List<_Span> input) {
  if (input.length > 100000) return [];
  final sorted =
      input
          .where(
            (cue) =>
                cue.$1 >= 0 &&
                cue.$2 <= 86400000 &&
                cue.$2 - cue.$1 >= 80 &&
                cue.$2 - cue.$1 <= 30000,
          )
          .toList()
        ..sort((a, b) => a.$1.compareTo(b.$1));
  final spans = <_Span>[];
  for (final (start, end) in sorted) {
    if (spans.isEmpty || start > spans.last.$2 + 60) {
      spans.add((start, end));
    } else {
      spans.last = (spans.last.$1, max(end, spans.last.$2));
    }
  }
  return spans;
}

int _firstEndingAfter(List<_Span> spans, int time) {
  var lo = 0, hi = spans.length;
  while (lo < hi) {
    final mid = (lo + hi) ~/ 2;
    if (spans[mid].$2 <= time) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  return lo;
}

class _Window {
  final List<_Span> cues;
  final int center;
  const _Window(this.cues, this.center);
}

List<_Window> _windows(List<_Span> spans, bool sparse) {
  final windows = <_Window>[];
  final size = (spans.length / max(1, (spans.length / 24).round())).ceil();
  for (var i = 0; i < spans.length;) {
    var j = i + 1;
    while (j < spans.length &&
        j - i < size &&
        (!sparse || spans[j].$1 - spans[j - 1].$2 <= 15000) &&
        spans[j].$2 - spans[i].$1 <= 240000) {
      j++;
    }
    if (j - i >= 8 && spans[j - 1].$2 - spans[i].$1 >= 14000) {
      windows.add(
        _Window(spans.sublist(i, j), (spans[i].$1 + spans[j - 1].$2) ~/ 2),
      );
    }
    i = j;
  }
  if (windows.length <= 64) return windows;
  return List.generate(
    64,
    (i) => windows[(i * (windows.length - 1) / 63).round()],
  );
}

typedef _Match = ({_Window window, double score, int shift, double margin});

_Match _match(List<_Span> ref, _Window window, double rate, bool sparse) {
  // In sparse mode slide the scaled subtitles under the sampled audio.
  // Unrecorded portions of the movie are never scored as silence.
  final scale = sparse ? 1.0 : rate;
  final searchScale = sparse ? rate : 1.0;
  final cues = window.cues;
  final origin = (cues.first.$1 * scale).round();
  final width = ((cues.last.$2 * scale - origin) / _tick).round();
  final length = width + 2 * _radius;
  final n = 1 << (length - 1).bitLength;
  final x = Float64List(n), y = Float64List(n);
  for (final (start, end) in cues) {
    x.fillRange(
      ((start * scale - origin) / _tick).round(),
      ((end * scale - origin) / _tick).round(),
      1,
    );
  }
  final base = origin - _limit;
  for (
    var i = _firstEndingAfter(ref, (base / searchScale).floor());
    i < ref.length;
    i++
  ) {
    final start = ref[i].$1 * searchScale, end = ref[i].$2 * searchScale;
    if (start >= base + length * _tick) break;
    y.fillRange(
      max(0, ((start - base) / _tick).round()),
      min(length, ((end - base) / _tick).round()),
      1,
    );
  }
  final speech = x.reduce((a, b) => a + b);
  final prefix = Int32List(length + 1);
  for (var i = 0; i < length; i++) {
    prefix[i + 1] = prefix[i] + y[i].toInt();
  }
  _correlate(x, y);

  // Pearson correlation discounts long silences and varying speech density.
  var best = 0.0;
  var peak = _radius;
  for (var i = 0; i <= 2 * _radius; i++) {
    final count = prefix[i + width] - prefix[i];
    final variance = speech * (width - speech) * count * (width - count);
    x[i] = variance <= 0 ? 0 : (width * x[i] - speech * count) / sqrt(variance);
    if (x[i] > best) {
      best = x[i];
      peak = i;
    }
  }
  var rival = 0.0;
  for (var i = 0; i <= 2 * _radius; i++) {
    if ((i - peak).abs() * _tick >= 1200) rival = max(rival, x[i]);
  }
  final shift = (peak - _radius) * _tick * (sparse ? -1 : 1);
  if (sparse) {
    final left = ((origin - shift) / rate).floor();
    final right = ((cues.last.$2 - shift) / rate).ceil();
    final begin = _firstEndingAfter(ref, left);
    final end = _firstEndingAfter(ref, right);
    window = _Window(
      ref.sublist(begin, min(end + 1, ref.length)),
      (left + right) ~/ 2,
    );
  }
  return (
    window: window,
    score: best.clamp(0, 1),
    shift: shift,
    margin: best - rival,
  );
}

double _median(List<double> values) {
  values.sort();
  return (values[(values.length - 1) ~/ 2] + values[values.length ~/ 2]) / 2;
}

// Estimate residual linear drift from separated windows. A single edit
// must not turn an otherwise constant offset into a movie-wide stretch.
double _refineRate(List<_Match> matches, double scale) {
  if (matches.length < 2) return scale;
  final slopes = <double>[];
  for (var i = 0; i < matches.length; i++) {
    for (var j = i + 1; j < matches.length; j++) {
      final dt = matches[j].window.center - matches[i].window.center;
      if (dt < 30000) continue;
      slopes.add((matches[j].shift - matches[i].shift) / dt);
    }
  }
  if (slopes.isEmpty) return scale;
  final slope = _median(slopes);
  if (slope.abs() > .012 || slope.abs() < .000015) return scale;
  final intercept = _median([
    for (final m in matches) m.shift - slope * m.window.center,
  ]);
  final inliers = matches.where(
    (m) => (m.shift - slope * m.window.center - intercept).abs() < 180,
  );
  return inliers.length >= matches.length * .8 ? scale + slope : scale;
}

// Recover millisecond precision from nearby speech boundaries. Matching
// starts and ends separately tolerates translations splitting one cue.
int _offset(List<_Span> ref, List<_Match> group, double scale) {
  final coarse = _median([for (final m in group) m.shift.toDouble()]).round();
  final votes = <double>[];
  for (final m in group) {
    for (final (a, b) in m.window.cues) {
      final start = (a * scale).round(), end = (b * scale).round();
      for (
        var i = _firstEndingAfter(ref, start + coarse - 300);
        i < ref.length;
        i++
      ) {
        final (left, right) = ref[i];
        if (left > end + coarse + 300) break;
        if ((left - start - coarse).abs() <= 300) {
          votes.add((left - start).toDouble());
        }
        if ((right - end - coarse).abs() <= 300) {
          votes.add((right - end).toDouble());
        }
      }
    }
  }
  return votes.length < 4 ? coarse : _median(votes).round();
}

int _overlap(List<_Span> ref, _Span cue, double scale, int offset) {
  final a = (cue.$1 * scale).round() + offset,
      b = (cue.$2 * scale).round() + offset;
  var total = 0;
  for (
    var i = _firstEndingAfter(ref, a);
    i < ref.length && ref[i].$1 < b;
    i++
  ) {
    total += min(ref[i].$2, b) - max(ref[i].$1, a);
  }
  return total;
}

// Moving the cut past a cue exchanges its new-offset overlap for the old one.
_Span? _cut(
  List<_Span> ref,
  List<_Span> target,
  double scale,
  int from,
  int to,
  int old,
  int next,
) {
  var balance = 0, best = 0;
  var cut = _firstEndingAfter(target, from);
  for (var i = cut; i < target.length && target[i].$1 < to; i++) {
    balance +=
        _overlap(ref, target[i], scale, old) -
        _overlap(ref, target[i], scale, next);
    if (balance > best) {
      best = balance;
      cut = i + 1;
    }
  }
  if (cut <= 0 || cut >= target.length) return null;
  final end = target[cut - 1].$2, start = target[cut].$1;
  if ((end * scale).round() + old > (start * scale).round() + next) return null;
  return (end, start);
}

/// Maps target timestamps to reference time. Use [sparseReference] for
/// independently sampled audio excerpts with absolute movie timestamps.
SyncResult? alignSubtitles(
  List<(int, int)> reference,
  List<(int, int)> target, {
  bool sparseReference = false,
}) {
  final ref = _speech(reference), track = _speech(target);
  if (ref.length < 8 || track.length < 8) return null;
  final windows = _windows(sparseReference ? ref : track, sparseReference);
  if (windows.isEmpty) return null;

  List<_Match> scan(double rate) => [
    for (final w in windows)
      _match(sparseReference ? track : ref, w, rate, sparseReference),
  ];
  double quality(List<_Match> matches) =>
      matches.fold<double>(0, (v, m) => v + m.score) / matches.length;
  var scale = 1.0;
  var matches = scan(scale);
  for (final ratio in [24 / 23.976, 25 / 23.976, 25 / 24]) {
    for (final rate in [ratio, 1 / ratio]) {
      final candidate = scan(rate);
      if (quality(candidate) > quality(matches) + .003) {
        matches = candidate;
        scale = rate;
      }
    }
  }
  bool reliable(_Match m) => m.score >= .42 && m.margin >= .075;
  final refined = _refineRate(matches.where(reliable).toList(), scale);
  if (refined != scale && refined >= .9 && refined <= 1.1) {
    final candidate = scan(refined);
    if (quality(candidate) >= quality(matches) - .005) {
      matches = candidate;
      scale = refined;
    }
  }
  final accepted = matches.where(reliable).toList();
  if (accepted.isEmpty || accepted.length < windows.length * .55) return null;
  if (accepted.length == 1 &&
      (accepted.first.score < .65 || accepted.first.margin < .14)) {
    return null;
  }
  if (sparseReference && accepted.length < 2 && accepted.first.score < .80) {
    return null;
  }
  if (accepted.length == 2 && quality(accepted) < .58) return null;
  // Discard an isolated excursion bracketed by a consistent alignment.
  for (var i = accepted.length - 2; i > 0; i--) {
    final prev = accepted[i - 1].shift;
    if ((accepted[i + 1].shift - prev).abs() <= 400 &&
        (accepted[i].shift - prev).abs() > 550) {
      accepted.removeAt(i);
    }
  }
  if (accepted.length < windows.length * .55) return null;
  final groups = <List<_Match>>[];
  for (final m in accepted) {
    if (groups.isEmpty || (m.shift - groups.last.first.shift).abs() > 550) {
      groups.add([]);
    }
    groups.last.add(m);
  }
  if (groups.length > 12 || (sparseReference && groups.length > 1)) return null;
  final offsets = <int>[];
  final changes = <(int, int, int)>[];
  for (final group in groups) {
    if (groups.length > 1 &&
        group.length == 1 &&
        (group.first.score < .85 || accepted.length >= 4)) {
      return null;
    }
    final offset = _offset(ref, group, scale);
    if (offset.abs() > _limit) return null;
    if (offsets.isNotEmpty) {
      final before = groups[offsets.length - 1].last.window.center;
      final after = group.first.window.center;
      final cut = _cut(ref, track, scale, before, after, offsets.last, offset);
      if (cut == null || (changes.isNotEmpty && cut.$1 <= changes.last.$2)) {
        return null;
      }
      changes.add((cut.$1, cut.$2, offset));
    }
    offsets.add(offset);
  }
  return SyncResult._(
    scale,
    offsets.first,
    (quality(accepted) * accepted.length / windows.length).clamp(0, 1),
    changes,
  );
}
