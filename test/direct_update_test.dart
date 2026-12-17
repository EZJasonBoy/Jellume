import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jellume/core/direct_update.dart';

void main() {
  const tag = 'direct-v1.24.1+137-g123456789abc';
  const name = 'Jellume-1.24.1-direct-arm64.apk';
  const abis = ['arm64-v8a', 'armeabi-v7a'];
  final data = {
    'tag_name': tag,
    'body': '## Changes\n* Fix https://github.com/eater-altria/Jellume/pull/42\n\n**Full Changelog**: https://github.com/eater-altria/Jellume/compare/a...b',
    'draft': false,
    'prerelease': false,
    'assets': [
      for (final arch in ['arm64', 'armv7'])
        for (final suffix in ['', '.sha256'])
          {'name': 'Jellume-1.24.1-direct-$arch.apk$suffix', 'size': 3},
    ],
  };
  test('uses Direct build number and exact ABI assets', () {
    expect(DirectRelease.parse(data, 136, abis)!.notes, 'Changes\n• Fix #42');
    expect(DirectRelease.parse(data, 137, abis), isNull);
    expect(DirectRelease.parse(data, 138, abis), isNull);
    expect(DirectRelease.parse(data, 136, abis)!.apk.pathSegments.last, name);
    expect(
      DirectRelease.parse(data, 136, ['armeabi-v7a'])!.apk.pathSegments.last,
      contains('armv7'),
    );
    expect(
      () => DirectRelease.parse(data, 136, ['x86']),
      throwsUnsupportedError,
    );
    for (final bad in [
      {'tag_name': 'v2.0.0'},
      {'draft': true},
      {'prerelease': true},
      {'assets': []},
    ]) {
      expect(
        () => DirectRelease.parse({...data, ...bad}, 136, abis),
        throwsA(anything),
      );
    }
  });

  for (final mode in [
    'success',
    'checksum',
    'cancel',
    'truncated',
    'rate limit',
  ]) {
    test('Direct download $mode', () async {
      final dir = await Directory.systemTemp.createTemp();
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/update.apk');
      final update = DirectUpdate(
        client: MockClient((request) async {
          expect(request.headers.containsKey('Authorization'), isFalse);
          if (request.url.host == 'api.github.com') {
            expect(
              request.url.path,
              '/repos/eater-altria/Jellume/releases/latest',
            );
            return http.Response(
              jsonEncode(data),
              mode == 'rate limit' ? 403 : 200,
            );
          }
          expect(request.url.host, 'github.com');
          expect(request.url.pathSegments[4], tag);
          if (request.url.path.endsWith('.sha256')) {
            return http.Response(
              '${sha256.convert(utf8.encode(mode == 'checksum' ? 'bad' : 'apk'))}  $name\n',
              200,
            );
          }
          return http.Response(mode == 'truncated' ? 'ap' : 'apk', 200);
        }),
      );
      addTearDown(update.close);
      final latest = update.latest(136, abis);
      if (mode == 'rate limit') {
        await expectLater(latest, throwsA(isA<HttpException>()));
        return;
      }
      final result = update.download((await latest)!, file, (value) {
        if (mode == 'cancel') update.close();
      });
      if (mode == 'success') {
        await result;
        expect(await file.readAsString(), 'apk');
      } else {
        await expectLater(result, throwsFormatException);
        expect(await file.exists(), isFalse);
      }
    });
  }
}
