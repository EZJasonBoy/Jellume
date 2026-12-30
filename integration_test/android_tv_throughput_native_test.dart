import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/network_proxy.dart';
import 'package:jellume/player/matroska_dolby_vision.dart';
import 'package:jellume/player/matroska_pgs.dart';
import 'package:jellume/player/media_relay.dart';
import 'package:jellume/player/relay_metrics.dart';

// Keep the reader independent of Flutter, as mpv would be. Time the body
// separately from opening a connection, building a relay and decoding.
Future<Json> _download(Uri url, int length) async {
  final client = AppNetwork.mediaClient();
  final clock = Stopwatch()..start();
  try {
    final request = await client.getUrl(url);
    request.headers.set('Range', 'bytes=0-${length - 1}');
    request.headers.set('Accept-Encoding', 'identity');
    final response = await request.close().timeout(const Duration(seconds: 10));
    if (response.statusCode != 206 || response.contentLength != length) {
      throw const HttpException('Unexpected range response');
    }
    int? first, previous;
    var bytes = 0, gap = 0;
    await for (final chunk in response.timeout(const Duration(seconds: 10))) {
      if (chunk.isEmpty) continue;
      final now = clock.elapsedMicroseconds;
      first ??= now;
      if (previous != null && now - previous > gap) gap = now - previous;
      previous = now;
      bytes += chunk.length;
    }
    if (bytes != length) throw const HttpException('Incomplete body');
    final elapsed = clock.elapsedMicroseconds - first!;
    return {
      'bytes': bytes,
      'first_us': first,
      'body_us': elapsed,
      'max_gap_us': gap,
      'mbps': bytes * 8 / elapsed,
    };
  } finally {
    AppNetwork.closeMedia(client);
  }
}

Future<Json> _consume(Uri url, int length) =>
    Isolate.run(() => _download(url, length));

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Android TV throughput without player pacing', (_) async {
    const port = int.fromEnvironment(
      'JELLUME_FIXTURE_PORT',
      defaultValue: 5277,
    );
    const server = Server(
      id: 'fixture',
      name: 'fixture',
      address: 'http://10.0.2.2:$port',
      protocol: 'emby',
      userId: 'u',
      userName: 'test',
      token: 'fixture',
      deviceId: 'fixture',
    );
    final api = MediaApi(server);
    addTearDown(api.close);
    final runs = <Json>[];
    const routes = ['direct', 'local', 'worker'];
    const rounds = int.fromEnvironment('DOWNLOAD_ROUNDS', defaultValue: 3);
    for (final scenario in ['raw', 'busy', 'steady', 'hiccup']) {
      final capped = scenario == 'steady' || scenario == 'hiccup';
      final source = api.base.resolve(
        '/Videos/${capped ? "steady" : "raw"}/stream',
      );
      for (var round = 0; round < rounds; round++) {
        // Rotate the order so the same route isn't always cold.
        for (var i = 0; i < routes.length; i++) {
          final route = routes[(i + round) % routes.length];
          final pgs = MatroskaPgs();
          final clock = Stopwatch()..start();
          final relay = route == 'direct'
              ? null
              : MediaRelay.local(
                  api,
                  source,
                  {'Container': 'mkv'},
                  metrics: RelayMetrics(() => clock.elapsedMilliseconds),
                  inspectRange: route == 'local' ? pgs.range : null,
                  dolbyVision: MatroskaDolbyVision(),
                );
          Timer? busy;
          try {
            final url = route == 'worker'
                ? await relay!.openForAndroidTv(captions: pgs)
                : await relay?.open() ?? source;
            if (scenario == 'busy') {
              // A stress case, not a claim about normal frame times.
              busy = Timer.periodic(const Duration(milliseconds: 100), (_) {
                sleep(const Duration(milliseconds: 60));
              });
            } else if (scenario == 'hiccup') {
              busy = Timer(const Duration(milliseconds: 500), () {
                sleep(const Duration(milliseconds: 900));
              });
            }
            final sample = await _consume(url, (capped ? 16 : 64) * 1048576);
            final result = {
              'case': scenario,
              'round': round,
              'route': route,
              ...sample,
            };
            debugPrint('TV_DOWNLOAD $result');
            runs.add(result);
          } finally {
            busy?.cancel();
            relay?.close();
            pgs.dispose();
          }
        }
      }
    }
    binding.reportData = {'runs': runs};
  }, timeout: const Timeout(Duration(minutes: 8)));
}
