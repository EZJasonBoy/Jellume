import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/ai_service.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/series_preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

void main() {
  late SharedPreferences store;
  SeriesPreferences prefs({
    String series = 'show',
    int? season = 1,
    Server server = fixtureServer,
  }) => SeriesPreferences.forItem(
    store,
    server,
    MediaItem({
      'Type': 'Episode',
      'SeriesId': series,
      'ParentIndexNumber': season,
    }),
  )!;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    store = await SharedPreferences.getInstance();
  });

  test(
    'series and season scopes isolate accounts and handle specials',
    () async {
      final first = prefs();
      await first.saveRate(1.25);
      await first.saveAudio(TrackFeatures('jpn', 'Stereo'));
      await first.saveDelay(-500);
      await first.saveSubtitle(null);
      final special = prefs(season: 0);
      expect(special.rate, 1.25);
      expect(special.audio, isNotNull);
      expect(special.delay, 0);
      expect(special.subtitlesOff, isFalse);
      expect(prefs().subtitlesOff, isTrue);
      expect(prefs().delay, -500);
      await prefs().saveDelay(0);
      expect(prefs().delay, 0);
      expect(prefs(season: null).hasSeason, isFalse);
      expect(prefs(series: 'other').rate, isNull);
      for (final field in ['address', 'userId', 'id']) {
        final other = prefs(
          server: Server.fromJson({...fixtureServer.toJson(), field: 'other'}),
        );
        expect(other.audio, isNull);
        expect(other.subtitlesOff, isFalse);
      }
      expect(
        SeriesPreferences.forItem(
          store,
          fixtureServer,
          MediaItem({'Type': 'Movie'}),
        ),
        isNull,
      );
    },
  );

  test('matches language aliases, script and group, skips ambiguous and forced tracks', () {
    final saved = TrackFeatures('chi', 'S01E01 简中 Group A');
    final options = ['繁中 Group A', '简中 Group B', 'S01E02 简中 Group A'];
    expect(saved.match(options, (t) => TrackFeatures('zh', t)), options.last);
    expect(
      saved.match(['简中 forced', '繁中'], (t) => TrackFeatures('zh', t)),
      isNull,
    );
    expect(
      saved.match(['简中 B', '简中 C'], (t) => TrackFeatures('zh', t)),
      isNull,
    );
    expect(
      TrackFeatures(
        'ja',
        null,
      ).match(['en', 'jpn'], (s) => TrackFeatures(s, null)),
      'jpn',
    );
    expect(
      TrackFeatures(null, null).match([1], (_) => TrackFeatures(null, null)),
      isNull,
    );
  });

  test('dual tracks remap independently, consent is specific to one service configuration', () async {
    final ja = TrackFeatures('ja', 'Japanese');
    final en = TrackFeatures('en', 'English');
    const choices = [(source: 0, target: '简体中文'), (source: 1, target: null)];
    const ai = AiService(
      'translator',
      'https://translator.invalid',
      'private-key',
      'model',
    );
    const changed = AiService(
      'translator',
      'https://translator.invalid',
      'new-key',
      'model',
    );
    await prefs().saveCaptions(choices, [ja, en], ai, authorize: false);
    final saved = prefs().captions([en, ja])!;
    expect(saved.choices, [
      (source: 1, target: '简体中文'),
      (source: 0, target: null),
    ]);
    expect(saved.authorized, isFalse);
    expect(saved.service([changed, ai]), ai);
    expect(prefs().captions([ja]), isNull);
    await prefs().saveCaptions(choices, [ja, en], ai, authorize: true);
    final authorized = prefs().captions([en, ja])!;
    expect(authorized.authorized, isTrue);
    expect(authorized.service([changed]), isNull);
    final data = store.getKeys().map((k) => '$k ${store.get(k)}').join();
    for (final secret in [
      'private-key',
      'translator.invalid',
      'fixture.invalid',
      'Japanese',
    ]) {
      expect(data, isNot(contains(secret)));
    }
    await prefs().saveCaptions(choices, [ja], ai, authorize: true);
    expect(prefs().captions([ja, en]), isNull);
  });
}
