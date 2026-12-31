@TestOn('browser')
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hex/hex.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:web/web.dart' as web;

import 'package:s256_web_wallet/providers/address_book_provider.dart';
import 'package:s256_web_wallet/providers/app_refresher.dart';
import 'package:s256_web_wallet/providers/wallet_provider.dart';
import 'package:s256_web_wallet/screens/dashboard_screen.dart';
import 'package:s256_web_wallet/services/payment_link_inbox.dart';
import 'package:s256_web_wallet/services/s256_signer.dart';
import 'package:s256_web_wallet/services/wallet_service.dart';

import '../helpers/fake_node.dart';

// The amount as it is typed, key after key, up to the coins that are sent.
// Run with: flutter test --platform chrome test/browser
void main() {
  final service = WalletService();
  final wallet = service.generateNewWallet();
  final script = HEX.encode(S256Signer.scriptFromAddress(wallet['address']!));
  final other = service.generateNewWallet()['address']!;
  late FakeNode node;

  http.Client client() => MockClient((req) async {
        if (req.url.path.endsWith('/rpc')) {
          final sent = http.Request(req.method, req.url)
            ..headers.addAll(req.headers)
            ..body = req.body;
          return http.Response.fromStream(await node.client.send(sent));
        }
        if (req.url.path.endsWith('/price')) return http.Response('{"price":0.5}', 200);
        return http.Response(jsonEncode({'txCount': 0, 'transactions': []}), 200);
      });

  Future<void> steps(WidgetTester tester, [int n = 10]) async {
    for (var i = 0; i < n; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> onSendTab(WidgetTester tester, List<double> coins, Future<void> Function(Finder amount) body) async {
    tester.view.physicalSize = const Size(700, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    web.window.localStorage.clear();
    addTearDown(() => web.window.localStorage.clear());
    node = FakeNode();
    for (final (i, coin) in coins.indexed) {
      node.addCoin('0${i + 1}' * 32, coin, script);
    }
    final p = WalletProvider(), r = AppRefresher(p);
    await http.runWithClient(() async {
      await tester.runAsync(() async {
        expect(await p.loadWifWallet(wallet['privateKey']!), isTrue, reason: p.message);
        await r.refresh();
      });
      await tester.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider<WalletProvider>.value(value: p),
          ChangeNotifierProvider<AppRefresher>.value(value: r),
          ChangeNotifierProvider(create: (_) => AddressBookProvider()),
          ChangeNotifierProvider(create: (_) => PaymentLinkInbox()),
        ],
        child: const MaterialApp(home: DashboardScreen()),
      ));
      await steps(tester);
      await tester.tap(find.text('Send').first);
      await steps(tester);
      await tester.enterText(find.byType(TextField).first, other);
      await steps(tester);
      await body(find.byType(TextField).at(1));
    }, client);
    await tester.pumpWidget(const SizedBox());
    p.logout();
    r.dispose();
    await tester.pump(const Duration(seconds: 6));
  }

  Future<String> type(WidgetTester tester, Finder field, String text) async {
    final controller = tester.widget<TextField>(field).controller!;
    await tester.enterText(field, '');
    for (final key in text.split('')) {
      await tester.enterText(field, controller.text + key);
    }
    await tester.pump();
    return controller.text;
  }

  String? error(WidgetTester tester, Finder field) => tester.widget<TextField>(field).decoration!.errorText;
  Finder sendButton() => find.byWidgetPredicate((w) => w is ElevatedButton).last;

  for (final (typed, coins) in [('1,25', '1.25000000'), ('0,1', '0.10000000'), ('1.25', '1.25000000')]) {
    testWidgets('"$typed" sends $coins', (tester) async {
      await onSendTab(tester, [5000], (amount) async {
        expect(await type(tester, amount, typed), typed);
        expect(error(tester, amount), isNull);
        await tester.tap(sendButton());
        await steps(tester);
        final confirm = find.byType(AlertDialog);
        expect(find.descendant(of: confirm, matching: find.text('$coins S256')), findsNWidgets(2));
        await tester.tap(find.text('Agree & Send'));
        await steps(tester, 15);
        final script = HEX.encode(S256Signer.scriptFromAddress(other));
        var sats = (double.parse(coins) * 1e8).round();
        final bytes = <int>[]; // little-endian, as in the payment
        for (var i = 0; i < 8; i++, sats ~/= 256) {
          bytes.add(sats % 256);
        }
        final value = HEX.encode(bytes);
        expect(node.received.single, contains('$value${(script.length ~/ 2).toRadixString(16).padLeft(2, '0')}$script'));
      });
    });
  }

  testWidgets('an unclear amount is refused as it was typed', (tester) async {
    await onSendTab(tester, [5000], (amount) async {
      for (final typed in ['1,250.50', '1.250,50', '0.1.2', '1 250', '1e3', '0.123456789', '-1', '0']) {
        expect(await type(tester, amount, typed), typed);
        expect(error(tester, amount), isNotNull, reason: typed);
        expect(tester.widget<ElevatedButton>(sendButton()).onPressed, isNull, reason: typed);
      }
      expect(node.received, isEmpty);
    });
  });

  testWidgets('MAX gives a valid amount when the sum of the coins carries rounding noise', (tester) async {
    expect(0.1 + 0.7, isNot(0.8));
    await onSendTab(tester, [0.1, 0.7], (amount) async {
      await tester.tap(find.text('MAX'));
      await tester.pump();
      expect(tester.widget<TextField>(amount).controller!.text, '0.80000000');
      expect(error(tester, amount), isNull);
    });
  });
}
