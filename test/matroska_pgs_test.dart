import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/player/matroska_pgs.dart';
import 'package:jellume/player/pgs_bitmap.dart';
import 'package:jellume/player/pgs_packets.dart';

List<int> _u16(int n) => [n >> 8 & 255, n & 255];

List<int> _element(int tag, List<int> bytes) => [
  for (var shift = ((tag.bitLength - 1) ~/ 8) * 8; shift >= 0; shift -= 8)
    tag >> shift & 255,
  if (bytes.length < 127)
    0x80 | bytes.length
  else
    ..._u16(0x4000 | bytes.length),
  ...bytes,
];

List<int> _track(int id, {bool encoded = false}) => _element(0xae, [
  ..._element(0xd7, [id]),
  ..._element(0x86, 'S_HDMV/PGS'.codeUnits),
  if (encoded) ..._element(0x6d80, []),
]);
List<int> _block(
  int id,
  int delta,
  List<int> payload, {
  int tag = 0xa3,
  int flags = 0,
}) => _element(tag, [0x80 | id, ..._u16(delta), flags, ...payload]);
List<int> _cluster(int ticks, List<int> blocks) =>
    _element(0x1f43b675, [..._element(0xe7, _u16(ticks)), ...blocks]);
List<int> _segment(int type, List<int> bytes) => [
  type,
  ..._u16(bytes.length),
  ...bytes,
];
Uint8List _display({
  int count = 1,
  int flags = 0,
  List<int>? crop,
  int height = 1,
  List<int> runs = const [0, 0x82, 1, 0, 0],
  bool fragmented = false,
}) => Uint8List.fromList([
  ..._segment(0x16, [
    ..._u16(1920),
    ..._u16(1080),
    0x10,
    0,
    1,
    0x80,
    0,
    0,
    count,
    for (var i = 0; i < count; i++) ...[
      ..._u16(i),
      0,
      flags | (i == 0 && crop != null ? 0x80 : 0),
      ..._u16(30 + i),
      ..._u16(52 + i * 200),
      if (i == 0 && crop != null)
        for (final value in crop) ..._u16(value),
    ],
  ]),
  if (count > 0) ...[
    ..._segment(0x14, [0, 0, 0, 16, 128, 128, 0, 1, 235, 128, 128, 128]),
    for (var i = 0; i < count; i++) ...[
      ..._segment(0x15, [
        ..._u16(i),
        0,
        fragmented ? 0x80 : 0xc0,
        0,
        ..._u16(4 + runs.length),
        ..._u16(2),
        ..._u16(height),
        ...runs.take(fragmented ? 2 : runs.length),
      ]),
      if (fragmented) ..._segment(0x15, [..._u16(i), 0, 0x40, ...runs.skip(2)]),
    ],
  ],
  ..._segment(0x80, []),
]);

List<int> _sup(int startMs, Uint8List data) {
  final segments = <int>[];
  final timestamp = ByteData(4)..setUint32(0, startMs * 90);
  for (var i = 0; i < data.length;) {
    final next = i + 3 + (data[i + 1] << 8) + data[i + 2];
    segments.addAll([
      0x50,
      0x47,
      ...timestamp.buffer.asUint8List(),
      0,
      0,
      0,
      0,
      ...data.sublist(i, next),
    ]);
    i = next;
  }
  return segments;
}

void main() {
  test('SUP indexes 90 kHz presentations, preserves clears and supports backward seeks', () {
    final dual = _display(count: 2);
    final bytes = Uint8List.fromList([
      ..._sup(1200, dual),
      ..._sup(3750, _display(count: 0)),
    ]);
    final track = SupPgs(bytes);
    expect(track.at(1199), isNull);
    final first = track.at(1200)!;
    expect(first.data, dual);
    expect(track.at(3749), same(first));
    expect(decodePgs(track.at(3750)!.data), isEmpty);
    expect(decodePgs(track.at(1500)!.data), hasLength(2));
    expect(() => SupPgs(Uint8List(13)), throwsFormatException);
    expect(
      () => SupPgs(Uint8List.sublistView(bytes, 0, bytes.length - 1)),
      throwsFormatException,
    );
    expect(
      () => SupPgs(Uint8List.sublistView(bytes, 0, bytes.length - 13)),
      throwsFormatException,
    );
  });

  test(
    'zlib is per block, bounded and only accepted for simple frame compression',
    () {
      List<int> track(int id, int algorithm) => _element(0xae, [
        ..._element(0xd7, [id]),
        ..._element(0x86, 'S_HDMV/PGS'.codeUnits),
        ..._element(
          0x6d80,
          _element(0x6240, [
            ..._element(0x5032, [1]),
            ..._element(0x5034, _element(0x4254, [algorithm])),
          ]),
        ),
      ]);
      final stream = MatroskaPgs()..selected = 3;
      final display = _display();
      final compressed = zlib.encode(display);
      stream.range(0)!([
        ...track(3, 0),
        ...track(4, 3),
        ..._cluster(100, _block(3, 0, compressed)),
      ]);
      expect(stream.supports(4), isFalse);
      final packet = stream.at(100)!;
      expect(packet.data, compressed);
      expect(packet.unpack(), display);
      final tooLarge = PgsPacket(
        0,
        Uint8List.fromList(zlib.encode(Uint8List(PgsPacket.maxBytes + 1))),
        compressed: true,
      );
      expect(tooLarge.unpack, throwsFormatException);
      final invalid = PgsPacket(0, Uint8List(10), compressed: true);
      expect(invalid.unpack, throwsFormatException);
    },
  );

  test('bytewise EBML parsing isolates tracks, skips video, scales signed deltas and honors duration', () {
    final shown = _display();
    final clear = _display(count: 0);
    final contents = [
      ..._element(0x1a45dfa3, [1, 2, 3]),
      ..._element(0x18538067, [
        ..._element(0x1549a966, _element(0x2ad7b1, [0x1e, 0x84, 0x80])),
        ..._element(0x1654ae6b, [
          ..._track(3),
          ..._track(5),
          ..._track(6, encoded: true),
        ]),
        ..._cluster(500, [
          ..._block(1, 0, List.filled(400, 0xff)),
          ..._block(5, 0, clear),
          ..._element(0xa0, [
            ..._block(3, -30, shown, tag: 0xa1),
            ..._element(0x9b, [100]),
          ]),
          ..._element(0xa0, [
            ..._element(0x9b, [100]),
            ..._block(3, 200, shown, tag: 0xa1),
          ]),
          ..._block(3, 350, clear),
        ]),
      ]),
    ];
    final track = MatroskaPgs()..selected = 3;
    final add = track.range(0)!;
    for (final byte in contents) {
      add([byte]);
    }
    expect(track.supports(1), isFalse);
    expect(track.supports(6), isFalse);
    expect(track.at(939), isNull);
    expect(track.at(940)?.data, shown);
    expect(track.at(1139)?.data, shown);
    expect(track.at(1140), isNull);
    expect(track.at(1400)?.data, shown);
    expect(track.at(1600), isNull);
    expect(track.at(1700)?.data, clear);
    track.selected = 5;
    expect(track.at(1100)?.data, clear);
  });

  test('reopening at a known cluster preserves a PGS cue until its clear', () {
    final track = MatroskaPgs()..selected = 3;
    final clear = _display(count: 0);
    final cluster = _cluster(5005, _block(3, 745, clear));
    track.range(0)!([
      ..._track(3),
      ..._cluster(4000, _block(3, 0, _display())),
      ...cluster,
    ]);
    track.range(500)!(cluster);
    expect(track.at(5005)?.startMs, 4000);
    expect(track.at(5749)?.startMs, 4000);
    expect(track.at(5750)?.data, clear);
  });

  test('seek requests do not leak a cue across an unseen clear or poison an independent range', () {
    final track = MatroskaPgs()..selected = 3;
    final open = track.range(0)!;
    open([..._track(3), ..._cluster(0, _block(3, 50, _display()))]);
    track.range(301)!([0, 0, 0]);
    track.range(400)!(_element(0x1c53bb6b, [0]));
    expect(track.at(100)?.startMs, 50);
    final seek = track.range(500)!;
    seek(_cluster(5000, _block(3, 500, _display())));
    expect(track.at(5100), isNull);
    expect(track.at(5500)?.startMs, 5500);
    open(_cluster(1000, _block(3, 100, _display(count: 0))));
    expect(track.at(100)?.startMs, 50);
    expect(track.at(5500)?.startMs, 5500);
    track.dispose();
    open([0]);
    expect(track.range(0), isNull);
    expect(track.at(5500), isNull);
  });

  test('malformed headers and laced PGS disable the reader without breaking the relay', () {
    for (final bytes in [
      [0],
      _element(0xae, [0xff]),
      _cluster(0, _block(3, 0, [1, 2, 3], flags: 2)),
      _cluster(0, _element(0xa3, [1, 0, 0, 0])),
    ]) {
      var changed = 0;
      final track = MatroskaPgs()
        ..selected = 3
        ..onChange = () {
          changed++;
        };
      track.range(0)!([..._track(3), ...bytes]);
      expect(track.supports(3), isFalse);
      expect(changed, 1);
    }
  });

  test('packet history is bounded, including repeated range downloads', () {
    final track = MatroskaPgs()..selected = 3;
    final append = track.range(0)!;
    append(_track(3));
    for (var i = 0; i < 2100; i++) {
      final packet = _cluster(i, _block(3, 0, [1]));
      append(packet);
      append(packet);
    }
    expect(track.at(5), isNull);
    expect(track.at(2099)?.startMs, 2099);
  });

  test('PGS supports split objects, two placements, alpha, transparent runs and clears', () {
    final bitmaps = decodePgs(_display(count: 2, fragmented: true));
    expect(bitmaps, hasLength(2));
    expect((bitmaps.first.x, bitmaps.first.y), (30, 52));
    expect((bitmaps.last.x, bitmaps.last.y), (31, 252));
    expect((bitmaps.first.planeWidth, bitmaps.first.planeHeight), (1920, 1080));
    expect(bitmaps.first.rgba, List.filled(8, 128));
    expect(decodePgs(_display(runs: [0, 1, 1, 0, 0])).single.rgba, [
      0,
      0,
      0,
      0,
      128,
      128,
      128,
      128,
    ]);
    expect(decodePgs(_display(count: 0)), isEmpty);
  });

  test('crop applies to the source rectangle of only the specified object', () {
    final pair = decodePgs(
      _display(
        count: 2,
        height: 3,
        crop: [1, 1, 1, 2],
        runs: [1, 1, 0, 0, 0, 1, 1, 0, 0, 1, 0, 1, 0, 0],
      ),
    );
    expect((pair.first.x, pair.first.y), (30, 52));
    expect((pair.first.width, pair.first.height), (1, 2));
    expect(pair.first.rgba, [128, 128, 128, 128, 0, 0, 0, 0]);
    expect((pair.last.x, pair.last.y), (31, 252));
    expect((pair.last.width, pair.last.height), (2, 3));
  });

  test('fades replay consecutive palette deltas after a seek', () {
    Uint8List fade(int number, int color, int alpha) {
      final pcs = _display().sublist(3, 22)
        ..[6] = number
        ..[7] = 0
        ..[8] = 0x80;
      return Uint8List.fromList([
        ..._segment(0x16, pcs),
        ..._segment(0x14, [0, number, color, 235, 128, 128, alpha]),
        ..._segment(0x80, []),
      ]);
    }

    final sup = SupPgs(
      Uint8List.fromList([
        ..._sup(500, _display()),
        ..._sup(800, fade(2, 1, 64)),
        ..._sup(900, fade(3, 0, 32)),
      ]),
    );
    final third = sup.at(950)!;
    expect(decodePgs(third.displaySet(sup.at)).single.rgba, List.filled(8, 64));
    expect(
      decodePgs(sup.at(550)!.displaySet(sup.at)).single.rgba,
      List.filled(8, 128),
    );
    expect(() => third.displaySet((_) => null), throwsFormatException);
    expect(() => third.displaySet((_) => sup.at(550)), throwsFormatException);
    expect(() => third.displaySet((_) => third), throwsFormatException);
    final changed = PgsPacket(901, fade(4, 1, 20)..[19] = 40);
    expect(() => changed.displaySet(sup.at), throwsFormatException);
  });

  test(
    'unsupported and truncated PGS display sets request the compatibility path',
    () {
      final valid = _display();
      for (var n = 0; n < valid.length; n++) {
        expect(
          () => decodePgs(Uint8List.sublistView(valid, 0, n)),
          throwsFormatException,
        );
      }
      for (final packet in [
        _display(count: 3),
        _display(flags: 128),
        _display(crop: [0, 0, 0, 1]),
        _display(crop: [1, 0, 2, 1]),
        _display(crop: [0, 1, 1, 1]),
        _display(runs: [0, 0x83, 1]),
        _display(runs: [0, 0xc0]),
        _display(runs: [0, 0x80, 1]),
        _display(runs: [1, 0, 0]),
      ]) {
        expect(() => decodePgs(packet), throwsFormatException);
      }
    },
  );
}
