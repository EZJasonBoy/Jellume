import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/continuation.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/sync/trakt_progress.dart';

import 'support/trakt_fixture.dart';

void main() {
  final now = DateTime.utc(2026, 12, 1, 16);
  DateTime ago(int minutes) => now.subtract(Duration(minutes: minutes));
  WatchPoint point(
    double p, {
    int? age,
    int minutes = 60,
    bool watched = false,
  }) => WatchPoint(
    percent: p,
    at: age == null ? null : ago(age),
    runtimeMs: minutes * 60000,
    watched: watched,
  );
  final base = TraktSnapshot(
    point(30, age: 30),
    point(30, age: 30),
    false,
    ago(29),
  );
  TraktSource compare(
    WatchPoint server,
    WatchPoint? remote, {
    TraktSnapshot? snapshot,
    bool playing = false,
    DateTime? manualAt,
    DateTime? eventAt,
  }) => mergeTrakt(
    server: server,
    remote: remote,
    base: snapshot,
    now: now,
    playing: playing,
    manualAt: manualAt,
    eventAt: eventAt,
  );

  test('normalize exact movie/episode IDs and reject missing or contradictory metadata', () {
    final id = TraktMedia.parse('movie', {
      'Tmdb': '00101',
      'IMDb': ' TT0123456 ',
      'Tvdb': '21',
      'unknown': 3,
    })!;
    expect(id.ids, {'tmdb': 101, 'imdb': 'tt0123456'});
    expect(id.matches(TraktMedia.fromItem(movie())!), isTrue);
    expect(
      id.matches(TraktMedia.parse('movie', {'tmdb': 101, 'imdb': 'tt99'})!),
      isFalse,
    );
    expect(id.matches(TraktMedia.parse('episode', {'tmdb': 101})!), isFalse);
    expect(TraktMedia.parse('movie', {'Imdb': 'invalid', 'Tmdb': 0}), isNull);
    expect(
      TraktMedia.fromItem(MediaItem({'Type': 'Series', 'ProviderIds': id.ids})),
      isNull,
    );
    expect(
      TraktMedia.fromItem(
        MediaItem({
          'Type': 'Episode',
          'IsMissing': true,
          'ProviderIds': id.ids,
        }),
      ),
      isNull,
    );
    final episode = TraktMedia.fromItem(
      MediaItem({
        'Type': 'Episode',
        'SeriesId': 'private',
        'ProviderIds': {'Tvdb': '52'},
      }),
    )!;
    expect(episode.body(42.5), {
      'episode': {
        'ids': {'tvdb': 52},
      },
      'progress': 42.5,
    });
  });

  test('history and rewatch progress coexist, and later completion supersedes a stale pause', () {
    final id = TraktMedia.fromItem(movie())!;
    final index = TraktIndex(
      [
        paused(ago(4), 35),
        paused(ago(10), 46),
        paused(ago(1), 100),
        paused(ago(1), -10),
      ],
      [watchedAt(ago(8))],
    );
    final rewatch = index.lookup(id)!;
    expect(rewatch.percent, 35);
    expect(rewatch.watched, isTrue);
    expect(rewatch.lastWatched, ago(8));
    expect(rewatch.position(sampleRuntime), const Duration(minutes: 21));
    expect(index.paused, hasLength(1));
    index.put(TraktEntry.parse(watchedAt(ago(1)), history: true)!);
    expect(index.lookup(id)!.percent, 0);
    expect(index.paused, isEmpty);
  });

  test('prior snapshots accept either side moving backward and keep the previous choice', () {
    expect(compare(point(30), point(60), snapshot: base), TraktSource.trakt);
    expect(compare(point(30), point(10), snapshot: base), TraktSource.trakt);
    expect(compare(point(15), point(30), snapshot: base), TraktSource.server);
    expect(compare(point(0), point(65)), TraktSource.trakt);
    final picked = TraktSnapshot(point(50), point(22), true, ago(1));
    expect(
      compare(
        point(50),
        point(22),
        snapshot: TraktSnapshot.decode(picked.encode()),
      ),
      TraktSource.trakt,
    );
    expect(compare(point(50), null, snapshot: picked), TraktSource.server);
  });

  test('concurrent edits, stale clocks, unknown dates and future dates stay ambiguous', () {
    expect(
      compare(point(50, age: 5), point(70, age: 4), snapshot: base),
      TraktSource.ask,
    );
    expect(
      compare(point(50, age: 30), point(70, age: 5), snapshot: base),
      TraktSource.ask,
    );
    expect(compare(point(30), point(70, age: 4)), TraktSource.ask);
    expect(compare(point(30, age: 4), point(70, age: -4)), TraktSource.ask);
    expect(compare(point(30, age: 4), point(33, age: 3)), TraktSource.server);
    expect(compare(point(30), point(30.4)), TraktSource.server);
    expect(compare(point(30), point(30.5)), TraktSource.ask);
  });

  test('an active session, manual choice, or actual offline event takes precedence', () {
    expect(compare(point(10), point(70), playing: true), TraktSource.playing);
    expect(
      compare(point(0), point(70, age: 5), manualAt: ago(2)),
      TraktSource.server,
    );
    expect(
      compare(point(0), point(70, age: 1), manualAt: ago(6)),
      TraktSource.trakt,
    );
    expect(
      compare(point(70), point(10, age: 2), eventAt: ago(3)),
      TraktSource.trakt,
    );
    expect(
      compare(point(70), point(10, age: 3), eventAt: ago(2)),
      TraktSource.server,
    );
    expect(
      compare(point(0, watched: true, age: 12), point(10, age: 1)),
      TraktSource.trakt,
    );
    expect(compare(point(60, age: 12), point(30, age: 2)), TraktSource.trakt);
    expect(compare(point(30, age: 2), point(60, age: 12)), TraktSource.server);
  });

  test('do not auto-sync incompatible versions or missing local duration', () {
    expect(compare(point(0, minutes: 0), point(50)), TraktSource.incompatible);
    expect(compare(point(0, minutes: 90), point(50)), TraktSource.incompatible);
    expect(compare(point(0, minutes: 63), point(50)), TraktSource.trakt);
    expect(compare(point(0), point(50, minutes: 0)), TraktSource.trakt);
  });

  test('smart continuation keeps a watched episode with an active rewatch', () {
    MediaItem episode(int number, bool watched) => MediaItem({
      'Type': 'Episode',
      'Id': 'e$number',
      'SeriesId': 's',
      'ParentIndexNumber': 1,
      'IndexNumber': number,
      'UserData': {
        'Played': watched,
        'PlaybackPositionTicks': watched ? 100000000 : 0,
        if (watched) 'LastPlayedDate': ago(2).toIso8601String(),
      },
    });
    expect(continuationTarget([episode(1, true), episode(2, false)])!.id, 'e1');
  });
}
