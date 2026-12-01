import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:s256_web_wallet/widgets/qr_code_view.dart';

const _address = 's21q64suyd4cr4d53y3nj2hp3jl09utrx0e0d08m8d';
const _request =
    's256:$_address?amount=12.5&label=Coffee%20and%20cake&message=Thanks%20for%20the%20order%20no.%2042';

void main() {
  test('encodes an address and a payment request', () {
    final a = QrCodeView.encode(_address);
    final r = QrCodeView.encode(_request);
    expect(a, isNotNull);
    expect(r, isNotNull);
    expect(a!.moduleCount, greaterThanOrEqualTo(21));
    expect(r!.moduleCount, greaterThan(a.moduleCount));
  });

  test('returns null when the data is too long for any QR code', () {
    expect(QrCodeView.encode('x' * 5000), isNull);
  });

  testWidgets('renders the code, and a message when it is too long', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: Center(child: QrCodeView(data: _address, size: 260))),
    ));
    expect(find.byType(CustomPaint), findsWidgets);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: Center(child: QrCodeView(data: 'x' * 5000, size: 260))),
    ));
    expect(find.text('Too long for a QR code'), findsOneWidget);
  });

  // With QR_OUT=<dir> the rendered widget is written out as PNGs, so an
  // external decoder can check they scan (not part of the normal run).
  final out = Platform.environment['QR_OUT'];
  testWidgets('writes PNGs for an external decoder', (tester) async {
    final cases = {
      'address': _address,
      'request': _request,
      'unicode': 's256:$_address?label=Café%20Zoë&message=${'ünïcödé ' * 6}',
      'long': 's256:$_address?message=${'a long message ' * 12}',
    };
    for (final e in cases.entries) {
      final key = GlobalKey();
      await tester.pumpWidget(MaterialApp(
        home: Center(
          child: RepaintBoundary(
            key: key,
            child: Container(
              padding: const EdgeInsets.all(24),
              color: Colors.white,
              child: QrCodeView(data: e.value, size: 260),
            ),
          ),
        ),
      ));
      await tester.runAsync(() async {
        final boundary = key.currentContext!.findRenderObject() as RenderRepaintBoundary;
        final image = await boundary.toImage(pixelRatio: 3);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        File('$out/${e.key}.png').writeAsBytesSync(bytes!.buffer.asUint8List());
        File('$out/${e.key}.txt').writeAsStringSync(e.value);
      });
    }
  }, skip: out == null);
}
