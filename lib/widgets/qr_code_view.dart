import 'package:material_ui/material_ui.dart';
import 'package:qr/qr.dart';

/// A QR code drawn with package:qr: black modules on a transparent background
/// (the caller puts it on white and provides the quiet zone around it).
///
/// Error correction is the low level, like the qr_flutter widget this replaces,
/// so a long payment request still fits a small, easy-to-scan code.
class QrCodeView extends StatelessWidget {
  final String data;
  final double size;

  const QrCodeView({super.key, required this.data, required this.size});

  /// Null when [data] is too long for any QR code version.
  static QrImage? encode(String data) {
    try {
      return QrImage(QrCode(
        payload: QrPayload.fromString(data),
        errorCorrectLevel: QrErrorCorrectLevel.low,
      ));
    } on InputTooLongException {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final image = encode(data);
    if (image == null) {
      return SizedBox(
        width: size,
        height: size,
        child: const Center(
          child: Text(
            'Too long for a QR code',
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.black87),
          ),
        ),
      );
    }
    return Semantics(
      label: 'QR code',
      image: true,
      child: SizedBox(
        width: size,
        height: size,
        child: CustomPaint(painter: _QrPainter(image)),
      ),
    );
  }
}

class _QrPainter extends CustomPainter {
  final QrImage image;

  _QrPainter(this.image);

  @override
  void paint(Canvas canvas, Size size) {
    final count = image.moduleCount;
    final module = size.shortestSide / count;
    // One path, each module a hair wider than its cell, so no light seams show
    // between neighbouring modules at fractional sizes.
    final path = Path();
    for (var y = 0; y < count; y++) {
      for (var x = 0; x < count; x++) {
        if (image.isDark(y, x)) {
          path.addRect(Rect.fromLTWH(x * module, y * module, module + 0.5, module + 0.5));
        }
      }
    }
    canvas.drawPath(path, Paint()..color = Colors.black);
  }

  @override
  bool shouldRepaint(covariant _QrPainter old) => old.image != image;
}
