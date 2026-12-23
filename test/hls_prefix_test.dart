import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/player/hls_routes.dart';

void main() {
  Stream<List<int>> splitBytes(String text) =>
      Stream.fromIterable(utf8.encode(text).map((byte) => [byte]));

  for (final (name, prolog) in [
    (
      'mixed prolog',
      '<?xml version="1.0"?>\n<!-- first\nsecond -->\n<?viewer a?b?> ',
    ),
    ('comments', '<!-- leading comment --> \n<!-- another -->'),
    ('processing instruction', '<?viewer a?b?>\n'),
    ('BOM and spaces', '\ufeff${' ' * 13}<!-- comment -->'),
    ('a comment ending at byte 507', '<!--${'x' * 500}-->'),
  ]) {
    test('DASH root after $name is rejected across byte boundaries', () async {
      await expectLater(
        rejectNestedPlaylist(splitBytes('$prolog<MPD xmlns="urn:test"/>')),
        emitsError(isA<FormatException>()),
      );
    });
  }

  test(
    'a signature split at the initial probe limit is still checked',
    () async {
      for (final text in ['#EXTM3U', '<MPD/>', '<!-- comment --><MPD/>']) {
        await expectLater(
          rejectNestedPlaylist(splitBytes('${' ' * 14}$text')),
          emitsError(isA<FormatException>()),
        );
      }
    },
  );

  test('only the XML root is checked and TTML bytes are preserved', () async {
    final text =
        '<?xml version="1.0"?>\n<!-- <MPD/> --><?viewer <MPD/>?>'
        '<tt><body>${'字幕' * 128}</body></tt>';
    final bytes = utf8.encode(text);
    final output = rejectNestedPlaylist(Stream.value(bytes))
        .expand((part) => part);
    expect(await output.toList(), bytes);
  });

  test('short ranges ending in partial or similar names pass intact', () async {
    for (final text in ['#EXT', '<MPD', '<MPData/>', '<?p?><tt/>']) {
      expect(
        await rejectNestedPlaylist(splitBytes(text)).single,
        text.codeUnits,
      );
    }
  });

  for (final (name, text, allowed) in [
    ('HLS', '\ufeff \u2003#EXTM3U\nfile.ts', false),
    ('DASH', '<?xml version="1.0"?>\n<!-- 字幕 -->\u2003<MPD/>', false),
    (
      'TTML',
      '<?xml version="1.0"?>\n<!-- 字幕 <MPD/> --><?p <MPD/>?><tt/>',
      true,
    ),
  ]) {
    test('$name detection is independent of the short-read position', () async {
      final bytes = utf8.encode(text);
      for (var split = 1; split < bytes.length; split++) {
        final probe = PlaylistProbe();
        final output = <int>[];
        Future<void> read(int start, int end) => probe
            .check(
              Stream.value(bytes.sublist(start, end)),
              expectedBytes: bytes.length - start,
            )
            .forEach(output.addAll);
        final result = read(0, split).then((_) => read(split, bytes.length));
        if (allowed) {
          await result;
          expect(output, bytes, reason: 'split at $split');
        } else {
          await expectLater(
            result,
            throwsFormatException,
            reason: 'split at $split',
          );
          expect(output, isEmpty, reason: 'split at $split');
        }
      }
    });
  }

  test(
    'a new prefix retains its own probe at the previous 512-byte limit',
    () async {
      final probe = PlaylistProbe();
      final comment = '<!--${'x' * 506}'.codeUnits;
      final first = probe.check(Stream.value(comment), expectedBytes: 517);
      expect(await first.toList(), isEmpty);
      final second = probe.check(
        Stream.value('#EXT'.codeUnits),
        expectedBytes: 7,
      );
      expect(await second.single, comment);
      expect(probe.pending, 4);
      await expectLater(
        probe.check(Stream.value('M3U'.codeUnits), expectedBytes: 3),
        emitsError(isA<FormatException>()),
      );
    },
  );

  for (final (name, text) in [
    ('media', '0123456789abcdef'),
    ('a known TTML root', '<?p?><tt>1234567'),
    ('XML', '<!--${'a' * 508}'),
  ]) {
    test(
      '$name starts streaming at the probe limit and cancels promptly',
      () async {
        final source = StreamController<List<int>>();
        addTearDown(source.close);
        final first = rejectNestedPlaylist(source.stream).first;
        source.add(text.codeUnits);
        expect(await first.timeout(const Duration(seconds: 1)), text.codeUnits);
        expect(source.hasListener, isFalse);
      },
    );
  }
}
