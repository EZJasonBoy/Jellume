import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/artwork_cache.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/network_policy.dart';
import 'package:jellume/core/top_shelf.dart';
import 'package:jellume/l10n/strings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixture_api.dart';

class _ShelfCache extends ArtworkCache {
  final invalidated = <String>[];
  bool offline = true;

  @override
  Future<String> keyFor(String url, String account) async =>
      url.contains('/first/') ? 'first' : 'second';

  @override
  Future<Uint8List> load(
    String url,
    String key, {
    int? generation,
    Map<String, String> headers = const {},
    MediaHttpApproval? approvedServer,
  }) async {
    if (offline && key == 'first') throw const FormatException();
    return Uint8List.fromList([1]);
  }

  @override
  Future<void> invalidate(String key) async => invalidated.add(key);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'partial downloads and rejected images retry until fully published',
    () async {
      SharedPreferences.setMockInitialValues({});
      final api = FixtureApi();
      final app = FixtureApp(await SharedPreferences.getInstance(), api);
      addTearDown(app.dispose);
      app.settings['showPreviewImage'] = true;
      final cache = _ShelfCache();
      final lateResult = Completer<List<int>>();
      final published = <List<String>>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(TopShelfPublisher.channel, (
        call,
      ) async {
        if (call.method == 'selectAccount') return null;
        final items = call.arguments['items'] as List;
        published.add([for (final item in items) item['id'] as String]);
        if (published.length == 5) return lateResult.future;
        return switch (published.length) {
          1 => <int>[],
          2 => [1],
          3 => [0, 1],
          _ => <int>[],
        };
      });
      addTearDown(
        () =>
            messenger.setMockMethodCallHandler(TopShelfPublisher.channel, null),
      );
      final publisher = TopShelfPublisher(app, cache: cache);
      addTearDown(publisher.dispose);
      final heroes = [
        for (final id in ['first', 'second'])
          MediaItem({
            'Id': id,
            'Name': id,
            'ImageTags': {'Primary': 'tag'},
          }),
      ];
      Future<void> publish() async {
        publisher.publish(api, heroes, AppStrings.source);
        publisher.publish(api, heroes, AppStrings.source);
        await drain();
      }

      await publish();
      expect(published.single, ['second']);
      cache.offline = false;
      await publish();
      expect(cache.invalidated, ['second']);
      await publish();
      expect(cache.invalidated, ['second', 'first', 'second']);
      await publish();
      await publish();
      expect(published.length, 4);
      expect(published.last, ['first', 'second']);

      publisher.publish(api, heroes.reversed.toList(), AppStrings.source);
      await drain();
      expect(published.length, 5);
      await publish();
      lateResult.complete([0]);
      await drain();
      await publish();
      expect(published.length, 6);
      expect(cache.invalidated, ['second', 'first', 'second']);
    },
  );
}
