import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/player/subtitle_sync/matcher.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

class _Api extends FixtureApi {
  final callsByIndex = <int>[];
  final content = <int, String>{};
  void Function(RequestScope)? onRead;
  @override
  Future<Uint8List> subtitleBytes(Uri address, RequestScope scope) async {
    final index = int.parse(address.pathSegments.reversed.elementAt(2));
    callsByIndex.add(index);
    onRead?.call(scope);
    final body = content[index];
    if (body == null) throw const ApiException(404);
    return utf8.encode(body);
  }
}

class _Session implements PlaybackSession {
  _Session(this.app);
  @override
  final FixtureApp app;
  @override
  Server get server => fixtureServer;
  @override
  final item = media('video');
  @override
  bool closed = false;
  @override
  Json? source = {'Id': 'source', 'Path': '/library/movie.mkv'};
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Json _track(int index, [Json options = const {}]) => {
  'Type': 'Subtitle',
  'Index': index,
  'Codec': 'subrip',
  'IsExternal': false,
  'DisplayTitle': 'Track $index',
  ...options,
};

void main() {
  final random = Random(1234);
  var time = 0;
  final target = List.generate(160, (_) {
    final start = time + 500 + random.nextInt(4000);
    time = start + 800 + random.nextInt(2600);
    return (start, time);
  });
  String stamp(int ms) =>
      Duration(milliseconds: ms + 2400).toString().substring(0, 11);
  String srt(Iterable<(int, int)> cues) => [
    for (final (start, end) in cues)
      '${stamp(start)} --> ${stamp(end)}\nHello\n',
  ].join('\n');
  late _Session session;
  late _Api api;
  late RequestScope scope;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    api = _Api();
    session = _Session(FixtureApp(await SharedPreferences.getInstance(), api));
    scope = RequestScope();
    addTearDown(session.app.dispose);
  });

  test(
    'extracts embedded text, skips self, partial and bitmap, compares matches',
    () async {
      session.source!['MediaStreams'] = [
        _track(0),
        _track(1, {'IsForced': true}),
        _track(2, {'Codec': 'pgssub'}),
        _track(3, {'Title': 'Signs & Songs'}),
        _track(4, {'IsExternal': true, 'IsDefault': true}),
        _track(5),
        _track(6, {'IsDefault': true}),
      ];
      api.content[6] = srt([
        for (final (i, cue) in target.indexed)
          if (i % 4 != 0) cue,
      ]);
      api.content[5] = srt(target);
      final match = await matchSubtitle(
        session,
        target,
        0,
        scope,
        allowAudio: false,
      );
      expect(api.callsByIndex, [6, 5]);
      expect(match?.referenceLabel, 'Track 5');
      expect(match?.result.offsetMs, closeTo(2400, 50));
    },
  );

  test('bounds retries and falls back to a same-name sidecar', () async {
    session.source!['MediaStreams'] = [
      for (var i = 0; i < 6; i++) _track(i),
      _track(6, {'IsExternal': true, 'Path': '/library/other.srt'}),
      _track(7, {'IsExternal': true, 'Path': '/library/movie.en.srt'}),
    ];
    api.content[1] = 'invalid';
    api.content[7] = srt(target);
    final match = await matchSubtitle(
      session,
      target,
      null,
      scope,
      allowAudio: false,
    );
    expect(api.callsByIndex, [0, 1, 2, 7]);
    expect(match?.referenceLabel, 'Track 7');
  });

  test('no available reference returns null without audio', () async {
    session.source!['MediaStreams'] = [_track(1), _track(1)];
    expect(
      await matchSubtitle(session, target, null, scope, allowAudio: false),
      isNull,
    );
    expect(api.callsByIndex, [1]);
  });

  test(
    'cancellation during failed download suppresses retries and audio',
    () async {
      session.source!['MediaStreams'] = [_track(1), _track(2)];
      api.onRead = (work) => work.cancel();
      await expectLater(
        matchSubtitle(session, target, null, scope, allowAudio: true),
        throwsA(isA<Cancelled>()),
      );
      expect(api.callsByIndex, [1]);
    },
  );

  test('late response after source switch is discarded', () async {
    session.source!['MediaStreams'] = [_track(1)];
    api.content[1] = srt(target);
    api.onRead = (_) => session.source = {'Id': 'other'};
    await expectLater(
      matchSubtitle(session, target, null, scope, allowAudio: false),
      throwsA(isA<Cancelled>()),
    );
  });

  test('account switch stops retry after failed request', () async {
    session.source!['MediaStreams'] = [_track(1), _track(2)];
    api.onRead = (_) => session.app.servers = [];
    await expectLater(
      matchSubtitle(session, target, null, scope, allowAudio: true),
      throwsA(isA<Cancelled>()),
    );
    expect(api.callsByIndex, [1]);
  });
}
