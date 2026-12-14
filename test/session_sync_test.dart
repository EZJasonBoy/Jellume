import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/ai_service.dart';
import 'package:jellume/player/apple_tv_player.dart';
import 'package:jellume/player/session.dart';
import 'package:jellume/player/subtitle_sync/engine.dart';
import 'package:jellume/player/subtitle_sync/matcher.dart';
import 'package:jellume/player/translated_subtitles.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

class _Api extends FixtureApi {
  final requested = <int>[];
  @override
  Future<Uint8List> subtitleBytes(Uri address, RequestScope scope) async {
    final id = int.parse(address.pathSegments[address.pathSegments.length - 3]);
    requested.add(id);
    final random = Random(23);
    var start = id == 7 ? 4000 : 6000;
    final lines = <CaptionLine>[];
    for (var i = 0; i < 150; i++) {
      final end = start + (12 + random.nextInt(40)) * 40;
      lines.add(CaptionLine(start, end, 'line $i'));
      start = end + (6 + random.nextInt(90)) * 40;
    }
    return utf8.encode(CaptionTrack(lines, null).srt);
  }
}

class _Service extends AiService {
  _Service() : super('test', 'https://fixture.invalid', 'synthetic', 'test');
  final response = Completer<Map<int, String>>();
  @override
  Future<Map<int, String>> translate(
    Map<int, String> lines,
    String language,
    RequestScope scope, {
    List<String> context = const [],
  }) => response.future;
}

class _App extends FixtureApp {
  _App(super.preferences, super.fixture);
  bool get listening => hasListeners;
  void switchAway() {
    servers = [];
    notifyListeners();
    servers = [fixtureServer];
  }
}

class _Player extends AppleTvPlayer {
  _Player(PlayerConfiguration configuration)
    : super(configuration: configuration);
  @override
  Future<void> stop() async {}
  @override
  Future<void> setSubtitleDelay(Duration delay) async {}
  int additions = 0;
  bool fail = false;
  Completer<void>? pending;
  final started = Completer<void>();
  @override
  Future<void> setSubtitleTrack(SubtitleTrack track) async {
    if (track.uri && !state.tracks.subtitle.contains(track)) {
      additions++;
      if (pending != null) {
        started.complete();
        await pending!.future;
      }
    }
    state = state.copyWith(
      track: state.track.copyWith(subtitle: track),
      tracks: Tracks(subtitle: {...state.tracks.subtitle, track}.toList()),
    );
    if (fail) {
      fail = false;
      throw const FormatException();
    }
  }
}

const _text = '1\n00:00:01,000 --> 00:00:02,000\nHello\n';
final _match = (
  result: SyncResult(scale: 1, offsetMs: 2000, confidence: .9),
  referenceLabel: 'Ref',
);
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late PlaybackSession session;
  late _App app;
  late _Player player;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    app = _App(await SharedPreferences.getInstance(), _Api());
    app.settings['rememberSubtitle'] = false;
    session =
        PlaybackSession(
            app: app,
            server: fixtureServer,
            item: media('film'),
            appleTv: true,
            appleTvPlayerFactory: (config) => player = _Player(config),
          )
          ..ready = true
          ..subtitleMatcher =
              (s, target, excluded, work, {required allowAudio}) async {
                expect(target, [(1000, 2000)]);
                expect(excluded, isNull);
                return _match;
              };
    await session.importSubtitle('English', 'eng', utf8.encode(_text));
  });
  tearDown(() async {
    await session.stop();
    session.dispose();
    app.dispose();
  });

  test(
    'server target excluded from real matching and restored after undo',
    () async {
      session.source = {
        'Id': 'disc',
        'MediaStreams': [
          for (final index in [7, 9])
            {
              'Type': 'Subtitle',
              'Index': index,
              'IsExternal': index == 7,
              'Codec': 'srt',
              'DisplayTitle': 'Track $index',
            },
        ],
      };
      session.subtitleMatcher = matchSubtitle;
      final updates = <List<String>>[];
      session.addListener(() => updates.add(session.syncTargets));
      await session.selectServerSubtitle(session.textSources.first);
      expect(updates.last, ['Track 7']);
      final original = player.state.track.subtitle;
      final preview = (await session.previewSync(0, allowAudio: false))!;
      expect(preview.referenceLabel, 'Track 9');
      expect(preview.offsetMs, closeTo(2000, 40));
      expect((app.fixture as _Api).requested, [7, 9]);
      await session.applySync(preview);
      expect(session.reportBody()['SubtitleStreamIndex'], 7);
      expect(session.syncTargets, ['Track 7']);
      await session.undoSync(0);
      expect(player.state.track.subtitle, original);
      expect(session.selectedServerSubtitle, 7);
    },
  );

  test('AI translation completes on the retimed secondary slot', () async {
    final service = _Service();
    await session.applyCaptions(
      [(source: -1, target: null), (source: 0, target: 'English')],
      service,
      RequestScope(),
    );
    expect(session.syncTargets, hasLength(1));
    await session.applySync((await session.previewSync(0))!);
    service.response.complete({0: 'translated'});
    await drain();
    final track = session.captions!.tracks.last!;
    expect(track.at(3500), 'translated');
    await session.undoSync(0);
    expect(track.at(1500), 'translated');
  });

  test(
    'native copy keeps original, manual delay and stable track count',
    () async {
      final file = session.importedCaptions.values.single;
      await session.adjustSubtitleDelay(350);
      final preview = (await session.previewSync(0))!;
      expect(preview.referenceLabel, 'Ref');
      expect(preview.offsetMs, 2000);
      expect(preview.confidence, .9);
      expect(preview.segmentCount, 1);
      expect(session.canUndoSync(0), isFalse);
      await session.applySync(preview);
      expect(
        await File.fromUri(Uri.parse(player.state.track.subtitle.id))
            .readAsString(),
        contains('00:00:03,000'),
      );
      expect(await file.readAsString(), _text);
      expect(session.canUndoSync(0), isTrue);
      await session.applySync((await session.previewSync(0))!);
      await session.undoSync(0);
      expect(player.state.track.subtitle.id, file.uri.toString());
      expect(session.subtitleDelayMs, 350);
      expect(session.canUndoSync(0), isFalse);
      await session.applySync((await session.previewSync(0))!);
      expect(player.additions, 2);
      expect(session.importedCaptions.values.single, file);
    },
  );
  test('failed platform selection restores current subtitle', () async {
    final original = player.state.track.subtitle;
    final preview = (await session.previewSync(0))!;
    player.fail = true;
    await expectLater(session.applySync(preview), throwsFormatException);
    expect(player.state.track.subtitle, original);
    expect(session.canUndoSync(0), isFalse);
  });
  test('duplicate overlay choices have independent timing and share late translations', () async {
    await session.applyCaptions(
      [(source: 0, target: null), (source: 0, target: null)],
      null,
      RequestScope(),
    );
    expect(session.syncTargets, hasLength(2));
    final original = session.captions!.tracks.last!;
    await session.applySync((await session.previewSync(0))!);
    final first = session.captions!.tracks.first!;
    original.translated[0] = '译文';
    expect(first.at(3200), '译文');
    expect(first.at(1200), '');
    expect(original.at(1200), '译文');
    expect(session.canUndoSync(1), isFalse);
    await session.applySync((await session.previewSync(1))!);
    await session.undoSync(0);
    expect(first.at(1200), '译文');
    expect(original.at(3200), '译文');
  });
  test(
    'piecewise timing reorders valid cues without changing translation IDs',
    () {
      final track = CaptionTrack(const [
        CaptionLine(100, 200, 'a'),
        CaptionLine(300, 400, 'b'),
        CaptionLine(500, 600, 'c'),
      ], 'English');
      track.setTiming(
        (ms) => ms < 300
            ? ms + 1000
            : ms < 500
            ? ms - 350
            : -1,
      );
      track.translated.addAll({0: 'A', 1: 'B', 2: 'C'});
      expect(track.at(10), 'B');
      expect(track.at(1150), 'A');
      expect(track.srt, contains('1\n00:00:00,000 --> 00:00:00,050\nB'));
      expect(track.srt, isNot(contains('C')));
      track.setTiming(null);
      expect(track.at(510), 'C');
    },
  );
  test(
    'no match, failure and explicit cancellation release listener',
    () async {
      session.subtitleMatcher = (s, t, i, w, {required allowAudio}) async =>
          null;
      expect(await session.previewSync(0), isNull);
      expect(app.listening, isFalse);
      session.subtitleMatcher = (s, t, i, w, {required allowAudio}) async =>
          throw const ApiException(500);
      await expectLater(session.previewSync(0), throwsA(isA<ApiException>()));
      expect(app.listening, isFalse);
      session.subtitleMatcher = (s, t, i, w, {required allowAudio}) async =>
          _match;
      final preview = (await session.previewSync(0))!;
      session.cancelSync();
      expect(app.listening, isFalse);
      await expectLater(session.applySync(preview), throwsA(isA<Cancelled>()));
    },
  );
  test('replacement media invalidates a confirmed preview even with the same track ID', () async {
    final preview = (await session.previewSync(0))!;
    session.source = {'Id': 'other'};
    await expectLater(session.applySync(preview), throwsA(isA<Cancelled>()));
    expect(app.listening, isFalse);
    expect(player.additions, 1);
  });

  for (final cause in ['account', 'track', 'stop', 'cancel']) {
    test('late match discarded on $cause', () async {
      final started = Completer<RequestScope>();
      final release = Completer<void>();
      session.subtitleMatcher = (s, t, i, w, {required allowAudio}) async {
        expect(allowAudio, isFalse);
        started.complete(w);
        await release.future;
        return _match;
      };
      final preview = session.previewSync(0, allowAudio: false);
      final work = await started.future;
      switch (cause) {
        case 'account':
          app.switchAway();
        case 'track':
          await session.selectSubtitle(SubtitleTrack.no());
        case 'stop':
          await session.stop();
        case 'cancel':
          session.cancelSync();
      }
      expect(work.cancelled, isTrue);
      release.complete();
      expect(await preview, isNull);
    });
  }
  test('switch wins against in-flight native load', () async {
    final preview = (await session.previewSync(0))!;
    player.pending = Completer<void>();
    final apply = expectLater(
      session.applySync(preview),
      throwsA(isA<Cancelled>()),
    );
    await player.started.future;
    final selection = session.selectSubtitle(SubtitleTrack.no());
    player.pending!.complete();
    await Future.wait([selection, apply]);
    expect(session.syncTargets, isEmpty);
    expect(player.state.track.subtitle.id, 'no');
  });
}
