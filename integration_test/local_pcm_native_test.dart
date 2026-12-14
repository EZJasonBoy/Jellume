import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/subtitle_audio.dart';
import 'package:jellume/player/media_relay.dart';
import 'package:jellume/player/subtitle_sync/local_pcm.dart';
import 'package:jellume/player/subtitle_sync/audio_reference.dart';
import 'package:jellume/player/subtitle_sync/engine.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('local PCM from static MP4 and MKV', (tester) async {
    const port = int.fromEnvironment(
      'JELLUME_FIXTURE_PORT',
      defaultValue: 5277,
    );
    final api = MediaApi(
      const Server(
        id: 'sync',
        name: 'Synthetic',
        address: 'http://127.0.0.1:$port/proxy',
        protocol: 'jellyfin',
        userId: 'u',
        userName: 'test',
        token: 'fixture',
        deviceId: 'test',
      ),
    );
    for (final ext in ['mp4', 'mkv']) {
      final id = ext == 'mkv' ? 'subtitle-test' : 'movie-0';
      final relay = MediaRelay.sampling(
        api,
        api.staticAudioSource(id, 'source-$id'),
        {'Container': ext},
      );
      try {
        final uri = await relay.open();
        final data = await decodePcm(uri, 16500, 12);
        expect(data.length, 192000);
        final pcm = Int16List.view(
          data.buffer,
          data.offsetInBytes,
          data.length ~/ 2,
        );
        var crossings = 0;
        for (var i = 1; i < pcm.length; i++) {
          if (pcm[i - 1] < 0 && pcm[i] >= 0) crossings++;
        }
        expect(crossings / 12, closeTo(440, 4));
      } finally {
        relay.close();
      }
    }
    final reference = await sampleReference(
      api,
      RequestScope(),
      'sync-audio',
      {
        'Id': 'source-sync-audio',
        'Protocol': 'File',
        'Container': 'mp4',
        'RunTimeTicks': 1200000000,
        'MediaStreams': [
          {'Index': 1, 'Type': 'Audio'},
        ],
      },
      '1',
      () => true,
    );
    expect(reference.length, greaterThan(32));
    final delayed = <(int, int)>[];
    for (var i = 0; i < 60; i++) {
      final start = i * 2000 + 100 + (i * i * 73 % 700) + 2400;
      delayed.add((start, start + 440 + (i * 137 % 620)));
    }
    final result = alignSubtitles(reference, delayed, sparseReference: true);
    expect(result?.offsetMs, closeTo(-2400, 100));
  });
}
