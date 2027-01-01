import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/player/tvos_dolby_subtitles.dart';
import 'package:media_kit/media_kit.dart';

void main() {
  const descriptions = [
    {
      'index': 4,
      'ordinal': 1,
      'codec': 'pgs',
      'language': 'zho',
      'default': true,
    },
    {'index': 7, 'ordinal': 3, 'codec': 'ass', 'language': 'eng'},
    {'index': 9, 'ordinal': 4, 'codec': 'srt', 'title': 'SubRip'},
    {'index': 12, 'ordinal': 5, 'codec': 'vtt'},
  ];
  late TvDolbySubtitles subs;
  setUp(() => subs = TvDolbySubtitles(descriptions));
  tearDown(() => subs.dispose());

  test(
    'gaps in MKV subtitle ordinals do not renumber preferences or reports',
    () {
      expect(subs.tracks.map((t) => t.id), ['1', '3', '4', '5']);
      expect(subs.preferred(null)?.id, '1');
      expect(subs.preferred(7)?.id, '3');
      expect(subs.preferred(-1), isNull);
      expect(subs.index('3'), 7);
      expect(subs.index('2'), isNull);
      expect(subs.tracks[2].title, 'SubRip');
      expect(subs.tracks.first.codec, 'pgs');
    },
  );

  test('PGS follows jumps, late packets, offsets and off without reviving an old cue', () {
    final bytes = Uint8List.fromList([0x16, 0, 0]);
    subs.select(subs.tracks.first);
    subs.position(const Duration(milliseconds: 650));
    subs.add([
      [4, 500, 500, bytes],
    ]);
    expect(subs.visible.value.bitmap?.startMs, 500);
    subs.delay(const Duration(milliseconds: 200));
    expect(subs.visible.value.bitmap, isNull);
    subs.position(const Duration(milliseconds: 700));
    expect(subs.visible.value.bitmap?.startMs, 500);
    subs.position(const Duration(milliseconds: 1200));
    expect(subs.visible.value.bitmap, isNull);
    subs.add([
      [4, 1500, 0, bytes],
    ]);
    subs.position(const Duration(seconds: 2));
    expect(subs.visible.value.bitmap?.startMs, 1500);
    subs.add([], seekMs: 3500);
    subs.position(const Duration(seconds: 4));
    expect(subs.visible.value.bitmap, isNull);
    subs.position(const Duration(milliseconds: 800));
    expect(subs.visible.value.bitmap?.startMs, 500);
    subs.select(SubtitleTrack.no());
    expect(subs.visible.value.bitmap, isNull);
  });

  test(
    'ASS removes packet fields and tags and preserves commas and line breaks',
    () {
      final bytes = utf8.encode(r'9,0,S,,0,0,0,,{\i1}One, two{\i0}\NNext');
      subs.select(subs.tracks[1]);
      subs.add([
        [7, 1000, 2000, bytes],
        [7, 1000, 2000, bytes],
      ]);
      subs.position(const Duration(milliseconds: 1200));
      expect(subs.visible.value.text, 'One, two\nNext');
      subs.add([
        [7, 2000, 200, utf8.encode('10,0,S,,0,0,0,,Top')],
      ]);
      subs.position(const Duration(milliseconds: 2100));
      expect(subs.visible.value.text, 'One, two\nNext\nTop');
      subs.position(const Duration(milliseconds: 2400));
      expect(subs.visible.value.text, 'One, two\nNext');
      subs.select(SubtitleTrack.uri('file:///tmp/synthetic.srt'));
      expect(subs.visible.value.text, isEmpty);
    },
  );

  test(
    'selecting an embedded subtitle while paused renders the current line',
    () {
      subs.add([
        [9, 100, 1000, utf8.encode('<i>First</i>')],
        [12, 100, 1000, utf8.encode('Second')],
        [7, 100, 1000, utf8.encode('malformed')],
        [12, 1000, -1, Uint8List(10)],
      ]);
      subs.position(const Duration(milliseconds: 400));
      subs.select(subs.tracks[2]);
      expect(subs.visible.value.text, 'First');
      subs.select(subs.tracks[3]);
      expect(subs.visible.value.text, 'Second');
      subs.select(subs.tracks[1]);
      expect(subs.visible.value.text, isEmpty);
      subs.dispose();
      subs.add([
        [4, 10, 60, Uint8List(2)],
      ]);
    },
  );

  test('ASS sidecars are parsed as text captions with their own timing', () {
    final ass = TvAssCaptionFile(
      '[Events]\nDialogue: 0,0:00:01.05,0:00:02.50,Default,,0,0,0,,Line, two',
    );
    expect(ass.captions.single.text, 'Line, two');
    expect(ass.captions.single.start.inMilliseconds, 1050);
    expect(ass.captions.single.end.inMilliseconds, 2500);
  });
}
