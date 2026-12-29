import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/series_preferences.dart';
import 'package:jellume/player/apple_tv_player.dart';
import 'package:jellume/player/session.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

const _key = 'subtitle/fixture/disc';
const _source = {
  'Id': 'disc',
  'Container': 'mkv',
  'Path': '/fixture.strm',
  'MediaStreams': [
    {'Type': 'Video', 'Index': 0, 'Codec': 'h264'},
    {'Type': 'Audio', 'Index': 1, 'Codec': 'aac', 'Language': 'eng'},
    {'Type': 'Audio', 'Index': 3, 'Codec': 'aac', 'Language': 'jpn'},
    {'Type': 'Audio', 'Index': 4, 'Codec': 'aac', 'Language': 'chi'},
    {'Type': 'Subtitle', 'Index': 5, 'Codec': 'srt', 'IsExternal': false},
    {'Type': 'Subtitle', 'Index': 8, 'Codec': 'srt', 'IsExternal': true},
  ],
};

class _Api extends FixtureApi {
  final source = {..._source};
  final requests = <RequestScope>[];
  final download = Completer<Uint8List>();

  @override
  Future<Object?> post(
    String path, {
    Object? body,
    Json params = const {},
    RequestScope? scope,
  }) async => path.endsWith('/PlaybackInfo')
      ? {
          'MediaSources': [source],
          'PlaySessionId': 'session',
        }
      : {};

  @override
  Future<Uint8List> subtitleBytes(Uri address, RequestScope scope) {
    requests.add(scope);
    return download.future;
  }
}

class _Player extends AppleTvPlayer {
  _Player(PlayerConfiguration config) : super(configuration: config);
  final selected = <String>[];
  String? delayedSubtitle;
  final readingSubtitle = Completer<void>();
  final releaseSubtitle = Completer<void>();
  final switchingAudio = Completer<void>();
  final releaseAudio = Completer<void>();
  final audioWrites = <String>[];
  String? failAudioOnce;
  int _decoder = 0;

  @override
  Future<Json?> capabilities() async => null;

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    _decoder++;
    localAudioTracks.addAll(const {
      1: AudioTrack('1', 'English', 'eng'),
      3: AudioTrack('2', 'Japanese', 'jpn'),
      4: AudioTrack('3', 'Chinese', 'chi'),
    });
    state = PlayerState(
      playing: play,
      tracks: Tracks(audio: localAudioTracks.values.toList()),
    );
  }

  @override
  Future<void> setAudioTrack(AudioTrack track) async {
    final decoder = _decoder;
    audioWrites.add(track.id);
    if (track.id == '2' && !switchingAudio.isCompleted) {
      switchingAudio.complete();
      await releaseAudio.future;
    }
    if (track.id == failAudioOnce) {
      failAudioOnce = null;
      throw const FormatException('Audio switch failed');
    }
    // Mirror AppleTvPlayer's decoder ownership check, exercised separately
    // with the real adapter in apple_tv_track_lifecycle_test.dart.
    if (_decoder == decoder) {
      state = state.copyWith(track: state.track.copyWith(audio: track));
    }
  }

  void publishSubtitle() {
    state = state.copyWith(
      tracks: const Tracks(subtitle: [SubtitleTrack('1', 'English', 'eng')]),
    );
    tracksController.add(state.tracks);
  }

  @override
  Future<void> setSubtitleTrack(SubtitleTrack track) async {
    selected.add(track.id);
    if (track.id == delayedSubtitle) {
      final revision = selected.length;
      delayedSubtitle = null;
      readingSubtitle.complete();
      await releaseSubtitle.future;
      if (selected.length != revision) return;
    }
    state = state.copyWith(
      track: state.track.copyWith(subtitle: track),
      tracks: Tracks(
        audio: state.tracks.audio,
        subtitle: {...state.tracks.subtitle, track}.toList(),
      ),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FixtureApp app;
  late _Api api;
  late _Player player;
  late PlaybackSession session;
  late SeriesPreferences season;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    api = _Api();
    app = FixtureApp(await SharedPreferences.getInstance(), api);
    final episode = MediaItem({
      'Type': 'Episode',
      'Id': 'episode',
      'SeriesId': 'series',
      'ParentIndexNumber': 1,
      'MediaSources': [api.source],
    });
    season = SeriesPreferences.forItem(
      app.preferences,
      fixtureServer,
      episode,
    )!;
    session = PlaybackSession(
      app: app,
      server: fixtureServer,
      item: episode,
      appleTv: true,
      appleTvPlayerFactory: (config) => player = _Player(config),
    );
  });

  tearDown(() async {
    if (!player.releaseAudio.isCompleted) player.releaseAudio.complete();
    if (!player.releaseSubtitle.isCompleted) player.releaseSubtitle.complete();
    if (!api.download.isCompleted) api.download.complete(Uint8List(0));
    await session.stop();
    session.dispose();
    app.dispose();
  });

  void expectAudio(String nativeId, int index, String language) {
    expect(player.state.track.audio.id, nativeId);
    expect(session.audioTrackId, 'server:$index');
    expect(session.reportBody()['AudioStreamIndex'], index);
    expect(app.preferences.getString('audio/fixture/disc'), 'server:$index');
    expect(season.audio?.fields['language'], language);
  }

  for (final (sequence, target, failure) in [
    ('A → B → A', 0, null),
    ('A → B → C', 2, null),
    ('A → B → A with a failed return to A', 0, '1'),
    ('A → B → C with a failed switch to B', 2, '2'),
    ('A → B → C with a failed switch to C', 2, '3'),
  ]) {
    test('TV audio follows the final choice in $sequence', () async {
      await season.saveSubtitle(null);
      await session.open();
      expect(session.audioTrackId, 'server:1');
      final generation = session.mediaGeneration;
      player.failAudioOnce = failure;
      final first = session.selectAudio(session.audioTracks[1]);
      await player.switchingAudio.future;
      final latest = session.selectAudio(session.audioTracks[target]);
      await drain();
      expect(player.audioWrites, ['1', '2']);
      player.releaseAudio.complete();
      await Future.wait([first, latest]);
      expect(session.error, isNull);
      if (target == 0) {
        expectAudio('1', 1, 'eng');
      } else {
        expectAudio('3', 4, 'chi');
      }
      final retry = failure == player.state.track.audio.id;
      expect(session.mediaGeneration, generation + (retry ? 1 : 0));
    });
  }

  test('switching away and back invalidates queued TV choices', () async {
    await season.saveSubtitle(null);
    await session.open();
    await session.selectAudio(session.audioTracks.first);
    final first = session.selectAudio(session.audioTracks[1]);
    await player.switchingAudio.future;
    final latest = session.selectAudio(session.audioTracks.last);
    final other = Server.fromJson({...fixtureServer.toJson(), 'id': 'other'});
    app.servers = [fixtureServer, other];
    await app.select(other);
    await app.select(fixtureServer);
    await drain();
    expect(session.error, isA<Cancelled>());
    await session.retry();
    expect(session.ready, isTrue);
    expectAudio('1', 1, 'eng');
    player.releaseAudio.complete();
    await Future.wait([first, latest]);
    expect(player.audioWrites, ['1', '2', '1']);
    expectAudio('1', 1, 'eng');
  });

  test('stop discards queued TV audio and a late native failure', () async {
    await season.saveSubtitle(null);
    await session.open();
    await session.selectAudio(session.audioTracks.first);
    final first = session.selectAudio(session.audioTracks[1]);
    await player.switchingAudio.future;
    final latest = session.selectAudio(session.audioTracks.last);
    await session.stop();
    player.releaseAudio.completeError(const Cancelled());
    await Future.wait([first, latest]);
    expect(player.audioWrites, ['1', '2']);
    expectAudio('1', 1, 'eng');
  });

  test(
    'reopened TV playback switches audio before the old write returns',
    () async {
      await season.saveSubtitle(null);
      await session.open();
      final generation = session.mediaGeneration;
      final old = session.selectAudio(session.audioTracks[1]);
      await player.switchingAudio.future;

      await session.open();
      final reopened = session.mediaGeneration;
      expect(reopened, greaterThan(generation));
      await session
          .selectAudio(session.audioTracks.last)
          .timeout(const Duration(seconds: 3));
      expectAudio('3', 4, 'chi');

      final writes = [...player.audioWrites];
      player.releaseAudio.complete();
      await old;
      expect(player.audioWrites, writes);
      expect(session.mediaGeneration, reopened);
      expectAudio('3', 4, 'chi');
    },
  );

  test('a same-source reopen discards a late unindexed audio choice', () async {
    final streams = objects(_source['MediaStreams']);
    for (final stream in streams.where((s) => s['Type'] == 'Audio')) {
      stream.remove('Index');
    }
    api.source['MediaStreams'] = streams;
    await season.saveSubtitle(null);
    await session.open();
    expect(session.audioTracks.map((t) => t.id), ['1', '2', '3']);
    await session.selectAudio(session.audioTracks.first);
    final generation = session.mediaGeneration;
    final old = session.selectAudio(session.audioTracks[1]);
    await player.switchingAudio.future;

    await session.open();
    expect(session.ready, isTrue);
    expect(session.mediaGeneration, greaterThan(generation));
    player.releaseAudio.complete();
    await old;

    expect(player.audioWrites, ['1', '2']);
    expect(app.preferences.getString('audio/fixture/disc'), '1');
    expect(season.audio?.fields['language'], 'eng');
  });

  test(
    'season off takes priority without overwriting the saved source ID',
    () async {
      await app.preferences.setString(_key, 'server:8');
      await season.saveSubtitle(null);
      await session.open();
      expect(session.error, isNull);
      expect(player.selected, ['no']);
      expect(api.requests, isEmpty);
      expect(app.preferences.getString(_key), 'server:8');
    },
  );

  test(
    'late embedded tracks resume a pending preference exactly once',
    () async {
      await app.preferences.setString(_key, 'server:5');
      await session.open();
      expect(session.error, isNull);
      expect(player.selected, isEmpty);
      player.publishSubtitle();
      await drain();
      await session.applyTrackPreferences();
      expect(player.selected, ['1']);
      expect(session.reportBody()['SubtitleStreamIndex'], 5);
      expect(api.requests, isEmpty);
      expect(season.subtitle, isNull);
    },
  );

  test('a restored sidecar is reused until the session stops', () async {
    await app.preferences.setString(_key, 'server:8');
    final bytes = Uint8List.fromList(
      '1\n00:00:00,000 --> 00:00:02,000\nTest\n'.codeUnits,
    );
    api.download.complete(bytes);
    await session.open();
    expect(session.error, isNull);
    expect(session.selectedServerSubtitle, 8);
    final file = File.fromUri(Uri.parse(player.selected.single));
    expect(await file.readAsBytes(), bytes);
    expect(season.subtitle, isNull);
    await session.selectServerSubtitle(session.serverSubtitles.single);
    expect(api.requests, hasLength(1));
    expect(season.subtitle?.fields['external'], isTrue);
    await session.stop();
    expect(await file.exists(), isFalse);
  });

  Future<void> reopenWithCachedSubtitle({
    required bool evicted,
    SubtitleTrack? choice,
  }) async {
    await app.preferences.setString(_key, 'server:8');
    api.download.complete(Uint8List.fromList([1]));
    await session.open();
    player.delayedSubtitle = player.selected.single;
    final reopening = session.open();
    await player.readingSubtitle.future;
    if (choice != null) await session.selectSubtitle(choice);
    if (evicted) {
      player.releaseSubtitle.completeError(const FileSystemException());
    } else {
      player.releaseSubtitle.complete();
    }
    await reopening;
    expect(session.error, isNull);
  }

  test('an evicted subtitle is downloaded again when still selected', () async {
    await reopenWithCachedSubtitle(evicted: true);
    expect(api.requests, hasLength(2));
    expect(player.state.track.subtitle.id, isNot(player.selected.first));
    expect(session.selectedServerSubtitle, 8);
  });

  for (final (choice, evicted) in [
    (SubtitleTrack.no(), true),
    (const SubtitleTrack('1', 'English', 'eng'), true),
    (SubtitleTrack.no(), false),
  ]) {
    final off = choice.id == 'no';
    test(
      'ignore late cache ${evicted ? 'failure' : 'success'} after '
      '${off ? 'turning subtitles off' : 'selecting embedded subtitles'}',
      () async {
        await reopenWithCachedSubtitle(evicted: evicted, choice: choice);
        expect(api.requests, hasLength(1));
        expect(session.serverSubtitleIndices, isEmpty);
        expect(player.state.track.subtitle, choice);
        expect(session.selectedServerSubtitle, off ? null : 5);
        expect(app.preferences.getString(_key), off ? 'no' : 'server:5');
      },
    );
  }

  test(
    'a failed remembered download leaves video ready and does not retry',
    () async {
      await app.preferences.setString(_key, 'server:8');
      api.download.complete(Uint8List(0));
      await session.open();
      expect(session.error, isNull);
      expect(session.ready, isTrue);
      await session.applyTrackPreferences();
      expect(api.requests, hasLength(1));
      expect(player.selected, isEmpty);
      expect(app.preferences.getString(_key), 'server:8');
    },
  );

  for (final cause in ['manual selection', 'account switch', 'stop']) {
    test('automatic STRM download cannot override $cause', () async {
      await session.open().timeout(const Duration(seconds: 3));
      expect(session.error, isNull);
      expect(session.ready, isTrue);
      await session.applyTrackPreferences();
      final work = api.requests.single;
      switch (cause) {
        case 'manual selection':
          await session.selectSubtitle(SubtitleTrack.no());
          expect(work.cancelled, isTrue);
        case 'account switch':
          app.servers = [];
        case 'stop':
          await session.stop();
          expect(work.cancelled, isTrue);
      }
      api.download.complete(Uint8List.fromList([1]));
      await drain();
      final manual = cause == 'manual selection';
      expect(player.selected, manual ? ['no'] : isEmpty);
      expect(session.selectedServerSubtitle, isNull);
      expect(season.subtitlesOff, manual);
      expect(app.preferences.getString(_key), manual ? 'no' : isNull);
    });
  }

  test(
    'a switch while hiding subtitles invalidates the pending player write',
    () async {
      await session.open();
      final changing = session.selectSubtitle(SubtitleTrack.no());
      app.servers = [];
      await changing;
      expect(player.selected, isEmpty);
      expect(season.subtitlesOff, isFalse);
      expect(app.preferences.getString(_key), isNull);
    },
  );
}
