import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';
import 'package:jellume/player/apple_tv_player.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/sync/trakt_coordinator.dart';
import 'package:jellume/sync/trakt_progress.dart';
import 'package:jellume/sync/trakt_store.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/detail.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';

import 'support/fixture_api.dart';
import 'support/trakt_fixture.dart';
import 'support/trakt_widgets.dart';

class _Library extends FixtureApi {
  final MediaItem detail;
  _Library(this.detail);
  @override
  Future<MediaItem> item(String id, RequestScope scope) async => detail;
  @override
  Future<MediaPage> similar(
    String id,
    RequestScope scope, {
    int? limit,
  }) async => MediaPage([], 0);

  @override
  Future<Object?> post(
    String path, {
    Object? body,
    Json params = const {},
    RequestScope? scope,
  }) async => path.endsWith('/PlaybackInfo')
      ? {
          'PlaySessionId': 'fixture',
          'MediaSources': [
            {
              'Id': 'source',
              'Container': 'mp4',
              'SupportsDirectPlay': true,
              'MediaStreams': [
                {'Index': 0, 'Type': 'Video', 'Codec': 'h264'},
                {'Index': 1, 'Type': 'Audio', 'Codec': 'aac'},
              ],
            },
          ],
        }
      : {};
}

class _DelayedPlayer extends AppleTvPlayer {
  _DelayedPlayer(PlayerConfiguration configuration)
    : super(configuration: configuration);
  final opened = Completer<void>();
  final seeks = <Duration>[];
  int ignoredSeeks = 0;
  @override
  Future<Json?> capabilities() async => {};
  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    state = PlayerState(
      position: (playable as Media).start ?? Duration.zero,
      playing: play,
    );
    opened.complete();
  }

  void measure(Duration duration) {
    state = state.copyWith(duration: duration);
    durationController.add(duration);
  }

  void transientDecoderError() => errorController.add('switching decoder');

  @override
  Future<void> play() async => state = state.copyWith(playing: true);
  @override
  Future<void> seek(Duration duration) async {
    seeks.add(duration);
    if (seeks.length <= ignoredSeeks) return;
    state = state.copyWith(position: duration);
  }

  @override
  Future<void> stop() async => state = PlayerState();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const runtime = Duration(minutes: 90);
  const seek = Duration(minutes: 2);
  late TraktFixture remote;
  late AppState app;
  late _Library api;
  MediaItem unknown({int seconds = 0, DateTime? at, int tmdb = 101}) {
    final data = movie(id: '123', seconds: seconds, at: at, tmdb: tmdb).data;
    data.remove('RunTimeTicks');
    return MediaItem({
      ...data,
      'MediaSources': [
        {'Id': 'source'},
      ],
    });
  }

  Future<TraktPlan?> plan(MediaItem item, {bool restart = false}) =>
      app.trakt.prepare(fixtureServer, item, RequestScope(), restart: restart);
  setUp(() async {
    remote = TraktFixture()..seed();
    api = _Library(unknown());
    remote.playback.addAll([
      paused(remote.now, 48 * 100 / 140, tmdb: 202, minutes: 140),
      paused(remote.now, 2 * 100 / 90, minutes: 90),
    ]);
    app = await remote.app(library: api);
    app.settings = {
      ...AppState.defaults,
      'showPreviewImage': false,
      'language': 'zh-Hans',
    };
  });
  tearDown(() async {
    await app.trakt.drained;
    app.dispose();
  });

  test(
    'an exact match previews Trakt progress without inventing a server runtime',
    () async {
      final item = unknown();
      final start = await plan(item);
      expect(start?.source, TraktSource.trakt);
      expect(start?.position, seek);
      final preview = app.current(fixtureServer, item);
      expect(preview.positionTicks, 1200000000);
      expect(preview.progress, closeTo(2 / 90, 0.0001));
      expect(item.ticks, 0);
      expect(item.positionTicks, 0);
      expect(app.current(fixtureServer, unknown(tmdb: 909)).positionTicks, 0);
      expect(
        app.current(fixtureServer, unknown(tmdb: 202)).positionTicks,
        const Duration(minutes: 48).inMicroseconds * 10,
      );
      expect(remote.scrobbles, isEmpty);
    },
  );

  test(
    'an estimated position is scaled only for a verified compatible cut',
    () async {
      final item = unknown(
        seconds: 20,
        at: remote.now.subtract(const Duration(minutes: 10)),
      );
      final start = (await plan(item))!;
      expect(start.needsRuntime, isTrue);
      expect(
        app.trakt.match(fixtureServer, item)?.status,
        TraktMatch.estimated,
      );
      expect(start.measured(Duration.zero), isNull);
      expect(start.measured(const Duration(minutes: 95)), isNull);
      final measured = start.measured(const Duration(minutes: 93))!;
      expect(measured.needsRuntime, isFalse);
      expect(measured.position, const Duration(seconds: 124));
      expect(
        measured.choose(TraktSource.server).position,
        const Duration(seconds: 20),
      );
      expect(
        start.measured(const Duration(minutes: 94, seconds: 30))?.position,
        const Duration(seconds: 126),
      );
      final switched = Server.fromJson({
        ...fixtureServer.toJson(),
        'id': 'another',
      });
      app.servers.add(switched);
      await app.select(switched);
      await app.trakt.configure(enabled: true);
      expect(app.trakt.begin(measured, runtime), isNull);
      expect(remote.scrobbles, isEmpty);
    },
  );

  test(
    'ambiguous edits keep two distinct absolute positions and require a choice',
    () async {
      final item = unknown(seconds: 24);
      final start = (await plan(item))!;
      expect(start.source, TraktSource.ask);
      expect(
        start.choose(TraktSource.server).position,
        const Duration(seconds: 24),
      );
      expect(start.choose(TraktSource.trakt).position, seek);
      expect(app.trakt.begin(start, runtime), isNull);
    },
  );

  test(
    'a short older server start is compared using its absolute time',
    () async {
      final older = unknown(
        seconds: 20,
        at: remote.now.subtract(const Duration(minutes: 8)),
      );
      final start = await plan(older);
      expect(start?.source, TraktSource.trakt);
      expect(start?.position, seek);
      expect(
        start?.choose(TraktSource.server).position,
        const Duration(seconds: 20),
      );
      expect((await plan(older, restart: true))?.source, TraktSource.server);
      remote.now = remote.now.add(const Duration(minutes: 8));
      final newer = unknown(seconds: 10, at: remote.now);
      expect((await plan(newer))?.position, const Duration(seconds: 10));
      app.trakt.mark(fixtureServer, older);
      expect((await plan(older))?.source, TraktSource.server);
    },
  );

  test(
    'browse and unknown duration never upload an estimated position',
    () async {
      final item = unknown();
      api.onQuery = (_, _) async => MediaPage([item], 1);
      final home = await app.resumePage(fixtureServer, 0, RequestScope());
      expect(home.items, hasLength(1));
      expect(
        app.current(fixtureServer, home.items.single).positionTicks,
        1200000000,
      );
      final start = await plan(item);
      expect(app.trakt.begin(start, Duration.zero), isNull);
      expect(app.trakt.begin(start, const Duration(minutes: 140)), isNull);
      await app.trakt.drained;
      expect(remote.scrobbles, isEmpty);
      expect(
        TraktStore(
          app.preferences,
          app.trakt.account!,
          fixtureServer,
        ).snapshots,
        isEmpty,
      );
      expect(app.trakt.pending, 0);
    },
  );

  test('only a compatible measured duration can start scrobbling', () async {
    final item = unknown(
      seconds: 15,
      at: remote.now.subtract(const Duration(minutes: 8)),
    );
    final start = await plan(item);
    const actual = Duration(minutes: 91);
    final playback = app.trakt.begin(start, actual);
    expect(playback, isNotNull);
    playback!.update(seek, actual, playing: true);
    await app.trakt.drained;
    final saved = TraktStore(
      app.preferences,
      app.trakt.account!,
      fixtureServer,
    ).snapshots.values.single;
    expect(saved.server.runtimeMs, actual.inMilliseconds);
    expect(saved.server.position(actual), const Duration(seconds: 15));
    expect(remote.scrobbles.single.url.path, '/scrobble/start');
    playback.finish(seek, actual, completed: false);
    await app.trakt.drained;
    expect(remote.scrobbles.last.url.path, '/scrobble/stop');
  });

  test('a first viewing with unknown duration records once the player has measured it', () async {
    remote.playback.clear();
    final item = unknown(seconds: 20);
    final start = await plan(item);
    expect(start?.position, const Duration(seconds: 20));
    expect(app.trakt.begin(start, Duration.zero), isNull);
    expect(app.trakt.begin(start, runtime), isNotNull);
  });

  test('a history entry without a pause permits a measured rewatch', () async {
    remote.playback.clear();
    remote.history.add(watchedAt(remote.now.subtract(const Duration(days: 1))));
    final start = await plan(unknown(seconds: 20));
    expect(start?.source, TraktSource.server);
    expect(start?.position, const Duration(seconds: 20));
    expect(app.trakt.begin(start, Duration.zero), isNull);
    expect(app.trakt.begin(start, runtime), isNotNull);
  });

  group('delayed playback duration', () {
    late PlaybackSession session;
    late _DelayedPlayer player;
    late Future<void> opening;
    const localPosition = Duration(seconds: 20);
    setUp(() async {
      final item = unknown(
        seconds: localPosition.inSeconds,
        at: remote.now.subtract(const Duration(minutes: 12)),
      );
      session = PlaybackSession(
        app: app,
        server: fixtureServer,
        item: item,
        traktPlan: await plan(item),
        appleTv: true,
        appleTvPlayerFactory: (config) => player = _DelayedPlayer(config),
      );
      opening = session.open();
      await player.opened.future.timeout(const Duration(seconds: 3));
      await drain();
      expect(player.state.position, localPosition);
      expect(player.state.playing, isFalse);
      expect(remote.scrobbles, isEmpty);
    });
    tearDown(() async {
      await session.stop();
      session.dispose();
    });
    test('seeks once before play and ignores later duration changes', () async {
      player.measure(runtime);
      await opening;
      expect(session.error, isNull);
      expect(player.state.playing, isTrue);
      expect(session.lastPosition, seek);
      player.measure(const Duration(minutes: 91));
      await drain();
      expect(player.seeks, [seek]);
      await app.trakt.drained;
      expect(remote.scrobbles.single.url.path, '/scrobble/start');
    });
    test('closing during verification cancels the wait and the seek', () async {
      await session.stop().timeout(const Duration(seconds: 2));
      await opening;
      expect(player.seeks, isEmpty);
      expect(remote.scrobbles, isEmpty);
    });
    test('only confirms a seek after the playback head really moved', () async {
      player.ignoredSeeks = 1;
      player.measure(runtime);
      await drain();
      expect(player.seeks, [seek]);
      expect(session.lastPosition, localPosition);
      expect(player.state.playing, isFalse);
      expect(remote.scrobbles, isEmpty);
      await opening;
      expect(player.seeks, [seek, seek]);
      expect(player.state.position, seek);
      expect(session.lastPosition, seek);
      await app.trakt.drained;
      expect(remote.scrobbles.single.url.path, '/scrobble/start');
    });
    test(
      'an ignored seek never reports a position the player did not reach',
      () async {
        player.ignoredSeeks = 2;
        player.measure(runtime);
        await opening;
        expect(player.seeks, [seek, seek]);
        expect(player.state.position, localPosition);
        expect(session.lastPosition, localPosition);
        expect(player.state.playing, isTrue);
        await session.stop();
        await app.trakt.drained;
        expect(remote.scrobbles, isEmpty);
      },
    );
    test(
      'a recoverable decoder error does not discard the resume point',
      () async {
        player.transientDecoderError();
        await drain();
        player.measure(runtime);
        await opening;
        expect(player.seeks, [seek]);
        expect(session.lastPosition, seek);
      },
    );
    test(
      'a server switch while waiting invalidates the previous position',
      () async {
        final other = Server.fromJson({
          ...fixtureServer.toJson(),
          'id': 'other',
        });
        app.servers.add(other);
        await app.select(other);
        player.measure(runtime);
        await opening;
        expect(session.ready, isFalse);
        expect(player.seeks, isEmpty);
        expect(remote.scrobbles, isEmpty);
      },
    );
    test(
      'a late duration after timeout cannot overwrite a newer pause',
      () async {
        await opening.timeout(const Duration(seconds: 12));
        expect(player.state.playing, isTrue);
        expect(session.lastPosition, localPosition);
        player.measure(runtime);
        await drain();
        expect(player.seeks, isEmpty);
        await session.stop();
        await app.trakt.drained;
        expect(remote.scrobbles, isEmpty);
        expect(app.trakt.pending, 0);
      },
    );
  });

  test('unmatched IDs, incompatible cuts, and disabled resume keep server progress', () async {
    final item = unknown(seconds: 15);
    remote.playback[1] = paused(remote.now, 25, minutes: 0);
    expect((await plan(item))?.source, isNot(TraktSource.trakt));
    expect(app.current(fixtureServer, item).positionTicks, 150000000);
    remote.playback[1] = paused(remote.now, 25, minutes: 90);
    final cut = MediaItem({
      ...item.data,
      'RunTimeTicks': 0,
      'MediaSources': [
        {'RunTimeTicks': '84000000000'},
      ],
    });
    expect((await plan(cut))?.source, TraktSource.incompatible);
    final missing = MediaItem({...item.data, 'ProviderIds': {}});
    expect(await plan(missing), isNull);
    await app.trakt.configure(resume: false);
    expect((await plan(item))?.position, const Duration(seconds: 15));
    expect(app.current(fixtureServer, item).positionTicks, 150000000);
  });

  testWidgets(
    'detail page shows Continue 02:00 when all server runtimes are missing',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        AppScope(
          state: app,
          child: MaterialApp(
            home: DetailPage(server: fixtureServer, initial: api.detail),
          ),
        ),
      );
      await advance(tester, const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(find.textContaining('02:00'), findsOneWidget);
      expect(find.textContaining('48:00'), findsNothing);
      await tester.drag(
        find.byType(CustomScrollView).first,
        const Offset(0, -600),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Trakt · 已估算续播位置，播放前核对片长 · TMDB 101'),
        findsOneWidget,
      );
      expect(remote.scrobbles, isEmpty);
    },
  );
}
