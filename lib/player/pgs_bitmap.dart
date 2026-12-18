import 'dart:typed_data';

/// A positioned object from a self-contained Blu-ray display set.
class PgsBitmap {
  PgsBitmap(
    this.x,
    this.y,
    this.width,
    this.height,
    this.planeWidth,
    this.planeHeight,
    this.rgba,
  );
  final int x, y, width, height, planeWidth, planeHeight;
  final Uint8List rgba;
}

typedef _Crop = ({int x, int y, int width, int height});

class _ObjectData {
  final rle = BytesBuilder(copy: false);
  int width = 0, height = 0, length = 0;
  bool last = false;
}

void _check(bool valid) {
  if (!valid) throw const FormatException('Unsupported PGS display set');
}

/// Decodes an independent display set into one or two positioned objects.
/// Keeping them separate avoids a full 4K allocation for top and bottom text.
List<PgsBitmap> decodePgs(Uint8List bytes) {
  final data = ByteData.sublistView(bytes);
  int u16(int offset) => data.getUint16(offset);
  int planeW = 0, planeH = 0;
  int? paletteId;
  final colors = Uint32List(256);
  final placements = <({int id, int x, int y, _Crop? crop})>[];
  final objects = <int, _ObjectData>{};
  var palette = false, ended = false;
  var pixels = 0;
  _check(bytes.length >= 14 && bytes[0] == 0x16);
  for (var offset = 0; offset < bytes.length;) {
    _check(offset + 3 <= bytes.length && !ended);
    final type = bytes[offset];
    final n = u16(offset + 1);
    final p = offset + 3;
    offset = p + n;
    _check(offset <= bytes.length);
    switch (type) {
      case 0x16: // Presentation composition
        _check(p == 3 && n >= 11);
        planeW = u16(p);
        planeH = u16(p + 2);
        final count = bytes[p + 10];
        _check(count <= 2 && bytes[p + 8] == 0);
        paletteId = bytes[p + 9];
        var i = p + 11;
        for (var j = 0; j < count; j++) {
          _check(i + 8 <= offset);
          final id = u16(i), x = u16(i + 4), y = u16(i + 6);
          final cropped = (bytes[i + 3] & 0x80) != 0;
          i += 8;
          _Crop? crop;
          if (cropped) {
            _check(i + 8 <= offset);
            crop = (
              x: u16(i),
              y: u16(i + 2),
              width: u16(i + 4),
              height: u16(i + 6),
            );
            i += 8;
          }
          placements.add((id: id, x: x, y: y, crop: crop));
        }
        _check(i == offset);
      case 0x14: // Limited-range Y, Cr, Cb, alpha to premultiplied RGBA
        _check(n >= 7 && (n - 2) % 5 == 0 && bytes[p] == paletteId);
        for (var i = p + 2; i < offset; i += 5) {
          final luma = 1.1644 * (bytes[i + 1] - 16);
          final cr = bytes[i + 2] - 128;
          final cb = bytes[i + 3] - 128;
          final a = bytes[i + 4];
          int channel(double v) => (v.clamp(0, 255) * a / 255).round();
          final r = channel(luma + 1.7927 * cr);
          final g = channel(luma - .2132 * cb - .5329 * cr);
          final b = channel(luma + 2.1124 * cb);
          colors[bytes[i]] = r | (g << 8) | (b << 16) | (a << 24);
        }
        palette = true;
      case 0x15: // Object data may be split into several segments.
        _check(n >= 4);
        final id = u16(p);
        _check(placements.any((place) => place.id == id));
        final obj = objects.putIfAbsent(id, _ObjectData.new);
        _check(!obj.last);
        final first = (bytes[p + 3] & 0x80) != 0;
        obj.last = (bytes[p + 3] & 0x40) != 0;
        if (first) {
          _check(n >= 11 && obj.length == 0);
          obj.length = (bytes[p + 4] << 16) + u16(p + 5) - 4;
          obj.width = u16(p + 7);
          obj.height = u16(p + 9);
          pixels += obj.width * obj.height;
          _check(obj.width > 0 && obj.height > 0 && pixels <= 2097152);
        }
        _check(obj.length > 0);
        obj.rle.add(Uint8List.sublistView(bytes, p + (first ? 11 : 4), offset));
      case 0x17: // Window definition
        break;
      case 0x80:
        ended = true;
      default:
        throw const FormatException('Unknown PGS segment');
    }
  }
  _check(ended && (palette || placements.isEmpty));
  final decoded = <int, Uint8List>{};
  return placements.map((place) {
    final obj = objects[place.id];
    if (obj == null) throw const FormatException('Missing PGS object');
    final crop = place.crop;
    final w = crop?.width ?? obj.width, h = crop?.height ?? obj.height;
    _check(w > 0 && h > 0 && place.x + w <= planeW && place.y + h <= planeH);
    final source = decoded.putIfAbsent(
      place.id,
      () => _decodeRuns(obj, colors),
    );
    var rgba = source;
    if (crop != null) {
      _check(crop.x + w <= obj.width && crop.y + h <= obj.height);
      final stride = w * 4;
      rgba = Uint8List(stride * h);
      for (var row = 0; row < h; row++) {
        final start = ((row + crop.y) * obj.width + crop.x) * 4;
        rgba.setRange(row * stride, (row + 1) * stride, source, start);
      }
    }
    return PgsBitmap(place.x, place.y, w, h, planeW, planeH, rgba);
  }).toList();
}

Uint8List _decodeRuns(_ObjectData obj, Uint32List colors) {
  _check(obj.last && obj.rle.length == obj.length);
  final runs = obj.rle.takeBytes();
  final w = obj.width;
  final h = obj.height;
  final pixels = Uint32List(w * h);
  var cursor = 0, row = 0;
  for (var i = 0; i < runs.length;) {
    var color = runs[i++], count = 1;
    if (color == 0) {
      _check(i < runs.length);
      final flags = runs[i++];
      if (flags == 0) {
        row++;
        _check(row <= h && cursor == row * w);
        continue;
      }
      count = flags & 0x3f;
      if ((flags & 0x40) != 0) {
        _check(i < runs.length);
        count = (count << 8) | runs[i++];
      }
      if ((flags & 0x80) != 0) {
        _check(i < runs.length);
        color = runs[i++];
      }
    }
    _check(count > 0 && row < h && cursor + count <= (row + 1) * w);
    pixels.fillRange(cursor, cursor + count, colors[color]);
    cursor += count;
  }
  _check(cursor == pixels.length);
  return pixels.buffer.asUint8List();
}
