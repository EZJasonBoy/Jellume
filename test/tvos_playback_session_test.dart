import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show MethodChannel, PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:jellume/core/api.dart';
import 'package:jellume/core/ai_service.dart';
import 'package:jellume/core/diagnostic_report.dart';
import 'package:jellume/core/error_reports.dart';
import 'package:jellume/core/series_preferences.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/network_proxy.dart';
import 'package:jellume/player/apple_tv_player.dart';
import 'package:jellume/player/session.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

class _App extends FixtureApp {
  _App(super.preferences, super.fixture, {super.reports});

  final credentials = Completer<String?>();
  int serviceReads = 0;
  @override
  Future<String?> readAiServices() {
    serviceReads++;
    return credentials.future;
  }
}

class _Api extends FixtureApi {
  Server connection = fixtureServer;
  @override
  Server get server => connection;

  @override
  String get userAgent => 'LivingRoom/2.0';

  final events = <({String path, Json values})>[];
  int negotiations = 0;
  Object? secondFailure;
  Completer<void>? pending;
  final source = <String, dynamic>{
    'Id': 'disc',
    'Container': 'mp4',
    'SupportsDirectPlay': true,
    'SupportsDirectStream': true,
    'SupportsTranscoding': true,
    'MediaStreams': [
      {'Index': 0, 'Type': 'Video', 'Codec': 'h264'},
      {'Index': 2, 'Type': 'Audio', 'Codec': 'aac', 'Language': 'eng'},
      {
        'Index': 8,
        'Type': 'Subtitle',
        'Codec': 'srt',
        'Language': 'eng',
        'IsExternal': true,
        'DisplayTitle': 'English',
      },
    ],
  };

  @override
  Future<Object?> post(
    String path, {
    Object? body,
    Json params = const {},
    RequestScope? scope,
  }) async {
    final values = object(body);
    if (path.endsWith('/PlaybackInfo')) {
      final id = ++negotiations;
      await pending?.future;
      if (id == 2 && secondFailure != null) throw secondFailure!;
      final copy = values['AllowVideoStreamCopy'] == true;
      final audio = values['AudioStreamIndex'] ?? 2;
      final sourceAudio = objects(source['MediaStreams'])
          .singleWhere((s) => s['Type'] == 'Audio' && s['Index'] == audio);
      final audioCodec = values['AllowAudioStreamCopy'] == false
          ? 'aac'
          : sourceAudio['Codec'];
      return {
        'PlaySessionId': 's$id',
        'MediaSources': [
          {
            ...source,
            'DefaultAudioStreamIndex': audio,
            'TranscodingUrl':
                '/Videos/test/master.m3u8?SegmentContainer=mp4&VideoCodec=h264&AudioCodec=$audioCodec&AudioStreamIndex=$audio&AllowVideoStreamCopy=$copy',
          },
        ],
      };
    }
    events.add((path: path, values: values));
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
    events.add((path: path, values: params));
    return '';
  }

  int subtitleRequests = 0;
  Completer<void>? subtitleDownload;
  @override
  Future<Uint8List> subtitleBytes(Uri address, RequestScope scope) async {
    subtitleRequests++;
    if (subtitleDownload case final download?) await download.future;
    return Uint8List.fromList(
      '1\n00:00:00,000 --> 00:00:02,000\nTest\n'.codeUnits,
    );
  }
}

class _Player extends AppleTvPlayer {
  _Player(PlayerConfiguration configuration)
    : super(configuration: configuration);
  final starts = <({Duration? position, bool play})>[];
  final delays = <Duration>[];
  bool failDelay = false;
  @override
  Future<void> setSubtitleDelay(Duration delay) async {
    if (failDelay) throw const FormatException();
    delays.add(delay);
  }

  bool failOpen = false;
  Future<void> Function(Uri)? readMedia;
  Map<String, String>? lastHeaders;
  final hardware = <bool>[];
  final failures = <Object>[];
  Duration? pausedPosition;
  List<AudioTrack> nativeTracks = [];
  bool dolbyHls = false;
  @override
  Future<Json?> capabilities() async => {
    'hevcHardware': true,
    'hdr10': true,
    'dolbyVision': true,
    'dolbyHls': dolbyHls,
    'hlg': true,
  };

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    final media = playable as Media;
    lastHeaders = media.httpHeaders;
    starts.add((position: media.start, play: play));
    hardware.add(preferHardware);
    if (readMedia case final read?) await read(Uri.parse(media.uri));
    if (failures.isNotEmpty) throw failures.removeAt(0);
    if (failOpen) throw const FormatException('decode failed');
    localAudioTracks.addAll({
      2: AudioTrack('1', 'English', 'eng'),
      7: AudioTrack('2', 'Japanese', 'jpn'),
      19: AudioTrack('2', 'Japanese', 'jpn'),
    });
    playbackRequested = play;
    state = PlayerState(
      duration: const Duration(minutes: 10),
      playing: play,
      tracks: Tracks(audio: nativeTracks, subtitle: [SubtitleTrack.no()]),
      position: media.start ?? Duration.zero,
    );
  }

  @override
  Future<void> setAudioTrack(AudioTrack track) async =>
      state = state.copyWith(track: state.track.copyWith(audio: track));

  @override
  Future<void> pause() async {
    playbackRequested = false;
    await Future<void>.value();
    state = state.copyWith(
      playing: false,
      position: pausedPosition ?? state.position,
    );
  }

  @override
  Future<void> stop() async => state = PlayerState();
  @override
  Future<void> setSubtitleTrack(SubtitleTrack track) async {
    state = state.copyWith(
      track: state.track.copyWith(subtitle: track),
      tracks: Tracks(
        audio: state.tracks.audio,
        subtitle: [SubtitleTrack.no(), track],
      ),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Api api;
  late _Player player;
  late PlaybackSession session;
  late _App app;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    api = _Api();
    final cache = Directory.systemTemp.createTempSync('jellume-tv-reports-');
    addTearDown(() => cache.deleteSync(recursive: true));
    app = _App(
      await SharedPreferences.getInstance(),
      api,
      reports: ErrorReports(
        dsn: 'https://public@errors.invalid/1',
        cache: cache,
        device: 'tvOS',
      ),
    );
    app.settings['rememberSubtitle'] = false;
    session = PlaybackSession(
      app: app,
      server: fixtureServer,
      item: MediaItem({
        'Id': 'film',
        'MediaSources': [api.source],
      }),
      appleTv: true,
      appleTvPlayerFactory: (config) => player = _Player(config),
    );
  });
  tearDown(() async {
    await session.stop();
    session.dispose();
    app.dispose();
  });

  group('Dolby Vision through local fMP4', () {
    const channel = MethodChannel('app.altriayu.jellume/tvos_dolby');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late List<({bool aac, int audio})> routes;
    late List<Uri> originals;
    late List<String> closed;
    late List<Json> captions;
    setUp(() {
      routes = [];
      originals = [];
      closed = [];
      captions = [];
      app.settings['preferHwDecode'] = true;
      player.dolbyHls = true;
      api.source['Container'] = 'mkv';
      api.source['MediaStreams'] = [
        {
          'Index': 0,
          'Type': 'Video',
          'Codec': 'hevc',
          'DvProfile': 7,
          'DvBlSignalCompatibilityId': 6,
        },
        {'Index': 2, 'Type': 'Audio', 'Codec': 'truehd', 'Language': 'eng'},
        {'Index': 7, 'Type': 'Audio', 'Codec': 'aac', 'Language': 'jpn'},
      ];
      messenger.setMockMethodCallHandler(channel, (call) async {
        final args = call.arguments as Map;
        switch (call.method) {
          case 'open':
            final audio = args['audio'] as int;
            final aac = args['aac'] as bool;
            routes.add((aac: aac, audio: audio));
            expect(args['url'], startsWith('http://127.0.0.1:'));
            expect(args['url'], isNot(contains('synthetic')));
            originals.add(Uri.parse(args['url'] as String));
            return {
              'profile': 7,
              'subtitles': captions,
              'level': 6,
              'width': 3840,
              'height': 2160,
              'fps': 23.976,
              'codec': 'hvc1.2.4.L153.90',
              'audioChannels': audio == 7 ? 2 : 6,
              'audioRate': 48000,
              'sourceAudio': audio == 7 ? 'aac' : 'truehd',
              'audioFrame': audio == 7 || aac ? 1024 : 4608,
              'audioMode': audio == 7
                  ? 0
                  : aac
                  ? 2
                  : 1,
              'times': [0, 2000000, 4000000, 6000000],
              'folder': Directory.systemTemp.path,
            };
          case 'segment':
            return {'video': 50, 'audio': 10, 'rpu': 48};
          case 'prepareDisplay':
            return null;
          case 'close':
            closed.add(args['id'] as String);
            return null;
        }
        fail('unexpected operation');
      });
      addTearDown(() async {
        await session.stop();
        messenger.setMockMethodCallHandler(channel, null);
      });
    });
    test('Dolby speed counts origin reads without reports and resets on audio change', () async {
      final previous = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = previous);
      final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => origin.close(force: true));
      var reads = 0;
      origin.listen((request) {
        reads++;
        request.response.add(Uint8List(65536));
        request.response.close();
      });
      final server = api.connection = Server.fromJson({
        ...fixtureServer.toJson(),
        'address': 'http://127.0.0.1:${origin.port}',
      });
      final local = _App(app.preferences, api)
        ..servers = [server]
        ..settings['preferHwDecode'] = true;
      addTearDown(local.dispose);
      final playback = PlaybackSession(
        app: local,
        server: server,
        item: MediaItem({
          'Id': 'film',
          'MediaSources': [api.source],
        }),
        appleTv: true,
        appleTvPlayerFactory: (config) => _Player(config)
          ..dolbyHls = true
          ..readMedia = (uri) async {
            expect((await http.get(uri)).body, contains('#EXTM3U'));
          },
      );
      addTearDown(() async {
        await playback.stop();
        playback.dispose();
      });
      final speed = playback.cacheSpeed;
      Future<void> readOriginal() async {
        final measured = Completer<void>();
        void observe() {
          if (speed.value > 0 && !measured.isCompleted) measured.complete();
        }

        speed.addListener(observe);
        try {
          expect((await http.get(originals.last)).bodyBytes.length, 65536);
          await measured.future.timeout(const Duration(seconds: 3));
        } finally {
          speed.removeListener(observe);
        }
      }

      await playback.open();
      expect(playback.error, isNull);
      expect(playback.appleTvDolby?.audioPath, 'TrueHD → FLAC');
      await Future<void>.delayed(const Duration(milliseconds: 550));
      expect(reads, 0);
      expect(speed.value, 0);
      await readOriginal();
      await playback.selectAudio(
        playback.audioTracks.singleWhere((t) => t.id == 'server:7'),
      );
      expect(playback.appleTvDolby?.audioPath, 'AAC');
      expect(speed.value, 0);
      expect(originals, hasLength(2));
      await readOriginal();
      expect(reads, 2);
      await playback.stop();
      expect(speed.value, 0);
    });
    test('MKV subtitle selection keeps its stream index across audio changes', () async {
      captions.addAll([
        {'index': 10, 'ordinal': 1, 'codec': 'pgs', 'title': 'PGS'},
        {'index': 11, 'ordinal': 2, 'codec': 'ass', 'title': 'ASS'},
      ]);
      api.source['DefaultSubtitleStreamIndex'] = 10;
      api.source['MediaStreams'] = [
        ...objects(api.source['MediaStreams']),
        for (final c in captions)
          {
            'Index': c['index'],
            'Type': 'Subtitle',
            'Codec': c['codec'],
            'IsExternal': false,
          },
      ];
      app.settings['preferredSubtitleLanguage'] = 'auto';
      await session.open();
      expect(session.ready, true);
      expect(player.state.tracks.subtitle.map((t) => t.id), ['no', '1', '2']);
      expect(session.reportBody()['SubtitleStreamIndex'], 10);
      final ass = player.state.tracks.subtitle.last;
      await session.selectSubtitle(ass);
      expect(session.reportBody()['SubtitleStreamIndex'], 11);
      await session.selectAudio(
        session.audioTracks.singleWhere((t) => t.id == 'server:7'),
      );
      expect(session.reportBody()['SubtitleStreamIndex'], 11);
      expect(session.serverSubtitleIndices, isNot(contains('2')));
      expect(session.embeddedSubtitleStream(ass)?['Index'], 11);
      expect(api.subtitleRequests, 0);
    });
    test('a FLAC rejection retries AAC once with the same track and server session', () async {
      player.failures.add(const FormatException());
      await session.open(position: const Duration(seconds: 2));
      expect(session.ready, true);
      expect(session.error, isNull);
      expect(session.appleTvDolby?.audioPath, 'TrueHD → AAC');
      expect(routes, [(aac: false, audio: 2), (aac: true, audio: 2)]);
      expect(api.negotiations, 1);
      expect(session.reportBody()['AudioStreamIndex'], 2);
      expect(session.reportBody()['PlayMethod'], 'DirectPlay');
      expect(
        player.starts.map((e) => e.position),
        everyElement(const Duration(seconds: 2)),
      );
      expect(closed, hasLength(1));
      await session.stop();
      expect(closed.toSet(), hasLength(2));
    });
    test(
      'a track switch rebinds the new stream at the paused position',
      () async {
        await session.open();
        expect(session.appleTvDolby?.audioPath, 'TrueHD → FLAC');
        await player.pause();
        session.lastPosition = const Duration(seconds: 3);
        await session.selectAudio(
          session.audioTracks.singleWhere((t) => t.id == 'server:7'),
        );
        expect(session.appleTvDolby?.audioPath, 'AAC');
        expect(player.starts.last, (
          position: const Duration(seconds: 3),
          play: false,
        ));
        expect(routes, [(aac: false, audio: 2), (aac: false, audio: 7)]);
        expect(session.reportBody()['AudioStreamIndex'], 7);
        expect(closed, hasLength(1));
      },
    );
    test('a rejected original is never retried as AAC or mpv', () async {
      player.failures.add(ApiException(403));
      await session.open();
      expect(session.ready, isFalse);
      expect(session.error, isA<ApiException>());
      expect(routes, [(aac: false, audio: 2)]);
      expect(api.negotiations, 1);
      expect(closed, hasLength(1));
    });
    test('a late audio rejection preserves pause and cannot retry twice', () async {
      await session.open();
      await player.pause();
      session.lastPosition = const Duration(seconds: 4);
      final stale = player.onTerminalError!;
      stale(null);
      await drain();
      expect(session.ready, isTrue);
      expect(session.appleTvDolby?.audioPath, 'TrueHD → AAC');
      expect(player.starts.last, (
        position: const Duration(seconds: 4),
        play: false,
      ));
      stale(null);
      await drain();
      expect(routes, [(aac: false, audio: 2), (aac: true, audio: 2)]);
      player.onTerminalError!(null);
      await drain();
      expect(session.ready, isTrue);
      expect(player.useLocalDecoder, isTrue);
      expect(session.appleTvDolby, isNull);
      expect(routes, hasLength(2));
    });
    test(
      'two rejected renditions retire before the local decoder is used',
      () async {
        player.failures.addAll([
          const FormatException(),
          const FormatException(),
        ]);
        await session.open();
        expect(session.ready, isTrue);
        expect(session.appleTvDolby, isNull);
        expect(player.useLocalDecoder, isTrue);
        expect(routes, [(aac: false, audio: 2), (aac: true, audio: 2)]);
        expect(api.negotiations, 2);
        expect(closed.toSet(), hasLength(2));
      },
    );
  });

  test(
    'Emby STRM decoder recovery retains the server fallback until a new open',
    () async {
      final previous = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = previous);
      final proxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      AppNetwork.configure(
        NetworkProxy.tryParse('http://127.0.0.1:${proxy.port}', enabled: true)!,
      );
      addTearDown(() async {
        AppNetwork.configure(NetworkProxy.off);
        await proxy.close(force: true);
      });
      final calls = <String>[];
      proxy.listen((req) {
        calls.add(req.uri.path);
        if (req.uri.path == '/link') {
          req.response.statusCode = 403;
        } else if (req.uri.path.endsWith('.m3u8')) {
          req.response.write('#EXTM3U\n#EXTINF:5,\nsegment.ts\n');
        } else {
          req.response.add([1, 2, 3]);
        }
        req.response.close();
      });
      await session.stop();
      session.dispose();
      final server = api.connection = Server.fromJson({
        ...fixtureServer.toJson(),
        'protocol': 'emby',
        'address': 'http://192.168.1.27/emby',
      });
      app.servers = [server];
      api.source.addAll({
        'IsRemote': true,
        'Protocol': 'Http',
        'Path': 'http://192.168.1.27/link',
      });
      session = PlaybackSession(
        app: app,
        server: server,
        item: MediaItem({
          'Id': 'film',
          'MediaSources': [api.source],
        }),
        appleTv: true,
        appleTvPlayerFactory: (config) => player = _Player(config),
      );
      player.readMedia = (url) async {
        final response = await http.get(url);
        if (response.statusCode != 200) throw const HttpException('fixture');
      };
      player.failures.add(const FormatException('decode failed'));
      await session.open();
      expect(session.error, isNull);
      expect(player.starts, hasLength(2));
      const stream = '/emby/Videos/film/stream';
      expect(calls, ['/link', stream, stream]);
      await app.setStrmPlaybackMode(server, StrmPlaybackMode.directOnly);
      await session.open();
      expect(session.error, isA<FormatException>());
      expect(calls, ['/link', stream, stream, '/link']);
      api.source['Path'] = '/library/not-available.strm';
      final count = api.negotiations;
      await session.open();
      expect(session.error, isA<FormatException>());
      expect(api.negotiations, count + 1);
      expect(calls, hasLength(4));
      await session.open(maxBitrate: 5000000);
      expect(session.error, isNull);
      expect(session.transcode, isTrue);
      expect(calls.last, '/emby/Videos/test/master.m3u8');
    },
  );

  for (final (language, expected) in [('auto', 9), ('eng', 8)]) {
    test('remote STRM selects $language without saving a manual choice', () async {
      app.settings['rememberSubtitle'] = true;
      api.source['IsRemote'] = true;
      app.settings['preferredSubtitleLanguage'] = language;
      api.source['DefaultSubtitleStreamIndex'] = 9;
      (api.source['MediaStreams'] as List).add({
        'Type': 'Subtitle',
        'Index': 9,
        'Language': 'chi',
        'IsExternal': true,
        'Codec': 'srt',
        'Path': r'\\fixture\movies\Example.2009.chi.srt',
      });
      final loaded = Completer<void>();
      session.addListener(() {
        if (!loaded.isCompleted && session.selectedServerSubtitle != null) {
          loaded.complete();
        }
      });
      await session.open();
      expect(api.subtitleRequests, 1);
      await loaded.future.timeout(const Duration(seconds: 3));
      expect(session.selectedServerSubtitle, expected);
      expect(app.preferences.getString('subtitle/fixture/disc'), isNull);
    });
  }

  for (final mode in ['off', 'none', 'remembered off']) {
    test('remote STRM respects $mode', () async {
      api.source['IsRemote'] = true;
      if (mode == 'remembered off') {
        app.settings['rememberSubtitle'] = true;
        await app.preferences.setString('subtitle/fixture/disc', 'no');
      } else if (mode == 'off') {
        app.settings['preferredSubtitleLanguage'] = 'off';
      } else {
        app.settings['externalSubtitleRule'] = 'none';
      }
      await session.open();
      expect(session.error, isNull);
      expect(api.subtitleRequests, 0);
    });
  }

  test('a pending subtitle is scoped to its source', () async {
    api.source['IsRemote'] = true;
    app.settings['rememberSubtitle'] = true;
    await app.preferences.setString('subtitle/fixture/other', 'no');
    final download = api.subtitleDownload = Completer<void>();
    addTearDown(() {
      if (!download.isCompleted) download.complete();
    });
    await session.open();
    expect(api.subtitleRequests, 1);

    // Both sources publish a subtitle at the same index.
    api.source['Id'] = 'other';
    await session.selectSource('other', Duration.zero);
    expect(session.error, isNull);
    expect(session.source?['Id'], 'other');
    download.complete();
    await drain();
    await session.open();
    expect(session.error, isNull);
    expect(api.subtitleRequests, 1);
    expect(session.selectedServerSubtitle, isNull);
    expect(app.preferences.getString('subtitle/fixture/other'), 'no');
  });

  Future<void> episode(String id) async {
    await session.stop();
    session.dispose();
    api.source['Id'] = id;
    app.settings['rememberSubtitle'] = true;
    session = PlaybackSession(
      app: app,
      server: fixtureServer,
      item: MediaItem({
        'Type': 'Episode',
        'Id': id,
        'SeriesId': 'series',
        'ParentIndexNumber': 1,
        'MediaSources': [api.source],
      }),
      appleTv: true,
      appleTvPlayerFactory: (config) => player = _Player(config),
    );
    player.nativeTracks = [
      AudioTrack('av:0', 'English', 'en'),
      AudioTrack('av:1', 'Japanese', 'ja'),
    ];
    await session.open();
    expect(session.error, isNull);
  }

  test('episode playback remaps server indexes and applies only explicitly saved delay', () async {
    final streams = api.source['MediaStreams'] as List;
    streams.add({
      'Type': 'Audio',
      'Index': 7,
      'Language': 'jpn',
      'Codec': 'aac',
    });
    await episode('one');
    await session.selectAudio(session.audioTracks.last);
    await session.selectRate(1.25);
    await session.selectServerSubtitle(session.serverSubtitles.single);
    await session.adjustSubtitleDelay(500);
    streams.last['Index'] = 19;
    streams[2]['Index'] = 20;
    await episode('two');
    expect(session.audioTrackId, 'server:19');
    expect(player.state.rate, 1.25);
    expect(session.selectedServerSubtitle, 20);
    expect(session.subtitleDelayMs, 0);
    await session.adjustSubtitleDelay(-100);
    await session.saveSeasonDelay();
    await episode('three');
    expect(player.delays.single.inMilliseconds, -100);
    app.servers = [];
    await session.selectRate(2);
    await expectLater(session.saveSeasonDelay(), throwsA(isA<Cancelled>()));
    expect(
      SeriesPreferences.forItem(
        app.preferences,
        fixtureServer,
        session.item,
      )!.rate,
      1.25,
    );
  });

  test('restores text overlays and does not automatically fetch an unauthorized translation', () async {
    await episode('one');
    await session.applyCaptions(
      const [(source: 0, target: null), (source: -1, target: null)],
      null,
      RequestScope(),
    );
    await episode('two');
    for (var i = 0; i < 100 && session.captions == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(session.captionChoices.first.source, 0);
    expect(api.subtitleRequests, 2);
    final prefs = SeriesPreferences.forItem(
      app.preferences,
      fixtureServer,
      session.item,
    )!;
    await prefs.saveCaptions(
      const [(source: 0, target: 'English'), (source: -1, target: null)],
      [TrackFeatures('eng', 'English')],
      const AiService('AI', 'https://ai.invalid', 'test', 'test'),
      authorize: false,
    );
    await episode('three');
    expect(session.savedCaptions!.choices.first.target, 'English');
    expect(app.serviceReads, 0);
    expect(session.captions, isNull);
    expect(api.subtitleRequests, 2);
  });

  test('legacy and revoked season grants cannot resume after reauthorization', () async {
    await episode('one');
    const service = AiService('AI', 'https://ai.invalid', 'synthetic', 'model');
    app.credentials.complete(jsonEncode([service]));
    final store = AiSettings(app);
    final prefs = SeriesPreferences.forItem(
      app.preferences,
      fixtureServer,
      session.item,
    )!;
    Future<void> season(AiService value) async {
      await prefs.saveCaptions(
        const [(source: 0, target: 'English'), (source: -1, target: null)],
        [TrackFeatures('eng', 'English')],
        value,
        authorize: true,
      );
    }
    await season(service);
    final approved = await store.authorize(service, () async => true);
    await episode('two');
    await drain();
    expect(api.subtitleRequests, 0);
    await season(approved!);
    expect(session.savedCaptions!.consentId, approved.consentId);
    await store.revoke();
    await store.authorize(service, () async => true);
    await episode('three');
    await drain();
    expect(api.subtitleRequests, 0);
    expect(session.captions, isNull);
  });

  test(
    'late service lookup cannot start translation after an account switch',
    () async {
      await episode('one');
      const service = AiService(
        'AI',
        'https://ai.invalid',
        'synthetic',
        'model',
      );
      final prefs = SeriesPreferences.forItem(
        app.preferences,
        fixtureServer,
        session.item,
      )!;
      await prefs.saveCaptions(
        const [(source: 0, target: 'English'), (source: -1, target: null)],
        [TrackFeatures('eng', 'English')],
        service,
        authorize: true,
      );
      await episode('two');
      expect(app.serviceReads, 1);
      app.servers = [];
      app.credentials.complete(jsonEncode([service]));
      await drain();
      expect(api.subtitleRequests, 0);
      expect(session.captions, isNull);
    },
  );

  test('downloaded subtitles join local caption sources until stop', () async {
    await session.open();
    final bytes = Uint8List.fromList(
      '1\n00:00:00,000 --> 00:00:02,000\nTest\n'.codeUnits,
    );
    await session.importSubtitle('Test', 'en', bytes);
    final file = session.importedCaptions['Test']!;
    expect(await file.readAsBytes(), bytes);
    expect(player.state.track.subtitle.id, file.uri.toString());
    expect(session.selectedServerSubtitle, isNull);
    await session.stop();
    expect(await file.exists(), isFalse);
  });

  test(
    'timing changes serialize without seeking or accumulating rounding errors',
    () async {
      await session.open(position: const Duration(seconds: 2));
      expect(session.subtitleDelayMs, 0);
      await Future.wait([
        session.adjustSubtitleDelay(100),
        session.adjustSubtitleDelay(100),
        session.adjustSubtitleDelay(-1000),
      ]);
      expect(player.delays.map((d) => d.inMilliseconds), [100, 200, -800]);
      expect(session.captionTimeMs, 2800);
      expect(player.state.position, const Duration(seconds: 2));
      player.failDelay = true;
      await expectLater(
        session.adjustSubtitleDelay(1000),
        throwsFormatException,
      );
      expect(session.subtitleDelayMs, -800);
      player.failDelay = false;
      await session.adjustSubtitleDelay(5000);
      expect(session.captionTimeMs, -2200);
      await session.adjustSubtitleDelay(null);
      expect(session.captionTimeMs, 2000);
      await session.stop();
      await session.adjustSubtitleDelay(-100);
      expect(player.delays.last, Duration.zero);
    },
  );

  test('handoff samples the position after pause completes', () async {
    await session.open(position: const Duration(seconds: 7));
    player.pausedPosition = const Duration(seconds: 32);
    expect(await session.pauseForCast(), const Duration(seconds: 32));
    player.pausedPosition = Duration.zero;
    session.lastPosition = const Duration(seconds: 33);
    expect(await session.pauseForCast(), const Duration(seconds: 33));
  });

  test(
    'tvOS local decoder uses independent cache limits on each open',
    () async {
      api.source['Container'] = 'mkv';
      app.settings[tvForwardCacheSetting] = 91;
      app.settings[tvBackCacheSetting] = 12;
      await session.open();
      expect(player.useLocalDecoder, isTrue);
      expect(player.forwardCacheMiB, 91);
      expect(player.backCacheMiB, 12);
      app.settings[tvForwardCacheSetting] = 8192;
      app.settings[tvBackCacheSetting] = 8192;
      await session.open();
      expect(session.error, isNull);
      expect(player.forwardCacheMiB, 192);
      expect(player.backCacheMiB, 64);
    },
  );

  TvLocalFailure failure(String stage, int code) => TvLocalFailure.from(
    PlatformException(
      code: 'local-playback',
      message: 'https://invalid.example/secret',
      details: {'stage': stage, 'mpv': code, 'uri': 'secret'},
    ),
    'open',
  );

  test(
    'video open failure retries the pinned original once in software',
    () async {
      api.source['Container'] = 'mkv';
      player.failures.add(failure('output', -15));
      await session.open(position: const Duration(seconds: 14));
      expect(session.ready, isTrue);
      expect(player.hardware, [true, false]);
      expect(app.flag('preferHwDecode'), isTrue);
      expect(session.reportBody()['MediaSourceId'], 'disc');
      expect(session.reportBody()['PlayMethod'], 'DirectPlay');
      expect(player.starts.last.position, const Duration(seconds: 14));
      expect(session.playbackFailureDetail, isNull);
      expect(session.diagnostics.join(), isNot(contains('secret')));
      expect(session.hasReport(), isFalse);
      final report = session.takeReport(leaving: true)!;
      expect(report.kind, ReportKind.recovered);
      expect(report.toEvent().tags, containsPair('fallback', 'software'));
      expect(report.toEvent().tags, containsPair('failure', 'video'));
      final attempt = report.toEvent().contexts['playback_attempt'] as Map;
      expect(attempt['negotiations'], 2);
      final first = (attempt['retries'] as List).single;
      expect(first['stage'], 'output');
      expect(first['mpv'], -15);
      expect(first['phase'], 'open');
      expect(first['open'], 1);
      expect(first['decoder'], 'hardwareRequested');
      expect(report.toEvent().tags, isNot(contains('mpv')));
      expect(report.encoded, isNot(contains('secret')));
      expect(session.hasReport(leaving: true), isFalse);
      expect(
        api.events.where((e) => e.path == '/Sessions/Playing'),
        hasLength(1),
      );
    },
  );

  test('runtime video retry preserves pause, selection and rejects stale callbacks', () async {
    api.source['Container'] = 'mkv';
    await session.open();
    await session.seek(const Duration(seconds: 34));
    await session.selectSubtitle(SubtitleTrack('1', 'PGS', 'chi'));
    await player.pause();
    final old = player.onTerminalError!;
    old(failure('video', -20));
    await drain();
    expect(player.hardware, [true, false]);
    expect(player.starts.last, (
      position: const Duration(seconds: 34),
      play: false,
    ));
    expect(player.state.track.subtitle.id, '1');
    expect(session.audioTrackId, 'server:2');
    old(failure('video', -20));
    await drain();
    expect(session.ready, isTrue);
    player.onTerminalError!(failure('video', -20));
    await drain();
    expect(player.hardware, [true, false]);
    expect(session.playbackFailureDetail, contains('mpv video -20'));
    expect(session.playbackFailureDetail, contains('SW'));
    expect(api.events.where((e) => e.path.endsWith('/Stopped')), hasLength(2));
  });

  test('a rejected renegotiation does not inherit the old decoder and media response', () async {
    api.source['Container'] = 'mkv';
    api.secondFailure = const SocketException('secret');
    player.failures.add(failure('video', -20));
    await session.open();
    expect(session.ready, isFalse);
    final report = session.takeReport()!;
    final event = report.toEvent();
    expect(event.tags, containsPair('phase', 'negotiation'));
    expect(event.tags, containsPair('backend', 'negotiation'));
    expect(event.tags, containsPair('decoder', 'unknown'));
    expect(event.tags, containsPair('failure', 'connection'));
    expect(event.tags, isNot(contains('mpv')));
    expect(event.contexts, isNot(contains('player_state')));
    expect(event.contexts, isNot(contains('media_relay')));
    final attempt = event.contexts['playback_attempt'] as Map;
    expect(attempt, isNot(contains('session_returned')));
    expect(attempt['negotiations'], 2);
    expect((attempt['retries'] as List).single['mpv'], -20);
    expect(report.encoded, isNot(contains('secret')));
  });

  test(
    'a second open error ends recovery and retains the final reason',
    () async {
      api.source['Container'] = 'mkv';
      player.failures.addAll([failure('video', -20), failure('output', -15)]);
      await session.open();
      expect(player.hardware, [true, false]);
      expect(session.playbackFailureDetail, contains('mpv output -15'));
      expect(session.ready, isFalse);
      expect(api.events, isEmpty);
      final report = session.takeReport()!;
      expect(report.kind, ReportKind.playback);
      expect(report.toEvent().tags, containsPair('decoder', 'software'));
      expect(report.toEvent().tags, containsPair('mpv', '-15'));
      expect(report.toEvent().tags, containsPair('failure', 'video'));
      expect(report.encoded, isNot(contains('secret')));
      expect(session.takeReport(), isNull);
    },
  );

  test(
    'disabled hardware and non-video errors never trigger software retry',
    () async {
      api.source['Container'] = 'mkv';
      for (final error in [
        failure('audio', -14),
        failure('format', -17),
        failure('load', -13),
        failure('secret', -1),
        TvLocalFailure.from(TimeoutException('secret'), 'load'),
      ]) {
        player.failures.add(error);
        await session.open();
        expect(session.error, same(error));
        expect(session.playbackFailureDetail, isNot(contains('secret')));
      }
      app.settings['preferHwDecode'] = false;
      player.failures.add(failure('video', -20));
      await session.open();
      expect(player.hardware, [true, true, true, true, true, false]);
      expect(session.error, isA<TvLocalFailure>());
      expect(session.diagnostics.join(), isNot(contains('secret')));
    },
  );

  test('runtime fallback restores paused checkpoint and subtitle without a preference', () async {
    await session.open();
    expect(session.error, isNull);
    await session.seek(const Duration(seconds: 37));
    await session.selectServerSubtitle(session.serverSubtitles.single);
    await session.adjustSubtitleDelay(100);
    final local = player.state.track.subtitle.id;
    await player.pause();
    final oldFailure = player.onTerminalError!;
    oldFailure(null);
    await drain();
    expect(session.ready, isTrue);
    expect(session.error, isNull);
    expect(session.reportBody()['PlayMethod'], 'DirectPlay');
    expect(player.starts.last, (
      position: const Duration(seconds: 37),
      play: false,
    ));
    expect(player.state.track.subtitle.id, local);
    expect(player.delays.map((value) => value.inMilliseconds), [100, 100]);
    expect(session.reportBody()['AudioStreamIndex'], 2);
    expect(session.reportBody()['SubtitleStreamIndex'], 8);
    oldFailure(null);
    await drain();
    expect(player.starts, hasLength(2));
    final reports = api.events.where((e) => !e.path.endsWith('/Progress'));
    expect(reports.map((e) => (e.path, e.values['PlaySessionId'])), [
      ('/Sessions/Playing', 's1'),
      ('/Sessions/Playing/Stopped', 's1'),
      ('/Sessions/Playing', 's2'),
    ]);
    expect(reports.last.values['PositionTicks'], 370000000);
    await session.stop();
    expect(api.events.last.path, '/Sessions/Playing/Stopped');
    expect(api.events.any((e) => e.path == '/Videos/ActiveEncodings'), false);
    expect(await File.fromUri(Uri.parse(local)).exists(), isFalse);
  });

  test(
    'initial failure tries each route once and never reports a false start',
    () async {
      player.failOpen = true;
      await session.open();
      expect(session.ready, isFalse);
      expect(session.error, isA<FormatException>());
      expect(player.starts, hasLength(2));
      await session.stop();
      expect(api.events, isEmpty);
    },
  );

  test(
    'exit while renegotiating retains local progress and ignores late response',
    () async {
      await session.open();
      await session.seek(const Duration(seconds: 19));
      api.pending = Completer<void>();
      player.onTerminalError!(null);
      await drain();
      expect(api.negotiations, 2);
      final stopped = session.stop();
      api.pending!.complete();
      await stopped;
      expect(player.starts, hasLength(1));
      expect(app.current(fixtureServer, session.item).positionTicks, 190000000);
      expect(
        api.events.where((e) => e.path.endsWith('/Stopped')),
        hasLength(1),
      );
    },
  );

  test('native audio switch keeps the original connection and pins the source index on recovery', () async {
    (api.source['MediaStreams'] as List).add({
      'Index': 7,
      'Type': 'Audio',
      'Codec': 'ac3',
      'Language': 'jpn',
    });
    player.nativeTracks = [
      AudioTrack('av:0', 'English', 'en'),
      AudioTrack('av:1', 'Japanese', 'ja'),
    ];
    await session.open();
    expect(api.negotiations, 1);
    await session.selectAudio(
      session.audioTracks.singleWhere((t) => t.id == 'server:7'),
    );
    expect(player.state.track.audio.id, 'av:1');
    expect(session.reportBody()['AudioStreamIndex'], 7);
    expect(api.negotiations, 1);
    player.onTerminalError!(null);
    await drain();
    expect(session.ready, true);
    expect(session.reportBody()['AudioStreamIndex'], 7);
    expect(session.reportBody()['PlayMethod'], 'DirectPlay');
  });

  test(
    'local decoder failure terminates with the selected audio and position',
    () async {
      final streams = api.source['MediaStreams'] as List;
      streams.add({
        'Index': 7,
        'Type': 'Audio',
        'Codec': 'truehd',
        'Language': 'jpn',
        'Channels': 8,
      });
      await session.open();
      expect(session.ready, isTrue);
      final choice = session.audioTracks.singleWhere((t) => t.id == 'server:7');
      await session.selectAudio(choice);
      expect(session.audioTrackId, 'server:7');
      expect(session.reportBody()['AudioStreamIndex'], 7);
      expect(session.reportBody()['PlayMethod'], 'DirectPlay');
      await session.seek(const Duration(seconds: 103));
      player.onTerminalError!(null);
      await drain();
      expect(session.ready, false);
      expect(session.error, isA<FormatException>());
      expect(api.negotiations, 2);
      expect(session.lastPosition, const Duration(seconds: 103));
    },
  );

  test(
    'switching from a fixed bitrate to original retires the encoder once',
    () async {
      await session.open(maxBitrate: 5000000);
      expect(session.reportBody()['PlayMethod'], 'Transcode');
      expect(player.lastHeaders, {'User-Agent': api.userAgent});
      await session.open();
      expect(session.reportBody()['PlayMethod'], 'DirectPlay');
      expect(player.lastHeaders, isNull);
      await session.stop();
      expect(
        api.events
            .where((e) => e.path.endsWith('ActiveEncodings'))
            .map((e) => e.values['PlaySessionId']),
        ['s1'],
      );
    },
  );

  test(
    'network and authorization failures stop at the current route',
    () async {
      await session.open();
      player.onTerminalError!(const ApiException(403));
      await drain();
      expect(api.negotiations, 1);
      expect(session.error, isA<ApiException>());
      expect(session.ready, isFalse);
      final report = session.takeReport()!;
      expect(report.toEvent().tags, containsPair('http', '403'));
      expect(report.toEvent().tags, containsPair('failure', 'http'));
      expect(report.toEvent().tags, containsPair('phase', 'playback'));
      expect(
        report.toEvent().contexts['playback_setup'],
        containsPair('ready', true),
      );
      expect(
        report.toEvent().contexts['player_state'],
        containsPair('playing', true),
      );
      expect(session.takeReport(), isNull);
      await session.open();
      player.onTerminalError!(const SocketException('private-host'));
      await drain();
      expect(session.hasReport(), isTrue);
      app.servers = [];
      expect(session.takeReport(), isNull);
    },
  );
}
