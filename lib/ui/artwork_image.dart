import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../core/artwork_cache.dart';
import '../core/network_policy.dart';

/// Decode only the pixels needed to paint the artwork, preserving its aspect
/// ratio. Unlike fitting into a decode bounding box, cover must retain enough
/// pixels in the cropped direction too (e.g. a landscape image on a poster).
class ArtworkImage extends ImageProvider<ArtworkImageKey> {
  final ImageProvider source;
  final int width, height;
  final BoxFit fit;

  const ArtworkImage(
    this.source, {
    required this.width,
    required this.height,
    required this.fit,
  });

  @override
  Future<ArtworkImageKey> obtainKey(ImageConfiguration configuration) => source
      .obtainKey(configuration)
      .then((key) => ArtworkImageKey(key, width, height, fit));

  @override
  bool operator ==(Object other) =>
      other is ArtworkImage &&
      source == other.source &&
      width == other.width &&
      height == other.height &&
      fit == other.fit;

  @override
  int get hashCode => Object.hash(source, width, height, fit);

  @override
  ImageStreamCompleter loadImage(
    ArtworkImageKey key,
    ImageDecoderCallback decode,
  ) {
    final completer = source.loadImage(key.source, (buffer, {getTargetSize}) {
      return decode(
        buffer,
        getTargetSize: (intrinsicWidth, intrinsicHeight) {
          final original = ui.Size(
            intrinsicWidth.toDouble(),
            intrinsicHeight.toDouble(),
          );
          final fitted = applyBoxFit(
            key.fit,
            original,
            ui.Size(key.width.toDouble(), key.height.toDouble()),
          );
          final scale = math.min(
            1.0,
            math.max(
              fitted.destination.width / fitted.source.width,
              fitted.destination.height / fitted.source.height,
            ),
          );
          return ui.TargetImageSize(
            width: math.max(1, (intrinsicWidth * scale).ceil()),
            height: math.max(1, (intrinsicHeight * scale).ceil()),
          );
        },
      );
    });
    completer.addEphemeralErrorListener((error, stack) {
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(key));
    });
    return completer;
  }
}

@immutable
class ArtworkImageKey {
  final Object source;
  final int width, height;
  final BoxFit fit;
  const ArtworkImageKey(this.source, this.width, this.height, this.fit);

  @override
  bool operator ==(Object other) =>
      other is ArtworkImageKey &&
      source == other.source &&
      width == other.width &&
      height == other.height &&
      fit == other.fit;

  @override
  int get hashCode => Object.hash(source, width, height, fit);
}

/// Shares disk bytes across decode sizes, with separate decoded memory entries
/// for accounts and cache generations. Failures stay retryable.
typedef CachedArtworkKey = (String, String, ArtworkCache, int);

class CachedArtworkImage extends ImageProvider<CachedArtworkKey> {
  final String url, account;
  final Map<String, String> headers;
  final MediaHttpApproval? approvedServer;
  final ArtworkCache cache;
  final int generation;
  late final Future<String> _diskKey = cache.keyFor(url, account);

  CachedArtworkImage(
    this.url, {
    this.account = '',
    this.headers = const {},
    this.approvedServer,
    ArtworkCache? cache,
  }) : cache = cache ?? ArtworkCache.instance,
       generation = (cache ?? ArtworkCache.instance).generation;

  CachedArtworkKey get identity => (url, account, cache, generation);

  @override
  Future<CachedArtworkKey> obtainKey(ImageConfiguration configuration) {
    // Route visibility changes resolve the image again. A memory hit must
    // return its existing stream before Flutter builds the first return frame.

    cache.noteUse(url,account);
    return SynchronousFuture(identity);
  }

  @override
  bool operator ==(Object other) =>
      other is CachedArtworkImage &&
      url == other.url &&
      account == other.account &&
      identical(cache, other.cache) &&
      generation == other.generation;

  @override
  int get hashCode => Object.hash(url, account, cache, generation);

  @override
  ImageStreamCompleter loadImage(
    CachedArtworkKey key,
    ImageDecoderCallback decode,
  ) {
    return MultiFrameImageStreamCompleter(codec: _decode(decode), scale: 1);
  }

  Future<ui.Codec> _decode(ImageDecoderCallback decode) async {
    try {
      final digest = await _diskKey;
      final bytes = await cache.load(
        url,
        digest,
        generation: generation,
        headers: headers,
        approvedServer: approvedServer,
      );
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      try {
        return await decode(buffer);
      } catch (_) {
        await cache.invalidate(digest);
        rethrow;
      }
    } catch (_) {
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(identity));
      rethrow;
    }
  }
}
