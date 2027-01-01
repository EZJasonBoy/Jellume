import 'dart:async';

import 'package:flutter/rendering.dart' show PlatformViewHitTestBehavior;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/strings.dart';
import 'android_dolby_player.dart';
import 'pgs_overlay.dart';

/// A server label is sufficient to offer diagnostics, never to confirm DV.
class AndroidDolbyStatus extends StatelessWidget {
  const AndroidDolbyStatus(this.player, {super.key});
  final AndroidDolbyPlayer? player;

  @override
  Widget build(BuildContext context) {
    final dolby = player;
    if (dolby != null && (dolby.profile == null || dolby.failure != null)) {
      return const SizedBox.shrink();
    }
    final name = dolby == null
        ? 'mpv'
        : 'Dolby Vision Profile ${dolby.profile}';
    return ListTile(
      leading: Icon(dolby == null ? Icons.info_outline : Icons.hdr_on),
      title: Text(context.tr('视频解码 · {0}', [name])),
      subtitle: Text(
        dolby == null
            ? context.tr('未使用 Android 杜比视界专用解码器')
            : [
                ?dolby.decoder,
                context.tr(dolby.rpuSeen ? '检测到动态元数据 RPU' : '尚未确认动态元数据 RPU'),
                if (dolby.bt2020Pq) context.tr('解码输出为 BT.2020 PQ'),
                context.tr('已通过 SurfaceView 显示首帧'),
                if (dolby.audioPreferenceSkipped)
                  context.tr('首选音轨不受支持，已保留当前音轨'),
              ].join(' · '),
      ),
    );
  }
}

/// Keep the decoder's SurfaceView out of the 8-bit Flutter texture. Size
/// the native layer and any bitmap overlays to the same video rectangle.
class AndroidVideoView extends StatelessWidget {
  const AndroidVideoView({
    super.key,
    required this.type,
    required this.create,
    required this.ratio,
    required this.fit,
    required this.overlay,
  });

  final String type;
  final PlatformViewController Function(PlatformViewCreationParams) create;
  final double ratio;
  final BoxFit fit;
  final Widget overlay;

  @override
  Widget build(BuildContext context) => ExcludeFocus(
    child: LayoutBuilder(
      builder: (_, bounds) {
        final box = bounds.biggest;
        final fitWidth = (fit == BoxFit.cover) == (box.aspectRatio > ratio);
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
                  viewType: type,
                  onCreatePlatformView: create,
                  surfaceFactory: (_, controller) => AndroidViewSurface(
                    controller: controller as AndroidViewController,
                    gestureRecognizers: const {},
                    hitTestBehavior: PlatformViewHitTestBehavior.transparent,
                  ),
                ),
                overlay,
              ],
            ),
          ),
        );
      },
    ),
  );
}

class AndroidDolbyVideoView extends StatelessWidget {
  const AndroidDolbyVideoView({
    super.key,
    required this.player,
    required this.fit,
  });
  final AndroidDolbyPlayer player;
  final BoxFit fit;

  PlatformViewController _create(PlatformViewCreationParams params) {
    final view =
        PlatformViewsService.initExpensiveAndroidView(
          id: params.id,
          viewType: AndroidDolbyPlayer.viewType,
          layoutDirection: TextDirection.ltr,
        )..addOnPlatformViewCreatedListener((id) {
          params.onPlatformViewCreated(id);
          player.attach(id);
        });
    unawaited(view.create().catchError((Object _) => player.surfaceFailed()));
    return view;
  }

  @override
  Widget build(BuildContext context) => AndroidVideoView(
    type: AndroidDolbyPlayer.viewType,
    create: _create,
    ratio: player.aspect ?? 16 / 9,
    fit: fit,
    overlay: ValueListenableBuilder(
      valueListenable: player.overlayBitmap,
      builder: (_, packet, _) => packet == null
          ? const SizedBox.shrink()
          : PgsOverlay(packet, player.displaySet, player.subtitleFailed),
    ),
  );
}
