import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/core/subtitles.dart';
import 'package:jellume/player/external_player.dart';

Json sourceWithVideo(Map<String, dynamic> video) => {
  'Id': 'source-1',
  'MediaStreams': [
    {'Type': 'Audio', 'Codec': 'truehd'},
    {'Type': 'Video', 'Codec': 'hevc', ...video},
  ],
};

void main() {
  group('isDolbyVisionSource', () {
    test('detects DOVI range types on the selected source', () {
      for (final range in ['DOVI', 'DOVIWithHDR10', 'DOVIWithHLG']) {
        expect(
          isDolbyVisionSource(sourceWithVideo({'VideoRangeType': range})),
          isTrue,
          reason: range,
        );
      }
    });

    test('detects a reported DV profile without a range type', () {
      expect(isDolbyVisionSource(sourceWithVideo({'DvProfile': 7})), isTrue);
      expect(isDolbyVisionSource(sourceWithVideo({'DvProfile': '8'})), isTrue);
    });

    test('HDR10, SDR and unknown metadata stay in the built-in player', () {
      for (final video in [
        {'VideoRangeType': 'HDR10'},
        {'VideoRangeType': 'HDR10Plus'},
        {'VideoRangeType': 'SDR', 'VideoRange': 'SDR'},
        <String, dynamic>{},
        {'DvProfile': 0},
      ]) {
        expect(isDolbyVisionSource(sourceWithVideo(video)), isFalse);
      }
      expect(isDolbyVisionSource({'Id': 'x'}), isFalse);
      expect(
        isDolbyVisionSource({
          ...sourceWithVideo({'VideoRangeType': 'DOVI'}),
          'IsInfiniteStream': true,
        }),
        isFalse,
      );
    });

    test('external video streams do not trigger external playback', () {
      expect(
        isDolbyVisionSource({
          'MediaStreams': [
            {'Type': 'Video', 'IsExternal': true, 'VideoRangeType': 'DOVI'},
          ],
        }),
        isFalse,
      );
    });
  });

  group('ticks conversion', () {
    test('converts Emby ticks to integer milliseconds and back', () {
      expect(ticksToExternalMs(0), 0);
      expect(ticksToExternalMs(-5), 0);
      expect(ticksToExternalMs(10000), 1);
      expect(ticksToExternalMs(3600 * 10000000), 3600000);
      expect(externalMsToTicks(3600000), 3600 * 10000000);
      expect(externalMsToTicks(0), 0);
      expect(externalMsToTicks(-1), 0);
    });

    test('clamps to the Android int extra range', () {
      expect(ticksToExternalMs(1 << 62), 0x7fffffff);
    });
  });

  group('credential handling', () {
    test('strips api_key but keeps playback parameters', () {
      final uri = stripCredentialQuery(
        Uri.parse(
          'https://example.invalid/emby/Videos/1/stream'
          '?Static=true&MediaSourceId=abc&api_key=secret&PlaySessionId=s1',
        ),
      );
      expect(uri.queryParameters, {
        'Static': 'true',
        'MediaSourceId': 'abc',
        'PlaySessionId': 's1',
      });
      expect(uri.toString(), isNot(contains('secret')));
    });

    test('header lines drop the API content type and unsafe values', () {
      expect(
        externalHeaderLines({
          'User-Agent': 'Jellume',
          'X-Emby-Token': 'token-value',
          'Content-Type': 'application/json',
          'Bad': 'a\r\nInjected: 1',
          'Empty': '',
        }),
        ['User-Agent: Jellume', 'X-Emby-Token: token-value'],
      );
    });
  });

  group('externalSubtitles', () {
    ServerSubtitle subtitle(
      String name,
      String language,
      String path, {
      bool external = true,
      int? index,
    }) => ServerSubtitle(
      index: index,
      isExternal: external,
      title: name,
      language: language,
      uri: Uri.parse('https://example.invalid$path?api_key=secret'),
    );

    test('passes external text subtitles and enables the preferred one', () {
      final result = externalSubtitles([
        subtitle('English', 'eng', '/subs/1/Stream.srt', index: 3),
        subtitle('简体中文', 'chi', '/subs/2/Stream.ass', index: 4),
        subtitle('PGS', 'chi', '/subs/3/Stream.sup', index: 5),
        subtitle(
          'Embedded',
          'chi',
          '/subs/4/Stream.srt',
          external: false,
          index: 6,
        ),
      ], preferredLanguage: 'zh-Hans');
      expect(result.map((s) => s.name), ['English', '简体中文']);
      expect(result.map((s) => s.enabled), [false, true]);
      expect(result.last.streamIndex, 4);
      expect(result.first.uri.toString(), isNot(contains('secret')));
    });

    test('subtitles off enables none', () {
      final result = externalSubtitles([
        subtitle('English', 'eng', '/subs/1/Stream.vtt'),
      ], preferredLanguage: 'off');
      expect(result.single.enabled, isFalse);
    });
  });

  group('ExternalPlaybackResult', () {
    test('parses returned position, duration and end reason', () {
      final result = ExternalPlaybackResult.fromChannel({
        'position': 600000,
        'duration': 3600000,
        'endBy': 'user',
      });
      expect(result.position, const Duration(minutes: 10));
      expect(result.duration, const Duration(hours: 1));
      expect(result.completed, isFalse);
    });

    test('completion and near-end count as watched', () {
      expect(
        ExternalPlaybackResult.fromChannel({
          'position': 3600000,
          'duration': 3600000,
          'endBy': 'playback_completion',
        }).completed,
        isTrue,
      );
      expect(
        ExternalPlaybackResult.fromChannel({
          'position': 3595000,
          'duration': 3600000,
          'endBy': 'user',
        }).completed,
        isTrue,
      );
    });

    test('missing position stays null so progress is not cleared', () {
      final result = ExternalPlaybackResult.fromChannel({
        'position': null,
        'duration': null,
        'endBy': null,
      });
      expect(result.position, isNull);
      expect(result.completed, isFalse);
      expect(ExternalPlaybackResult.fromChannel(null).position, isNull);
    });
  });

  group('launchExternalPlayer', () {
    TestWidgetsFlutterBinding.ensureInitialized();

    test('assembles the channel request without credentials in the URL', () async {
      Map<Object?, Object?>? captured;
      const channel = MethodChannel('test/external_player');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            captured = call.arguments as Map<Object?, Object?>;
            return {'position': 123000, 'duration': 3600000, 'endBy': 'user'};
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );

      final result = await launchExternalPlayer(
        uri: Uri.parse(
          'https://example.invalid/Videos/1/stream?Static=true&api_key=secret',
        ),
        title: 'Movie',
        resume: const Duration(minutes: 2),
        headers: {'User-Agent': 'Jellume', 'X-Emby-Token': 'token-value'},
        subtitles: [
          ExternalSubtitle(
            uri: Uri.parse('https://example.invalid/subs/1.srt'),
            name: '简体中文',
            enabled: true,
            streamIndex: 4,
          ),
        ],
        channel: channel,
      );

      expect(result.position, const Duration(seconds: 123));
      expect(captured?['url'], isNot(contains('secret')));
      expect(captured?['title'], 'Movie');
      expect(captured?['positionMs'], 120000);
      expect(captured?['headers'], [
        'User-Agent: Jellume',
        'X-Emby-Token: token-value',
      ]);
      final subtitles = captured?['subtitles'] as List<Object?>;
      expect(subtitles.single, {
        'url': 'https://example.invalid/subs/1.srt',
        'name': '简体中文',
        'enabled': true,
      });
    });

    test('no player maps to ExternalPlayerUnavailable', () async {
      const channel = MethodChannel('test/external_player_missing');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            throw PlatformException(code: 'no_player');
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      await expectLater(
        launchExternalPlayer(
          uri: Uri.parse('https://example.invalid/Videos/1/stream'),
          title: 'Movie',
          resume: Duration.zero,
          headers: const {},
          channel: channel,
        ),
        throwsA(isA<ExternalPlayerUnavailable>()),
      );
    });
  });

  test('external player setting defaults off and is not synced', () {
    expect(AppState.defaults[externalPlayerSetting], isFalse);
    expect(defaultAppSettings.containsKey(externalPlayerSetting), isFalse);
  });
}
