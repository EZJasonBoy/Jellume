import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

class PgsPacket {
  PgsPacket(this.startMs, this.data, {this.compressed = false});
  static const maxBytes = 2 * 1024 * 1024;
  final int startMs;
  final Uint8List data;
  final bool compressed;
  int? endMs;

  // Inflate only the selected, visible cue. A small container block can
  // otherwise expand well beyond the memory budget for the entire track.
  Uint8List unpack() {
    if (!compressed) return data;
    final sink = _PgsBuffer();
    zlib.decoder.startChunkedConversion(sink)
      ..add(data)
      ..close();
    return sink.bytes.takeBytes();
  }

  /// A fade can reference the last bitmap while changing a few palette
  /// entries. Resolve only consecutive updates from this track's history,
  /// including when seeking straight into a fade.
  Uint8List displaySet(PgsPacket? Function(int)? lookup) {
    var bytes = unpack();
    if (bytes.length < 14 || bytes[11] != 0x80 || lookup == null) return bytes;
    var time = startMs;
    final updates = <Uint8List>[];
    final latest = ByteData.sublistView(bytes);
    var sequence = latest.getUint16(8);
    var total = 0;
    while (true) {
      total += bytes.length;
      final view = ByteData.sublistView(bytes);
      if (total > maxBytes ||
          bytes.length < 17 ||
          bytes.first != 0x16 ||
          view.getUint32(3) != latest.getUint32(3) ||
          view.getUint16(8) != sequence ||
          bytes[12] != latest.getUint8(12) ||
          bytes[13] == 0 ||
          bytes[bytes.length - 3] != 0x80 ||
          view.getUint16(bytes.length - 2) != 0) {
        throw const FormatException('Incomplete PGS palette history');
      }
      final body = 3 + view.getUint16(1);
      if (body < 14 ||
          body > 46 ||
          body > bytes.length - 3 ||
          body != latest.getUint16(1) + 3) {
        throw const FormatException('Invalid PGS composition');
      }
      for (var i = 13; i < body; i++) {
        if (bytes[i] != latest.getUint8(i)) {
          throw const FormatException('PGS object changed during fade');
        }
      }
      if (bytes[11] == 0) {
        final result = BytesBuilder(copy: false)
          ..add(Uint8List.sublistView(bytes, 0, bytes.length - 3));
        for (final palette in updates.reversed) {
          result.add(palette);
        }
        result.add(const [0x80, 0, 0]);
        return result.takeBytes();
      }
      // Only a palette segment may change. Require matching placements and
      // an uninterrupted sequence back to the original display set.
      if (updates.length >= 64 ||
          bytes[10] != 0 ||
          bytes[11] != 0x80 ||
          body + 6 > bytes.length ||
          bytes[body] != 0x14 ||
          body + 6 + view.getUint16(body + 1) != bytes.length) {
        throw const FormatException('Unsupported PGS palette update');
      }
      updates.add(Uint8List.sublistView(bytes, body, bytes.length - 3));
      final previous = lookup(time - 1);
      if (previous == null || previous.startMs >= time) {
        throw const FormatException('Missing PGS palette base');
      }
      time = previous.startMs;
      bytes = previous.unpack();
      sequence = (sequence - 1) & 0xffff;
    }
  }
}

class _PgsBuffer implements Sink<List<int>> {
  final bytes = BytesBuilder(copy: false);

  @override
  void add(List<int> chunk) {
    if (bytes.length + chunk.length > PgsPacket.maxBytes) {
      throw const FormatException('Oversized PGS packet');
    }
    bytes.add(chunk);
  }

  @override
  void close() {}
}

/// SUP stores each PGS segment with a 90 kHz timestamp. Index only the start
/// of each composition and unpack its segments on demand when it is visible.
class SupPgs {
  SupPgs(this._bytes) {
    final data = ByteData.sublistView(_bytes);
    int? start;
    for (var offset = 0; offset < _bytes.length;) {
      if (offset + 13 > _bytes.length || data.getUint16(offset) != 0x5047) {
        throw const FormatException('Invalid SUP segment');
      }
      final type = _bytes[offset + 10];
      if (type == 0x16) {
        if (start != null || _index.length >= 32768) {
          throw const FormatException('Unsupported SUP composition');
        }
        start = offset;
        final ms = (data.getUint32(offset + 2) / 90).round();
        _index[ms] = offset;
      }
      offset += 13 + data.getUint16(offset + 11);
      if (start == null ||
          offset > _bytes.length ||
          offset - start > PgsPacket.maxBytes) {
        throw const FormatException('Invalid SUP length');
      }
      if (type == 0x80) start = null;
    }
    if (start != null || _index.isEmpty) {
      throw const FormatException('Incomplete SUP file');
    }
  }

  final Uint8List _bytes;
  final _index = SplayTreeMap<int, int>();
  PgsPacket? _last;

  PgsPacket? at(int ms) {
    final start = _index.lastKeyBefore(ms + 1);
    if (start == null) return null;
    if (_last?.startMs == start) return _last;
    final data = ByteData.sublistView(_bytes);
    final payload = BytesBuilder(copy: false);
    var offset = _index[start]!;
    while (true) {
      final type = _bytes[offset + 10];
      final end = offset + 13 + data.getUint16(offset + 11);
      payload.add(Uint8List.sublistView(_bytes, offset + 10, end));
      if (type == 0x80) break;
      offset = end;
    }
    return _last = PgsPacket(start, payload.takeBytes());
  }
}
