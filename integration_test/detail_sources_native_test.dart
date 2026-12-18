import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/l10n/strings.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/detail.dart';
import 'package:jellume/ui/theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test/support/fixture_api.dart';

final _movie = MediaItem({
  ...media('星海远航').data,
  'MediaSources': [
    {
      'Id': 'uhd',
      'Name': '蓝光原盘',
      'Container': 'mkv',
      'Size': 45741401702,
      'Bitrate': 58240000,
      'MediaStreams': [
        {
          'Type': 'Video',
          'Width': 3840,
          'Height': 2160,
          'VideoRangeType': 'DOVI',
          'Codec': 'hevc',
        },
        {'Type': 'Audio', 'Codec': 'truehd', 'DisplayTitle': 'Dolby Atmos'},
      ],
    },
    {
      'Id': 'hd',
      'Name': '高清版',
      'Container': 'mkv',
      'Size': 916140851,
      'Bitrate': 4950000,
    },
  ],
});

class _MovieApi extends FixtureApi {
  @override
  Future<MediaItem> item(String id, RequestScope scope) async => _movie;
  @override
  Future<MediaPage> similar(
    String id,
    RequestScope scope, {
    int? limit,
  }) async => MediaPage([], 0);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('detail selects a source from the shelf and the full list', (
    tester,
  ) async {
    await Glass.initialize();
    final app = FixtureApp(await SharedPreferences.getInstance(), _MovieApi());
    addTearDown(app.dispose);
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: MaterialApp(
          locale: appLocale('zh-Hans'),
          supportedLocales: appSupportedLocales,
          localizationsDelegates: const [
            AppStrings.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          theme: createAppTheme(Colors.blue, Brightness.dark),
          home: DetailPage(server: fixtureServer, initial: _movie),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('4K'), findsOneWidget);
    for (final name in ['4k', 'dolby-vision', 'atmos']) {
      await precacheImage(
        AssetImage('assets/badges/$name.webp'),
        tester.element(find.text('资源')),
      );
    }
    await tester.pumpAndSettle();
    final withBadges = find.widgetWithText(PressableCard, '蓝光原盘');
    final withoutBadges = find.widgetWithText(PressableCard, '高清版');
    expect(
      tester.getSize(withBadges).height,
      tester.getSize(withoutBadges).height,
    );
    expect(
      tester.getBottomLeft(find.text('58.24 Mbps').first).dy,
      closeTo(tester.getBottomLeft(find.text('4.95 Mbps').first).dy, .01),
    );
    await tester.drag(find.text('蓝光原盘').first, const Offset(-255, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.text('高清版').first);
    await tester.pumpAndSettle();
    expect(find.text('4K'), findsNothing);
    expect(find.text('4.95 Mbps'), findsWidgets);
    await tester.tap(find.text('全部'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, '蓝光原盘'));
    await tester.pumpAndSettle();
    expect(find.text('4K'), findsOneWidget);
  });
}
