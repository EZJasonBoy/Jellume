import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/presentation.dart';

void main() {
  test('source badges follow the default audio stream and source bitrate', () {
    final info = SourceSummary({
      'Bitrate': 58240000,
      'DefaultAudioStreamIndex': 2,
      'MediaStreams': [
        {
          'Type': 'Video',
          'Width': 3840,
          'Height': 1600,
          'VideoRangeType': 'DOVIWithHDR10',
          'BitRate': 50000000,
        },
        {'Type': 'Audio', 'Index': 1, 'Codec': 'aac', 'IsDefault': true},
        {
          'Type': 'Audio',
          'Index': 2,
          'Codec': 'truehd',
          'DisplayTitle': 'English - Dolby Atmos',
        },
      ],
    });
    expect(info.quality, '4K');
    expect(info.range, 'Dolby Vision');
    expect(info.audio, 'Dolby Atmos');
    expect(info.bitrate, '58.24 Mbps');
  });
  test('only explicit SDR and Atmos metadata produces those labels', () {
    expect(SourceSummary({}).range, isEmpty);
    final info = SourceSummary(
      {},
      fallback: {
        'MediaStreams': [
          {
            'Type': 'Video',
            'Height': 1080,
            'VideoRange': 'SDR',
            'BitRate': 4950000,
          },
          {'Type': 'Audio', 'Codec': 'eac3'},
        ],
      },
    );
    expect(info.range, 'SDR');
    expect(info.quality, '1080p');
    expect(info.bitrate, '4.95 Mbps');
    expect(info.audio, 'Dolby Digital Plus');
  });
}
