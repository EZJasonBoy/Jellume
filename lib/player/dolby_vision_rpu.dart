// Profile 7 to 8.1 mapping adapted from libdovi 3.4.0 (quietvoid, MIT).
// See LICENSE.libdovi. The caller supplies a single HEVC UNSPEC62 NAL,
// without Annex B start codes or a container length prefix.
import 'dart:typed_data';

/// Convert one RPU, keeping its scene metadata. Reject unsupported syntax
/// instead of labelling an unchanged Profile 7 payload as Profile 8.1.
Uint8List profile81Rpu(Uint8List nal) {
  if (nal.length < 25 ||
      nal.length > 8192 ||
      nal[0] != 0x7c ||
      nal[1] != 1 ||
      nal[2] != 0x19) {
    throw const FormatException();
  }
  final raw = Uint8List(nal.length);
  var n = 0;
  var zeros = 0;
  for (var i = 2; i < nal.length; i++) {
    final b = nal[i];
    if (zeros == 2 && b == 3) {
      if (i + 1 >= nal.length || nal[i + 1] > 3) throw const FormatException();
      zeros = 0;
      continue;
    }
    raw[n++] = b;
    zeros = b == 0 ? zeros + 1 : 0;
  }
  final paddedLength = n;
  while (n > 0 && raw[n - 1] == 0) {
    n--;
  }
  if (n < 10 ||
      raw[n - 1] != 0x80 ||
      _crc(raw, n - 5) != ByteData.sublistView(raw).getUint32(n - 5)) {
    throw const FormatException();
  }
  final bits = _RpuBits(Uint8List.sublistView(raw, 0, n - 5));
  bits.convert();
  final body = bits.output;
  final end = bits.written ~/ 8;
  ByteData.sublistView(body).setUint32(end, _crc(body, end));
  body[end + 4] = 0x80;
  final result = BytesBuilder()..add(const [0x7c, 1]);
  zeros = 0;
  final paddedEnd = end + 5 + (paddedLength - n);
  for (var i = 0; i < paddedEnd; i++) {
    final b = i < end + 5 ? body[i] : 0;
    if (zeros == 2 && b <= 3) {
      result.addByte(3);
      zeros = 0;
    }
    result.addByte(b);
    zeros = b == 0 ? zeros + 1 : 0;
  }
  return result.takeBytes();
}

// CRC-32/MPEG-2 excludes the 0x19 prefix and the trailing stop bit.
int _crc(Uint8List bytes, int end) {
  var crc = 0xffffffff;
  for (var i = 1; i < end; i++) {
    crc ^= bytes[i] << 24;
    for (var bit = 0; bit < 8; bit++) {
      crc =
          ((crc << 1) ^ ((crc & 0x80000000) != 0 ? 0x04c11db7 : 0)) &
          0xffffffff;
    }
  }
  return crc;
}

class _RpuBits {
  _RpuBits(this.input) : output = Uint8List(input.length + 64);
  final Uint8List input;
  final Uint8List output;
  int cursor = 0, written = 0;

  int read(int count) {
    if (cursor + count > input.length * 8) throw const FormatException();
    var value = 0;
    for (var i = 0; i < count; i++, cursor++) {
      value = (value << 1) | ((input[cursor >> 3] >> (7 - (cursor & 7))) & 1);
    }
    return value;
  }

  void skip(int count) {
    if (cursor + count > input.length * 8) throw const FormatException();
    cursor += count;
  }

  void write(int count, int value) {
    if (written + count > (output.length - 5) * 8) {
      throw const FormatException();
    }
    for (var i = count - 1; i >= 0; i--, written++) {
      output[written >> 3] |= ((value >> i) & 1) << (7 - (written & 7));
    }
  }

  // Signed and unsigned Exp-Golomb coefficients occupy the same bit count.
  int ue([int max = 0x7fffffff]) {
    var zeros = 0;
    while (read(1) == 0) {
      if (++zeros > 30) throw const FormatException();
    }
    final value = (1 << zeros) - 1 + read(zeros);
    if (value > max) throw const FormatException();
    return value;
  }

  void copy(int start, int end) {
    final saved = cursor;
    cursor = start;
    while (cursor < end) {
      final count = (end - cursor).clamp(1, 24);
      write(count, read(count));
    }
    cursor = saved;
  }

  void convert() {
    // UHD Blu-ray, 10-bit BL/EL, 12-bit reconstruction, integer coefficients.
    if (read(8) != 25 ||
        read(6) != 2 ||
        read(11) != 18 ||
        read(4) != 1 ||
        read(4) != 0 ||
        read(1) != 1) {
      throw const FormatException();
    }
    read(1); // chroma_resampling_explicit_filter_flag
    if (read(2) != 0) throw const FormatException();
    final denom = ue(23);
    read(2); // vdr_rpu_normalized_idc
    if (read(1) != 0 || ue() != 2 || ue() != 2 || ue() != 4) {
      throw const FormatException();
    }
    read(1);
    final reserved = read(3);
    if (reserved > 1) throw const FormatException();
    copy(0, cursor);
    if (read(2) != 2) throw const FormatException();
    write(2, 1); // No EL resampling, residual disabled.
    final flags = read(2);
    write(2, flags);
    if ((flags & 1) == 0) {
      _mapping(denom);
    } else {
      final start = cursor;
      ue(15); // Reference the same previously converted RPU.
      copy(start, cursor);
    }
    if ((flags & 2) != 0) {
      _displayMetadata(compressed: reserved == 1);
    }
    // Extension blocks (including CM v4) start on a new byte. Their internal
    // alignment stays unchanged when the preceding mapping shrinks.
    if (read((-cursor) & 7) != 0) throw const FormatException();
    write((-written) & 7, 0);
    copy(cursor, input.length * 8);
  }

  void _mapping(int denom) {
    final start = cursor;
    ue(15);
    ue(0); // mapping_color_space
    ue(0); // mapping_chroma_format_idc
    copy(start, cursor);
    final pivots = cursor;
    final pieces = <int>[];
    for (var c = 0; c < 3; c++) {
      final count = ue(7) + 1;
      pieces.add(count);
      skip((count + 1) * 10);
    }
    final nlq = cursor;
    if (read(3) != 0 || read(10) + read(10) != 1023) {
      throw const FormatException();
    }
    ue(); // partitions, reset to 1 x 1 below
    ue();
    final curves = cursor;
    for (final count in pieces) {
      for (var i = 0; i < count; i++) {
        final method = ue(1);
        final int coefficients;
        if (method == 0) {
          final order = ue(1);
          if (order == 0 && read(1) != 0) throw const FormatException();
          coefficients = order + 2;
        } else {
          final order = read(2);
          if (order > 2) throw const FormatException();
          coefficients = 1 + 7 * (order + 1);
        }
        for (var j = 0; j < coefficients; j++) {
          ue();
          read(denom);
        }
      }
    }
    final curveEnd = cursor;
    var mel = true;
    for (var c = 0; c < 3; c++) {
      final offset = read(10);
      final max = (ue() << denom) | read(denom);
      final slope = (ue() << denom) | read(denom);
      final threshold = (ue() << denom) | read(denom);
      if (offset != 0 || max != 1 << denom || slope != 0 || threshold != 0) {
        mel = false;
      }
    }
    if (mel) {
      copy(pivots, nlq);
      write(2, 3);
      copy(curves, curveEnd);
    } else {
      // FEL reshaping requires residual samples. Map the HDR10 base to
      // itself with two pivots and a first-order polynomial per component.
      for (var c = 0; c < 3; c++) {
        write(1, 1);
        write(10, 0);
        write(10, 1023);
      }
      write(2, 3);
      for (var c = 0; c < 3; c++) {
        write(3, 6); // polynomial, first order, no interpolation
        write(1, 1); // se(0)
        write(denom, 0);
        write(3, 2); // se(1)
        write(denom, 0);
      }
    }
  }

  void _displayMetadata({required bool compressed}) {
    final start = cursor;
    ue(15);
    ue(15);
    ue();
    copy(start, cursor);
    if (!compressed) {
      // Profile 8.1 YCbCr -> RGB, offsets, RGB -> LMS.
      skip(384);
      for (final v in const [
        9574,
        0,
        13802,
        9574,
        -1540,
        -5348,
        9574,
        17610,
        0,
      ]) {
        write(16, v);
      }
      for (final v in const [16777216, 134217728, 134217728]) {
        write(32, v);
      }
      for (final v in const [
        7222,
        8771,
        390,
        2654,
        12430,
        1300,
        0,
        422,
        15962,
      ]) {
        write(16, v);
      }
      copy(cursor, cursor + 85); // EOTF and signal depth
      skip(85);
      read(2);
      write(2, 0); // signal_color_space
      copy(cursor, cursor + 38);
      skip(38);
    }
    final count = cursor;
    ue(255);
    copy(count, cursor);
  }
}
