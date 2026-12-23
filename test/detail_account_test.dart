import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/ui/components.dart';
import 'package:jellume/ui/detail.dart';
import 'package:jellume/ui/page_visibility.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

const _item = '/Users/u/Items/show';
const _seasons = '/Shows/show/Seasons';
const _similar = '/Items/show/Similar';
const _series = {'Id': 'show', 'Type': 'Series', 'Name': 'Series'};
final _other = Server.fromJson({
  ...fixtureServer.toJson(),
  'id': 'other',
  'userId': 'other',
});

class _DetailApi extends FixtureApi {
  final paths = <String>[];
  late RequestScope work;
  late Completer<Object?> response;

  @override
  Future<Object?> get(
    String path, {
    Json params = const {},
    RequestScope? scope,
  }) {
    paths.add(path);
    work = scope!;
    response = Completer<Object?>();
    return response.future;
  }
}

void main() {
  late _DetailApi api;
  late FixtureApp app;
  late NavigatorState navigator;

  Future<void> open(WidgetTester tester, String pending) async {
    SharedPreferences.setMockInitialValues({});
    api = _DetailApi();
    app = FixtureApp(await SharedPreferences.getInstance(), api)
      ..servers = [fixtureServer, _other];
    addTearDown(app.dispose);
    final observer = BrowseRouteObserver();
    addTearDown(observer.dispose);
    await tester.pumpWidget(
      AppScope(
        state: app,
        child: NavigationActivity(
          observer: observer,
          child: MaterialApp(
            navigatorObservers: [observer],
            home: DetailPage(
              server: fixtureServer,
              initial: MediaItem(_series),
            ),
          ),
        ),
      ),
    );
    navigator = observer.navigator!;
    if (pending != _item) {
      api.response.complete(_series);
      await tester.pumpAndSettle();
    }
    if (pending == _similar) {
      api.response.complete([]);
      await tester.pumpAndSettle();
    }
    expect(api.paths.last, pending);
  }

  Future<void> cover(WidgetTester tester) async {
    navigator.push(MaterialPageRoute(builder: (_) => const SizedBox.shrink()));
    await tester.pumpAndSettle();
    expect(api.work.cancelled, isTrue);
  }

  for (final (path, result) in [
    (_item, {..._series, 'Overview': 'Stale detail'}),
    (
      _seasons,
      [
        {'Id': 's1', 'Type': 'Season', 'Name': 'Stale season'},
      ],
    ),
    (_similar, [media('Stale recommendation').data]),
  ]) {
    for (final fail in [false, true]) {
      testWidgets(
        'switching accounts drops late ${fail ? 'error' : 'result'} for $path',
        (tester) async {
          await open(tester, path);
          final requested = api.paths.toList();
          await app.select(_other);
          if (fail) {
            api.response.completeError(const FormatException('Stale error'));
          } else {
            api.response.complete(result);
          }
          // Resolve before the account change can rebuild the route.
          await tester.idle();
          await tester.pumpAndSettle();
          expect(find.text('Stale detail'), findsNothing);
          expect(find.text('Stale season'), findsNothing);
          expect(find.byType(MediaCard), findsNothing);
          expect(find.byType(InlineStatus), findsNothing);
          await cover(tester);
          navigator.pop();
          await tester.pumpAndSettle();
          expect(api.paths, requested);
        },
      );
    }
  }

  testWidgets('account changes cancel visible work before a reply arrives', (
    tester,
  ) async {
    await open(tester, _seasons);
    await app.select(_other);
    await tester.pump();
    expect(api.work.cancelled, isTrue);
    api.response.complete([]);
    await tester.pumpAndSettle();
    expect(api.paths, [_item, _seasons]);
  });

  testWidgets('retry actions cannot request data for the previous account', (
    tester,
  ) async {
    await open(tester, _seasons);
    api.response.completeError(const FormatException('Seasons failed'));
    await tester.pumpAndSettle();
    expect(api.paths.last, _similar);
    api.response.completeError(const FormatException('Similar failed'));
    await tester.pumpAndSettle();
    final errors = tester
        .widgetList<InlineStatus>(find.byType(InlineStatus))
        .toList();
    expect(errors, hasLength(2));
    await app.select(_other);
    for (final error in errors) {
      error.retry!();
    }
    await tester.pumpAndSettle();
    expect(api.paths, [_item, _seasons, _similar]);
  });

  testWidgets(
    'replacing the account under the same server ID while covered blocks resume',
    (tester) async {
      await open(tester, _similar);
      final stale = api.response;
      await cover(tester);
      app.servers = [
        Server.fromJson({...fixtureServer.toJson(), 'userId': 'replacement'}),
      ];
      navigator.pop();
      await tester.pumpAndSettle();
      stale.completeError(const FormatException('Late error'));
      await tester.pumpAndSettle();
      expect(api.paths, [_item, _seasons, _similar]);
      expect(find.byType(InlineStatus), findsNothing);
    },
  );

  testWidgets(
    'same account resumes the interrupted stage and ignores old work',
    (tester) async {
      await open(tester, _seasons);
      final stale = api.response;
      await cover(tester);
      stale.completeError(const FormatException('Cancelled'));
      await tester.idle();
      navigator.pop();
      await tester.pumpAndSettle();
      expect(api.paths, [_item, _seasons, _item]);
      expect(find.byType(InlineStatus), findsNothing);
      api.response.complete(_series);
      await tester.pumpAndSettle();
      api.response.complete([]);
      await tester.pumpAndSettle();
      final interrupted = api.response;
      await cover(tester);
      navigator.pop();
      await tester.pumpAndSettle();
      expect(api.paths, [_item, _seasons, _item, _seasons, _similar, _similar]);
      interrupted.complete([media('Stale recommendation').data]);
      await tester.pumpAndSettle();
      expect(find.byType(MediaCard), findsNothing);
      api.response.complete([media('Fresh recommendation').data]);
      await tester.pumpAndSettle();
      expect(find.byType(MediaCard), findsOneWidget);
    },
  );
}
