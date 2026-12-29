import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/l10n/strings.dart';
import 'package:jellume/ui/components.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

void main() {
  final artwork = find.byType(Artwork);
  final hdr = find.text('HDR10+');
  final episode = MediaItem({
    'Id': 'pilot',
    'Type': 'Episode',
    'Name': 'Pilot',
    'SeriesName': 'Orbit',
    'ParentIndexNumber': 2,
    'IndexNumber': 3,
    'DateCreated': DateTime.now().toUtc().toIso8601String(),
    'UserData': {'IsFavorite': true, 'PlayedPercentage': 25},
    'MediaStreams': [
      {'Type': 'Video', 'VideoRangeType': 'HDR10Plus'},
    ],
  });

  Future<FixtureApp> pumpCard(
    WidgetTester tester, {
    bool row = false,
    bool below = false,
  }) async {
    SharedPreferences.setMockInitialValues({});
    final app = FixtureApp(await SharedPreferences.getInstance(), FixtureApi());
    addTearDown(app.dispose);
    final card = MediaCard(
      server: fixtureServer,
      item: episode,
      landscape: true,
      horizontal: row,
      badgesBelowArtwork: below,
      showEpisodeSeason: true,
      onTap: () {},
    );
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: MaterialApp(
          localizationsDelegates: const [AppStrings.delegate],
          home: Center(child: SizedBox(width: 320, child: card)),
        ),
      ),
    );
    return app;
  }

  testWidgets('poster reacts to its own patch and settings', (tester) async {
    final app = await pumpCard(tester);
    final star = find.byIcon(CupertinoIcons.star_fill);
    expect(tester.getRect(artwork).contains(tester.getCenter(hdr)), isTrue);
    final newBadge = tester.getRect(find.text('New'));
    expect(newBadge.left, greaterThan(tester.getRect(star).right));
    final original = tester.widget<Artwork>(artwork);
    app.updateUserData(fixtureServer, media('other'), {'Played': true});
    await tester.pump();
    expect(tester.widget<Artwork>(artwork), same(original));

    app.updateUserData(fixtureServer, episode, {'Played': true});
    await tester.pump();
    expect(find.text('New'), findsNothing);
    expect(find.byIcon(CupertinoIcons.checkmark), findsOneWidget);
    await app.setSetting('showHdrBadge', false);
    await tester.pump();
    expect(hdr, findsNothing);
    expect(star, findsOneWidget);
  });

  testWidgets('history and row badges follow the caption', (tester) async {
    for (final row in [false, true]) {
      final app = await pumpCard(tester, row: row, below: !row);
      app.updateUserData(fixtureServer, episode, {'Played': true});
      await tester.pump();
      expect(find.text(row ? 'Pilot' : 'Orbit'), findsOneWidget);
      final title = find.bySemanticsLabel(RegExp('Orbit · S02E03 Pilot'));
      expect(title, findsOneWidget);
      final caption = tester.getRect(find.text('Orbit · Season 2, Episode 3'));
      expect(tester.getRect(hdr).top, greaterThan(caption.bottom));
      final watched = find.byIcon(CupertinoIcons.checkmark_circle);
      expect(tester.widget<Icon>(watched).semanticLabel, 'Watched');
      final progress = find.byType(LinearProgressIndicator);
      expect(tester.widget<LinearProgressIndicator>(progress).value, .25);
      expect(tester.getBottomLeft(progress), tester.getBottomLeft(artwork));
    }
  });
}
