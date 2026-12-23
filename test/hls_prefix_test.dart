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
