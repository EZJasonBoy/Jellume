import 'package:material_ui/material_ui.dart';
import 'package:qr/qr.dart';

class LinkQr extends CustomPainter {
  LinkQr(String url)
    : image = QrImage(QrCode(payload: QrPayload.fromString(url)));
  final QrImage image;
  @override
  void paint(Canvas canvas, Size size) {
    final modules = image.moduleCount;
    final cell = size.shortestSide / (modules + 8);
    final paint = Paint()
      ..isAntiAlias = false
      ..color = Colors.white;
    canvas.drawRect(Offset.zero & size, paint);
    paint.color = Colors.black;
    for (var row = 0; row < modules; row++) {
      for (var col = 0; col < modules; col++) {
        if (image.isDark(row, col)) {
          canvas.drawRect(
            Rect.fromLTWH((col + 4) * cell, (row + 4) * cell, cell, cell),
            paint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(LinkQr oldDelegate) => image != oldDelegate.image;
}
