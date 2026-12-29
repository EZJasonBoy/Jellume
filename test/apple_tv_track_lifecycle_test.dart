import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/player/apple_tv_player.dart';
import 'package:media_kit/media_kit.dart';
// video_player exposes its test platform only through this transitive package.
// ignore: depend_on_referenced_packages
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

const _audio = AudioTrack('1', null, null);
const _embedded = SubtitleTrack('2', null, null);
final _external = SubtitleTrack.uri('file:///fixture.srt');
const _srt = '1\n00:00:00,000 --> 00:00:02,000\nFixture\n';

class _SubtitleFile extends Fake implements File {
  final content = Completer<String>();

  @override
  Future<String> readAsString({Encoding encoding = utf8}) => content.future;

  Future<void> select(AppleTvPlayer player) => IOOverrides.runZoned(
    () => player.setSubtitleTrack(_external),
    createFile: (_) => this,
  );
}

// Keep video_player's controller and caption rendering, faking only the device.
class _VideoPlatform extends VideoPlayerPlatform {
  int _nextId = 0;

  @override
  Future<void> init() async {}
  @override
  Future<void> setMixWithOthers(bool mixWithOthers) async {}
  @override
  Future<int> createWithOptions(VideoCreationOptions options) async =>
      ++_nextId;
  @override
  Future<void> setLooping(int playerId, bool looping) async {}
  @override
  Future<void> setVolume(int playerId, double volume) async {}
  @override
  Future<void> pause(int playerId) async {}
  @override
  Future<void> dispose(int playerId) async {}
  @override
  Widget buildViewWithOptions(VideoViewOptions options) => const SizedBox();
  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => Stream.value(
    VideoEvent(
      eventType: VideoEventType.initialized,
      duration: const Duration(minutes: 1),
      size: const Size(1280, 720),
    ),
  );
}

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const channel = MethodChannel('app.altriayu.jellume/mpv');
  final original = VideoPlayerPlatform.instance;
  final media = Media('http://127.0.0.1/fixture');
  late AppleTvPlayer player;
  setUp(() {
    VideoPlayerPlatform.instance = _VideoPlatform();
    player = AppleTvPlayer(configuration: const PlayerConfiguration());
  });
  tearDown(() async {
    try {
      await player.dispose();
    } finally {
      messenger.setMockMethodCallHandler(channel, null);
      VideoPlayerPlatform.instance = original;
    }
  });

  List<Object> watchTracks() {
    final events = <Object>[];
    player.stream.track.listen(events.add);
    player.stream.tracks.listen(events.add);
    return events;
  }

  group('local decoder', () {
    late Map<String, Completer<void>> pending;
    Completer<void> hold(String method) => pending[method] = Completer<void>();

    setUp(() async {
      pending = {};
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'status') {
          return const {
            'ready': true,
            'position': 0,
            'duration': 60,
            'buffer': 0,
            'width': 1280,
            'height': 720,
          };
        }
        if (call.method == 'tracks') {
          return const [
            {'type': 'audio', 'ffIndex': 1, 'id': '1'},
            {'type': 'audio', 'ffIndex': 3, 'id': '3'},
            {'type': 'sub', 'id': '2'},
          ];
        }
        await pending.remove(call.method)?.future;
        return null;
      });
      player.useLocalDecoder = true;
      await player.open(media, play: false);
    });

    for (final method in ['aid', 'sid', 'subtitle']) {
      test('late $method cannot republish tracks during close', () async {
        final selection = hold(method);
        final close = hold('close');
        final events = watchTracks();
        final selecting = switch (method) {
          'aid' => player.setAudioTrack(_audio),
          'sid' => player.setSubtitleTrack(_embedded),
          _ => player.setSubtitleTrack(_external),
        };
        final stopping = player.stop();
        try {
          expect(pending, isEmpty);
          selection.complete();
          await selecting;
          expect(player.state.track, const Track());
          expect(player.state.tracks, const Tracks());
        } finally {
          close.complete();
          await stopping;
        }
        expect(events, isEmpty);
      });
    }

    test('a retired decoder cannot publish tracks after reopening', () async {
      final audio = hold('aid');
      final subtitle = hold('subtitle');
      final selecting = Future.wait([
        player.setAudioTrack(_audio),
        player.setSubtitleTrack(_external),
      ]);
      await player.open(media, play: false);
      final latest = player.localAudioTracks[3]!;
      await player.setAudioTrack(latest);
      final events = watchTracks();
      audio.complete();
      subtitle.complete();
      await selecting;
      await Future<void>.value();
      expect(player.state.track.audio, latest);
      expect(player.state.tracks.subtitle, [SubtitleTrack.no(), _embedded]);
      expect(events, isEmpty);
    });

    test(
      'a late close preserves the new AVPlayer subtitle selection',
      () async {
        final close = hold('close');
        final stopping = player.stop();
        player.useLocalDecoder = false;
        await player.open(media, play: false);
        await player.setSubtitleTrack(SubtitleTrack.no());
        close.complete();
        await stopping;
        expect(player.state.track.subtitle, SubtitleTrack.no());
      },
    );

    test('disabling subtitles supersedes a pending external track', () async {
      final selection = hold('subtitle');
      final selecting = player.setSubtitleTrack(_external);
      await player.setSubtitleTrack(SubtitleTrack.no());
      final events = watchTracks();
      selection.complete();
      await selecting;
      await Future<void>.value();
      expect(player.state.track.subtitle, SubtitleTrack.no());
      expect(player.state.tracks.subtitle, [SubtitleTrack.no(), _embedded]);
      expect(events, isEmpty);
    });

    test('audio changes do not cancel a valid external subtitle', () async {
      final selection = hold('subtitle');
      final selecting = player.setSubtitleTrack(_external);
      await player.setAudioTrack(_audio);
      selection.complete();
      await selecting;
      expect(player.state.track.audio, _audio);
      expect(player.state.track.subtitle, _external);
      expect(player.state.tracks.subtitle, [
        SubtitleTrack.no(),
        _embedded,
        _external,
      ]);
    });
  });

  group('AVPlayer', () {
    setUp(() => player.open(media, play: false));

    for (final phase in ['file read', 'caption update']) {
      testWidgets('disabling subtitles wins during a pending $phase', (
        tester,
      ) async {
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: player.video(BoxFit.contain),
          ),
        );
        final events = watchTracks();
        final file = _SubtitleFile();
        final selecting = file.select(player);
        if (phase == 'caption update') {
          // Resume the file read, leaving setClosedCaptionFile in flight.
          file.content.complete(_srt);
          await Future<void>.value();
        }
        await player.setSubtitleTrack(SubtitleTrack.no());
        if (!file.content.isCompleted) file.content.complete(_srt);
        await selecting;
        await tester.pump();
        expect(find.text('Fixture'), findsNothing);
        expect(player.state.track.subtitle, SubtitleTrack.no());
        expect(player.state.tracks.subtitle, [SubtitleTrack.no()]);
        expect(
          events,
          unorderedEquals([player.state.track, player.state.tracks]),
        );

        await file.select(player);
        await tester.pump();
        expect(find.text('Fixture'), findsOneWidget);
        expect(player.state.track.subtitle, _external);
      });
    }

    test('a file read cannot publish to a replacement controller', () async {
      final file = _SubtitleFile();
      final selecting = file.select(player);
      await player.open(media, play: false);
      final events = watchTracks();
      file.content.complete(_srt);
      await selecting;
      await Future<void>.value();
      expect(player.state.track, const Track());
      expect(player.state.tracks, const Tracks());
      expect(events, isEmpty);
    });
  });
}
