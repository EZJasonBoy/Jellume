import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';

import 'android_tv_surface.dart';
import 'android_video_view.dart';
import 'pgs_overlay.dart';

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
      return StreamBuilder(
        stream: widget.player.stream.videoParams,
        initialData: widget.player.state.videoParams,
        builder: (_, snapshot) {
          final params = snapshot.data;
          final width = params?.dw ?? 0;
          final height = params?.dh ?? 0;
          return AndroidVideoView(
            type: _type,
            create: _create,
            fit: widget.fit,
            ratio: width > 0 && height > 0 ? width / height : size.aspectRatio,
            overlay: ValueListenableBuilder(
              valueListenable: widget.surface.caption,
              builder: (_, packet, _) => packet == null
                  ? const SizedBox.shrink()
                  : PgsOverlay(
                      packet,
                      widget.surface.displaySet,
                      () => unawaited(
                        widget.surface.useTexture(TextureReason.bitmapSubtitle),
                      ),
                    ),
            ),
          );
        },
      );
    },
  );
}
