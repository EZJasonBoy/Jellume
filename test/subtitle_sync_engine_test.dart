import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/player/subtitle_sync/engine.dart';

List<(int, int)> _fixture({int seed = 42, int count = 120}) {
  final random = Random(seed);
  var time = 65000;
  return List.generate(count, (_) {
    final start = time + 300 + random.nextInt(3400);
    time = start + 700 + random.nextInt(2600);
    return (start, time);
  });
}

void main() {
  final target = _fixture();
  List<(int, int)> mapped(int Function(int) f) => [
    for (final (a, b) in target) (f(a), f(b)),
  ];

  for (final offset in [-60000, -1943, 0, 4231, 60000]) {
    test('constant offset $offset', () {
      final result = alignSubtitles(mapped((t) => t + offset), target)!;
      expect(result.scale, 1);
      expect(result.offsetMs, offset);
      expect(result.mapMs(12345), 12345 + offset);
      expect(result.confidence, inInclusiveRange(.95, 1));
      expect(result.segmentCount, 1);
    });
  }

  for (final rate in [25 / 23.976, 24 / 25, 23.976 / 24, 1.0045]) {
    test('rate $rate', () {
      int transform(int t) => (t * rate).round() - 1234;
      final result = alignSubtitles(mapped(transform), target)!;
      expect(result.segmentCount, 1);
      for (final (a, b) in target) {
        expect(result.mapMs(a), closeTo(transform(a), 80));
        expect(result.mapMs(b), closeTo(transform(b), 80));
      }
    });
  }

  test('cut inside a window', () {
    int transform(int t) => t + (t < target[57].$1 ? -3200 : 6400);
    final result = alignSubtitles(mapped(transform), target)!;
    expect(result.segmentCount, 2);
    for (final (a, b) in target) {
      expect(result.mapMs(a), transform(a));
      expect(result.mapMs(b), transform(b));
    }
  });

  test('split, omitted, jittered and overlapping cues', () {
    final reference = <(int, int)>[];
    for (var i = 0; i < target.length; i++) {
      if (i % 9 == 0) continue;
      final (a, b) = target[i];
      final mid = (a + b) ~/ 2;
      reference.add((a + 2020 + i % 80, mid + 1920));
      reference.add((mid + 2090, b + 1950));
      if (i % 5 == 0) reference.add((a + 2200, mid + 2110));
    }
    final result = alignSubtitles(reference.reversed.toList(), target)!;
    expect(result.mapMs(target.last.$2), closeTo(target.last.$2 + 2000, 170));
  });

  test('reject wrong sources and repeated cadence', () {
    for (var seed = 0; seed < 6; seed++) {
      expect(alignSubtitles(_fixture(seed: seed), target), isNull);
    }
    final regular = List.generate(100, (i) => (i * 3000, i * 3000 + 1500));
    expect(alignSubtitles(regular, regular), isNull);
  });

  test('reject little evidence and discard outliers without allocating by timestamp', () {
    expect(alignSubtitles([], target), isNull);
    expect(alignSubtitles(target, target.take(5).toList()), isNull);
    final dirty = [
      ...target,
      (-2, 1200),
      (123, 122),
      (1, 1 << 60),
      (1 << 55, (1 << 55) + 900),
    ];
    expect(alignSubtitles(dirty, target)!.offsetMs, 0);
  });
  test('long movie with sparse audio samples and unrelated audio', () {
    final movie = _fixture(count: 1800);
    List<(int, int)> sample(List<(int, int)> source) => [
      for (final index in [100, 850, 1530])
        for (final (a, b) in source.skip(index).take(18)) (a + 2850, b + 2670),
    ];
    final result = alignSubtitles(sample(movie), movie, sparseReference: true)!;
    expect(result.mapMs(movie.last.$2), closeTo(movie.last.$2 + 2760, 150));
    expect(result.segmentCount, 1);
    for (var seed = 0; seed < 8; seed++) {
      expect(
        alignSubtitles(
          sample(_fixture(seed: seed, count: 1800)),
          movie,
          sparseReference: true,
        ),
        isNull,
      );
    }
  });

  test('one displaced window cannot create two edits', () {
    int transform(int t) =>
        t + (t >= target[48].$1 && t < target[72].$1 ? 4300 : 0);
    final result = alignSubtitles(mapped(transform), target)!;
    expect(result.segmentCount, 1);
    expect(result.offsetMs, 0);
  });

  test('reject backwards edit across consecutive cues', () {
    int transform(int t) => t + (t < target[48].$1 ? 8500 : 0);
    expect(alignSubtitles(mapped(transform), target), isNull);
  });

  test('compress a silent gap without reversing any timestamp', () {
    final track = [
      for (final (a, b) in target)
        if (a < target[48].$1) (a, b) else (a + 6000, b + 6000),
    ];
    final result = alignSubtitles(target, track)!;
    expect(result.segmentCount, 2);
    expect(result.mapMs(track[47].$2), target[47].$2);
    expect(result.mapMs(track[48].$1), target[48].$1);
    for (var i = track[47].$2; i < track[48].$1; i++) {
      expect(result.mapMs(i), lessThanOrEqualTo(result.mapMs(i + 1)));
    }
  });
}
