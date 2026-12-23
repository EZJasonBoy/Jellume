import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/subtitles.dart';
import 'package:jellume/player/apple_tv_player.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/player/subtitle_sync/engine.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

const _text = '1\n00:00:01,000 --> 00:00:02,000\nHello\n';
const _audio = [AudioTrack('1', null, 'en'), AudioTrack('2', null, 'fr')];

class _Api extends FixtureApi {
  final downloads = <Uri>[];
  final posts = <String>[];
  Completer<void>? pending;

  @override
  Future<Uint8List> subtitleBytes(Uri address, RequestScope scope) async {
    downloads.add(address);
    await pending?.future;
    return utf8.encode(_text);
  }

  @override
  Future<Object?> post(
    String path, {
    Object? body,
    Json params = const {},
    RequestScope? scope,
  }) async {
    posts.add(path);
    if (!path.endsWith('/PlaybackInfo')) return {};
    return {
      'PlaySessionId': 'attempt',
      'MediaSources': [
        {'Id': 'disc', 'Container': 'mkv'},
        {'Id': 'other', 'Container': 'mkv'},
      ],
    };
  }
}

class _Events extends AppleTvPlayer {
  _Events(PlayerConfiguration config) : super(configuration: config);

  void failVideo() => logController.add(
    const PlayerLog(prefix: 'vd', level: 'error', text: 'decoder failed'),
  );
}

// Use the session's injectable streams without creating a native video output.
class _MobileSession extends PlaybackSession {
  _MobileSession(FixtureApp app, _Mpv mpv)
    : super(
        app: app,
        server: fixtureServer,
        item: media('film'),
        appleTv: true,
        appleTvPlayerFactory: (config) => mpv.events = _Events(config),
      ) {
    player.platform = mpv;
    _mobile = true;
  }

  bool _mobile = false;
  @override
  AppleTvPlayer? get appleTvPlayer => _mobile ? null : super.appleTvPlayer;
}

class _Mpv extends Fake implements NativePlayer {
  late final _Events events;
  @override
  PlayerStream get stream => events.stream;
  @override
  PlayerState state = const PlayerState();
  int opens = 0;
  bool rejectFile = false;
  Future<void> Function()? duringReopen;
  final writes = <Object>[];

  @override
  Future<void> open(
    Playable playable, {
    bool play = true,
    bool synchronized = true,
  }) async {
    state = PlayerState(
      playing: play,
      tracks: const Tracks(video: [VideoTrack('1', null, null)], audio: _audio),
    );
    if (opens > 0) await duringReopen?.call();
    opens++;
  }

  @override
  Future<void> setAudioTrack(
    AudioTrack track, {
    bool synchronized = true,
  }) async {
    writes.add(track);
    state = state.copyWith(track: state.track.copyWith(audio: track));
  }

  @override
  Future<void> setSubtitleTrack(
    SubtitleTrack track, {
    bool synchronized = true,
  }) async {
    writes.add(track);
    // media_kit keeps the URI selected but mpv enumerates numeric IDs afresh.
    state = state.copyWith(track: state.track.copyWith(subtitle: track));
    if (!track.uri || rejectFile) return;
    void publish() {
      final tracks = state.tracks;
      final id = '${tracks.subtitle.length - 1}';
      state = state.copyWith(
        tracks: Tracks(
          video: tracks.video,
          audio: tracks.audio,
          subtitle: [
            ...tracks.subtitle,
            SubtitleTrack(id, track.title, track.language),
          ],
        ),
      );
    }

    if (opens == 2) {
      Timer.run(publish);
    } else {
      publish();
    }
  }

  @override
  Future<String> getProperty(
    String name, {
    bool waitForInitialization = true,
  }) async => name == 'hwdec' ? 'auto' : 'no';
  @override
  Future<void> setProperty(
    String name,
    String value, {
    bool waitForInitialization = true,
  }) async {}
  @override
  Future<void> setVolume(double volume, {bool synchronized = true}) async {}
  @override
  Future<void> stop({
    bool open = false,
    bool notify = true,
    bool synchronized = true,
  }) async {
    state = const PlayerState();
  }

  @override
  Future<void> dispose({bool synchronized = true}) => events.dispose();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Api api;
  late FixtureApp app;
  late _Mpv mpv;
  late PlaybackSession session;

  ServerSubtitle sidecar(int index) => ServerSubtitle(
    index: index,
    isExternal: true,
    title: 'Track $index',
    language: 'en',
    uri: Uri.parse('https://fixture.invalid/$index'),
  );

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    api = _Api();
    app = FixtureApp(await SharedPreferences.getInstance(), api);
    mpv = _Mpv();
    session = _MobileSession(app, mpv);
    await session.open();
    expect(session.error, isNull);
    await session.selectServerSubtitle(sidecar(7));
  });

  tearDown(() async {
    await session.stop();
    session.dispose();
    app.dispose();
  });

  Future<void> recover() async {
    final done = Completer<void>();
    void changed() {
      if (mpv.opens == 2 || session.error != null) done.complete();
    }

    session.addListener(changed);
    mpv.writes.clear();
    mpv.events.failVideo();
    await done.future.timeout(const Duration(seconds: 10));
    session.removeListener(changed);
    expect(session.error, isNull);
    expect(api.posts, ['/Items/film/PlaybackInfo', '/Sessions/Playing']);
  }

  test(
    'reused mpv ID follows the restored server track and sync source',
    () async {
      await session.selectServerSubtitle(sidecar(9));
      final uri = mpv.state.track.subtitle;
      // Selecting a cached sidecar uses its numeric ID.
      await session.selectServerSubtitle(sidecar(9));
      expect(mpv.state.track.subtitle.id, '2');
      await recover();
      expect(mpv.writes, [uri]);
      expect(session.serverSubtitleIndices, {'1': 9});
      expect(session.syncTargets, ['Track 9']);
      await session.selectServerSubtitle(sidecar(9));
      expect(mpv.state.track.subtitle.id, '1');
      expect(session.syncTargets, ['Track 9']);
      expect(session.reportBody()['SubtitleStreamIndex'], 9);
      expect(api.downloads, [sidecar(7).uri, sidecar(9).uri]);
      await session.selectServerSubtitle(sidecar(7));
      expect(api.downloads.last, sidecar(7).uri);
      expect(session.serverSubtitleIndices, {'1': 9, '2': 7});
    },
  );

  test(
    'recovery keeps a corrected import and undo restores its original file',
    () async {
      await session.selectServerSubtitle(sidecar(9));
      await session.importSubtitle('Imported', 'en', utf8.encode(_text));
      final original = mpv.state.track.subtitle;
      session.subtitleMatcher = (s, t, i, w, {required allowAudio}) async => (
        result: SyncResult(scale: 1, offsetMs: 1000, confidence: .9),
        referenceLabel: 'Ref',
      );
      await session.applySync((await session.previewSync(0))!);
      final corrected = mpv.state.track.subtitle;
      await recover();
      expect(mpv.writes, [corrected]);
      expect(session.serverSubtitleIndices, isEmpty);
      await session.selectSubtitle(mpv.state.tracks.subtitle.last);
      expect(session.syncTargets, ['Imported']);
      expect(session.canUndoSync(0), isTrue);
      await session.undoSync(0);
      expect(mpv.state.track.subtitle, original);
      expect(session.canUndoSync(0), isFalse);
      expect(session.syncTargets, ['Imported']);
      await session.applySync((await session.previewSync(0))!);
      expect(mpv.state.track.subtitle.id, '1');
      expect(session.canUndoSync(0), isTrue);
      await session.undoSync(0);
      expect(mpv.state.track.subtitle.id, '2');
      expect(mpv.state.tracks.subtitle, hasLength(4));
    },
  );

  test('a new sidecar can claim the old ID while audio is restored', () async {
    await session.selectAudio(_audio.first);
    mpv.duringReopen = () => session.selectServerSubtitle(sidecar(11));
    await recover();
    expect(mpv.writes, [isA<SubtitleTrack>(), _audio.first]);
    expect(session.serverSubtitleIndices, {'1': 11});
    expect(session.syncTargets, ['Track 11']);
    expect(session.reportBody()['SubtitleStreamIndex'], 11);
    expect(app.preferences.getString('subtitle/fixture/disc'), 'server:11');
  });

  test('a pending download finishing on the reopened file wins', () async {
    api.pending = Completer<void>();
    final selection = session.selectServerSubtitle(sidecar(9));
    mpv.duringReopen = () {
      api.pending!.complete();
      return selection;
    };
    await recover();
    expect(mpv.writes, hasLength(1));
    expect(session.serverSubtitleIndices, {'1': 9});
    expect(session.syncTargets, ['Track 9']);
    expect(session.reportBody()['SubtitleStreamIndex'], 9);
  });

  test('an unconfirmed sub-add keeps video and saved preferences', () async {
    mpv.rejectFile = true;
    await recover();
    expect(session.selectedServerSubtitle, isNull);
    expect(session.serverSubtitleIndices, isEmpty);
    expect(session.syncTargets, isEmpty);
    expect(session.ready, isTrue);
    expect(app.preferences.getString('subtitle/fixture/disc'), 'server:7');
  });

  test('a source change during reopen retires both saved tracks', () async {
    await session.selectAudio(_audio.first);
    final switched = Completer<void>();
    mpv.duringReopen = () async {
      mpv.duringReopen = null;
      switched.complete(session.selectSource('other', Duration.zero));
    };
    mpv.writes.clear();
    mpv.events.failVideo();
    await switched.future.timeout(const Duration(seconds: 10));
    expect(session.error, isNull);
    expect(session.source?['Id'], 'other');
    expect(mpv.writes, isEmpty);
    expect(session.selectedServerSubtitle, isNull);
    expect(session.serverSubtitleIndices, isEmpty);
    expect(session.syncTargets, isEmpty);
    expect(app.preferences.getString('subtitle/fixture/disc'), 'server:7');
    expect(app.preferences.getString('subtitle/fixture/other'), isNull);
  });

  test(
    'a new audio selection and subtitles off supersede the snapshot',
    () async {
      await session.selectAudio(_audio.first);
      mpv.duringReopen = () async {
        await session.selectAudio(_audio.last);
        await session.selectSubtitle(SubtitleTrack.no());
      };
      await recover();
      expect(mpv.writes, [_audio.last, SubtitleTrack.no()]);
      expect(session.serverSubtitleIndices, isEmpty);
      expect(session.selectedServerSubtitle, isNull);
      expect(app.preferences.getString('audio/fixture/disc'), '2');
      expect(app.preferences.getString('subtitle/fixture/disc'), 'no');
    },
  );
}
