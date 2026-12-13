import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/player/playback_reporter.dart';
import 'package:jellume/player/progress_recovery.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

class _Api extends FixtureApi {
  bool offline = true;
  Json data = {'PlaybackPositionTicks': 5, 'Played': false};
  final posts = <Json>[];
  final reads = <RequestScope>[];
  Completer<void>? gate;

  @override
  Future<MediaItem> item(String id, RequestScope scope) async {
    reads.add(scope);
    await gate?.future;
    if (id == 'gone') throw const ApiException(404);
    if (id == 'unavailable') throw const ApiException(503);
    return media(id).withUserData(data);
  }

  @override
  Future<Object?> post(
    String path, {
    Object? body,
    Json params = const {},
    RequestScope? scope,
  }) async {
    if (offline) throw const Cancelled();
    posts.add({'path': path, ...object(body)});
    return null;
  }
}

void main() {
  late SharedPreferences prefs;
  late _Api api;
  late FixtureApp app;
  late ProgressRecovery recovery;
  Json at(int tick) => {
    'ItemId': 'episode',
    'PositionTicks': tick,
    'PlaySessionId': 'secret-session',
  };

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    api = _Api();
    app = FixtureApp(prefs, api);
    recovery = ProgressRecovery(app);
  });

  tearDown(() {
    recovery.detach();
    app.dispose();
  });

  Json queued() => jsonDecode(prefs.getString(prefs.getKeys().single)!);
  Future<void> enqueue(String id) async {
    final body = {...at(12), 'ItemId': id};
    final reporter = PlaybackReporter(api, recovery: recovery)
      ..start(() => body);
    await reporter.finish(body, encoded: false);
  }

  Future<void> fail() async {
    final reporter = PlaybackReporter(api, recovery: recovery)
      ..start(() => at(1));
    reporter.progress(at(10));
    await reporter.finish(at(20), encoded: false);
    expect(queued()['episode']['ticks'], 20);
    expect(queued()['episode'].keys, unorderedEquals(['ticks', 'time']));
  }

  test(
    'restart checks remote and retries latest stop without session credentials',
    () async {
      await fail();
      await prefs.reload();
      final restarted = FixtureApp(prefs, api);
      final retry = ProgressRecovery(restarted)..attach();
      await drain();
      expect(api.reads, hasLength(1));
      expect(prefs.getKeys(), isNotEmpty);
      api.offline = false;
      retry.setForeground(true);
      await drain();
      expect(api.posts, [
        {
          'path': '/Sessions/Playing/Stopped',
          'ItemId': 'episode',
          'PositionTicks': 20,
        },
      ]);
      expect(prefs.getKeys(), isEmpty);
      retry.detach();
      restarted.dispose();
    },
  );

  for (final data in [
    {'Played': true, 'PlaybackPositionTicks': 0},
    {'PlaybackPositionTicks': 20},
    {'PlaybackPositionTicks': 30},
    {'PlaybackPositionTicks': 1, 'LastPlayedDate': '2099-01-01T12:00:00Z'},
    <String, dynamic>{},
  ]) {
    test('never overwrites remote state $data', () async {
      await fail();
      api.offline = false;
      api.data = data;
      recovery.attach();
      await drain();
      expect(api.posts, isEmpty);
      expect(prefs.getKeys().isEmpty, data.isNotEmpty);
    });
  }

  test(
    'account switch cancels a late read and isolates same item IDs',
    () async {
      await fail();
      await enqueue('more');
      api.offline = false;
      api.gate = Completer();
      recovery.attach();
      app.servers = [
        Server.fromJson({...fixtureServer.toJson(), 'userId': 'other'}),
      ];
      app.updateUserData(app.active!, media('episode'), {'Played': false});
      api.gate!.complete();
      await drain();
      expect(api.reads.single.cancelled, isTrue);
      expect(api.posts, isEmpty);
      expect(prefs.getKeys(), hasLength(1));
    },
  );

  test(
    'live playback supersedes a pending check and clears failed progress',
    () async {
      await fail();
      api.gate = Completer();
      recovery.attach();
      final reporter = PlaybackReporter(api, recovery: recovery)
        ..start(() => at(25));
      await drain();
      expect(queued()['episode']['ticks'], 25);
      api.offline = false;
      api.gate!.complete();
      await reporter.finish(at(30), encoded: false);
      expect(api.posts.single['PositionTicks'], 30);
      expect(prefs.getKeys(), isEmpty);
    },
  );

  test(
    'missing and unavailable items do not block a later checkpoint',
    () async {
      await enqueue('gone');
      await enqueue('unavailable');
      await fail();
      api.offline = false;
      api.data['LastPlayedDate'] = '2020-01-01T12:00:00Z';
      recovery.attach();
      await drain();
      expect(api.posts.single['ItemId'], 'episode');
      expect(queued().keys, ['unavailable']);
    },
  );

  testWidgets('foreground retry stops while disabled or backgrounded', (
    tester,
  ) async {
    await fail();
    app.settings['smartContinuation'] = false;
    recovery.attach();
    await tester.pump(const Duration(minutes: 1));
    expect(api.reads, isEmpty);
    app.settings['smartContinuation'] = true;
    recovery.setForeground(true);
    await tester.pump();
    expect(api.reads, hasLength(1));
    recovery.setForeground(false);
    await tester.pump(const Duration(minutes: 2));
    expect(api.reads, hasLength(1));
    recovery.setForeground(true);
    await tester.pump();
    api.offline = false;
    await tester.pump(const Duration(minutes: 1));
    expect(api.posts.single['PositionTicks'], 20);
    expect(prefs.getKeys(), isEmpty);
  });

  test('cancelled late 404 leaves both checkpoints untouched', () async {
    await enqueue('gone');
    await enqueue('next');
    api.offline = false;
    api.gate = Completer();
    recovery.attach();
    recovery.setForeground(false);
    api.gate!.complete();
    await drain();
    expect(api.reads.single.cancelled, isTrue);
    expect(api.posts, isEmpty);
    expect(queued().keys, ['gone', 'next']);
  });
}
