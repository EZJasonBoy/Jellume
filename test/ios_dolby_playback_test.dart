import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/ios_dolby_playback.dart';
import 'package:jellume/core/models.dart';

const _device = {'hevcHardware': true, 'dolbyVision': true, 'dolbyHls': true};
const _truehd = {
  'Index': 3,
  'Type': 'Audio',
  'Codec': 'truehd',
  'Language': 'jpn',
};
const _aac = {'Index': 8, 'Type': 'Audio', 'Codec': 'aac', 'Language': 'eng'};

Json _source({
  String container = 'mkv',
  Json video = const {'DvProfile': 7, 'DvBlSignalCompatibilityId': 6},
  List<Json> tracks = const [_truehd, _aac],
}) => {
  'Container': container,
  'DefaultAudioStreamIndex': 3,
  'MediaStreams': [
    {'Type': 'Video', 'Index': 0, 'Codec': 'hevc', ...video},
    ...tracks,
  ],
};

IosDolbyPlan? _select(
  Json source, {
  String? audio,
  String? language,
  int? preferred,
}) => IosDolbyPlan.select(
  source,
  _device,
  hardware: true,
  transcode: false,
  audioId: audio,
  preferredIndex: preferred,
  language: language,
);

void main() {
  test('MKV keeps stream indices and mobile IDs including the default TrueHD track', () {
    final source = _source();
    final first = _select(source)!;
    expect(first.hls, isTrue);
    expect(first.audioId, '1');
    expect(first.audioIndex, 3);
    expect(_select(source, audio: '2', preferred: 3)!.audioIndex, 8);
    expect(_select(source, preferred: 8)!.audioId, '2');
    expect(_select(source, language: 'en')!.audioIndex, 8);
    expect(_select(source, audio: 'no'), isNull);
    expect(_select(_source(tracks: const []))!.audioId, 'no');
  });

  test('only positive device capability and an original with hardware enabled qualify', () {
    for (final caps in <Json?>[
      null,
      {},
      for (final key in _device.keys) {..._device, key: false},
    ]) {
      expect(
        IosDolbyPlan.select(_source(), caps, hardware: true, transcode: false),
        isNull,
      );
    }
    expect(
      IosDolbyPlan.select(
        _source(),
        _device,
        hardware: false,
        transcode: false,
      ),
      isNull,
    );
    expect(
      IosDolbyPlan.select(_source(), _device, hardware: true, transcode: true),
      isNull,
    );
  });

  test(
    'server labels authorize an MKV probe, including Emby with no profile',
    () {
      for (final video in <Json>[
        {'DvProfile': '8.1', 'DvBlSignalCompatibilityId': 1},
        {'VideoRangeType': 'DOVIWithHDR10'},
        {'ExtendedVideoType': 'Dolby Vision'},
        {'Codec': 'dvh1'},
      ]) {
        expect(
          _select(_source(container: 'Matroska', video: video))?.hls,
          isTrue,
        );
      }
      for (final video in <Json>[
        {},
        {'VideoRangeType': 'HDR10'},
        {'DvProfile': 5},
        {'DvProfile': 8, 'DvBlSignalCompatibilityId': 4},
        {'DvProfile': 7, 'DvBlSignalCompatibilityId': 1},
        {'DvProfile': 7, 'IsExternal': true},
        {'DvProfile': 7, 'Codec': 'h264'},
        {'DvProfile': 7, 'Rotation': 90},
        {'DvProfile': 7, 'BitDepth': 12},
        {'DvProfile': 7, 'RealFrameRate': 120},
        {'DvProfile': 7, 'Width': 7680},
      ]) {
        expect(_select(_source(video: video)), isNull, reason: '$video');
      }
    },
  );

  test(
    'ambiguous, external or live inputs and invalid audio metadata stay on mpv',
    () {
      for (final media in [
        {..._source(), 'LiveStreamId': 'live'},
        {..._source(), 'IsInfiniteStream': true},
        _source(container: 'ts'),
        _source(tracks: const [_aac, _aac]),
        _source(
          tracks: const [
            {'Type': 'Video', 'Index': 7},
          ],
        ),
        _source(
          tracks: const [
            {'Type': 'Audio', 'Codec': 'truehd'},
          ],
        ),
        _source(
          tracks: const [
            {..._truehd, 'IsExternal': true},
          ],
        ),
      ]) {
        expect(_select(media), isNull);
      }
    },
  );

  test(
    'native MP4 direct mode does not silently drop audio or subtitle choices',
    () {
      IosDolbyPlan? mp4(Json video, [List<Json> tracks = const [_aac]]) =>
          _select(_source(container: 'mp4', video: video, tracks: tracks));
      for (final video in <Json>[
        {'DvProfile': 5},
        {'DvProfile': 8, 'DvBlSignalCompatibilityId': 1},
        {'DvProfile': 8, 'DvBlSignalCompatibilityId': 4},
      ]) {
        expect(mp4(video)?.hls, false);
        expect(mp4(video, [_truehd]), isNull);
        expect(mp4(video, [_aac, _truehd]), isNull);
        expect(
          mp4(video, [
            _aac,
            {'Type': 'Subtitle'},
          ]),
          isNull,
        );
        expect(
          mp4(video, [
            _aac,
            {'Type': 'Subtitle', 'IsExternal': true},
          ])?.hls,
          false,
        );
      }
      expect(mp4({'DvProfile': 7}), isNull);
      expect(mp4({'DvProfile': 8, 'ElPresentFlag': 1}), isNull);
      expect(mp4({'VideoRangeType': 'HDR10'}), isNull);
    },
  );
}
