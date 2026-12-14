import 'dart:math';
import 'dart:typed_data';

import '../../core/subtitle_audio.dart' show sampleRate, maxWaveHeader;

/// Accept only mono 8 kHz signed PCM16. FFmpeg may leave both streaming
/// length fields at zero or UINT32_MAX until the file is finalized.
Uint8List waveSamples(Uint8List bytes, int seconds) {
  final wave = ByteData.sublistView(bytes);
  int word(int i) => wave.getUint16(i, Endian.little);
  int size(int i) => wave.getUint32(i, Endian.little);
  bool placeholder(int n) => n == 0 || n == 0xffffffff;
  if (bytes.length < 44 ||
      wave.getUint32(0) != 0x52494646 ||
      wave.getUint32(8) != 0x57415645) {
    throw const FormatException();
  }
  final count = seconds * sampleRate * 2;
  var pcm = false;
  for (var i = 12; i + 8 <= min(maxWaveHeader, bytes.length);) {
    final tag = wave.getUint32(i);
    final length = size(i + 4);
    i += 8;
    if (tag == 0x666d7420) {
      // fmt
      if (pcm ||
          length < 16 ||
          i + length > bytes.length ||
          word(i) != 1 ||
          word(i + 2) != 1 ||
          size(i + 4) != sampleRate ||
          size(i + 8) != sampleRate * 2 ||
          word(i + 12) != 2 ||
          word(i + 14) != 16) {
        throw const FormatException();
      }
      pcm = true;
    } else if (tag == 0x64617461) {
      // data
      if (!pcm ||
          (!placeholder(length) && length < count) ||
          (!placeholder(size(4)) && size(4) + 8 < i + count) ||
          bytes.length < i + count) {
        throw const FormatException();
      }
      return Uint8List.sublistView(bytes, i, i + count);
    }
    i += length + (length & 1);
  }
  throw const FormatException();
}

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
