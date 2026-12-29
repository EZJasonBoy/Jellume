import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/tvos_playback.dart';
import 'package:jellume/player/apple_tv_player.dart';
import 'package:jellume/player/session.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

const _hls =
    '/master.m3u8?SegmentContainer=mp4&VideoCodec=h264&AllowVideoStreamCopy=false';

Json _info(String source, {String url = _hls}) => {
  'PlaySessionId': 'session-$source',
  'MediaSources': [
    {'Id': source, 'SupportsTranscoding': true, 'TranscodingUrl': url},
  ],
};

class _Api extends FixtureApi {
  final requested = Completer<RequestScope>();
  final response = Completer<Json>();
  final events = <String>[];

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
    scope!.check();
    if (path.endsWith('/PlaybackInfo')) {
      if (requested.isCompleted) return jsonEncode(_info('new'));
      requested.complete(scope);
      // The response can already be available when the caller cancels.
      return jsonEncode(await response.future);
    }
    final data = method == 'DELETE' ? params : object(body);
    events.add('$method $path ${data['PlaySessionId']}');
    return '';
  }
}

class _Player extends AppleTvPlayer {
  _Player(PlayerConfiguration configuration)
    : super(configuration: configuration);

  @override
  Future<Json?> capabilities() async => null;

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    state = PlayerState(playing: play);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Api api;
  late PlaybackSession session;
  const discard = 'DELETE /Videos/ActiveEncodings session-old';

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    api = _Api();
    final app = FixtureApp(await SharedPreferences.getInstance(), api);
    session = PlaybackSession(
      app: app,
      server: api.server,
      item: MediaItem({'Id': 'film'}),
      appleTv: true,
      appleTvPlayerFactory: _Player.new,
    );
    addTearDown(() async {
      await session.stop();
      session.dispose();
      app.dispose();
    });
  });

  test('cancellation still takes precedence over missing sources', () async {
    final scope = RequestScope();
    final discarded = <String>[];
    final plan = negotiateTvPlayback(
      api: api,
      itemId: 'film',
      scope: scope,
      maxBitrate: 5000000,
      onDiscardEncoding: (id) async => discarded.add(id),
    );
    expect(await api.requested.future, same(scope));
    scope.cancel();
    api.response.complete({'PlaySessionId': 'session-old'});
    await expectLater(plan, throwsA(isA<Cancelled>()));
    expect(discarded, ['session-old']);
  });

  test('exit discards a late encoder without reporting playback', () async {
    final opening = session.open(sourceId: 'old', maxBitrate: 5000000);
    final scope = await api.requested.future;
    final stopping = session.stop();
    api.response.complete(_info('old'));
    await Future.wait([opening, stopping]);
    expect(scope.cancelled, isTrue);
    expect(api.events, [discard]);
  });

  test('switching sources leaves the new encoder active until stop', () async {
    final first = session.open(sourceId: 'old', maxBitrate: 5000000);
    final scope = await api.requested.future;
    final next = session.open(sourceId: 'new', maxBitrate: 5000000);
    api.response.complete(_info('old'));
    await Future.wait([first, next]);
    expect(scope.cancelled, isTrue);
    expect(session.ready, isTrue);
    expect(session.playSessionId, 'session-new');
    expect(api.events, [discard, 'POST /Sessions/Playing session-new']);
    await session.stop();
    expect(api.events, [
      discard,
      'POST /Sessions/Playing session-new',
      'POST /Sessions/Playing/Stopped session-new',
      'DELETE /Videos/ActiveEncodings session-new',
    ]);
  });

  for (final (reason, response) in [
    ('missing source', {'PlaySessionId': 'session-old'}),
    ('missing URL', _info('old', url: '')),
    ('invalid URL', _info('old', url: 'file:///master.m3u8')),
    ('unsupported HLS', _info('old', url: '/master.m3u8?VideoCodec=vp9')),
  ]) {
    test(
      'rejected fixed bitrate discards its encoder once ($reason)',
      () async {
        api.response.complete(response);
        await session.open(sourceId: 'old', maxBitrate: 5000000);
        expect(session.error, isA<FormatException>());
        expect(session.playSessionId, isNull);
        expect(api.events, [discard]);
        await session.stop();
        expect(api.events, [discard]);
      },
    );
  }

  for (final (reason, limit, response) in [
    ('original media', null, {'PlaySessionId': 'session-old'}),
    ('missing session ID', 5000000, _info('old')..remove('PlaySessionId')),
    ('blank session ID', 5000000, _info('old')..['PlaySessionId'] = '  '),
  ]) {
    test('rejected playback skips encoder cleanup for $reason', () async {
      api.response.complete(response);
      await session.open(sourceId: 'old', maxBitrate: limit);
      expect(session.error, isA<FormatException>());
      await session.stop();
      expect(api.events, isEmpty);
    });
  }
}
