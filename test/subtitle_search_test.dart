import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/http_transport.dart';
import 'package:jellume/core/xunlei_subtitles.dart';
import 'package:jellume/player/subtitle_search.dart';
import 'package:material_ui/material_ui.dart';

class _Source extends Fake implements XunleiSubtitles {
  final first = Completer<List<SubtitleRelease>>();
  final scopes = <RequestScope>[];
  bool closed = false;

  @override
  Future<List<SubtitleRelease>> search(String query, RequestScope work) async {
    scopes.add(work);
    if (query == 'Old') return first.future;
    if (scopes.length == 2) throw const ApiException(403);
    return [demo(query)];
  }

  SubtitleRelease demo(String name) => (
    title: name,
    uri: Uri.parse('https://subtitle.v.geilijiasu.com/test.ass'),
    languages: ['简体'],
    duration: const Duration(minutes: 23),
    format: 'ASS',
  );

  @override
  void close() => closed = true;
}

void main() {
  testWidgets(
    'search requires confirmation and discards stale results on small screens',
    (tester) async {
      tester.view.physicalSize = const Size(320, 480);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final source = _Source();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: SubtitleSearch(
                initialQuery: 'Old',
                service: source,
                isCurrent: () => true,
                onSelected: (_) => fail('unexpected download'),
              ),
            ),
          ),
        ),
      );
      expect(find.textContaining('将搜索词发送给迅雷'), findsOneWidget);
      expect(find.textContaining('有权使用的字幕'), findsOneWidget);
      expect(find.textContaining('仅用于本次播放'), findsOneWidget);
      expect(source.scopes, isEmpty);
      final search = find.byIcon(Icons.search);
      await tester.tap(search);
      await tester.pump();
      const query = 'Demo.S03E02';
      await tester.enterText(find.byType(TextField), query);
      await tester.pump();
      expect(source.scopes.single.cancelled, isTrue);
      await tester.tap(search);
      await tester.pump();
      expect(find.textContaining('字幕请求失败'), findsOneWidget);
      await tester.tap(search);
      await tester.pumpAndSettle();
      source.first.complete([source.demo('Stale')]);
      await tester.pumpAndSettle();
      expect(find.text('Stale'), findsNothing);
      expect(find.text('简体中文 · ASS · 23:00'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(source.closed, isTrue);
    },
  );
}
