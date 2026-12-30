import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:s256_web_wallet/widgets/old_key_dialog.dart';

void main() {
  testWidgets('shows the key, and goes on only after it is confirmed as saved', (tester) async {
    bool? result;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async =>
              result = await showOldKeyDialog(context, address: 's2old', privateKey: 'test-key'),
          child: const Text('open'),
        ),
      ),
    ));
    TextButton next() => tester.widget(find.widgetWithText(TextButton, 'Continue'));

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('s2old'), findsOneWidget);
    expect(find.text('test-key'), findsOneWidget);
    expect(find.textContaining('Coins sent later to your old address can only be reached with this key.'),
        findsOneWidget);
    expect(next().onPressed, isNull);

    await tester.tapAt(const Offset(5, 5)); // beside the dialog
    await tester.pumpAndSettle();
    expect(find.text('test-key'), findsOneWidget);

    await tester.tap(find.byType(Checkbox));
    await tester.pumpAndSettle();
    expect(next().onPressed, isNotNull);
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(result, isTrue);

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(next().onPressed, isNull); // asked again every time
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(result, isFalse);
  });
}
