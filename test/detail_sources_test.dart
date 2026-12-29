import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/l10n/strings.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/detail.dart';
import 'package:jellume/ui/tv_mode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

class _SourceApi extends FixtureApi {
  _SourceApi(this.movie);
  final MediaItem movie;

  @override
  Future<MediaItem> item(String id, RequestScope scope) async => movie;

  @override
  Future<MediaPage> similar(
    String id,
    RequestScope scope, {
    int? limit,
  }) async => MediaPage([], 0);
}

Future<void> _open(
  WidgetTester tester,
  Json data, {
  TargetPlatform? tvPlatform,
}) async {
  final tv = tvPlatform != null;
  final appleTv = tvPlatform == TargetPlatform.iOS;
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = switch (tvPlatform) {
    null => const Size(360, 760),
    TargetPlatform.iOS => const Size(1920, 1080),
    _ => const Size(960, 540),
  };
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final movie = MediaItem({
    'Id': 'movie',
    'Name': 'Film',
    'Type': 'Movie',
    ...data,
  });
  final app = FixtureApp(
    await SharedPreferences.getInstance(),
    _SourceApi(movie),
  );
  addTearDown(app.dispose);
  await tester.pumpWidget(
    AppScope(
      state: app,
      child: TvMode(
        enabled: tv,
        appleTv: appleTv,
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: const [AppStrings.delegate],
          theme: tv ? tvTheme(ThemeData(platform: tvPlatform)) : null,
          scrollBehavior: tv ? const TvScrollBehavior() : null,
          home: DetailPage(server: fixtureServer, initial: movie),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

String _selectedId(WidgetTester tester) => tester
    .widget<SourceInformation>(
      find.byType(SourceInformation, skipOffstage: false),
    )
    .source['Id'];

void main() {
  const video = {'Type': 'Video', 'Width': 3840, 'Height': 2160};

  testWidgets('item metadata alone supplies a read-only source', (
    tester,
  ) async {
    await _open(tester, {'Container': 'mp4', 'Size': 2097152});
    expect(find.text('MP4 · 2.0 MB'), findsOneWidget);
    expect(find.byType(PressableCard), findsNothing);
    expect(find.text('All'), findsNothing);
  });

  testWidgets('a single source inherits file details without a picker', (
    tester,
  ) async {
    await _open(tester, {
      'Container': 'mkv',
      'Size': 1073741824,
      'MediaStreams': [video],
      'MediaSources': [
        {'Id': 'only', 'Name': '  '},
      ],
    });
    expect(find.text('MKV'), findsOneWidget);
    expect(find.text('MKV · 1.0 GB'), findsOneWidget);
    expect(find.text('4K'), findsOneWidget);
    expect(find.byType(PressableCard), findsNothing);
    expect(find.text('All'), findsNothing);
  });

  testWidgets('cards and sheet share titles, eligibility and selection', (
    tester,
  ) async {
    await _open(tester, {
      'Container': 'mov',
      'MediaSources': [
        {'Id': 'a', 'Name': '  Cut '},
        {'Id': '', 'Container': 'mkv', 'Size': 1073741824},
        {
          'Id': 'b',
          'Name': 'Cut',
          'MediaStreams': [video],
        },
        {'Id': 'c', 'Name': ' '},
      ],
    });
    final first = find.widgetWithText(PressableCard, 'Cut #1');
    final third = find.widgetWithText(PressableCard, 'Cut #3');
    final last = find.widgetWithText(PressableCard, 'Media file');
    expect(first.hitTestable(), findsOneWidget);
    expect(tester.getSemantics(first), isSemantics(isSelected: true));
    expect(find.text('MKV'), findsOneWidget);
    expect(find.widgetWithText(PressableCard, 'MKV'), findsNothing);
    expect(last, findsOneWidget);
    expect(third.hitTestable(), findsNothing);
    expect(tester.getSize(first).height, tester.getSize(third).height);
    expect(find.text('4K'), findsNothing);

    await tester.tap(find.text('All'));
    await tester.pumpAndSettle();
    ListTile tile(String title) =>
        tester.widget(find.widgetWithText(ListTile, title));
    expect(tile('Cut #1').selected, isTrue);
    expect(tile('MKV').onTap, isNull);
    expect(tile('Media file').selected, isFalse);
    await tester.tap(find.widgetWithText(ListTile, 'Cut #3'));
    await tester.pumpAndSettle();
    expect(_selectedId(tester), 'b');
    expect(find.text('4K'), findsOneWidget);
    expect(tester.getSemantics(third), isSemantics(isSelected: true));
    expect(tester.getCenter(third).dx, closeTo(180, .01));

    await tester.drag(third, const Offset(-260, 0));
    await tester.pumpAndSettle();
    await tester.tap(last);
    await tester.pumpAndSettle();
    expect(_selectedId(tester), 'c');
    expect(find.text('4K'), findsNothing);
    await tester.tap(find.text('All'));
    await tester.pumpAndSettle();
    expect(tile('Media file').selected, isTrue);
    expect(tile('Cut #3').selected, isFalse);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('TV selection and dismissal return focus to All ($platform)', (
      tester,
    ) async {
      await _open(tester, {
        'MediaSources': [
          {'Id': 'a', 'Name': 'First'},
          {'Id': 'b', 'Name': 'Second'},
        ],
      }, tvPlatform: platform);
      Future<void> press(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
      }

      await press(LogicalKeyboardKey.arrowDown);
      final cardTitle = find.descendant(
        of: find.byType(PressableCard),
        matching: find.text('First'),
      );
      expect(Focus.of(tester.element(cardTitle)).hasPrimaryFocus, isTrue);
      await press(LogicalKeyboardKey.arrowUp);
      final trigger = tester
          .widget<TextButton>(find.widgetWithText(TextButton, 'All'))
          .focusNode!;
      expect(trigger.hasPrimaryFocus, isTrue);
      await press(LogicalKeyboardKey.select);
      await press(LogicalKeyboardKey.arrowDown);
      await press(LogicalKeyboardKey.select);
      expect(_selectedId(tester), 'b');
      expect(trigger.hasPrimaryFocus, isTrue);
      await press(LogicalKeyboardKey.select);
      expect(find.byType(SheetHeader), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(_selectedId(tester), 'b');
      expect(trigger.hasPrimaryFocus, isTrue);
    });
  }
}
