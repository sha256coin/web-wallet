// The status line: when it is wider than the window it moves to the left by
// itself in a seamless loop, pauses while the pointer is over it or after a
// drag or wheel, and still scrolls by hand (Flutter on the web only scrolls by
// touch unless the mouse is allowed). Runs in Chrome:
//
//   flutter test --platform chrome test/browser/status_strip_browser_test.dart
//
// The pulsing dot animates forever, so these tests never use pumpAndSettle.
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

Future<void> _pump(WidgetTester tester, double width, {bool reduceMotion = false}) async {
  tester.view.physicalSize = Size(width, 600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  if (reduceMotion) {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
  }
  await tester.pumpWidget(
    ChangeNotifierProvider<WalletProvider>(
      create: (_) => _FakeProvider(),
      child: const MaterialApp(home: Scaffold(body: StatusStrip())),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50)); // the overflow check runs after layout
}

ScrollPosition _position(WidgetTester tester) =>
    tester.state<ScrollableState>(find.byType(Scrollable)).position;

double _pixels(WidgetTester tester) => _position(tester).pixels;

/// A mouse that starts outside the strip, so it is not hovering it.
Future<TestGesture> _mouse(WidgetTester tester) async {
  final g = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await g.addPointer(location: const Offset(5, 500));
  return g;
}

Future<void> _wait(WidgetTester tester, Duration d) async {
  // In steps, so the ticker sees ordinary frames.
  var left = d;
  while (left > Duration.zero) {
    final step = left > const Duration(milliseconds: 100) ? const Duration(milliseconds: 100) : left;
    await tester.pump(step);
    left -= step;
  }
}

void main() {
  testWidgets('a wide window shows everything once and does not move', (tester) async {
    await _pump(tester, 1600);
    expect(find.text('SERVER'), findsOneWidget);
    await _wait(tester, const Duration(seconds: 5));
    expect(_pixels(tester), 0);
  });

  testWidgets('a narrow window moves the line to the left by itself', (tester) async {
    await _pump(tester, 360);
    expect(find.text('SERVER'), findsNWidgets(2), reason: 'two copies make the loop seamless');
    await _wait(tester, const Duration(seconds: 2));
    expect(_pixels(tester), closeTo(2 * StatusStrip.pixelsPerSecond, 8));
  });

  testWidgets('the loop wraps instead of running off the end', (tester) async {
    await _pump(tester, 360);
    var wraps = 0;
    var previous = _pixels(tester);
    for (var i = 0; i < 90; i++) {
      await _wait(tester, const Duration(seconds: 1));
      final now = _pixels(tester);
      expect(now, lessThanOrEqualTo(_position(tester).maxScrollExtent));
      if (now < previous) wraps++;
      previous = now;
    }
    expect(wraps, greaterThanOrEqualTo(1));
  });

  testWidgets('it stops while the mouse is over it and resumes later', (tester) async {
    await _pump(tester, 360);
    final mouse = await _mouse(tester);
    await mouse.moveTo(tester.getCenter(find.byType(StatusStrip)));
    await _wait(tester, const Duration(milliseconds: 100));
    final held = _pixels(tester);
    await _wait(tester, const Duration(seconds: 3));
    expect(_pixels(tester), held, reason: 'paused while hovering');

    await mouse.moveTo(const Offset(5, 500));
    await _wait(tester, const Duration(seconds: 1));
    expect(_pixels(tester), held, reason: 'still waiting just after leaving');
    await _wait(tester, const Duration(seconds: 5));
    expect(_pixels(tester), greaterThan(held + 20), reason: 'moving again');
  });

  testWidgets('the mouse wheel scrolls it by hand and stops at the start', (tester) async {
    await _pump(tester, 360);
    final mouse = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(mouse.hover(tester.getCenter(find.byType(StatusStrip))));
    await tester.pump(const Duration(milliseconds: 100));
    final before = _pixels(tester);
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, 120)));
    await tester.pump();
    expect(_pixels(tester), before + 120);

    await tester.sendEventToBinding(mouse.scroll(const Offset(0, -2000)));
    await tester.pump();
    expect(_pixels(tester), 0, reason: 'never scrolls before the start');
  });

  testWidgets('dragging with the mouse moves it', (tester) async {
    await _pump(tester, 360);
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(StatusStrip)),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveBy(const Offset(-150, 0));
    await tester.pump();
    await gesture.up();
    await tester.pump(const Duration(seconds: 1));
    expect(_pixels(tester), greaterThan(100));
  });

  testWidgets('it stays still when the system asks for reduced motion', (tester) async {
    await _pump(tester, 360, reduceMotion: true);
    await _wait(tester, const Duration(seconds: 5));
    expect(_pixels(tester), 0);
  });
}
