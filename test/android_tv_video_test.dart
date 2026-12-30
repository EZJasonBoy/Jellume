import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:jellume/core/http_transport.dart';
import 'package:jellume/player/android_tv_surface.dart';
import 'package:jellume/player/android_tv_video.dart';
import 'package:media_kit/media_kit.dart';

class _Backend extends PlatformPlayer {
  _Backend() : super(configuration: const PlayerConfiguration());

  void video(VideoParams params) => videoParamsController.add(params);
  final seeks = <Duration>[];
  @override
  Future<void> seek(Duration duration) async => seeks.add(duration);
}

void main() {
  const fullHd = Size(1920, 1080);
  const uhd = VideoParams(
    w: 3840,
    h: 2160,
    dw: 3840,
    dh: 2160,
    rotate: 0,
    gamma: 'pq',
    primaries: 'bt.2020',
    pixelformat: 'mediacodec',
  );
  late _Backend backend;
  late Player player;
  setUp(() {
    backend = _Backend();
    player = Player(platformPlayer: backend);
  });
  tearDown(() => player.dispose());

  test(
    'prepare the first GPU texture without publishing decoder metadata',
    () async {
      final output = AndroidTvVideoOutput(player, fullHd);
      final dimensions = <(int?, int?)>[];
      final decoded = <VideoParams>[];
      final playerEvents = player.stream.videoParams.listen(decoded.add);
      final controllerEvents = output.stream.videoParams.listen((params) {
        dimensions.add((params.dw, params.dh));
        if (dimensions.length == 1) output.seek(Duration.zero);
      });
      addTearDown(controllerEvents.cancel);
      addTearDown(playerEvents.cancel);
      await output.prepareTexture(const Size(3840, 2160));
      expect(dimensions, [(1920, 1080)]);
      expect(decoded, isEmpty);
      expect(backend.seeks, isEmpty);
      await output.prepareTexture(const Size(3840, 2160));
      backend.video(const VideoParams(dw: 1280, dh: 720));
      await Future<void>.delayed(Duration.zero);
      expect(dimensions, [(1920, 1080), (1280, 720)]);
      expect(decoded.single.dw, 1280);
      await output.seek(Duration.zero);
      expect(backend.seeks, [Duration.zero]);
    },
  );

  test(
    'only suppress the initial texture refresh of a playing original',
    () async {
      final output = AndroidTvVideoOutput(
        player,
        fullHd,
        openingOriginal: () => true,
      );
      await output.seek(player.state.position);
      expect(backend.seeks, isEmpty);
      await player.seek(const Duration(seconds: 12));
      await output.seek(Duration.zero);
      expect(backend.seeks, [const Duration(seconds: 12), Duration.zero]);
    },
  );

  test(
    'paused or changed positions retain the controller restore seek',
    () async {
      for (final initial in [false, true]) {
        final output = AndroidTvVideoOutput(
          player,
          fullHd,
          openingOriginal: () => initial,
        );
        await output.seek(initial ? const Duration(seconds: 8) : Duration.zero);
      }
      expect(backend.seeks, [Duration.zero, const Duration(seconds: 8)]);
    },
  );

  test(
    'the texture controller only receives dimensions after handoff',
    () async {
      final surface = AndroidTvSurface(
        write: (_, _) async {},
        read: (_) async => '',
        restoreFrame: () async {},
        captionTime: () => 0,
      );
      addTearDown(surface.close);
      final output = AndroidTvVideoOutput(player, fullHd, surface: surface);
      final ready = surface.prepare((
        size: const Size(3840, 2160),
        matroska: false,
      ), RequestScope());
      final lease = surface.attach(42);
      await ready;
      final received = <VideoParams>[];
      final subscription = output.stream.videoParams.listen(received.add);
      addTearDown(subscription.cancel);
      final original = player.stream.videoParams.first;
      backend.video(uhd);
      expect(await original, same(uhd));
      expect(received, isEmpty);
      await surface.useTexture();
      await lease;
      backend.video(uhd);
      await Future<void>.delayed(Duration.zero);
      expect(received.single.dw, 1920);
    },
  );

  test('only controller display dimensions change on a 1080p TV UI', () async {
    final output = AndroidTvVideoOutput(player, fullHd);
    expect(output.platform, same(backend));
    expect(output.stream.width, same(player.stream.width));
    expect(output.stream.position, same(player.stream.position));
    expect(output.stream.subtitle, same(player.stream.subtitle));
    final original = player.stream.videoParams.first;
    final surface = output.stream.videoParams.first;
    backend.video(uhd);
    expect(await original, same(uhd));
    final params = await surface;
    expect((params.dw, params.dh), (1920, 1080));
    expect((params.w, params.h), (3840, 2160));
    expect(params.gamma, 'pq');
    expect(params.primaries, 'bt.2020');
    expect(params.pixelformat, 'mediacodec');
  });

  test(
    'fits each source using display aspect and rotation, never upscales',
    () async {
      final output = AndroidTvVideoOutput(player, fullHd);
      final sizes = output.stream.videoParams
          .map((v) => (v.dw, v.dh, v.rotate))
          .take(7)
          .toList();
      backend
        ..video(const VideoParams(dw: 3840, dh: 1600, rotate: 180))
        ..video(const VideoParams())
        ..video(const VideoParams(dw: 1280, dh: 720, rotate: 0))
        ..video(const VideoParams(dw: 2160, dh: 3840, rotate: 90))
        ..video(const VideoParams(dw: 3840, dh: 2160, rotate: 270))
        ..video(
          const VideoParams(w: 1440, h: 1440, dw: 1920, dh: 1440, rotate: 0),
        )
        ..video(uhd);
      expect(await sizes, [
        (1920, 800, 180),
        (null, null, null),
        (1280, 720, 0),
        (1080, 1920, 90),
        (1080, 608, 270),
        (1440, 1080, 0),
        (1920, 1080, 0),
      ]);
    },
  );

  test('retains full output for 4K or unavailable display metrics', () async {
    for (final size in [const Size(3840, 2160), Size.zero, Size.infinite]) {
      final surface = AndroidTvVideoOutput(
        player,
        size,
      ).stream.videoParams.first;
      backend.video(uhd);
      expect(await surface, same(uhd));
    }
  });
}
