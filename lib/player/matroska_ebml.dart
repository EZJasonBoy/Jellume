import 'dart:typed_data';

int vintWidth(int first) {
  if (first == 0) throw const FormatException();
  return 9 - first.bitLength;
}

int readUint(List<int> data, int start, int length, {bool vint = false}) {
  if (length < 1 || length > 8 || start < 0 || start > data.length - length) {
    throw const FormatException();
  }
  var n = data[start];
  if (vint) n &= 0xff >> length;
  for (var i = 1; i < length; i++) {
    n = (n << 8) | data[start + i];
  }
  return n;
}

typedef EbmlField = ({int id, int start, int end, Uint8List bytes});

/// Child elements of a bounded, complete Matroska master element.
Iterable<EbmlField> ebmlFields(Uint8List data) sync* {
  for (var i = 0; i < data.length;) {
    final start = i;
    final idSize = vintWidth(data[i]);
    if (idSize > 4 || i + idSize >= data.length) throw const FormatException();
    final id = readUint(data, i, idSize);
    i += idSize;
    final n = vintWidth(data[i]);
    if (i + n > data.length) throw const FormatException();
    final size = readUint(data, i, n, vint: true);
    i += n;
    final end = i + size;
    if (end > data.length) throw const FormatException();
    yield (
      id: id,
      start: start,
      end: end,
      bytes: Uint8List.sublistView(data, i, end),
    );
    i = end;
  }
}
