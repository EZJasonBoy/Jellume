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

class _Preferences extends Fake implements SharedPreferences {
  final _values = <String, String>{};
  Future<void> Function()? onWrite;

  @override
  Object? get(String key) => _values[key];

  @override
  String? getString(String key) => _values[key];

  @override
  Future<bool> setString(String key, String value) async {
    _values[key] = value;
    await onWrite?.call();
    return true;
  }
}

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
  void Function()? onVideoCheck;
  Future<void> Function()? duringReopen;
  Future<void> Function()? onCachedSelection;
  FutureOr<void> Function(void Function())? onAdd;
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
    if (!track.uri) {
      await onCachedSelection?.call();
      return;
    }
    if (rejectFile) return;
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

    if (onAdd case final add?) {
      await add(publish);
    } else if (opens == 2) {
      Timer.run(publish);
    } else {
      publish();
    }
  }

  @override
  Future<String> getProperty(
    String name, {
    bool waitForInitialization = true,
  }) async {
    if (name == 'vid') onVideoCheck?.call();
    return name == 'hwdec' ? 'auto' : 'no';
  }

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
  late _Preferences prefs;
  late FixtureApp app;
  late _Mpv mpv;
  late PlaybackSession session;

  ServerSubtitle sidecar(int index, {String? title}) => ServerSubtitle(
    index: index,
    isExternal: true,
    title: title ?? 'Track $index',
    language: 'en',
    uri: Uri.parse('https://fixture.invalid/$index'),
  );

  setUp(() async {
    api = _Api();
    prefs = _Preferences();
    app = FixtureApp(prefs, api);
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
      if (!done.isCompleted && (mpv.opens == 2 || session.error != null)) {
        done.complete();
      }
    }

    session.addListener(changed);
    mpv.writes.clear();
    mpv.events.failVideo();
    await done.future.timeout(const Duration(seconds: 10));
    session.removeListener(changed);
    expect(session.error, isNull);
    expect(api.posts, ['/Items/film/PlaybackInfo', '/Sessions/Playing']);
  }

  Future<void> correctSubtitle() async {
    session.subtitleMatcher = (s, t, i, w, {required allowAudio}) async => (
      result: SyncResult(scale: 1, offsetMs: 1000, confidence: .9),
      referenceLabel: 'Ref',
    );
    await session.applySync((await session.previewSync(0))!);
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
      await correctSubtitle();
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

  test(
    'undo after recovery keeps the original on server reselection',
    () async {
      final original = mpv.state.track.subtitle;
      await correctSubtitle();
      await recover();
      await session.selectSubtitle(SubtitleTrack.no());
      await session.selectServerSubtitle(sidecar(7));
      expect(mpv.state.track.subtitle.id, '1');
      expect(session.canUndoSync(0), isTrue);
      await session.undoSync(0);
      expect(mpv.state.track.subtitle, original);
      await session.selectSubtitle(SubtitleTrack.no());
      await session.selectServerSubtitle(sidecar(7));
      expect(mpv.state.track.subtitle.id, '2');
      expect(session.canUndoSync(0), isFalse);
      expect(session.reportBody()['SubtitleStreamIndex'], 7);
      expect(api.downloads, [sidecar(7).uri]);
    },
  );

  test('an installed file survives a pending preference write', () async {
    final saving = Completer<void>();
    final saved = Completer<void>();
    prefs.onWrite = () {
      saving.complete();
      return saved.future;
    };
    final selection = session.selectServerSubtitle(sidecar(9));
    await saving.future;
    final active = mpv.state.track.subtitle;
    await recover();
    final targets = session.syncTargets;
    saved.complete();
    await selection;
    expect(mpv.writes, [active]);
    expect(session.serverSubtitleIndices, {'1': 9});
    expect(targets, ['Track 9']);
    expect(session.reportBody()['SubtitleStreamIndex'], 9);
  });

  test(
    'recovery waits for the previous file to confirm its last addition',
    () async {
      final submitted = Completer<void Function()>();
      mpv.onAdd = submitted.complete;
      final selection = session.selectServerSubtitle(sidecar(9));
      mpv.onVideoCheck = await submitted.future;
      mpv.onAdd = null;
      final active = mpv.state.track.subtitle;
      await Future.wait([recover(), selection]);
      expect(mpv.writes, [active]);
      expect(session.serverSubtitleIndices, {'1': 9});
      expect(session.syncTargets, ['Track 9']);
      expect(session.reportBody()['SubtitleStreamIndex'], 9);
    },
  );

  for (final when in ['before', 'during']) {
    test(
      'a failed download started $when recovery keeps the previous file',
      () async {
        final active = mpv.state.track.subtitle;
        api.pending = Completer<void>();
        late Future<void> selection;
        void start() {
          selection = expectLater(
            session.selectServerSubtitle(sidecar(9)),
            throwsA(isA<ApiException>()),
          );
        }

        if (when == 'before') {
          start();
        } else {
          mpv.duringReopen = () async => start();
        }
        await recover();
        api.pending!.completeError(const ApiException(503));
        await selection;
        expect(mpv.writes, [active]);
        expect(session.serverSubtitleIndices, {'1': 7});
        expect(session.syncTargets, ['Track 7']);
        expect(session.reportBody()['SubtitleStreamIndex'], 7);
        expect(prefs.getString('subtitle/fixture/disc'), 'server:7');
      },
    );
  }

  for (final local in [false, true]) {
    test(
      'a same-title replacement cannot claim the recovering ${local ? 'local' : 'server'} ID',
      () async {
        if (local) {
          await session.selectSubtitle(
            SubtitleTrack.uri(
              'file:///fixture/subtitle',
              title: 'Track 7',
              language: 'en',
            ),
          );
        }
        final first = Completer<void Function()>();
        final second = Completer<void Function()>();
        mpv.onAdd = (publish) {
          (first.isCompleted ? second : first).complete(publish);
        };
        final recovery = recover();
        final publishFirst = await first.future;
        final replacement = sidecar(9, title: 'Track 7');
        final selection = session.selectServerSubtitle(replacement);
        // Give an overlapping sub-add a chance to observe an empty track list.
        await Future.any([
          second.future,
          Future<void>.delayed(const Duration(milliseconds: 150)),
        ]);
        publishFirst();
        (await second.future)();
        await Future.wait([recovery, selection]);
        expect(mpv.state.tracks.subtitle.skip(2).map((t) => t.title), [
          'Track 7',
          'Track 7',
        ]);
        expect(session.serverSubtitleIndices['2'], 9);
        expect(session.serverSubtitleIndices['1'], isNot(9));
        await session.selectServerSubtitle(replacement);
        expect(mpv.state.track.subtitle.id, '2');
        expect(session.reportBody()['SubtitleStreamIndex'], 9);
        expect(prefs.getString('subtitle/fixture/disc'), 'server:9');
      },
    );
  }

  testWidgets('a slow sub-add cannot lend its ID to a same-title file', (
    tester,
  ) async {
    final release = Completer<void>();
    final additions = <void Function()>[];
    mpv.onAdd = (publish) async {
      additions.add(publish);
      if (additions.length == 1) await release.future;
    };
    Future<void> select(String path) => session.selectSubtitle(
      SubtitleTrack.uri('file:///fixture/$path', title: 'Same', language: 'en'),
    );

    final first = select('a');
    await tester.pump(const Duration(seconds: 4));
    var confirmed = false;
    final second = select('b').whenComplete(() => confirmed = true);
    await tester.pump();
    expect(additions, hasLength(1));
    release.complete();
    await tester.pump();
    expect(additions, hasLength(1));
    additions.first();
    await tester.pump(const Duration(milliseconds: 100));
    expect(additions, hasLength(2));
    expect(confirmed, isFalse);
    additions.last();
    await tester.pump(const Duration(milliseconds: 100));
    expect(confirmed, isTrue);
    await Future.wait([first, second]);
  });

  testWidgets('a missing ID times out three seconds after sub-add returns', (
    tester,
  ) async {
    mpv.onAdd = (_) => Future<void>.delayed(const Duration(seconds: 2));
    var finished = false;
    final selection = session
        .selectSubtitle(mpv.state.track.subtitle)
        .whenComplete(() => finished = true);
    await tester.pump(const Duration(seconds: 4));
    expect(finished, isFalse);
    await tester.pump(const Duration(seconds: 1));
    expect(finished, isTrue);
    await selection;
  });

  testWidgets('a rejected sub-add releases the queue immediately', (
    tester,
  ) async {
    final track = mpv.state.track.subtitle;
    final error = StateError('sub-add rejected');
    mpv.onAdd = (_) => throw error;
    final failure = expectLater(
      session.selectSubtitle(track),
      throwsA(same(error)),
    );
    await tester.pump();
    mpv.onAdd = null;
    final retry = session.selectSubtitle(track);
    await tester.pump();
    expect(mpv.state.tracks.subtitle.last.id, '2');
    await Future.wait([failure, retry]);
  });

  test('stop releases a pending sub-add and skips queued files', () async {
    final submitted = Completer<void>();
    final release = Completer<void>();
    mpv.onAdd = (_) {
      submitted.complete();
      return release.future;
    };
    final first = session.selectServerSubtitle(sidecar(9));
    await submitted.future;
    final track = SubtitleTrack.uri('file:///fixture/queued');
    final queued = session.selectSubtitle(track);
    try {
      await Future.wait([first, queued, session.stop()])
          .timeout(const Duration(seconds: 2));
    } finally {
      release.complete();
    }
    expect(mpv.writes, isNot(contains(track)));
    expect(session.serverSubtitleIndices.values, isNot(contains(9)));
    expect(prefs.getString('subtitle/fixture/disc'), 'server:7');
  });

  for (final waitFor in ['command', 'ID']) {
    test(
      'a source change interrupts the wait for the old sub-add $waitFor',
      () async {
        final submitted = Completer<void>();
        final release = Completer<void>();
        mpv.onAdd = (_) async {
          submitted.complete();
          if (waitFor == 'command') await release.future;
        };
        mpv.events.failVideo();
        await submitted.future.timeout(const Duration(seconds: 5));
        mpv.onAdd = null;
        try {
          await session
              .selectSource('other', Duration.zero)
              .timeout(const Duration(seconds: 2));
          await session
              .selectServerSubtitle(sidecar(9, title: 'Track 7'))
              .timeout(const Duration(seconds: 2));
        } finally {
          release.complete();
        }
        await Future<void>.delayed(Duration.zero);
        expect(session.serverSubtitleIndices, {'1': 9});
        expect(session.reportBody()['SubtitleStreamIndex'], 9);
        expect(prefs.getString('subtitle/fixture/other'), 'server:9');
        expect(prefs.getString('subtitle/fixture/disc'), 'server:7');
      },
    );
  }

  test(
    'a late cached selection cannot save the same index on another source',
    () async {
      final started = Completer<void>();
      final release = Completer<void>();
      mpv.onCachedSelection = () {
        started.complete();
        return release.future;
      };
      final selection = session.selectServerSubtitle(sidecar(7));
      await started.future;
      await session.selectSource('other', Duration.zero);
      await session.selectServerSubtitle(sidecar(7), restoring: true);
      release.complete();
      await selection;
      expect(session.reportBody()['SubtitleStreamIndex'], 7);
      expect(prefs.getString('subtitle/fixture/other'), isNull);
      expect(prefs.getString('subtitle/fixture/disc'), 'server:7');
    },
  );

  test(
    'renaming the server during import keeps Download B as the sync target',
    () async {
      final importing = session.importSubtitle(
        'Download B',
        'en',
        utf8.encode(_text),
      );
      final renamed = Server.fromJson({
        ...fixtureServer.toJson(),
        'name': 'Renamed',
      });
      app.servers = [renamed];
      await app.select(renamed);
      await importing;
      expect(session.syncTargets, ['Download B']);
      expect(
        mpv.state.track.subtitle.id,
        session.importedCaptions['Download B']?.uri.toString(),
      );
      await correctSubtitle();
      expect(session.canUndoSync(0), isTrue);
      expect(session.syncTargets, ['Download B']);
      expect(session.reportBody()['SubtitleStreamIndex'], isNull);
    },
  );

  for (final rename in [true, false]) {
    test(
      'pending download checks login after changing ${rename ? 'name' : 'token'}',
      () async {
        api.pending = Completer<void>();
        final selection = session.selectServerSubtitle(sidecar(9));
        app.servers = [
          Server.fromJson({
            ...fixtureServer.toJson(),
            if (rename) 'name': 'Renamed' else 'token': 'new-session',
          }),
        ];
        api.pending!.complete();
        await selection;
        final expected = rename ? 9 : 7;
        expect(session.reportBody()['SubtitleStreamIndex'], expected);
        expect(prefs.getString('subtitle/fixture/disc'), 'server:$expected');
      },
    );
  }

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
