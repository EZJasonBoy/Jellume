import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import 'pgs_bitmap.dart';
import 'pgs_packets.dart';

class PgsOverlay extends StatefulWidget {
  const PgsOverlay(this.packet, this.displaySet, this.onFailure, {super.key});
  final PgsPacket packet;
  final Uint8List Function(PgsPacket packet) displaySet;
  final VoidCallback onFailure;

  @override
  State<PgsOverlay> createState() => _PgsOverlayState();
}

class _PgsOverlayState extends State<PgsOverlay> {
  final _images = <PgsBitmap, ui.Image>{};
  int _revision = 0;

  @override
  void initState() {
    super.initState();
    _decode();
  }

  @override
  void didUpdateWidget(PgsOverlay oldWidget) {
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
      final bitmaps = decodePgs(widget.displaySet(packet));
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
      widget.onFailure();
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
