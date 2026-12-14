import 'dart:math';
import 'dart:typed_data';

import 'local_pcm.dart' show sampleRate;

const _frameMs = 20;
const _samples = sampleRate * _frameMs ~/ 1000;

// Require pitch periodicity over at least two cycles. Reject pure tones
// with a near-perfect second-order linear prediction.
bool _voiced(Float64List frame, double energy) {
  double adjacent = 0;
  var crossings = 0;
  for (var i = 1; i < _samples; i++) {
    adjacent += frame[i] * frame[i - 1];
    if (frame[i] * frame[i - 1] < 0) crossings++;
  }
  if (crossings < 3 || crossings > 68) return false;
  final coefficient = 2 * adjacent / energy;
  double residual = 0;
  for (var i = 2; i < _samples; i++) {
    final error = frame[i] + frame[i - 2] - coefficient * frame[i - 1];
    residual += error * error;
  }
  if (residual < energy * 0.001) return false;
  for (var lag = 20; lag <= 80; lag++) {
    double xy = 0, norm = 0;
    for (var i = lag; i < _samples; i++) {
      final x = frame[i], y = frame[i - lag];
      xy += x * y;
      norm += x * x + y * y;
    }
    if (2 * xy > 0.55 * norm) return true;
  }
  return false;
}

/// Adaptive energy gate plus voiced frames. Bridge brief unvoiced consonants,
/// discard clicks and sustained activity without meaningful timing edges.
List<(int, int)> detectSpeech(Uint8List samples, int startMs) {
  final data = ByteData.sublistView(samples);
  final frame = Float64List(_samples);
  final energies = <double>[];
  final voiced = <bool>[];
  double previous = 0, filtered = 0;
  for (
    var offset = 0;
    offset + 2 * _samples <= samples.length;
    offset += 2 * _samples
  ) {
    double energy = 0;
    for (var i = 0; i < _samples; i++) {
      final x = data.getInt16(offset + 2 * i, Endian.little).toDouble();
      filtered = x - previous + 0.92 * filtered;
      previous = x;
      frame[i] = filtered;
      energy += filtered * filtered;
    }
    energies.add(energy);
    voiced.add(energy > _samples * 64 * 64 && _voiced(frame, energy));
  }
  if (energies.isEmpty) return [];
  final sorted = energies.toList()..sort();
  final threshold = max(
    sorted[sorted.length ~/ 6] * 3,
    sorted[sorted.length * 9 ~/ 10] * 0.01,
  );
  final result = <(int, int)>[];
  int? first;
  int last = 0, hits = 0;
  for (var i = 0; i <= voiced.length; i++) {
    if (i < voiced.length && voiced[i] && energies[i] > threshold) {
      first ??= i;
      last = i;
      hits++;
    } else if (first != null && (i == voiced.length || i - last > 10)) {
      if (hits >= 5 && last - first < 600) {
        result.add((
          startMs + first * _frameMs,
          startMs + (last + 1) * _frameMs,
        ));
      }
      first = null;
      hits = 0;
    }
  }
  return result;
}
