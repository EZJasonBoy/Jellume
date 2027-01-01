import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/player/matroska_dolby_vision.dart';
import 'package:jellume/player/playback_diagnostics.dart';
import 'package:jellume/player/video_recovery.dart';
import 'package:media_kit/media_kit.dart';

class _Player extends Fake implements Player {
  final calls = <Object>[];
  @override
  PlayerState state = const PlayerState();

  Future<void> _record(Object value) =>
      Future.microtask(() => calls.add(value));

  @override
  Future<void> open(Playable playable, {bool play = true}) =>
      _record((playable, play));
  @override
  Future<void> setRate(double rate) => _record(rate);
  @override
  Future<void> setAudioTrack(AudioTrack track) => _record(track);
  @override
  Future<void> setSubtitleTrack(SubtitleTrack track) => _record(track);
}

void main() {
  const profile = DolbyVisionMode.profile81;
  const hdr = DolbyVisionMode.hdr10;
  const original = DolbyVisionMode.original;

  test('only automatic Dolby conversions count as fallbacks', () {
    VideoRetry choose(DolbyVisionMode mode, {required bool manual}) =>
        VideoRetry.choose(
          hardwareEnabled: true,
          triedSoftware: false,
          directSurface: true,
          outputFailure: true,
          requested: (mode: mode, manual: manual),
          next: hdr,
        )!;

    for (final mode in [original, profile]) {
      final retry = choose(mode, manual: true);
      expect(retry.dolby, mode);
      expect(retry.fallback, isNull);
    }
    expect(choose(profile, manual: false).fallback, PlaybackRecovery.profile81);
    expect(choose(hdr, manual: false).fallback, PlaybackRecovery.hdr10);
    expect(choose(original, manual: false).fallback, isNull);
  });

  test('decoder retries prefer Dolby, then texture, then software', () {
    VideoRetry? retry({
      bool direct = false,
      bool output = false,
      DolbyVisionMode? next,
    }) => VideoRetry.choose(
      hardwareEnabled: true,
      triedSoftware: false,
      directSurface: direct,
      outputFailure: output,
      next: next,
    );

    final dolby = retry(direct: true, next: profile)!;
    expect(dolby.dolby, profile);
    expect(dolby.fallback, PlaybackRecovery.profile81);
    expect(retry(direct: true), VideoRetry.texture);
    expect(VideoRetry.texture.fallback, isNull);
    expect(retry(), VideoRetry.software);
    expect(VideoRetry.software.fallback, PlaybackRecovery.software);
    // An output failure cannot be fixed by changing the video bitstream.
    expect(retry(direct: true, output: true, next: hdr), VideoRetry.texture);
    expect(retry(output: true, next: profile), isNull);
  });

  test('software-only playback and an exhausted retry are terminal', () {
    for (final (hardware, tried) in [(false, false), (true, true)]) {
      for (final manual in [false, true]) {
        expect(
          VideoRetry.choose(
            hardwareEnabled: hardware,
            triedSoftware: tried,
            directSurface: true,
            outputFailure: false,
            next: profile,
            requested: manual ? (mode: profile, manual: true) : null,
          ),
          isNull,
        );
      }
    }
  });

  final media = Media(
    'http://127.0.0.1/retry',
    start: const Duration(seconds: 17),
  );
  const audio = AudioTrack('2', null, null);
  const sub = SubtitleTrack('4', 'English', 'en');
  const paused = PlayerState(
    rate: 1.5,
    track: Track(audio: audio, subtitle: sub),
  );

  test('reopening restores pause, rate and explicit tracks in order', () async {
    final player = _Player();
    await reopenVideo(player, media, paused, current: () => true);
    expect(player.calls, [(media, false), 1.5, audio, sub]);
  });

  test(
    'a native compatibility switch restores tracks without a second open',
    () async {
      final player = _Player();
      await reopenVideo(
        player,
        media,
        paused,
        current: () => true,
        alreadyOpened: true,
      );
      expect(player.calls, [1.5, audio, sub]);
    },
  );

  test('changing one choice leaves the other restore independent', () async {
    for (final changeAudio in [false, true]) {
      final player = _Player();
      await reopenVideo(
        player,
        media,
        paused,
        current: () => true,
        audioCurrent: () => !changeAudio,
        subtitleCurrent: () => changeAudio,
      );
      expect(player.calls, [(media, false), 1.5, changeAudio ? sub : audio]);
    }
  });

  test('reopening leaves automatic tracks and a retained rate alone', () async {
    const playing = PlayerState(playing: true, rate: 1.5);
    final player = _Player()..state = playing;
    await reopenVideo(player, media, playing, current: () => true);
    expect(player.calls, [(media, true)]);
  });

  test(
    'switching back to a previously faster mpv restores normal speed',
    () async {
      final player = _Player()..state = const PlayerState(rate: 1.5);
      await reopenVideo(
        player,
        media,
        const PlayerState(),
        current: () => true,
      );
      expect(player.calls, [(media, false), 1.0]);
    },
  );

  test('explicitly disabled tracks stay disabled after reopening', () async {
    final player = _Player();
    final tracks = Track(audio: AudioTrack.no(), subtitle: SubtitleTrack.no());
    await reopenVideo(
      player,
      media,
      PlayerState(track: tracks),
      current: () => true,
    );
    expect(player.calls, [(media, false), tracks.audio, tracks.subtitle]);
  });

  test('an obsolete generation stops each remaining restore write', () async {
    final writes = [(media, false), 1.5, audio, sub];
    for (var limit = 0; limit < writes.length; limit++) {
      final player = _Player();
      await reopenVideo(
        player,
        media,
        paused,
        current: () => player.calls.length < limit,
      );
      expect(player.calls, writes.take(limit));
    }
  });

  testWidgets('cached subtitles wait for video and rebind by URI', (
    tester,
  ) async {
    final file = File('/captions/corrected.srt');
    final player = _Player();
    final pending = reopenVideo(
      player,
      media,
      paused,
      current: () => true,
      subtitleFile: file,
    );
    await tester.pump();
    expect(player.calls, [(media, false), 1.5, audio]);
    player.state = const PlayerState(
      tracks: Tracks(video: [VideoTrack('1', null, null)]),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await pending;
    final restored = player.calls.last as SubtitleTrack;
    expect(restored.uri, isTrue);
    expect(restored.id, file.uri.toString());
    expect(restored.title, sub.title);
    expect(restored.language, sub.language);
  });

  testWidgets('changing generation during sub-add wait cancels the write', (
    tester,
  ) async {
    final player = _Player();
    var generation = 1;
    final pending = reopenVideo(
      player,
      media,
      PlayerState(track: Track(subtitle: SubtitleTrack.data('text'))),
      current: () => generation == 1,
    );
    await tester.pump();
    generation++;
    await tester.pump(const Duration(milliseconds: 100));
    await pending;
    expect(player.calls, [(media, false)]);
  });

  testWidgets('turning subtitles off during the video wait skips sub-add', (
    tester,
  ) async {
    final player = _Player();
    var selected = true;
    final pending = reopenVideo(
      player,
      media,
      paused,
      current: () => true,
      subtitleCurrent: () => selected,
      subtitleFile: File('/captions/old.srt'),
    );
    await tester.pump();
    selected = false;
    player.state = const PlayerState(
      tracks: Tracks(video: [VideoTrack('1', null, null)]),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await pending;
    expect(player.calls, [(media, false), 1.5, audio]);
  });

  testWidgets('external subtitle wait remains bounded without video tracks', (
    tester,
  ) async {
    final player = _Player();
    final external = SubtitleTrack.uri('file:///captions/external.srt');
    final pending = reopenVideo(
      player,
      media,
      PlayerState(track: Track(subtitle: external)),
      current: () => true,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 4900));
    expect(player.calls, [(media, false)]);
    await tester.pump(const Duration(milliseconds: 100));
    expect(player.calls, [(media, false), external]);
    await pending;
  });
}
