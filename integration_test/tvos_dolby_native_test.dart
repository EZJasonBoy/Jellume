import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/player/apple_tv_player.dart';
import 'package:jellume/player/media_relay.dart';
import 'package:jellume/player/pgs_bitmap.dart';
import 'package:jellume/player/tvos_dolby_hls.dart';
import 'package:media_kit/media_kit.dart' show Media, PlayerConfiguration;

/// Parses and packages the real sample on an SDR simulator. Decoding and
/// application of the RPUs still require a Dolby Vision TV and HDMI link.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const port = int.fromEnvironment('JELLUME_FIXTURE_PORT', defaultValue: 5279);
  const base = 'http://127.0.0.1:$port';
  if (const bool.fromEnvironment('JELLUME_DV_STEP_SAMPLES')) {
    for (final (name, profile) in [
      ('02-DV81-Steady', 8),
      ('03-DV81-Step4s', 8),
      ('04-DV7-MEL-Step4s', 7),
      ('06-DV7-MEL-L2-Step4s-TrueHD-Subs', 7),
    ]) {
      test(
        '4K MKV on Apple platforms preserves the RPU pattern for $name',
        () async {
          final api = MediaApi(
            Server.fromJson({'address': base, 'id': 'fixture'}),
          );
          addTearDown(api.close);
          final relay = MediaRelay.local(
            api,
            Uri.parse('$base/fixture/dv/$name.mkv'),
            {'Container': 'mkv'},
          );
          addTearDown(relay.close);
          final hls = TvDolbyHls(aac: false);
          addTearDown(hls.close);
          final master = await hls.open(
            await relay.open(),
            audioIndex: 1,
            bitrate: 0,
            scope: RequestScope(),
          );
          final plan = hls.manifest!;
          expect(plan.profile, profile);
          expect(plan.width, 3840);
          expect(plan.height, 2160);
          if (name.startsWith('06')) {
            expect(plan.audioPath, 'TrueHD → FLAC');
            expect(plan.channels, 6);
            expect(hls.subtitles!.tracks.map((s) => s.codec), [
              'srt',
              'pgs',
              'ass',
            ]);
          }
          final rpus = <String>[];
          for (var i = 0; i < plan.count; i++) {
            final part = await http.get(master.resolve('v$i.m4s'));
            expect(part.statusCode, 200);
            rpus.addAll(_readRpus(part.bodyBytes));
          }
          expect(rpus, hasLength(24 * 24));
          final steps = [for (var i = 24; i < rpus.length; i += 96) rpus[i]];
          expect(steps.toSet(), hasLength(name.startsWith('02') ? 1 : 2));
          for (var i = 2; i < steps.length; ++i) {
            expect(steps[i], steps[i % 2]);
          }
          expect(hls.failure, isNull);
        },
      );
    }
  }
  for (final aac in [false, true]) {
    test('MKV over a guarded original with TrueHD, AAC retry = $aac', () async {
      final api = MediaApi(
        Server.fromJson({
          'address': base,
          'id': 'fixture',
          'token': 'synthetic',
        }),
      );
      addTearDown(api.close);
      final relay = MediaRelay.local(
        api,
        Uri.parse('$base/fixture/truehd/dolby-edit.mkv'),
        {'Container': 'mkv'},
      );
      addTearDown(relay.close);
      final hls = TvDolbyHls(aac: aac);
      addTearDown(hls.close);
      final master = await hls.open(
        await relay.open(),
        audioIndex: 1,
        bitrate: 1000000,
        scope: RequestScope(),
      );
      final plan = hls.manifest!;
      expect(plan.profile, 8);
      expect(plan.width, 320);
      expect(plan.channels, 6);
      expect(plan.audioPath, aac ? 'TrueHD → AAC' : 'TrueHD → FLAC');
      expect(plan.audioRate, 48000);
      final captions = hls.subtitles!;
      expect(captions.tracks.map((s) => s.codec), ['srt', 'pgs', 'ass']);
      expect(captions.index('2'), 4);
      captions.position(const Duration(milliseconds: 500));
      captions.select(captions.tracks.first);
      expect(captions.visible.value.text, 'First');
      captions.select(captions.tracks[1]);
      final picture = captions.visible.value.bitmap!;
      expect(decodePgs(captions.displaySet(picture)).single.width, 400);
      captions.select(captions.tracks.last);
      expect(captions.visible.value.text, 'First');
      expect(captions.visible.value.bitmap, isNull);
      expect(plan.times[1], 2035000);
      expect((await http.get(master)).body, contains('/db1p'));
      final header = (await http.get(master.resolve('v.mp4'))).bodyBytes;
      final atoms = latin1.decode(header);
      expect(atoms, contains('hvcC'));
      expect(atoms, contains('hvc1'));
      expect(atoms, contains('dvvC'));
      final pos = atoms.indexOf('dvvC') + 4;
      expect(header[pos + 2] >> 1, 8);
      expect(header[pos + 3] & 7, 5);
      expect(header[pos + 4] >> 4, 1);
      final sound = (await http.get(master.resolve('a.mp4'))).bodyBytes;
      expect(latin1.decode(sound), contains(aac ? 'mp4a' : 'fLaC'));
      // The iOS simulator can play the real audio playlist even when it
      // lacks hardware HEVC and refuses the PQ video rendition.
      if (Platform.isIOS) {
        final player = AppleTvPlayer(
          configuration: const PlayerConfiguration(),
        );
        Object? terminal;
        player.onTerminalError = (error) => terminal = error ?? 'rejected';
        try {
          await player.setVolume(0);
          await player.open(Media(master.resolve('a.m3u8').toString()));
          final deadline = DateTime.now().add(const Duration(seconds: 10));
          while (terminal == null &&
              player.state.position < const Duration(milliseconds: 2400) &&
              DateTime.now().isBefore(deadline)) {
            await Future<void>.delayed(const Duration(milliseconds: 100));
          }
          expect(terminal, isNull);
          expect(
            player.state.position.inMilliseconds,
            greaterThanOrEqualTo(2400),
          );
        } finally {
          await player.dispose();
        }
      }
      for (final index in [0, 1, plan.count - 1, 2]) {
        final responses = await Future.wait([
          http.get(master.resolve('v$index.m4s')),
          http.get(master.resolve('a$index.m4s')),
        ]);
        for (final (track, r) in responses.indexed) {
          expect(r.statusCode, 200);
          final atoms = latin1.decode(r.bodyBytes);
          expect(atoms, contains('moof'));
          final offset = atoms.indexOf('tfdt');
          expect(offset, greaterThan(0));
          final data = ByteData.sublistView(r.bodyBytes);
          expect(data.getUint8(offset + 4), 1);
          final start = data.getUint64(offset + 8);
          final time = plan.times[index] / Duration.microsecondsPerSecond;
          if (track == 0) {
            expect(start, (time * 90000).round());
          } else {
            final frame = plan.audioFrame;
            expect(start, (time * plan.audioRate / frame).ceil() * frame);
          }
        }
        expect(
          latin1.decode(responses.first.bodyBytes),
          contains('\x7c\x01\x19'),
        );
      }
      expect(hls.failure, isNull);
      captions.position(const Duration(seconds: 5));
      expect(captions.visible.value.text, 'Second');
      captions.select(captions.tracks[1]);
      expect(captions.visible.value.bitmap!.startMs, 5000);
      captions.position(const Duration(milliseconds: 500));
      expect(captions.visible.value.bitmap!.startMs, 200);
      await hls.close();
      await expectLater(http.get(master), throwsA(isA<http.ClientException>()));
    });
  }
}

// Walk the length-prefixed HEVC samples in the test muxer's mdat. Compare
// metadata bytes, independently of what the simulator can display.
Iterable<String> _readRpus(Uint8List fragment) sync* {
  final data = ByteData.sublistView(fragment);
  var offset = 0;
  while (offset < data.lengthInBytes) {
    final end = offset + data.getUint32(offset);
    expect(end, inInclusiveRange(offset + 8, data.lengthInBytes));
    if (data.getUint32(offset + 4) == 0x6d646174) {
      offset += 8;
      while (offset < end) {
        final size = data.getUint32(offset);
        offset += 4;
        expect(size, inInclusiveRange(2, end - offset));
        final type = fragment[offset] >> 1;
        expect(type, isNot(63));
        if (type == 62) {
          yield latin1.decode(
            Uint8List.sublistView(fragment, offset, offset + size),
          );
        }
        offset += size;
      }
    }
    offset = end;
  }
}
