// The status line can be scrolled sideways by mouse drag and mouse wheel
// (Flutter on the web only scrolls with touch by default). Runs in Chrome:
//
//   flutter test --platform chrome test/browser/status_strip_browser_test.dart
@TestOn('browser')
library;

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:s256_web_wallet/providers/wallet_provider.dart';
import 'package:s256_web_wallet/widgets/status_strip.dart';

class _FakeProvider extends WalletProvider {
  @override
  Future<Map<String, dynamic>?> getNetworkInfo() async =>
      {'blocks': 19868, 'networkhashps': 1.33e16, 'connections': 26};
}

Future<void> _pump(WidgetTester tester, double width) async {
  tester.view.physicalSize = Size(width, 600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ChangeNotifierProvider<WalletProvider>(
      create: (_) => _FakeProvider(),
      child: const MaterialApp(home: Scaffold(body: StatusStrip())),
    ),
  );
  await tester.pump();
}

ScrollPosition _position(WidgetTester tester) =>
    tester.state<ScrollableState>(find.byType(Scrollable)).position;

void main() {
  testWidgets('a narrow window can scroll the line with the mouse wheel', (tester) async {
    await _pump(tester, 360);
    expect(_position(tester).maxScrollExtent, greaterThan(0));
    expect(_position(tester).pixels, 0);

    final mouse = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(mouse.hover(tester.getCenter(find.byType(StatusStrip))));
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, 120)));
    await tester.pump();
    expect(_position(tester).pixels, 120);

    await tester.sendEventToBinding(mouse.scroll(const Offset(0, -500)));
    await tester.pump();
    expect(_position(tester).pixels, 0, reason: 'never scrolls past the start');
  });

  testWidgets('a narrow window can drag the line with the mouse', (tester) async {
    await _pump(tester, 360);
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(StatusStrip)),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveBy(const Offset(-150, 0));
    await tester.pump();
    await gesture.up();
    await tester.pump(const Duration(seconds: 1)); // the pulse dot animates forever, so no pumpAndSettle
    expect(_position(tester).pixels, greaterThan(100));
  });

  testWidgets('a wide window needs no scrolling and leaves the wheel to the page', (tester) async {
    await _pump(tester, 1600);
    expect(_position(tester).maxScrollExtent, 0);
    final mouse = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(mouse.hover(tester.getCenter(find.byType(StatusStrip))));
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, 120)));
    await tester.pump();
    expect(_position(tester).pixels, 0);
  });
}
