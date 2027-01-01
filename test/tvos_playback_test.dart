import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/tvos_playback.dart';

const _caps = {
  'hevcHardware': true,
  'dolbyVision': true,
  'hdr10': true,
  'hlg': true,
};
const _p7 = {
  'Codec': 'hevc',
  'Profile': 'Main 10',
  'DvProfile': 7,
  'DvLevel': 6,
  'VideoRangeType': 'DOVIWithEL',
  'BlPresentFlag': 1,
  'ElPresentFlag': 1,
  'DvBlSignalCompatibilityId': 6,
  'RealFrameRate': 23.976,
  'BitDepth': 10,
  'Level': 153,
  'Width': 3840,
  'Height': 2160,
};
Json _audio(int index, String codec, [String language = 'eng']) => {
  'Type': 'Audio',
  'Index': index,
  'Codec': codec,
  'Language': language,
  'Channels': codec == 'truehd' ? 8 : 6,
};
Json _source(String container, Json video, [List<Json>? audio]) => {
  'Id': 'version',
  'Container': container,
  'Bitrate': 71530000,
  'SupportsDirectPlay': true,
  'MediaStreams': [
    {'Type': 'Video', 'Index': 0, ...video},
    ...audio ?? [_audio(1, 'aac')],
    {'Type': 'Subtitle', 'Index': 9, 'Codec': 'pgssub'},
    {'Type': 'Subtitle', 'Index': 10, 'Codec': 'subrip'},
  ],
};

class _Fixture extends MediaApi {
  final Json source;
  String? transcodingUrl;
  final requests = <Json>[];
  final urls = <Uri>[];
  _Fixture(this.source, {String protocol = 'jellyfin'})
    : super(
        Server.fromJson({
          'id': 'synthetic',
          'address': 'https://server.invalid/proxy',
          'protocol': protocol,
          'token': 'synthetic-token',
          'userId': 'u',
          'deviceId': 'tv',
        }),
      );

  @override
  late final http.Client client = MockClient((request) async {
    final url = request.url;
    urls.add(url);
    if (url.path.endsWith('/PlaybackInfo')) {
      final body = object(jsonDecode(request.body));
      requests.add(body);
      final index = body['AudioStreamIndex'] ?? 1;
      final profile = object(body['DeviceProfile']);
      final codec =
          objects(profile['TranscodingProfiles']).firstOrNull?['VideoCodec'] ??
          'h264';
      final current = 'attempt-${requests.length}';
      final query =
          'SegmentContainer=mp4&VideoCodec=$codec&AudioCodec=aac&AllowVideoStreamCopy=false';
      return http.Response(
        jsonEncode({
          'PlaySessionId': current,
          'MediaSources': [
            {
              ...source,
              'DefaultAudioStreamIndex': index,
              'SupportsTranscoding': true,
              'TranscodingUrl':
                  transcodingUrl ??
                  '/Videos/item/master.m3u8?$query&AudioStreamIndex=$index&PlaySessionId=$current',
            },
          ],
        }),
        200,
      );
    }
    fail('unexpected request');
  });

  Future<TvPlaybackPlan> plan({
    Json? capabilities = _caps,
    bool hardware = true,
    bool known = true,
    int? audio,
    String? language,
    int? maxBitrate,
    RequestScope? scope,
    TvPlaybackStage stage = TvPlaybackStage.direct,
  }) => negotiateTvPlayback(
    api: this,
    itemId: 'item',
    scope: scope ?? RequestScope(),
    knownSource: known ? source : null,
    preferredAudioIndex: audio,
    preferredAudioLanguage: language,
    maxBitrate: maxBitrate,
    minimumStage: stage,
    capabilities: capabilities,
    preferHardware: hardware,
  );
}

void main() {
  const withDolbyHls = {..._caps, 'dolbyHls': true};
  for (final protocol in ['emby', 'jellyfin']) {
    for (final profile in [7, 8]) {
      test(
        '$protocol Profile $profile MKV keeps TrueHD and one static original',
        () async {
          final api = _Fixture(
            _source(
              'mkv',
              {
                ..._p7,
                'DvProfile': profile,
                'DvBlSignalCompatibilityId': profile == 7 ? 6 : 1,
                'ElPresentFlag': profile == 7 ? 1 : 0,
                'VideoRangeType': profile == 7 ? 'DOVIWithEL' : 'DOVIWithHDR10',
              },
              [_audio(1, 'truehd'), _audio(2, 'aac')],
            ),
            protocol: protocol,
          );
          final result = await api.plan(capabilities: withDolbyHls);
          expect(result.dolbyHls, isTrue);
          expect(result.stage, TvPlaybackStage.direct);
          expect(result.nextStage, TvPlaybackStage.local);
          expect(result.playMethod, 'DirectPlay');
          expect(result.audioIndex, 1);
          expect(result.requiresEncodingCleanup, isFalse);
          expect(result.uri.queryParameters['Static'], 'true');
          expect(api.requests.single['AudioStreamIndex'], 1);
          expect(api.requests.single['EnableTranscoding'], false);
          final changed = await api.plan(capabilities: withDolbyHls, audio: 2);
          expect(changed.audioIndex, 2);
          expect(changed.dolbyHls, isTrue);
          final retry = await api.plan(
            capabilities: withDolbyHls,
            stage: TvPlaybackStage.local,
            audio: 1,
          );
          expect(retry.dolbyHls, isFalse);
          expect(retry.stage, TvPlaybackStage.local);
          expect(retry.audioIndex, 1);
        },
      );
    }
  }
  test('Dolby probing accepts alternate server tags and only maps the selected audio', () async {
    for (final fields in [
      {'Codec': 'dvhe'},
      {'Codec': 'hevc', 'ExtendedVideoType': 'Dolby Vision'},
      {'Codec': 'hevc', 'VideoRange': 'Dolby Vision with HDR10'},
      {'Codec': 'hevc', 'DvProfile': '7.6'},
    ]) {
      final api = _Fixture(
        _source('matroska,webm', fields, [
          _audio(1, 'truehd'),
          {..._audio(2, 'aac'), 'IsExternal': true},
        ]),
      );
      final original = await api.plan(capabilities: withDolbyHls, audio: 1);
      expect(original.dolbyHls, isTrue);
      expect(original.audioIndex, 1);
      final external = await api.plan(capabilities: withDolbyHls, audio: 2);
      expect(external.dolbyHls, isFalse);
    }
  });
  test('tvOS Dolby HLS requires the output, matching original and hardware preference', () async {
    final api = _Fixture(_source('mkv', _p7));
    for (final flag in ['dolbyVision', 'hevcHardware', 'dolbyHls']) {
      final plan = await api.plan(capabilities: {...withDolbyHls, flag: false});
      expect(plan.dolbyHls, isFalse);
    }
    expect(
      (await api.plan(capabilities: withDolbyHls, hardware: false)).dolbyHls,
      isFalse,
    );
    expect(
      (await api.plan(
        capabilities: withDolbyHls,
        maxBitrate: 5000000,
      )).dolbyHls,
      isFalse,
    );
    for (final source in [
      _source('mp4', _p7),
      _source('mkv', {'Codec': 'hevc', 'VideoRangeType': 'HDR10'}),
      _source('mkv', {..._p7, 'DvProfile': 8, 'DvBlSignalCompatibilityId': 4}),
      _source('mkv', {..._p7, 'Rotation': 90}),
      _source('mkv', {..._p7, 'Width': 7680}),
      _source('mkv', _p7)..['LiveStreamId'] = 'live',
      _source('mkv', _p7)..['IsInfiniteStream'] = true,
      _source('mkv', _p7, [
        {..._audio(1, 'aac'), 'IsExternal': true},
      ]),
      _source('mkv', _p7)
        ..['MediaStreams'] = [
          {'Type': 'Video', ..._p7},
          {'Type': 'Video', ..._p7},
        ],
    ]) {
      final plan = await _Fixture(source).plan(capabilities: withDolbyHls);
      expect(plan.dolbyHls, isFalse);
    }
  });
  for (final (reason, path) in [
    (TvTranscodeRejection.playlist, 'stream.mp4'),
    (TvTranscodeRejection.audioSelection, 'a.m3u8?AudioStreamIndex=99'),
    (
      TvTranscodeRejection.subtitleBurnIn,
      'a.m3u8?SubtitleMethod=Encode&SubtitleStreamIndex=3',
    ),
    (TvTranscodeRejection.audioCodec, 'a.m3u8?AudioCodec=truehd'),
    (TvTranscodeRejection.videoCodec, 'a.m3u8?AudioCodec=aac&VideoCodec=av1'),
    (
      TvTranscodeRejection.segment,
      'a.m3u8?AudioCodec=aac&VideoCodec=h264&SegmentContainer=mkv',
    ),
    (
      TvTranscodeRejection.streamCopy,
      'a.m3u8?AudioCodec=aac&VideoCodec=h264&SegmentContainer=fmp4',
    ),
  ]) {
    test(
      'a rejected fixed-bitrate plan records ${reason.name} and releases the encoder',
      () async {
        final api = _Fixture(_source('mp4', {'Codec': 'h264'}))
          ..transcodingUrl = '/$path';
        addTearDown(api.close);
        final rejected = <TvTranscodeRejection>[];
        final discarded = <String>[];
        await expectLater(
          negotiateTvPlayback(
            api: api,
            itemId: 'item',
            scope: RequestScope(),
            maxBitrate: 5000000,
            preferredAudioIndex: 1,
            onTranscodeRejection: rejected.add,
            onDiscardEncoding: (id) async => discarded.add(id),
          ),
          throwsFormatException,
        );
        expect(rejected, [reason]);
        expect(discarded, ['attempt-1']);
      },
    );
  }

  for (final scenario in [
    (
      'mp4',
      {'Codec': 'h264', 'Level': 41, 'BitDepth': 8},
      TvPlaybackStage.direct,
    ),
    (
      'mp4',
      {'Codec': 'hevc', 'VideoRangeType': 'HDR10'},
      TvPlaybackStage.direct,
    ),
    ('mov', {'Codec': 'hevc', 'VideoRangeType': 'HLG'}, TvPlaybackStage.direct),
    ('m4v', {'Codec': 'hevc', 'DvProfile': 5}, TvPlaybackStage.direct),
    (
      'mp4',
      {'Codec': 'hevc', 'DvProfile': 8, 'DvBlSignalCompatibilityId': 1},
      TvPlaybackStage.direct,
    ),
    (
      'mkv',
      {'Codec': 'hevc', 'VideoRangeType': 'HDR10'},
      TvPlaybackStage.local,
    ),
    ('m2ts', {'Codec': 'h264'}, TvPlaybackStage.local),
    ('mkv', {'Codec': 'vc1'}, TvPlaybackStage.local),
    ('mp4', {'Codec': 'h264', 'BitDepth': 10}, TvPlaybackStage.local),
    ('mkv', {'Codec': 'hevc', 'Width': 7680}, TvPlaybackStage.local),
    (
      'mkv',
      {'Codec': 'hevc', 'DvProfile': 7, 'BlPresentFlag': 0},
      TvPlaybackStage.local,
    ),
  ]) {
    test(
      'matrix ${scenario.$1} ${scenario.$2} -> ${scenario.$3.name}',
      () async {
        final api = _Fixture(_source(scenario.$1, scenario.$2));
        final plan = await api.plan();
        expect(plan.stage, scenario.$3);
        expect(plan.requiresEncodingCleanup, false);
        expect(plan.uri.path, startsWith('/proxy/'));
      },
    );
  }

  for (final protocol in ['jellyfin', 'emby']) {
    test(
      '$protocol original ignores both dynamic URLs for every recovery stage',
      () async {
        final source = _source('mkv', _p7, [
          _audio(3, 'truehd'),
          _audio(8, 'ac3'),
        ])..['DirectStreamUrl'] = '/Videos/item/master.m3u8';
        final api = _Fixture(source, protocol: protocol);
        for (final stage in TvPlaybackStage.values) {
          final plan = await api.plan(stage: stage, audio: 3);
          expect(plan.stage, TvPlaybackStage.local);
          expect(plan.playMethod, 'DirectPlay');
          expect(plan.nextStage, isNull);
          expect(plan.audioIndex, 3);
          expect(plan.uri.queryParameters['Static'], 'true');
          expect(plan.uri.queryParameters['MediaSourceId'], 'version');
          expect(plan.uri.path, '/proxy/Videos/item/stream');
          final request = api.requests.last;
          expect(request['EnableTranscoding'], false);
          expect(request['EnableDirectStream'], false);
          expect(request['DeviceProfile']['TranscodingProfiles'], isEmpty);
          if (protocol == 'emby') {
            expect(api.urls.last.queryParameters['EnableTranscoding'], 'false');
          }
        }
        source['SupportsDirectPlay'] = false;
        await expectLater(api.plan(), throwsFormatException);
        expect(
          api.urls.every((url) => url.path.endsWith('/PlaybackInfo')),
          true,
        );
        await expectLater(api.plan(maxBitrate: 1234), throwsArgumentError);
      },
    );
  }

  test('proxy resolution preserves server-signed query escapes and duplicate HLS options', () {
    final api = _Fixture(_source('mp4', {'Codec': 'h264'}));
    const query = 'sig=a%2Fb&option=one&option=two&ApiKey=server-key';
    final media = api.resolveMedia('/Videos/item/master.m3u8?$query');
    expect(media.query, query);
    expect(media.path, '/proxy/Videos/item/master.m3u8');
    final authenticated = api.resolveMedia(
      '/Videos/item/master.m3u8?sig=a%2Fb&option=a&option=b',
    );
    expect(
      authenticated.query,
      'sig=a%2Fb&option=a&option=b&api_key=synthetic-token',
    );
  });

  test(
    'lightweight cached source discovers streams without forcing conversion',
    () async {
      final api = _Fixture(_source('mp4', {'Codec': 'h264'}));
      final plan = await negotiateTvPlayback(
        api: api,
        itemId: 'item',
        scope: RequestScope(),
        knownSource: {'Id': 'version'},
        capabilities: _caps,
      );
      expect(plan.stage, TvPlaybackStage.direct);
      expect(api.requests.single['MediaSourceId'], 'version');
    },
  );

  test('capability probe and user bitrate constrain the profile', () async {
    final api = _Fixture(
      _source('mp4', {'Codec': 'hevc', 'VideoRangeType': 'HDR10'}),
    );
    final plan = await api.plan(
      capabilities: {'hevcHardware': false},
      maxBitrate: 5000000,
    );
    expect(plan.stage, TvPlaybackStage.transcode);
    final request = api.requests.single;
    expect(request['MaxStreamingBitrate'], 5000000);
    expect(request['AllowVideoStreamCopy'], false);
    expect(
      objects(request['DeviceProfile']['TranscodingProfiles'])
          .single['VideoCodec'],
      'h264',
    );
  });
}
