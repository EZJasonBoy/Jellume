import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/player/subtitle_sync/rewriter.dart';

void main() {
  test(
    'preserves SRT BOM, separators, coordinates, markup and mixed newlines',
    () {
      const source =
          '\ufeff27\r\n  00:00:01,125\t-->  00:00:02.400 X1:20\r\n'
          '<i>一</i>\n00:00:02,000 --> 00:00:03,000\r\n\r\n'
          '00:59:59,600 --> 01:00:01,000\rend';
      expect(
        rewriteSubtitle(source, (t) => t + 500),
        '\ufeff27\r\n  00:00:01,625\t-->  00:00:02.900 X1:20\r\n'
        '<i>一</i>\n00:00:02,000 --> 00:00:03,000\r\n\r\n'
        '01:00:00,100 --> 01:00:01,500\rend',
      );
    },
  );

  test('drops invisible and reversed cues and clips a crossing at zero', () {
    const source =
        '1\n00:00:00,000 --> 00:00:00,500\nA\n\n'
        '2\n00:00:01,000 --> 00:00:03,000\nB\n\n'
        '3\n00:00:04,000 --> 00:00:06,000\nC';
    expect(
      rewriteSubtitle(source, (t) => t < 5000 ? t - 1500 : t - 4000).trim(),
      '2\n00:00:00,000 --> 00:00:01,500\nB',
    );
  });

  test('maps VTT inline clocks across segments and preserves metadata', () {
    const prefix =
        '\ufeffWEBVTT annotation\nKind: captions\n\n'
        'STYLE\n::cue { color: red }\n\nREGION\nid:r\n\n'
        'NOTE info\n00:01.000 --> 00:02.000\n\nid-1\n';
    const source =
        '00:01.000 --> 00:04.000 align:start region:r\n'
        '<v Joe>Hi <00:01.500><b>A</b>\n<00:03.500>B';
    expect(
      rewriteSubtitle(prefix + source, (t) => t < 2000 ? t + 100 : t + 3600000),
      '${prefix}00:01.100 --> 01:00:04.000 align:start region:r\n'
      '<v Joe>Hi <00:01.600><b>A</b>\n<01:00:03.500>B',
    );
  });

  test('keeps VTT markers strictly ordered and inside the cue', () {
    expect(
      rewriteSubtitle(
        'WEBVTT\n\n00:01.000 --> 00:05.000\n'
        '<00:01.200>A<00:03.000>B<00:03.100>C<00:04.000>D',
        (t) => t < 3100 ? t - 2000 : t - 2600,
      ),
      'WEBVTT\n\n00:00.000 --> 00:02.400\nA<00:01.000>BC<00:01.400>D',
    );
  });

  test('honors SSA field order and only rewrites events', () {
    const header =
        '[Script Info]\r\nTitle: a,b\r\n[Events]\r\n'
        'Format: Marked, End, Start, Style, Text\r\n';
    const footer = '\r\n[Fonts]\r\nDialogue: unrelated';
    expect(
      rewriteSubtitle(
        '${header}Dialogue: Marked=0,0:00:02.99, 0:00:01.02 ,Body,'
        '{\\i1}x,y\\Nz$footer',
        (t) => t + 16,
      ),
      '${header}Dialogue: Marked=0,0:00:03.01, 0:00:01.04 ,Body,'
      '{\\i1}x,y\\Nz$footer',
    );
  });

  const header = '[Events]\nFormat: Start, End, Text\nDialogue: ';
  test('sub-centisecond shifts preserve relative ASS timings', () {
    const effects = r'{\fad(100,200)\t(50,600,\fs25)\k10}A{\k15}B';
    const source = '${header}0:00:01.00,0:00:03.00,$effects';
    expect(rewriteSubtitle(source, (t) => t + 4), source);
  });

  test('maps ASS relative effect boundaries, including fade-out from end', () {
    const source =
        r'{\move(0,1,2,3, 500,1500)\fad(500,500)\t(500,1500,1.2,\fs30)}'
        r'{\fade(255,0,255,0,500,1500,2000)\t(2,\blur2)\move(0,1,2,3)}a,b';
    expect(
      rewriteSubtitle(
        '${header}0:00:01.00,0:00:03.00,$source',
        (t) => t < 2000 ? t + 100 : 2100 + (t - 2000) * 2,
      ),
      '${header}0:00:01.10,0:00:04.10,'
      r'{\move(0,1,2,3, 500,2000)\fad(500,1000)\t(500,2000,1.2,\fs30)}'
      r'{\fade(255,0,255,0,500,2000,3000)\t(2,\blur2)\move(0,1,2,3)}a,b',
    );
  });

  test('clips ASS karaoke syllables and respects absolute kt offsets', () {
    expect(
      rewriteSubtitle(
        '${header}0:00:01.00,0:00:03.00,'
        r'{\k20}a{\K40}b{\kf50}c{\kt150\ko20}d \k50',
        (t) => t * 2 - 3000,
      ),
      '${header}0:00:00.00,0:00:03.00,'
      r'{\k0}a{\K20}b{\kf100}c{\kt200\ko40}d \k50',
    );
  });

  test('uses cumulative centisecond rounding with default ASS fields', () {
    expect(
      rewriteSubtitle(
        '[Events]\nDialogue: 0,0:00:00.00,0:00:01.00,Default,,0,0,0,,'
        r'{\k1}a{\k1}b{\k1}c',
        (t) => t * 3 ~/ 2,
      ),
      '[Events]\nDialogue: 0,0:00:00.00,0:00:01.50,Default,,0,0,0,,'
      r'{\k2}a{\k1}b{\k2}c',
    );
  });

  test('rejects unsupported, malformed and entirely clipped files', () {
    for (final source in [
      '',
      '<tt>text</tt>',
      'WEBVTT\n\nNOTE comment',
      '00:60:00,000 --> 00:61:00,000\ntext',
      '00:00:01,000 --> 00:00:02,000\ntext\n\n2\nbad --> timing\nbad',
      '[Events]\nFormat: Text,Start,End\nDialogue: x,0:00:00.00,0:00:01.00',
      '${header}0:00:01.00,bad,x',
    ]) {
      expect(() => rewriteSubtitle(source, (t) => t), throwsFormatException);
    }
    expect(
      () =>
          rewriteSubtitle('00:00:00,000 --> 00:00:01,000\nx', (t) => t - 2000),
      throwsFormatException,
    );
  });
}
