import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show PlatformViewHitTestBehavior;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';

import 'android_tv_surface.dart';
import 'pgs_bitmap.dart';
import 'pgs_packets.dart';

class AndroidTvSurfaceView extends StatefulWidget {
  const AndroidTvSurfaceView({
    super.key,
    required this.surface,
    required this.player,
    required this.fit,
  });
  final AndroidTvSurface surface;
  final Player player;
  final BoxFit fit;

  @override
  State<AndroidTvSurfaceView> createState() => _AndroidTvSurfaceViewState();
}

class _AndroidTvSurfaceViewState extends State<AndroidTvSurfaceView> {
  static const _type = 'app.altriayu.jellume/tv_video';
  MethodChannel? _channel;

  @override
  void dispose() {
    _channel?.setMethodCallHandler(null);
    super.dispose();
  }

  PlatformViewController _create(PlatformViewCreationParams params) {
    final surface = widget.surface;
    final size = surface.view.value!;
    final channel = _channel = MethodChannel('$_type/${params.id}');
    channel.setMethodCallHandler((call) async {
      if (call.method == 'attach') {
        await surface.attach(call.arguments as int);
      } else if (call.method == 'lost') {
        await surface.lost();
      }
    });
    // Hybrid composition keeps the SurfaceView out of Flutter's texture layer.
    final view = PlatformViewsService.initExpensiveAndroidView(
      id: params.id,
      viewType: _type,
      layoutDirection: TextDirection.ltr,
      creationParams: [size.width.toInt(), size.height.toInt()],
      creationParamsCodec: const StandardMessageCodec(),
    )..addOnPlatformViewCreatedListener(params.onPlatformViewCreated);
    unawaited(
      view.create().catchError(
        (Object _) => surface.useTexture(TextureReason.create),
      ),
    );
    return view;
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: widget.surface.view,
    builder: (_, size, _) {
      if (size == null) return const SizedBox.shrink();
      return ExcludeFocus(
        child: StreamBuilder(
          stream: widget.player.stream.videoParams,
          initialData: widget.player.state.videoParams,
          builder: (_, snapshot) {
            final params = snapshot.data;
            final width = params?.dw ?? 0;
            final height = params?.dh ?? 0;
            final ratio = width > 0 && height > 0
                ? width / height
                : size.aspectRatio;
            return LayoutBuilder(
              builder: (_, bounds) {
                final box = bounds.biggest;
                final fitWidth =
                    (widget.fit == BoxFit.cover) == (box.aspectRatio > ratio);
                final w = fitWidth ? box.width : box.height * ratio;
                return ClipRect(
                  child: OverflowBox(
                    minWidth: w,
                    maxWidth: w,
                    minHeight: w / ratio,
                    maxHeight: w / ratio,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        PlatformViewLink(
                          viewType: _type,
                          onCreatePlatformView: _create,
                          surfaceFactory: (_, controller) => AndroidViewSurface(
                            controller: controller as AndroidViewController,
                            gestureRecognizers: const {},
                            hitTestBehavior:
                                PlatformViewHitTestBehavior.transparent,
                          ),
                        ),
                        ValueListenableBuilder(
                          valueListenable: widget.surface.caption,
                          builder: (_, packet, _) => packet == null
                              ? const SizedBox.shrink()
                              : _PgsOverlay(packet, widget.surface),
                        ),
                      ],
                    ),
                  ),
                );
              },
            );
          },
        ),
      );
    },
  );
}

class _PgsOverlay extends StatefulWidget {
  const _PgsOverlay(this.packet, this.surface);
  final PgsPacket packet;
  final AndroidTvSurface surface;

  @override
  State<_PgsOverlay> createState() => _PgsOverlayState();
}

class _PgsOverlayState extends State<_PgsOverlay> {
  final _images = <PgsBitmap, ui.Image>{};
  int _revision = 0;

  @override
  void initState() {
    super.initState();
    _decode();
  }

  @override
  void didUpdateWidget(_PgsOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.packet != widget.packet) _decode();
  }

  void _clear() {
    for (final image in _images.values) {
      image.dispose();
    }
    _images.clear();
  }

  void _decode() {
    final revision = ++_revision;
    final packet = widget.packet;
    try {
      final bitmaps = decodePgs(widget.surface.displaySet(packet));
      if (bitmaps.isEmpty) {
        _clear();
        return;
      }
      // Swap both objects together. Removing the current frame before
      // decoding the next palette would flash a blank frame during fades.
      final pending = <PgsBitmap, ui.Image>{};
      for (final bitmap in bitmaps) {
        ui.decodeImageFromPixels(
          bitmap.rgba,
          bitmap.width,
          bitmap.height,
          ui.PixelFormat.rgba8888,
          (image) {
            pending[bitmap] = image;
            if (pending.length != bitmaps.length) return;
            if (!mounted || revision != _revision) {
              for (final stale in pending.values) {
                stale.dispose();
              }
              return;
            }
            setState(() {
              _clear();
              for (final item in bitmaps) {
                _images[item] = pending[item]!;
              }
            });
          },
        );
      }
    } on FormatException {
      _clear();
      unawaited(widget.surface.useTexture(TextureReason.bitmapSubtitle));
    }
  }

  @override
  void dispose() {
    _clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: LayoutBuilder(
      builder: (_, bounds) => Stack(
        children: [
          for (final bitmap in _images.keys)
            Positioned(
              left: bitmap.x * bounds.maxWidth / bitmap.planeWidth,
              top: bitmap.y * bounds.maxHeight / bitmap.planeHeight,
              width: bitmap.width * bounds.maxWidth / bitmap.planeWidth,
              height: bitmap.height * bounds.maxHeight / bitmap.planeHeight,
              child: RawImage(image: _images[bitmap], fit: BoxFit.fill),
            ),
        ],
      ),
    ),
  );
}
