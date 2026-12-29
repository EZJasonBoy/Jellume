import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:path_provider/path_provider.dart';

import '../core/api.dart';
import '../core/library_poster_export.dart';
import '../core/models.dart';
import '../core/poster_image_writer.dart';
import '../l10n/strings.dart';
import 'poster_decoder.dart';

/// A 3-column contact sheet at native export resolution, independent of screen
/// size and UI image preferences. Only one row and three covers are live.
class PosterRenderer {
  static const width = 2160, margin = 48, gap = 24;
  static const posterWidth = 672, posterHeight = 1008;
  static const rowHeight = 1160, headerHeight = 280, footerHeight = 96;
  static const defaultItemsPerFile = 18;
  static int heightForItems(int count) => count <= 0
      ? 0
      : headerHeight + ((count + 2) ~/ 3) * rowHeight + footerHeight;
  static const background = Color(0xff111820);
  static const _primary = Color(0xfff4f7fa);
  final AppStrings strings;
  const PosterRenderer(this.strings);

  Future<PosterExportResult> export({
    required MediaApi api,
    required String title,
    required List<MediaItem> items,
    required RequestScope scope,
    required void Function(int completed, int missing) onProgress,
    int itemsPerFile = defaultItemsPerFile,
    PosterExportFormat format = PosterExportFormat.jpeg,
    Directory? temporaryDirectory,
  }) async {
    if (itemsPerFile < 1) {
      throw ArgumentError.value(itemsPerFile, 'itemsPerFile');
    }
    scope.check();
    final parent = temporaryDirectory ?? await getTemporaryDirectory();
    final directory = await _createDirectory(parent, scope);
    final rows = _PosterRows(api, items, scope, onProgress);
    final files = <PosterExportFile>[];
    try {
      for (var start = 0; start < items.length; start += itemsPerFile) {
        scope.check();
        files.add(
          await _writeFile(directory, rows, title, start, itemsPerFile, format),
        );
      }
      scope.check();
      return PosterExportResult(directory, files, items.length, rows.missing);
    } catch (_) {
      try {
        await directory.delete(recursive: true);
      } on FileSystemException {
        // Preserve the original error if the cache was already evicted.
      }
      rethrow;
    }
  }

  Future<Directory> _createDirectory(
    Directory parent,
    RequestScope scope,
  ) async {
    const prefix = 'library-poster-';
    // Allow a day from the latest share for recipients to finish copying.
    await for (final entry in parent.list(followLinks: false)) {
      scope.check();
      if (entry is! Directory ||
          !entry.uri.pathSegments
              .where((part) => part.isNotEmpty)
              .last
              .startsWith(prefix)) {
        continue;
      }
      try {
        final marker = File('${entry.path}/.shared');
        final timestamp = await marker.exists()
            ? await marker.stat()
            : await entry.stat();
        if (DateTime.now().difference(timestamp.modified) >
            const Duration(days: 1)) {
          await entry.delete(recursive: true);
        }
      } on FileSystemException {
        // The OS can evict temporary files during cleanup.
      }
    }
    scope.check();
    return parent.createTemp(prefix);
  }

  Future<PosterExportFile> _writeFile(
    Directory directory,
    _PosterRows rows,
    String title,
    int start,
    int itemsPerFile,
    PosterExportFormat format,
  ) async {
    final scope = rows.scope;
    final total = rows.items.length;
    final end = math.min(start + itemsPerFile, total);
    final index = start ~/ itemsPerFile + 1;
    final height = heightForItems(end - start);
    final actualFormat = format.forHeight(height);
    final file = File(
      '${directory.path}/posters-${index.toString().padLeft(3, '0')}.${actualFormat.extension}',
    );
    final partial = File('${file.path}.part');
    final previews = <PosterExportPreview>[];
    final writer = await PosterImageWriter.open(
      partial.path,
      width,
      height,
      format: actualFormat,
    );

    Future<void> addStrip(int height, void Function(Canvas) draw) async {
      scope.check();
      final preview = PosterExportPreview(
        File('${file.path}.preview-${previews.length}.png'),
        width ~/ 3,
        (height / 3).ceil(),
      );
      final rgba = await _strip(height, draw, preview);
      scope.check();
      await writer.add(rgba);
      previews.add(preview);
    }

    try {
      final range = strings.text('共 {0} 部 · 第 {1}–{2} 部', [
        total,
        start + 1,
        end,
      ]);
      await addStrip(
        headerHeight,
        (canvas) => _drawHeader(canvas, title, range),
      );
      for (var row = start; row < end; row += 3) {
        await rows.withCovers(
          row,
          end,
          (covers) => addStrip(
            rowHeight,
            (canvas) => _drawRow(canvas, rows.items, row, covers),
          ),
        );
      }
      await addStrip(
        footerHeight,
        (canvas) => _drawFooter(canvas, index, (total / itemsPerFile).ceil()),
      );
      scope.check();
    } catch (_) {
      await writer.dispose();
      rethrow;
    }
    // finish() disposes the writer even if the encoder fails.
    await writer.finish();
    scope.check();
    await partial.rename(file.path);
    return PosterExportFile(
      file,
      width,
      height,
      start + 1,
      end,
      previews: previews,
      format: actualFormat,
      bytes: await file.length(),
    );
  }

  void _drawHeader(Canvas canvas, String title, String range) {
    final label = strings.text('影视珍藏');
    _text(canvas, 'JELLUME  /  $label', 48, 35, size: 26);
    _text(canvas, title, 48, 80, size: 64, color: _primary);
    _text(canvas, range, 48, 180, size: 30);
  }

  void _drawFooter(Canvas canvas, int index, int count) {
    final page = index.toString().padLeft(2, '0');
    final total = count.toString().padLeft(2, '0');
    _text(canvas, 'JELLUME  ·  $page / $total', 48, 30, size: 26);
  }

  void _drawRow(
    Canvas canvas,
    List<MediaItem> items,
    int start,
    List<ui.Image?> covers,
  ) {
    for (var column = 0; column < covers.length; column++) {
      final item = items[start + column];
      final x = (margin + column * (posterWidth + gap)).toDouble();
      _drawCover(canvas, x, covers[column]);
      _text(
        canvas,
        item.localizedName(strings),
        x,
        posterHeight + 16,
        width: posterWidth.toDouble(),
        size: 34,
        maxLines: 2,
        color: _primary,
      );
      final number = (start + column + 1).toString().padLeft(3, '0');
      _text(
        canvas,
        item.year > 0 ? '$number  /  ${item.year}' : number,
        x,
        posterHeight + 103,
        width: posterWidth.toDouble(),
        size: 24,
      );
    }
  }

  void _drawCover(Canvas canvas, double x, ui.Image? cover) {
    final rect = Rect.fromLTWH(
      x,
      0,
      posterWidth.toDouble(),
      posterHeight.toDouble(),
    );
    canvas.save();
    canvas.clipRRect(RRect.fromRectAndRadius(rect, const Radius.circular(18)));
    canvas.drawRect(rect, Paint()..color = const Color(0xff243342));
    if (cover != null) {
      paintImage(
        canvas: canvas,
        rect: rect,
        image: cover,
        fit: BoxFit.cover,
        filterQuality: FilterQuality.high,
      );
    } else {
      _text(
        canvas,
        strings.text('暂无海报'),
        x + 40,
        450,
        width: posterWidth - 80,
        size: 40,
      );
    }
    canvas.restore();
  }

  Future<Uint8List> _strip(
    int height,
    void Function(Canvas) draw,
    PosterExportPreview preview,
  ) async {
    final picture = _record((canvas) {
      canvas.drawColor(background, BlendMode.src);
      draw(canvas);
    });
    ui.Picture? thumbnail;
    try {
      thumbnail = _record((canvas) {
        canvas.scale(1 / 3);
        canvas.drawPicture(picture);
      });
      final png = await _pixels(
        thumbnail,
        preview.width,
        preview.height,
        ui.ImageByteFormat.png,
      );
      await preview.file.writeAsBytes(png);
      return await _pixels(picture, width, height, ui.ImageByteFormat.rawRgba);
    } finally {
      thumbnail?.dispose();
      picture.dispose();
    }
  }

  ui.Picture _record(void Function(Canvas) draw) {
    final recorder = ui.PictureRecorder();
    try {
      draw(Canvas(recorder));
    } catch (_) {
      recorder.endRecording().dispose();
      rethrow;
    }
    return recorder.endRecording();
  }

  Future<Uint8List> _pixels(
    ui.Picture picture,
    int width,
    int height,
    ui.ImageByteFormat format,
  ) async {
    final image = await picture.toImage(width, height);
    try {
      final bytes = await image.toByteData(format: format);
      if (bytes == null) throw const FormatException('长图生成失败');
      return Uint8List.sublistView(bytes);
    } finally {
      image.dispose();
    }
  }

  void _text(
    Canvas canvas,
    String text,
    double x,
    double y, {
    double width = 2064,
    required double size,
    int maxLines = 1,
    Color color = const Color(0xffb1c8dc),
  }) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(color: color, fontSize: size, height: 1.15),
      ),
      textDirection: TextDirection.ltr,
      maxLines: maxLines,
      ellipsis: '…',
      locale: strings.locale,
    );
    try {
      painter.layout(maxWidth: width);
      painter.paint(canvas, Offset(x, y));
    } finally {
      painter.dispose();
    }
  }
}

class _PosterRows {
  _PosterRows(this.api, this.items, this.scope, this.onProgress);

  final MediaApi api;
  final List<MediaItem> items;
  final RequestScope scope;
  final void Function(int completed, int missing) onProgress;
  int completed = 0, missing = 0;

  Future<void> withCovers(
    int start,
    int end,
    Future<void> Function(List<ui.Image?>) render,
  ) async {
    scope.check();
    final covers = List<ui.Image?>.filled(math.min(3, end - start), null);
    Future<void> load(int column) async {
      covers[column] = await _loadCover(items[start + column]);
      scope.check();
      if (covers[column] == null) missing++;
      onProgress(++completed, missing);
    }

    try {
      // Wait for every decode before disposing, including after a sibling fails.
      await Future.wait(List.generate(covers.length, load));
      scope.check();
      await render(covers);
    } finally {
      for (final cover in covers) {
        cover?.dispose();
      }
    }
  }

  Future<ui.Image?> _loadCover(MediaItem item) async {
    try {
      final bytes = await api.posterBytes(item, scope);
      scope.check();
      if (bytes != null) return await decodePoster(bytes, scope);
    } on ApiException catch (error) {
      if (error.status == 401 || error.status == 403) rethrow;
    } catch (_) {
      scope.check();
    }
    return null;
  }
}
