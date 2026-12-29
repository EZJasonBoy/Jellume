import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/playback_quality.dart';
import 'package:jellume/core/series_preferences.dart';
import 'package:jellume/core/subtitles.dart';
import 'package:jellume/player/apple_tv_player.dart';
import 'package:jellume/player/session.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

enum _OpenStep { negotiation, decoder, rate }

class _App extends FixtureApp {
  _App(super.preferences, super.fixture);

  bool get listening => hasListeners;
  final connections = <Server>{};
  MediaApi? transport;

  @override
  MediaApi api(Server server) {
    connections.add(server);
    return transport ?? super.api(server);
  }
}

Json _source(String id, int index) => {
  'Id': id,
  'Container': 'mp4',
  'SupportsDirectPlay': true,
  'SupportsTranscoding': true,
  'TranscodingUrl':
      '/master.m3u8?SegmentContainer=mp4&VideoCodec=h264'
      '&AudioCodec=aac&AllowVideoStreamCopy=false',
  'MediaStreams': [
    {'Type': 'Video', 'Codec': 'h264', 'Index': 0},
    {'Type': 'Audio', 'Codec': 'aac', 'Index': index, 'Language': 'eng'},
  ],
};

class _Api extends FixtureApi {
  _Api(String protocol, String? address)
    : connection = Server.fromJson({
        ...fixtureServer.toJson(),
        'protocol': protocol,
        'address': ?address,
      });

  final Server connection;
  @override
  Server get server => connection;

  final sources = [_source('first', 2), _source('second', 9)];
  final requests =
      <({String path, Json params, Json body, RequestScope scope})>[];
  final reports = <Json>[];
  final events = <String>[];
  final subtitleDownload = Completer<RequestScope>();
  Future<void> Function()? onRequest;
  bool allowTranscode = true;

  @override
  Future<Uint8List> subtitleBytes(Uri address, RequestScope scope) async {
    subtitleDownload.complete(scope);
    await scope.delay(const Duration(minutes: 1));
    throw StateError('The stale subtitle download was not cancelled');
  }

  @override
  Future<bool> allowsVideoTranscoding(RequestScope scope) async =>
      allowTranscode;

  @override
  Future<Object?> post(
    String path, {
    Object? body,
    Json params = const {},
    RequestScope? scope,
  }) async {
    final data = object(body);
    if (path.endsWith('/PlaybackInfo')) {
      events.add('request ${data['MediaSourceId']}');
      requests.add((path: path, params: params, body: data, scope: scope!));
      final id = 's${requests.length}';
      await onRequest?.call();
      return {'PlaySessionId': id, 'MediaSources': sources};
    }
    events.add('$path ${data['PlaySessionId']}');
    reports.add(data);
    return {};
  }

  @override
  Future<String> request(
    String method,
    String path, {
    Json params = const {},
    Object? body,
    RequestScope? scope,
    bool redirects = true,
    int maxBytes = 32 * 1024 * 1024,
  }) async {
    events.add('$method $path ${params['PlaySessionId']}');
    return '';
  }
}

class _Player extends AppleTvPlayer {
  _Player(PlayerConfiguration configuration, this.events)
    : super(configuration: configuration);

  final List<String> events;
  final starts = <Media>[];
  Future<void> Function()? onOpen;
  Future<void> Function()? onRate;
  Object? stopError;

  void emitPosition(int seconds) {
    state = state.copyWith(position: Duration(seconds: seconds));
    positionController.add(state.position);
  }

  void emitError(String message) => errorController.add(message);

  @override
  Future<Json?> capabilities() async => null;

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    starts.add(playable as Media);
    events.add('open');
    await onOpen?.call();
    playbackRequested = play;
    state = PlayerState(playing: play, duration: const Duration(minutes: 20));
  }

  @override
  Future<void> setRate(double rate) async {
    await onRate?.call();
    await super.setRate(rate);
  }

  @override
  Future<void> pause() async {
    playbackRequested = false;
    state = state.copyWith(playing: false);
  }

  @override
  Future<void> stop() async {
    events.add('stop');
    if (stopError case final error?) throw error;
    state = PlayerState();
  }
}

// Inject the same in-memory backend for both routes. After construction,
// let PlaybackSession.open select the mobile route without loading libmpv.
class _MobileSession extends PlaybackSession {
  _MobileSession({
    required super.app,
    required super.server,
    required super.item,
    required super.appleTvPlayerFactory,
  }) : super(appleTv: true, requestedSource: 'second') {
    _mobile = true;
  }

  bool _mobile = false;
  @override
  AppleTvPlayer? get appleTvPlayer => _mobile ? null : super.appleTvPlayer;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('login comparison includes the endpoint, server, user and token', () {
    expect(fixtureServer.sameLogin(null), isFalse);
    for (final key in ['id', 'userId', 'address', 'token']) {
      final other = Server.fromJson({
        ...fixtureServer.toJson(),
        key: 'changed',
      });
      expect(fixtureServer.sameLogin(other), isFalse, reason: key);
    }
    final renamed = Server.fromJson({...fixtureServer.toJson(), 'name': 'new'});
    expect(fixtureServer.sameLogin(renamed), isTrue);
  });

  late _Api api;
  late _Player player;
  late _App app;
  late PlaybackSession session;

  Future<void> setup({
    bool tv = false,
    String protocol = 'jellyfin',
    String? address,
  }) async {
    SharedPreferences.setMockInitialValues({});
    api = _Api(protocol, address);
    app = _App(await SharedPreferences.getInstance(), api)
      ..servers = [api.server];
    final item = MediaItem({
      'Id': 'episode/a b',
      'Type': 'Episode',
      'SeriesId': 'show',
      'MediaSources': [...api.sources],
    });
    _Player create(PlayerConfiguration config) =>
        player = _Player(config, api.events);
    session = tv
        ? PlaybackSession(
            app: app,
            server: api.server,
            item: item,
            appleTv: true,
            appleTvPlayerFactory: create,
          )
        : _MobileSession(
            app: app,
            server: api.server,
            item: item,
            appleTvPlayerFactory: create,
          );
    addTearDown(() async {
      await session.stop();
      session.dispose();
      app.dispose();
    });
  }

  test(
    'decoder ticks update progress but never overwrite a cast position',
    () async {
      await setup();
      await session.open();
      var rebuilds = 0;
      session.addListener(() => rebuilds++);
      final progress = session.progress.value;
      player.emitPosition(14);
      await pumpEventQueue();
      expect(session.lastPosition, const Duration(seconds: 14));
      expect(session.hasValidPosition, isTrue);
      expect(session.progress.value, greaterThan(progress));
      expect(rebuilds, 0);

      session.recordRemotePosition(const Duration(seconds: 23), paused: true);
      player.emitPosition(15);
      await pumpEventQueue();
      expect(session.lastPosition, const Duration(seconds: 23));
      session.releaseCastPosition();
      player.emitPosition(16);
      await pumpEventQueue();
      expect(session.lastPosition, const Duration(seconds: 16));
    },
  );

  test('decoder diagnostics stay bounded and redact native errors', () async {
    await setup();
    await session.open();
    for (var i = 0; i < 24; i++) {
      player.emitError('e$i https://media.invalid/test ${api.server.token}');
    }
    await pumpEventQueue();
    expect(session.diagnostics, hasLength(20));
    expect(session.diagnostics.first, startsWith('e4 '));
    expect(session.diagnostics.last, startsWith('e23 '));
    expect(session.diagnostics.join(), isNot(contains(api.server.token)));
    expect(session.diagnostics.join(), isNot(contains('media.invalid')));
    expect(session.error, isNull);
  });

  test(
    'repeated errors cannot keep restarting the stalled clock grace period',
    () async {
      await setup();
      await session.open();
      player.emitError('initial failure');
      await pumpEventQueue();
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      player.emitError('repeated failure');
      await pumpEventQueue();
      await Future<void>.delayed(const Duration(milliseconds: 1000));
      expect(session.error, isFormatException);
      await session.retry();
      expect(session.error, isNull);
    },
  );

  for (final protocol in ['emby', 'jellyfin']) {
    test(
      'mobile $protocol preserves original and fixed PlaybackInfo payloads',
      () async {
        await setup(protocol: protocol);
        await SeriesPreferences.forItem(
          app.preferences,
          api.server,
          session.item,
        )!.saveAudio(TrackFeatures('eng', null));
        for (final limit in [5000000, null]) {
          final fixed = limit != null;
          await session.open(maxBitrate: limit, sourceId: fixed ? null : '');
          expect(session.error, isNull);
          final request = api.requests.last;
          final options = {
            ...playbackQualityOptions(limit),
            'UserId': api.server.userId,
            if (fixed) 'MediaSourceId': 'second',
            if (fixed) 'AudioStreamIndex': 9,
            'SubtitleStreamIndex': -1,
          };
          expect(request.path, '/Items/episode%2Fa%20b/PlaybackInfo');
          expect(
            jsonEncode(request.params),
            jsonEncode(protocol == 'emby' ? options : {}),
          );
          expect(
            jsonEncode(request.body),
            jsonEncode({
              ...options,
              'DeviceProfile': {
                'Name': 'Jellume mpv Mobile',
                'MaxStreamingBitrate': limit ?? 2147483647,
                'MaxStaticBitrate': 2147483647,
                'DirectPlayProfiles': originalPlayProfiles,
                'TranscodingProfiles': [
                  if (fixed)
                    {
                      'Container': 'ts',
                      'Type': 'Video',
                      'VideoCodec': 'h264',
                      'AudioCodec': 'aac,mp3',
                      'Protocol': 'hls',
                      'Context': 'Streaming',
                      'MaxAudioChannels': '6',
                    },
                ],
                'SubtitleProfiles': mobileSubtitleProfiles(directPlay: !fixed),
              },
            }),
          );
          expect(session.source?['Id'], fixed ? 'second' : 'first');
          final media = player.starts.last;
          expect(Uri.parse(media.uri).host, '127.0.0.1');
          expect(media.uri, isNot(contains(api.server.token)));
          expect(
            media.httpHeaders,
            fixed ? {'User-Agent': api.userAgent} : null,
          );
        }
      },
    );
  }

  test('mobile reuses the network preset but rechecks permission on version changes', () async {
    await setup();
    const network = MethodChannel('app.altriayu.jellume/playback_network');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var queries = 0;
    messenger.setMockMethodCallHandler(network, (_) async {
      queries++;
      return 'wifi';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(network, null));
    app.settings[defaultWifiBitrateSetting] = 5000000;
    await session.open(useBitratePreset: true);
    expect(session.bitrate, 5000000);
    api.allowTranscode = false;
    await session.selectSource('first', const Duration(seconds: 31));
    expect(session.bitrate, isNull);
    expect(session.transcode, isFalse);
    api.allowTranscode = true;
    await session.retry();
    expect(session.error, isNull);
    expect(session.source?['Id'], 'first');
    expect(session.bitrate, 5000000);
    expect(player.starts.last.start, const Duration(seconds: 31));
    expect(queries, 1);
  });

  test(
    'mobile rejects a missing version or unusable transcode before opening',
    () async {
      await setup();
      await session.open(sourceId: 'missing');
      expect((session.error as FormatException).message, '服务器没有返回可用的媒体版本');
      final selected = api.sources.last;
      final url = selected.remove('TranscodingUrl');
      await session.open(sourceId: 'second', maxBitrate: 5000000);
      expect((session.error as FormatException).message, '服务器无法提供所选码率，请检查转码权限');
      expect(player.starts, isEmpty);
      expect(api.reports, isEmpty);
      expect(api.events.where((e) => e.startsWith('DELETE')), [
        'DELETE /Videos/ActiveEncodings s2',
      ]);
      selected['TranscodingUrl'] = url;
      await session.retry();
      expect(session.ready, isTrue);
      expect(session.transcode, isTrue);
      expect(api.reports.single['MediaSourceId'], 'second');
    },
  );

  test(
    'mobile retires the negotiated encoder if URL validation fails',
    () async {
      await setup();
      api.sources.last['TranscodingUrl'] = 'ftp://fixture.invalid/master.m3u8';
      await session.open(maxBitrate: 5000000);
      expect(session.error, isA<FormatException>());
      await session.open(sourceId: 'first');
      expect(session.ready, isTrue);
      expect(api.events, [
        'request second',
        'stop',
        'DELETE /Videos/ActiveEncodings s1',
        'request first',
        'open',
        '/Sessions/Playing s2',
      ]);
    },
  );

  Future<void> rememberSubtitle() async {
    (api.sources.last['MediaStreams'] as List).add({
      'Type': 'Subtitle',
      'Index': 7,
      'IsExternal': true,
      'Codec': 'srt',
      'Language': 'eng',
    });
    await app.preferences.setString('subtitle/fixture/second', 'server:7');
  }

  Future<RequestScope> pendingSubtitle(Future<void> pending) async {
    await Future.any([pending, api.subtitleDownload.future]);
    expect(api.subtitleDownload.isCompleted, isTrue);
    final download = await api.subtitleDownload.future;
    expect(download.cancelled, isFalse);
    return download;
  }

  void expectRetired() {
    expect(app.listening, isFalse);
    expect(app.connections, {api.server});
    expect(session.ready, isFalse);
    expect(session.loading, isFalse);
    expect(session.source, isNull);
    expect(session.playSessionId, isNull);
    expect(session.transcode, isFalse);
    expect(session.error, isA<Cancelled>());
  }

  Future<void> switchAccount() async {
    final other = Server.fromJson({
      ...api.server.toJson(),
      'id': 'other',
      'userId': 'another-user',
    });
    app.servers = [api.server, other];
    await app.select(other);
  }

  test(
    'mobile cancels a remembered subtitle before queuing the next version',
    () async {
      await setup();
      await rememberSubtitle();
      await session.open(sourceId: 'first', maxBitrate: 5000000);
      final pending = session.open(sourceId: 'second', maxBitrate: 5000000);
      final download = await pendingSubtitle(pending);
      final latest = session.open(sourceId: 'first');
      expect(download.cancelled, isTrue);
      await Future.wait([pending, latest]);
      expect(session.ready, isTrue);
      expect(session.error, isNull);
      expect(session.source?['Id'], 'first');
      expect(api.events, [
        'request first',
        'open',
        '/Sessions/Playing s1',
        'stop',
        '/Sessions/Playing/Stopped s1',
        'DELETE /Videos/ActiveEncodings s1',
        'request second',
        'open',
        'stop',
        'DELETE /Videos/ActiveEncodings s2',
        'request first',
        'open',
        '/Sessions/Playing s3',
      ]);
    },
  );

  test(
    'tvOS fallback pins the plan and ignores callbacks from the failed decoder',
    () async {
      await setup(tv: true);
      api.sources.last = _source('second', 19);
      late void Function(Object?) staleFailure;
      final hardware = <bool>[];
      player.onOpen = () async {
        hardware.add(player.preferHardware);
        if (!player.useLocalDecoder) {
          staleFailure = player.onTerminalError!;
          throw const FormatException('decoder');
        }
        if (player.preferHardware) {
          throw TvLocalFailure.from(
            PlatformException(
              code: 'local-playback',
              details: {'stage': 'output'},
            ),
            'open',
          );
        }
        player.localAudioTracks[19] = AudioTrack('1', 'English', 'eng');
      };
      const resume = Duration(seconds: 38);
      await session.open(sourceId: 'second', position: resume);
      expect(session.error, isNull);
      expect(player.useLocalDecoder, isTrue);
      expect(hardware, [true, true, false]);
      expect(app.flag('preferHwDecode'), isTrue);
      expect(player.starts.map((media) => media.start), everyElement(resume));
      expect(api.requests.map((r) => r.body['MediaSourceId']), [
        'second',
        'second',
        'second',
      ]);
      expect(api.requests.map((r) => r.body['AudioStreamIndex']), [9, 19, 19]);
      expect(api.reports.single['PlaySessionId'], 's3');
      staleFailure(const ApiException(403));
      expect(session.ready, isTrue);
      expect(session.mediaGeneration, 1);
    },
  );

  test(
    'tvOS does not retry an authorization failure with another decoder',
    () async {
      await setup(tv: true);
      const denied = ApiException(403);
      player.onOpen = () async => throw denied;
      await session.open(sourceId: 'second');
      expect(session.error, same(denied));
      expect(api.events, ['request second', 'open', 'stop']);
    },
  );

  test(
    'a new mobile open does not inherit completion while restoring subtitles',
    () async {
      await setup();
      await session.open(sourceId: 'first');
      player.emitPosition(90);
      await pumpEventQueue();
      player.state = player.state.copyWith(completed: true);
      await switchAccount();
      await pumpEventQueue();
      expectRetired();
      await app.select(api.server);
      await rememberSubtitle();
      final opening = session.open(sourceId: 'second');
      await pendingSubtitle(opening);
      player.emitPosition(24);
      await pumpEventQueue();
      await Future.wait([opening, session.stop()]);
      final saved = app.itemPatch(api.server, session.item);
      expect(saved?['Played'], isFalse);
      expect(saved?['PlaybackPositionTicks'], 240000000);
    },
  );

  for (final tv in [false, true]) {
    final route = tv ? 'tvOS' : 'mobile';

    test('$route accepts a renamed server with the same credentials', () async {
      await setup(tv: tv);
      api.onRequest = () async {
        final renamed = Server.fromJson({
          ...api.server.toJson(),
          'name': 'Renamed',
        });
        app.servers = [renamed];
        await app.select(renamed);
      };
      await session.open(sourceId: 'second');
      expect(session.ready, isTrue);
      expect(api.reports.single['MediaSourceId'], 'second');
      await session.stop();
      expect(app.listening, isFalse);
    });

    test('$route retires active playback when the account changes', () async {
      await setup(tv: tv);
      await session.open(sourceId: 'first', maxBitrate: 5000000);
      player.emitPosition(33);
      await pumpEventQueue();
      final generation = session.mediaGeneration;
      final retired = Completer<void>();
      session.addListener(() {
        if (session.error is Cancelled && !retired.isCompleted) {
          retired.complete();
        }
      });
      await switchAccount();
      await app.select(api.server);
      await retired.future.timeout(const Duration(seconds: 2));
      expect(session.mediaGeneration, greaterThan(generation));
      expectRetired();
      expect(player.state.playing, isFalse);
      expect(api.events.where((e) => e == 'stop'), hasLength(1));
      await session.stop();
      expect(app.historyRevision(api.server), 1);
      expect(
        app.itemPatch(api.server, session.item)?['PlaybackPositionTicks'],
        330000000,
      );
      expect(api.events.where((e) => e.endsWith('Stopped s1')), hasLength(1));
      expect(api.events.where((e) => e.endsWith('Encodings s1')), hasLength(1));
    });

    test(
      '$route keeps completion on the original login after retirement',
      () async {
        await setup(tv: tv);
        await session.open();
        player.emitPosition(33);
        await pumpEventQueue();
        player.state = player.state.copyWith(completed: true);
        await switchAccount();
        await pumpEventQueue();
        expectRetired();
        await session.stop();
        expect(app.historyRevision(app.active!), 0);
        expect(app.itemPatch(api.server, session.item)?['Played'], isTrue);
      },
    );

    test(
      '$route releases a late encoder over HTTP even if the page exits',
      () async {
        final previous = HttpOverrides.current;
        HttpOverrides.global = null;
        addTearDown(() => HttpOverrides.global = previous);
        final host = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => host.close(force: true));
        await setup(tv: tv, address: 'http://127.0.0.1:${host.port}/proxy');
        final transport = app.transport = MediaApi(api.server);
        addTearDown(transport.close);
        final pending = Completer<HttpResponse>();
        final deletes = <String?>[];
        host.listen((request) async {
          await request.drain<void>();
          if (request.method == 'POST' &&
              request.uri.path.endsWith('/PlaybackInfo')) {
            pending.complete(request.response);
            return;
          }
          if (request.method == 'DELETE' &&
              request.uri.path == '/proxy/Videos/ActiveEncodings') {
            deletes.add(request.uri.queryParameters['PlaySessionId']);
          }
          request.response.statusCode = HttpStatus.noContent;
          await request.response.close();
        });
        final opening = session.open(maxBitrate: 5000000, sourceId: 'first');
        await Future.any([pending.future, opening])
            .timeout(const Duration(seconds: 3));
        expect(pending.isCompleted, isTrue, reason: '${session.error}');
        await switchAccount();
        final stopping = session.stop();
        await pumpEventQueue();
        final response = await pending.future;
        response.write(
          jsonEncode({'PlaySessionId': 'late', 'MediaSources': api.sources}),
        );
        await response.close();
        await Future.wait([opening, stopping]);
        expect(deletes, ['late']);
        expect(player.starts, isEmpty);
      },
    );

    test(
      '$route keeps the previous checkpoint while the next route opens',
      () async {
        await setup(tv: tv);
        await session.open(sourceId: 'first');
        player.emitPosition(83);
        await pumpEventQueue();
        final started = Completer<void>();
        api.onRequest = () {
          started.complete();
          return api.requests.last.scope.delay(const Duration(minutes: 1));
        };
        final opening = session.open(
          sourceId: 'second',
          position: const Duration(seconds: 8),
        );
        await started.future;
        await Future.wait([opening, session.stop()]);
        expect(
          app.itemPatch(api.server, session.item)?['PlaybackPositionTicks'],
          830000000,
        );
      },
    );

    test(
      '$route can switch away from a transport that ignores cancellation',
      () async {
        await setup(tv: tv);
        final started = Completer<RequestScope>();
        final release = Completer<void>();
        api.onRequest = () {
          started.complete(api.requests.single.scope);
          return release.future;
        };
        final opening = session.open(sourceId: 'first', maxBitrate: 5000000);
        final work = await started.future;
        api.onRequest = null;
        try {
          await session
              .open(sourceId: 'second')
              .timeout(const Duration(seconds: 3));
          expect(work.cancelled, isTrue);
          expect(session.ready, isTrue);
        } finally {
          release.complete();
          await opening;
        }
        await pumpEventQueue();
        expect(api.events.where((e) => e.startsWith('DELETE')), [
          'DELETE /Videos/ActiveEncodings s1',
        ]);
        expect(api.events.where((e) => e.contains('/Stopped')), isEmpty);
        await session.stop();
        expect(api.events.where((e) => e.contains('/Stopped')), [
          '/Sessions/Playing/Stopped s2',
        ]);
      },
    );

    test('$route bounds the wait for a stalled encoder negotiation', () async {
      await setup(tv: tv);
      final started = Completer<RequestScope>();
      api.onRequest = () {
        final work = api.requests.last.scope;
        started.complete(work);
        return work.delay(const Duration(minutes: 1));
      };
      final opening = session.open(maxBitrate: 5000000);
      final work = await started.future;
      await switchAccount();
      await Future.wait([opening, session.stop()])
          .timeout(const Duration(seconds: 3));
      expect(work.cancelled, isTrue);
      expect(player.starts, isEmpty);
    });

    test(
      '$route cancels a direct negotiation without waiting for a response',
      () async {
        await setup(tv: tv);
        final started = Completer<RequestScope>();
        api.onRequest = () {
          final work = api.requests.single.scope;
          started.complete(work);
          return work.delay(const Duration(minutes: 1));
        };
        final pending = session.open(sourceId: 'second');
        await Future.any([pending, started.future]);
        expect(started.isCompleted, isTrue);
        final work = await started.future;
        await switchAccount();
        expect(work.cancelled, isTrue);
        await pending;
        expectRetired();
        expect(api.events, ['request second']);
      },
    );

    test('$route retires queued opens across account changes', () async {
      await setup(tv: tv);
      final started = Completer<void>();
      final release = Completer<void>();
      api.onRequest = () {
        started.complete();
        return release.future;
      };
      final first = session.open(sourceId: 'first');
      await started.future;
      api.onRequest = null;
      final queued = session.open(sourceId: 'second');
      await switchAccount();
      await app.select(api.server);
      release.complete();
      await Future.wait([first, queued]);
      expect(api.events, ['request first']);
      expectRetired();
      await session.retry();
      expect(session.source?['Id'], 'second');
      expect(session.ready, isTrue);
    });

    test(
      '$route does not revive a negotiation when the account switches back',
      () async {
        await setup(tv: tv);
        await session.open(
          sourceId: 'first',
          maxBitrate: 5000000,
          position: const Duration(seconds: 42),
        );
        api.onRequest = () async {
          await switchAccount();
          await app.select(api.server);
        };
        await session.open(sourceId: 'second', maxBitrate: 5000000);
        expect(app.active, same(api.server));
        expect(api.reports.last['MediaSourceId'], 'first');
        expect(api.reports.last['PositionTicks'], 420000000);
        expect(api.events, [
          'request first',
          'open',
          '/Sessions/Playing s1',
          'stop',
          '/Sessions/Playing/Stopped s1',
          'DELETE /Videos/ActiveEncodings s1',
          'request second',
          'DELETE /Videos/ActiveEncodings s2',
        ]);
        expectRetired();
        api.onRequest = null;
        await session.retry();
        expect(session.ready, isTrue);
        expect(api.events.last, '/Sessions/Playing s3');
        expect(api.reports.last['MediaSourceId'], 'second');
      },
    );

    test(
      '$route cancels subtitle restoration on account change and only stops a reported start',
      () async {
        await setup(tv: tv);
        await rememberSubtitle();
        final pending = session.open(sourceId: 'second', maxBitrate: 5000000);
        final download = await pendingSubtitle(pending);
        await switchAccount();
        expect(download.cancelled, isTrue);
        await pending;
        expectRetired();
        expect(player.state.playing, isFalse);
        expect(api.events, [
          'request second',
          'open',
          if (tv) '/Sessions/Playing s1',
          'stop',
          if (tv) '/Sessions/Playing/Stopped s1',
          'DELETE /Videos/ActiveEncodings s1',
        ]);
      },
    );

    for (final limit in [null, 5000000]) {
      test(
        '$route drops a late PlaybackInfo after account change (limit $limit)',
        () async {
          await setup(tv: tv);
          api.onRequest = () async {
            app.servers = [
              Server.fromJson({...api.server.toJson(), 'token': 'rotated'}),
            ];
          };
          await session.open(sourceId: 'second', maxBitrate: limit);
          expect(player.starts, isEmpty);
          expectRetired();
          expect(api.events, [
            'request second',
            if (limit != null) 'DELETE /Videos/ActiveEncodings s1',
          ]);
          await session.stop();
          expect(api.reports, isEmpty);
          expect(
            api.events.where((event) => event.startsWith('DELETE')),
            hasLength(limit == null ? 0 : 1),
          );
        },
      );
    }

    test(
      '$route retires the old route if the account changes before the queue runs',
      () async {
        await setup(tv: tv);
        await session.open(
          sourceId: 'first',
          maxBitrate: 5000000,
          position: const Duration(seconds: 17),
        );
        final pending = session.open(sourceId: 'second');
        app.servers = [];
        player.stopError = StateError('failed to stop');
        await pending;
        expect(player.state.playing, isFalse);
        player.stopError = null;
        expect(api.events, [
          'request first',
          'open',
          '/Sessions/Playing s1',
          'stop',
          '/Sessions/Playing/Stopped s1',
          'DELETE /Videos/ActiveEncodings s1',
        ]);
        expect(api.reports.last['PositionTicks'], 170000000);
        expectRetired();
        app.servers = [api.server];
        await session.retry();
        expect(session.ready, isTrue);
        expect(api.reports.last['MediaSourceId'], 'second');
      },
    );

    if (tv) {
      for (final restoring in [false, true]) {
        test(
          'TV retries the current paused position after a login change (restoring=$restoring)',
          () async {
            await setup(tv: true);
            if (restoring) await rememberSubtitle();
            final opening = session.open(sourceId: 'second');
            if (restoring) {
              await pendingSubtitle(opening);
            } else {
              await opening;
            }
            player.emitPosition(33);
            await pumpEventQueue();
            await player.pause();
            await switchAccount();
            await app.select(api.server);
            await opening;
            await pumpEventQueue();
            expectRetired();
            await app.preferences.remove('subtitle/fixture/second');
            await session.retry();
            expect(session.ready, isTrue);
            expect(player.starts.last.start, const Duration(seconds: 33));
            expect(player.playbackRequested, isFalse);
            expect(session.source?['Id'], 'second');
          },
        );
      }

      test('TV retries the latest version after a failed negotiation and login change', () async {
        await setup(tv: true);
        await session.open(sourceId: 'first', maxBitrate: 5000000);
        api.onRequest = () async => throw const FormatException('unavailable');
        await session.open(sourceId: 'second');
        expect(session.error, isA<FormatException>());
        await switchAccount();
        await app.select(api.server);
        await pumpEventQueue();
        api.onRequest = null;
        await session.retry();
        expect(session.ready, isTrue);
        expect(session.source?['Id'], 'second');
        expect(session.transcode, isFalse);
      });

      test(
        'TV retry retains a paused checkpoint without a signed source',
        () async {
          await setup(tv: true);
          await session.open(
            sourceId: 'first',
            position: const Duration(seconds: 42),
          );
          await player.pause();
          api.onRequest = () async {
            await switchAccount();
            await app.select(api.server);
          };
          await session.open(maxBitrate: 5000000);
          expectRetired();
          api.onRequest = null;
          await session.retry();
          expect(session.ready, isTrue);
          expect(player.starts.last.start, const Duration(seconds: 42));
          expect(player.playbackRequested, isFalse);
          expect(api.reports.last['PositionTicks'], 420000000);
        },
      );
    }

    test(
      '$route retires a decoder that finishes opening after account change',
      () async {
        await setup(tv: tv);
        player.onOpen = () async {
          app.servers = [];
        };
        await session.open(sourceId: 'second', maxBitrate: 5000000);
        expectRetired();
        expect(player.state.playing, isFalse);
        expect(api.events, [
          'request second',
          'open',
          'stop',
          'DELETE /Videos/ActiveEncodings s1',
        ]);
        await session.stop();
        expect(
          api.events.where((event) => event.startsWith('DELETE')),
          hasLength(1),
        );
        expect(api.reports, isEmpty);
      },
    );

    for (final step in _OpenStep.values) {
      test(
        '$route supersedes an open while waiting for ${step.name}',
        () async {
          await setup(tv: tv);
          final started = Completer<void>(), release = Completer<void>();
          Future<void> block() {
            if (!started.isCompleted) started.complete();
            return release.future;
          }

          switch (step) {
            case _OpenStep.negotiation:
              api.onRequest = block;
            case _OpenStep.decoder:
              player.onOpen = block;
            case _OpenStep.rate:
              await SeriesPreferences.forItem(
                app.preferences,
                api.server,
                session.item,
              )!.saveRate(1.25);
              player.onRate = block;
          }
          final encoded = step != _OpenStep.negotiation;
          final first = session.open(
            maxBitrate: encoded ? 5000000 : null,
            sourceId: 'second',
          );
          await Future.any([started.future, first]);
          expect(started.isCompleted, isTrue, reason: '${session.error}');
          final skipped = session.open(sourceId: 'missing');
          const position = Duration(seconds: 42);
          final latest = session.open(sourceId: 'first', position: position);
          release.complete();
          expect(api.requests.single.scope.cancelled, isTrue);
          await Future.wait([first, skipped, latest]);
          expect(session.ready, isTrue);
          expect(session.error, isNull);
          expect(player.starts.last.start, position);
          expect(api.events, [
            'request second',
            if (encoded) ...[
              'open',
              'stop',
              'DELETE /Videos/ActiveEncodings s1',
            ],
            'request first',
            'open',
            '/Sessions/Playing s2',
          ]);
          expect(api.reports.single['MediaSourceId'], 'first');
        },
      );
    }

    test('$route preserves the old report even when stopping fails', () async {
      await setup(tv: tv);
      await session.open(
        maxBitrate: 5000000,
        sourceId: 'second',
        position: const Duration(seconds: 17),
      );
      player.stopError = StateError('failed to stop');
      await session.open(sourceId: 'first');
      expect(session.error, same(player.stopError));
      player.stopError = null;
      expect(api.reports.last, containsPair('PositionTicks', 170000000));
      expect(api.reports.last, containsPair('MediaSourceId', 'second'));
      expect(api.reports.last, containsPair('PlayMethod', 'Transcode'));
      await session.retry();
      expect(session.ready, isTrue);
      expect(player.playbackRequested, isTrue);
      expect(api.events, [
        'request second',
        'open',
        '/Sessions/Playing s1',
        'stop',
        '/Sessions/Playing/Stopped s1',
        'DELETE /Videos/ActiveEncodings s1',
        'request first',
        'open',
        '/Sessions/Playing s2',
      ]);
    });
  }
}
