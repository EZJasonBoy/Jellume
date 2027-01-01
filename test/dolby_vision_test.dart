import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/player/dolby_vision_rpu.dart';
import 'package:jellume/player/matroska_dolby_vision.dart';
import 'package:jellume/player/matroska_ebml.dart';
import 'package:jellume/player/matroska_pgs.dart';
import 'package:jellume/player/media_relay.dart';

// Synthetic RPUs with the same display metadata. The independent 8.1
// reference comes from dovi_tool 2.3.4 mode 2 for both input variants.
final _mel = base64Decode(
  'fAEZCAkIQGE2UK8AP/gB/8AP/AAf/6AAABAAAA0AAAMAgAAAaAAABAAAAwAAQAAAIAAA'
  'IAAAAwAEAAADAgAAAwIAAAMAAEAAACAAACAAADRKzAAAa9RKzfP51jhKzImUAAADAgAA'
  'AwAQAAADABAAAAMAOGxEhgMMFLxhHAooAAADA0x8tf/+AAADAAADAAADAADAQPsBwqYQ'
  'CgAAAwAAAwAAAwAkGA+gAMgPoAZATv4+WYA=',
);
// The FEL includes a non-identity luma polynomial that must be discarded.
final _fel = base64Decode(
  'fAEZCAkIQGE2UK8AP/gB/8AP/AAf+BABJoAAHkCAADQAAAMCAAADAaAAABAAAAgCQAAC'
  'ACACAAADAgCQAACACACAAACAJAAAIAIAIAAANErMAABr1ErN8/nWOErMiZQAAAMCAAAD'
  'ABAAAAMAEAAAAwA4bESGAwwUvGEcCigAAAMDTHy1//4AAAMAAAMAAAMAAMBA+wHCphAK'
  'AAADAAADAAADACQYD6AAyA+gBkBHx6KugA==',
);
final _p81 = base64Decode(
  'fAEZCAkIQGE2UG8AP/gB/8AP/9AAAAgAAAaAAABAAAA0AAADAgAAAwGiVmAAA16iVm+f'
  'zrHCVmRMoAAAEAAAAwCAAAADAIAAAAMBw2IkMBhgpeMI4FFAAAAaY+Wv//AAAAMAAAMA'
  'AAMABgIH2A4VMBAKAAADAAADAAADACQYD6AAyA+gBkCljHU9gA==',
);

List<int> _element(int id, List<int> data) => [
  for (var i = (id.bitLength - 1) ~/ 8; i >= 0; i--) (id >> (i * 8)) & 255,
  0x40 | (data.length >> 8),
  data.length & 255,
  ...data,
];
List<int> _mapping(String name, List<int> data) => _element(0x41e4, [
  ..._element(0x41e7, name.codeUnits),
  ..._element(0x41ed, data),
]);

List<int> _header({
  int profile = 7,
  int compatibility = 6,
  int flags = 7,
  bool encrypted = false,
  bool twoVideos = false,
  int width = 4,
}) {
  final video = _element(0xae, [
    ..._element(0xd7, [1]),
    ..._element(0x83, [1]),
    ..._element(0x86, 'V_MPEGH/ISO/HEVC'.codeUnits),
    ..._element(0x63a2, [1, ...List.filled(20, 0), width - 1, 0]),
    ..._mapping('dvcC', [
      1,
      0,
      profile << 1,
      (6 << 3) | flags,
      compatibility << 4,
      ...List.filled(19, 0),
    ]),
    ..._mapping('hvcE', [1, 2, 3]),
    if (encrypted) ..._element(0x6d80, []),
  ]);
  return [
    ..._element(0x1a45dfa3, []),
    0x18,
    0x53,
    0x80,
    0x67,
    0xff,
    ..._element(0x1654ae6b, [
      ..._element(0xbf, [0, 0, 0, 0]),
      ...video,
      if (twoVideos) ...video,
      ..._element(0xae, [
        ..._element(0xd7, [3]),
        ..._element(0x83, [17]),
        ..._element(0x86, 'S_HDMV/PGS'.codeUnits),
      ]),
    ]),
  ];
}

const _picture = [0x26, 1, 0x7c, 1, 0x7e, 1, 0, 0, 3, 1];
const _pgs = [0x16, 0, 2, 0x41, 0x42, 0x80, 0, 0];
final _audio = _element(0xa3, [0x82, 0, 0, 0, 0x7c, 1, 0x7e, 1]);
final _index = _element(0x1c53bb6b, [1, 2, 3]);
List<int> _nal(List<int> nal, int width) => [
  for (var i = width - 1; i >= 0; i--) (nal.length >> (i * 8)) & 255,
  ...nal,
];
List<int> _cluster({
  List<int>? rpu,
  bool laced = false,
  int width = 4,
  bool group = false,
}) {
  final block = _element(group ? 0xa1 : 0xa3, [
    0x81,
    0,
    0,
    laced ? 2 : 0,
    ..._nal([126, 1, ...List.filled(150, 13)], width),
    ..._nal(_picture, width),
    if (rpu != null) ..._nal(rpu, width),
    ..._nal([126, 1, 5], width),
  ]);
  return _element(0x1f43b675, [
    ..._element(0xe7, [50]),
    ..._audio,
    if (group)
      ..._element(0xa0, [
        ...block,
        ..._element(0x9b, [42]),
      ])
    else
      ...block,
    ..._element(0xa3, [0x83, 0, 1, 0, ..._pgs]),
  ]);
}

Future<Uint8List> _read(
  MatroskaDolbyVision d,
  List<int> bytes, {
  int start = 0,
  bool split = false,
}) async {
  final input = split
      ? Stream.fromIterable(bytes.map((b) => [b]))
      : Stream.value(bytes);
  final builder = BytesBuilder();
  await d.transform(input, start).forEach(builder.add);
  return builder.takeBytes();
}

void main() {
  test('libdovi converts MEL and FEL to the reference 8.1 RPU', () {
    for (final input in [_mel, _fel]) {
      final copy = Uint8List.fromList(input);
      expect(profile81Rpu(copy), _p81);
      expect(profile81Rpu(Uint8List.fromList([...input, 0, 0])), [
        ..._p81,
        0,
        0,
      ]);
      expect(copy, input);
      copy[15] ^= 1;
      expect(() => profile81Rpu(copy), throwsFormatException);
    }
    expect(() => profile81Rpu(_p81), throwsFormatException);
    expect(() => profile81Rpu(_mel.sublist(0, 30)), throwsFormatException);
  });

  test(
    'native conversion accepts a bounded NAL view and owns no Dart memory',
    () {
      final source = Uint8List.fromList([0xff, ..._fel, ..._mel, 0xff]);
      final original = Uint8List.fromList(source);
      final split = 1 + _fel.length;
      final first = profile81Rpu(Uint8List.sublistView(source, 1, split));
      final second = profile81Rpu(
        Uint8List.sublistView(source, split, source.length - 1),
      );
      expect(source, original);
      expect(first, _p81);
      second[0] ^= 1;
      expect(first, _p81);
      expect(source, original);
    },
  );

  test('rejects raw, Annex B and oversized inputs before resuming', () {
    for (final invalid in [
      Uint8List(0),
      Uint8List.sublistView(_mel, 2),
      Uint8List.fromList([0, 0, 0, 1, ..._mel]),
      Uint8List.fromList([0x7e, ..._mel.skip(1)]),
      Uint8List.fromList([..._mel, ...List.filled(8193 - _mel.length, 0)]),
    ]) {
      expect(() => profile81Rpu(invalid), throwsFormatException);
    }
    expect(profile81Rpu(_mel), _p81);
  });

  test(
    'probe needs one clear dual-layer Profile 7 HDR10-compatible track',
    () async {
      for (final bytes in [
        _header(profile: 5),
        _header(profile: 8),
        _header(compatibility: 1),
        _header(flags: 5),
        _header(encrypted: true),
        _header(twoVideos: true),
        _header(width: 3),
        [0, 0, 0],
        _header().sublist(0, 80),
        _cluster(rpu: _mel),
      ]) {
        final d = MatroskaDolbyVision();
        expect(await _read(d, bytes, split: true), bytes);
        expect(d.next, isNull);
        expect(() => d.select(DolbyVisionMode.profile81), throwsStateError);
      }
    },
  );

  for (final width in [1, 2, 4]) {
    test(
      'preserve offsets and PGS across fragmented and seek reads, NAL width $width',
      () async {
        final head = _header(width: width);
        final cluster = _cluster(rpu: _fel, width: width, group: width == 2);
        final source = [...head, ...cluster, ..._index];
        final d = MatroskaDolbyVision();
        expect(await _read(d, source, split: true), source);
        expect(d.next, DolbyVisionMode.profile81);
        for (final mode in [DolbyVisionMode.profile81, DolbyVisionMode.hdr10]) {
          final keepRpu = mode == DolbyVisionMode.profile81;
          d.select(mode);
          final out = await _read(d, source, split: true);
          expect(out, hasLength(source.length));
          expect(latin1.decode(out), isNot(contains('hvcE')));
          final tracks = ebmlFields(out.sublist(11, head.length)).single.bytes;
          final entries = ebmlFields(tracks);
          expect(entries.first.id, 0xec);
          final mappings = ebmlFields(entries.elementAt(1).bytes)
              .where((f) => f.id == 0x41e4);
          if (keepRpu) {
            final metadata = ebmlFields(mappings.single.bytes);
            expect(metadata.first.bytes, 'dvvC'.codeUnits);
            expect(metadata.last.bytes.take(5), [1, 0, 16, 53, 16]);
          } else {
            expect(mappings, isEmpty);
          }
          final fields = ebmlFields(out.sublist(head.length)).toList();
          expect(fields.last.start, cluster.length);
          expect(out.sublist(head.length + cluster.length), _index);
          final elements = ebmlFields(fields.first.bytes).toList();
          final audio = elements[1];
          expect(fields.first.bytes.sublist(audio.start, audio.end), _audio);
          final blocks = width == 2
              ? ebmlFields(elements[2].bytes).toList()
              : elements.sublist(2);
          expect(blocks[0].bytes, [
            0x81,
            0,
            0,
            0,
            ..._nal(_picture, width),
            if (keepRpu) ..._nal(_p81, width),
          ]);
          expect(blocks[1].id, 0xec);
          expect(blocks[1].bytes.every((b) => b == 0), isTrue);
          final pgs = MatroskaPgs()..selected = 3;
          pgs.range(0)!(out);
          expect(pgs.at(51)?.data, _pgs);
          expect(
            await _read(d, cluster, start: head.length, split: true),
            out.sublist(head.length, head.length + cluster.length),
          );
          expect(
            await _read(d, _index, start: head.length + cluster.length),
            _index,
          );
        }
        expect(d.next, isNull);
        d.select(DolbyVisionMode.original);
        expect(await _read(d, source), source);
      },
    );
  }

  test('Media3 can return from Cues to a known Cluster payload only', () async {
    final head = _header();
    final original = _cluster(rpu: _mel);
    final children = ebmlFields(Uint8List.fromList(original)).single.bytes;
    final body = [
      ..._element(0xbf, [1, 2, 3, 4]),
      ...children,
    ];
    final cluster = _element(0x1f43b675, body);
    final start = head.length + cluster.length - body.length;
    final dv = MatroskaDolbyVision();
    await _read(dv, head);
    dv.select(DolbyVisionMode.profile81);
    final converted = await _read(dv, [...head, ...cluster], split: true);
    await _read(dv, _index, start: head.length + cluster.length);
    final resumed = await _read(dv, body, start: start, split: true);
    expect(resumed, converted.sublist(start));
    expect(resumed.first, 0xec);
    await expectLater(_read(dv, body, start: start + 1), throwsFormatException);
    dv.select(DolbyVisionMode.hdr10);
    await expectLater(_read(dv, body, start: start), throwsFormatException);
  });

  test(
    'bad RPU only drops dynamic metadata, unsafe blocks disable retries',
    () async {
      final failed = <DolbyVisionMode>[];
      final d = MatroskaDolbyVision()..onInvalid = failed.add;
      await _read(d, _header());
      d.select(d.next!);
      final broken = Uint8List.fromList(_mel);
      broken[20] ^= 1;
      final cluster = _cluster(rpu: broken);
      for (final bytes in [cluster, _cluster(), cluster.sublist(0, 57)]) {
        await expectLater(
          _read(d, bytes, start: 1),
          throwsA(isA<DolbyVisionFormatException>()),
        );
      }
      expect(failed, [DolbyVisionMode.profile81]);
      d.select(d.next!);
      expect((await _read(d, cluster, start: 1)).length, cluster.length);
      expect(d.next, isNull);
      await expectLater(
        _read(d, _cluster(rpu: _mel, laced: true), start: 1),
        throwsFormatException,
      );
      expect(failed, [DolbyVisionMode.profile81, DolbyVisionMode.hdr10]);
      d.select(DolbyVisionMode.original);
      expect(d.next, isNull);
      expect(await _read(d, _header()), _header());
      expect(d.supported, isFalse);
    },
  );

  test(
    'cancelled or stale conversion never disables the new attempt',
    () async {
      final failed = <DolbyVisionMode>[];
      final d = MatroskaDolbyVision()..onInvalid = failed.add;
      await _read(d, _header());
      d.select(d.next!);
      final partial = _cluster(rpu: _mel).sublist(0, 55);
      await d
          .transform(Stream.value(partial), 1, cancelled: () => true)
          .drain<void>();
      final interrupted = StreamController<List<int>>();
      final errors = <Object>[];
      final stream = d.transform(interrupted.stream, 1).handleError(errors.add);
      final done = stream.drain<void>();
      interrupted
        ..add(partial)
        ..addError(const SocketException('Disconnected'));
      await interrupted.close();
      await done;
      expect(errors.single, isA<SocketException>());
      expect(failed, isEmpty);
      final controller = StreamController<List<int>>(sync: true);
      final old = d.transform(controller.stream, 1).toList();
      controller.add(partial);
      d.select(DolbyVisionMode.original);
      controller.add([0]);
      await controller.close();
      await old;
      expect(failed, isEmpty);
      expect(d.supported, isTrue);
    },
  );

  test('TV worker discovers Profile 7, forwards PGS, and applies mode before reload', () async {
    final data = [..._header(), ..._cluster(rpu: _mel), ..._index];
    final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => origin.close(force: true));
    origin.listen((req) async {
      req.response
        ..contentLength = data.length
        ..add(data);
      await req.response.close();
    });
    final base = 'http://127.0.0.1:${origin.port}';
    final api = MediaApi(Server.fromJson({'id': 'tv', 'address': base}));
    addTearDown(api.close);
    final dolby = MatroskaDolbyVision();
    final pgs = MatroskaPgs()..selected = 3;
    final relay = MediaRelay.local(api, Uri.parse('$base/media'), {
      'Container': 'mkv',
    }, dolbyVision: dolby);
    addTearDown(relay.close);
    final url = await relay.openForAndroidTv(captions: pgs);
    expect((await http.get(url)).bodyBytes, data);
    await relay.firstRead.future.timeout(const Duration(seconds: 3));
    expect(dolby.supported, isTrue);
    expect(pgs.supports(3), isTrue);
    expect(pgs.at(51)?.data, _pgs);
    for (final mode in [
      DolbyVisionMode.profile81,
      DolbyVisionMode.hdr10,
      DolbyVisionMode.original,
    ]) {
      dolby.select(mode);
      await relay.syncDolbyVision();
      expect((await http.get(url)).bodyBytes, await _read(dolby, data));
    }
  });

  test(
    'one original URL serves all modes and keeps the same range boundaries',
    () async {
      final head = _header(), cluster = _cluster(rpu: _mel);
      final data = [...head, ...cluster, ..._index];
      final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => origin.close(force: true));
      final requests = <String>[];
      origin.listen((request) async {
        final range = request.headers.value('range');
        requests.add('${request.method} ${request.uri} ${range ?? "full"}');
        final start = range == null
            ? 0
            : int.parse(range.substring(6).split('-').first);
        final response = request.response;
        if (range != null) {
          response.statusCode = 206;
          response.headers.set(
            'content-range',
            'bytes $start-${data.length - 1}/${data.length}',
          );
        }
        response.contentLength = data.length - start;
        if (request.method == 'GET') response.add(data.sublist(start));
        await response.close();
      });
      final base = 'http://127.0.0.1:${origin.port}';
      final api = MediaApi(Server.fromJson({'id': 'lab', 'address': base}));
      addTearDown(api.close);
      final d = MatroskaDolbyVision();
      final pgs = MatroskaPgs()..selected = 3;
      final relay = MediaRelay.local(
        api,
        Uri.parse('$base/test.mkv?Static=true'),
        {'Container': 'mkv'},
        dolbyVision: d,
        inspectRange: pgs.range,
      );
      addTearDown(relay.close);
      final local = await relay.open();
      expect((await http.get(local)).bodyBytes, data);
      expect(d.supported, isTrue);
      d.select(DolbyVisionMode.profile81);
      final p81 = await http.get(local);
      expect(p81.bodyBytes, await _read(d, data));
      expect(p81.contentLength, data.length);
      final seek = await http.get(
        local,
        headers: {'range': 'bytes=${head.length}-'},
      );
      expect(seek.statusCode, 206);
      expect(seek.bodyBytes, p81.bodyBytes.sublist(head.length));
      expect(pgs.at(51)?.data, _pgs);
      final bounded = await http.get(
        local,
        headers: {'range': 'bytes=${head.length}-${head.length + 99}'},
      );
      expect(bounded.statusCode, 206);
      expect(bounded.contentLength, 100);
      expect(
        bounded.headers['content-range'],
        'bytes ${head.length}-${head.length + 99}/${data.length}',
      );
      expect(bounded.bodyBytes, seek.bodyBytes.take(100));
      d.select(DolbyVisionMode.hdr10);
      expect((await http.get(local)).bodyBytes, await _read(d, data));
      d.select(DolbyVisionMode.original);
      expect((await http.get(local)).bodyBytes, data);
      expect(requests, [
        for (final r in [
          'full',
          'full',
          'bytes=${head.length}-',
          'bytes=${head.length}-',
          'full',
          'full',
        ])
          'GET /test.mkv?Static=true $r',
      ]);
      expect(relay.upstreamFailure, isNull);
    },
  );
}
