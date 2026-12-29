import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/detail.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

class _LogoApi extends FixtureApi {
  final movie = MediaItem({
    'Id': 'film',
    'Name': 'Logo only',
    'Type': 'Movie',
    'ImageTags': {'Logo': 'fixture'},
    'UserData': {'PlaybackPositionTicks': 200000000},
  });

  @override
  Future<MediaItem> item(String id, RequestScope scope) async => movie;

  @override
  Future<MediaPage> similar(
    String id,
    RequestScope scope, {
    int? limit,
  }) async => MediaPage([], 0);
}

void main() {
  testWidgets('logo-only detail adapts to rotation and live preview settings', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 720);
    tester.view.padding = const FakeViewPadding(top: 24);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final api = _LogoApi();
    final app = FixtureApp(await SharedPreferences.getInstance(), api)
      ..settings['showPreviewImage'] = true;
    addTearDown(app.dispose);
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: MaterialApp(
          home: DetailPage(server: fixtureServer, initial: api.movie),
        ),
      ),
    );
    await tester.pumpAndSettle();
    double? height() =>
        tester.widget<SliverAppBar>(find.byType(SliverAppBar)).expandedHeight;
    final play = find.widgetWithText(GlassActionButton, '继续 00:20');
    final restart = find.widgetWithText(GlassActionButton, '从头观看');
    expect(height(), 178);
    expect(tester.getCenter(play).dy, tester.getCenter(restart).dy);

    tester.view.physicalSize = const Size(720, 360);
    await tester.pumpAndSettle();
    expect(height(), closeTo((360 - 24) * .27, .01));
    expect(
      tester.getTopLeft(find.byType(GlassBackButton)),
      const Offset(14, 30),
    );
    expect(restart.hitTestable(), findsOneWidget);

    await app.setSetting('showPreviewImage', false);
    await tester.pumpAndSettle();
    expect(height(), isNull);
    expect(find.byType(FlexibleSpaceBar), findsNothing);
    expect(play.hitTestable(), findsOneWidget);
    expect(find.byTooltip('更多操作').hitTestable(), findsOneWidget);
  });
}
