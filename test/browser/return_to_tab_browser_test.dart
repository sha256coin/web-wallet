@TestOn('browser')
library;

import 'dart:async';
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
import 'package:s256_web_wallet/services/app_activity.dart';
import 'package:s256_web_wallet/services/browser_tab.dart';
import 'package:s256_web_wallet/services/payment_link_inbox.dart';
import 'package:s256_web_wallet/services/s256_signer.dart';
import 'package:s256_web_wallet/services/wallet_service.dart';

import '../helpers/fake_node.dart';

// The tab is hidden and shown again. A second provider stands for a second tab.
// Run with: flutter test --platform chrome test/browser
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final service = WalletService();
  final wallet = service.generateNewWallet();
  final wif = wallet['privateKey']!;
  final script = HEX.encode(S256Signer.scriptFromAddress(wallet['address']!));
  final other = service.generateNewWallet()['address']!;

  late FakeNode node;
  late DateTime clock;
  late List<String> asked; // every request, in order
  Object? explorer; // null: works, otherwise an HTTP status or 'offline'
  Completer<void>? hold; // the next answers wait for it
  var txs = <String>[];
  final cleanUp = <void Function()>[];

  setUp(() {
    web.window.localStorage.clear();
    appInBackground.value = false;
    clock = DateTime.now();
    asked = [];
    explorer = null;
    hold = null;
    txs = ['aa' * 32];
    node = FakeNode()
      ..addCoin('01' * 32, 1.0, script)
      ..addCoin('02' * 32, 0.5, script);
  });
  tearDown(() {
    for (final f in cleanUp.reversed) {
      f();
    }
    cleanUp.clear();
    appInBackground.value = false;
    web.window.localStorage.clear();
  });

  http.Client client() => MockClient((req) async {
        final rpc = req.url.path.endsWith('/rpc');
        asked.add(rpc ? (jsonDecode(req.body) as Map)['method'] as String : req.url.path.split('/').last);
        await hold?.future;
        if (rpc) return _forward(node, req);
        if (explorer case final int status) return http.Response('', status);
        if (explorer != null) throw http.ClientException('no connection');
        if (req.url.path.endsWith('/price')) return http.Response('{"price":0.5}', 200);
        final offset = int.parse(req.url.queryParameters['offset'] ?? '0');
        return http.Response(
            jsonEncode({
              'txCount': txs.length,
              'transactions': [
                for (final id in txs.skip(offset).take(10))
                  {'txid': id, 'confirmations': 5, 'blocktime': 1, 'addressAmount': {'net': 1, 'direction': 'in'}},
              ],
            }),
            200);
      });

  Future<T> online<T>(Future<T> Function() body) => http.runWithClient(body, client);
  Future<void> settle([int ms = 60]) => Future<void>.delayed(Duration(milliseconds: ms));

  Future<(WalletProvider, AppRefresher)> openTab() async {
    final p = WalletProvider();
    final r = AppRefresher(p, now: () => clock);
    cleanUp.add(() {
      p.logout(); // the provider itself lives as long as the page
      r.dispose();
    });
    expect(await online(() => p.loadWifWallet(wif)), isTrue, reason: p.message);
    await online(settle);
    await online(r.refresh);
    asked.clear();
    node.calls.clear();
    return (p, r);
  }

  Future<void> hideAndShow(AppRefresher r, {Duration away = const Duration(minutes: 1), int wait = 150}) =>
      online(() async {
        r.tabChanged(true);
        clock = clock.add(away);
        r.tabChanged(false);
        await settle(wait);
      });

  test('1: shown again: balance, history and price at once; the old values stay meanwhile', () async {
    final (p, r) = await openTab();
    final before = p.lastSync!;
    node.addCoin('03' * 32, 2.0, script);
    txs = ['bb' * 32, ...txs];
    hold = Completer();
    await hideAndShow(r);
    expect(asked.toSet(), containsAll(['scantxoutset', 'txs', 'price']));
    expect(r.updating, isTrue);
    expect(p.wallet!.totalBalance, 1.5);
    expect(p.wallet!.balanceKnown, isTrue);
    expect(p.transactions, hasLength(1));
    expect(r.price!.price, 0.5);
    expect(p.lastSync, before);
    hold!.complete();
    await settle(200);
    expect(r.updating, isFalse);
    expect(r.problem, isNull);
    expect(p.wallet!.totalBalance, 3.5);
    expect(p.transactions, hasLength(2));
    expect(p.lastSync!.isAfter(before), isTrue);
    expect(p.message, isNot(contains('Could not')));
  });

  for (final failure in <Object>[503, 'offline']) {
    test('2: it fails ($failure): the old values and the old time stay, no banner', () async {
      final (p, r) = await openTab();
      p.clearMessage();
      final before = p.lastSync;
      node.override['*'] = failure;
      explorer = failure;
      await hideAndShow(r);
      expect(r.problem, 'Could not refresh');
      expect(p.lastSync, before);
      expect(p.wallet!.totalBalance, 1.5);
      expect(p.wallet!.balanceKnown, isTrue);
      expect(p.transactions, hasLength(1));
      expect(r.price!.price, 0.5);
      expect(p.message, isEmpty);

      node.override.clear();
      explorer = null;
      await hideAndShow(r, away: const Duration(seconds: 1));
      expect(r.problem, isNull, reason: 'a failed one is tried again even within 10 seconds');
    });
  }

  test('3: under 10 seconds nothing is asked; never two at once', () async {
    final (p, r) = await openTab();
    await hideAndShow(r, away: const Duration(seconds: 9));
    expect(asked, isEmpty);
    hold = Completer();
    await hideAndShow(r, away: const Duration(seconds: 2));
    final first = online(r.refresh), second = online(r.refresh);
    await settle();
    hold!.complete();
    await Future.wait([first, second]);
    expect(asked.where((m) => m == 'scantxoutset'), hasLength(1));
    expect(asked.where((m) => m == 'txs'), hasLength(1));
    expect(p.wallet!.totalBalance, 1.5);
  });

  test('3: a payment with an unknown status is checked also under 10 seconds', () async {
    final (p, r) = await openTab();
    node.broadcast = Broadcast.requestLost;
    final sent = await online(() => p.sendTransaction(other, 0.7, manualFeeRateCoinPerKb: 0.00002));
    expect(sent['statusUnknown'], isTrue, reason: '${sent['message']}');
    await online(r.refresh);
    asked.clear();
    await hideAndShow(r, away: const Duration(seconds: 1));
    expect(asked, contains('getrawtransaction'));
    expect(p.unknownPayments, hasLength(1));
  });

  test('3: a payment that was sent is looked at also under 10 seconds, without a banner', () async {
    final (p, r) = await openTab();
    final sent = await online(() => p.sendTransaction(other, 0.7, manualFeeRateCoinPerKb: 0.00002));
    expect(sent['success'], isTrue, reason: '${sent['message']}');
    p.clearMessage();
    node.override['*'] = 503;
    await hideAndShow(r, away: const Duration(seconds: 1));
    expect(p.message, isEmpty);
    node.override.clear();
    node.mine(node.mempool.keys.toList());
    asked.clear();
    await hideAndShow(r, away: const Duration(seconds: 1));
    expect(asked, contains('scantxoutset'));
    expect(p.wallet!.isPending, isFalse);
  });

  test('4: a hidden tab asks nothing: no timer is left, a running refresh is dropped', () async {
    final timers = <Timer>[];
    await runZoned(() async {
      final (p, r) = await openTab();
      node.broadcast = Broadcast.requestLost;
      await online(() => p.sendTransaction(other, 0.7, manualFeeRateCoinPerKb: 0.00002));
      online(() async => r.watchPrice());
      await online(settle);
      expect(timers.where((t) => t.isActive), isNotEmpty);
      hold = Completer();
      final running = online(r.refresh);
      await settle();
      r.tabChanged(true);
      await running; // ends at once although no answer came
      expect(r.updating, isFalse);
      expect(r.problem, isNull);
      expect(timers.where((t) => t.isActive), isEmpty);
      hold!.complete();
      hold = null;
      asked.clear();
      await online(r.refresh);
      expect(asked, isEmpty);
      expect(p.historyUnavailable, isFalse);
      expect(r.problem, isNull);
    }, zoneSpecification: ZoneSpecification(
      createTimer: (self, parent, zone, d, f) {
        final t = parent.createTimer(zone, d, f);
        if (d >= const Duration(seconds: 16)) timers.add(t);
        return t;
      },
      createPeriodicTimer: (self, parent, zone, d, f) {
        final t = parent.createPeriodicTimer(zone, d, f);
        timers.add(t);
        return t;
      },
    ));
  });

  test('4: a payment that is being sent when the tab is hidden still goes out', () async {
    final (p, r) = await openTab();
    hold = Completer();
    final sending = online(() => p.sendTransaction(other, 0.7, manualFeeRateCoinPerKb: 0.00002));
    await settle();
    expect(p.isSending, isTrue);
    r.tabChanged(true);
    await settle();
    hold!.complete();
    final sent = await sending;
    expect(sent['success'], isTrue, reason: '${sent['message']}');
    expect(node.received, hasLength(1));
  });

  test('4: a refresh that runs during a payment is not cut off, the payment may need it', () async {
    final (p, r) = await openTab();
    hold = Completer();
    final sending = online(() => p.sendTransaction(other, 0.7, manualFeeRateCoinPerKb: 0.00002));
    final refreshing = online(r.refresh);
    await settle();
    r.tabChanged(true);
    await settle();
    expect(r.updating, isTrue);
    hold!.complete();
    expect((await sending)['success'], isTrue);
    await refreshing;
    expect(asked, containsAll(['scantxoutset', 'price']));
    expect(p.historyUnavailable, isFalse);
  });

  test('pages of the history that were loaded stay', () async {
    txs = [for (var i = 0; i < 25; i++) i.toRadixString(16).padLeft(64, '0')];
    final (p, r) = await openTab();
    await online(p.loadMoreTransactions);
    expect(p.transactions, hasLength(20));
    txs = ['ff' * 32, ...txs];
    await hideAndShow(r);
    expect(p.transactions, hasLength(21));
    expect(p.transactions.first.txid, 'ff' * 32);
    await online(p.loadMoreTransactions);
    expect({for (final t in p.transactions) t.txid}, hasLength(26));
  });

  group('6: two tabs', () {
    test('a payment of the other tab blocks this one, and only one goes out', () async {
      final (a, _) = await openTab();
      final (b, _) = await openTab();
      node.broadcast = Broadcast.requestLost;
      await online(() => a.sendTransaction(other, 0.7, manualFeeRateCoinPerKb: 0.00002));
      node.broadcast = Broadcast.ok;
      final sent = await online(() => b.sendTransaction(other, 0.7, manualFeeRateCoinPerKb: 0.00002));
      expect(sent['blocked'], isTrue);
      expect(b.unknownPayments, hasLength(1));
      expect(node.received, isEmpty);
    });

    test('both send at the same moment: the second is told to wait', () async {
      final (a, _) = await openTab();
      final (b, _) = await openTab();
      hold = Completer();
      final first = online(() => a.sendTransaction(other, 0.7, manualFeeRateCoinPerKb: 0.00002));
      await settle();
      final second = await online(() => b.sendTransaction(other, 0.4, manualFeeRateCoinPerKb: 0.00002));
      expect(second['success'], isFalse);
      expect(second['message'], contains('Another tab'));
      hold!.complete();
      expect((await first)['success'], isTrue);
      expect(node.received, hasLength(1));
      node.mine(node.mempool.keys.toList());
      expect((await online(() => b.sendTransaction(other, 0.1, manualFeeRateCoinPerKb: 0.00002)))['message'],
          isNot(contains('Another tab')), reason: 'free again');
    });

    test('settled in one tab: the other shows it when it is looked at', () async {
      final (a, _) = await openTab();
      final (b, rb) = await openTab();
      node.broadcast = Broadcast.replyLost;
      node.override['getrawtransaction'] = 'offline';
      await online(() => a.sendTransaction(other, 0.7, manualFeeRateCoinPerKb: 0.00002));
      await hideAndShow(rb);
      expect(b.unknownPayments, hasLength(1));
      node.override.clear();
      await online(a.checkUnknownPayments);
      node.mine(node.mempool.keys.toList());
      await hideAndShow(rb, away: const Duration(seconds: 1));
      expect(b.unknownPayments, isEmpty);
    });

    test('news from another tab arrives without a refresh', () async {
      final (a, _) = await openTab();
      final (b, _) = await openTab();
      node.broadcast = Broadcast.requestLost;
      await online(() => a.sendTransaction(other, 0.7, manualFeeRateCoinPerKb: 0.00002));
      expect(b.unknownPayments, isEmpty);
      web.window.dispatchEvent(web.StorageEvent('storage', web.StorageEventInit(key: 's256_pending_payments_v1')));
      await settle();
      expect(b.unknownPayments, hasLength(1));
    });

    test('the lock is a real browser lock, and an error gives it free', () async {
      final hold = Completer<int>();
      final first = inOneTabOnly('t', () => hold.future, busy: -1);
      await settle();
      expect(await inOneTabOnly('t', () async => 2, busy: -1), -1);
      hold.complete(1);
      expect(await first, 1);
      await settle();
      await expectLater(inOneTabOnly<int>('t', () async => throw StateError('x'), busy: -1), throwsStateError);
      await settle();
      expect(await inOneTabOnly('t', () async => 3, busy: -1), 3);
    });
  });

  test('the browser event is heard', () async {
    var heard = 0;
    final stop = onTabVisibility((hidden) => heard++);
    web.document.dispatchEvent(web.Event('visibilitychange'));
    expect(heard, 1);
    stop();
    web.document.dispatchEvent(web.Event('visibilitychange'));
    expect(heard, 1);
  });

  testWidgets('5: typed text and the send screen stay; a small sign shows the update', (tester) async {
    tester.view.physicalSize = const Size(700, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final (p, r) = (await tester.runAsync(openTab))!;
    await online(() => tester.pumpWidget(MultiProvider(
          providers: [
            ChangeNotifierProvider<WalletProvider>.value(value: p),
            ChangeNotifierProvider<AppRefresher>.value(value: r),
            ChangeNotifierProvider(create: (_) => AddressBookProvider()),
            ChangeNotifierProvider(create: (_) => PaymentLinkInbox()),
          ],
          child: const MaterialApp(home: DashboardScreen()),
        )));
    Future<void> steps([int n = 8]) async {
      for (var i = 0; i < n; i++) {
        await tester.runAsync(() => settle(20));
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    await online(steps);
    expect(find.textContaining('LAST SYNC'), findsOneWidget);
    expect(find.text('UPDATING'), findsNothing);
    hold = Completer();
    await tester.runAsync(() => hideAndShow(r));
    await tester.pump();
    expect(find.text('UPDATING'), findsOneWidget);
    expect(find.textContaining('LAST SYNC'), findsOneWidget);
    hold!.complete();
    hold = null;
    await online(steps);
    expect(find.text('UPDATING'), findsNothing);

    await tester.tap(find.text('Send').first);
    await online(() => steps(12));
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), other);
    await tester.enterText(fields.at(1), '0.25');
    await online(steps);
    final feesAsked = asked.where((m) => m.contains('fee')).length;
    node.addCoin('04' * 32, 2.0, script);
    await tester.runAsync(() => hideAndShow(r));
    await online(steps);
    expect(p.wallet!.totalBalance, 3.5);
    expect(tester.widget<TextField>(fields.at(0)).controller!.text, other);
    expect(tester.widget<TextField>(fields.at(1)).controller!.text, '0.25');
    expect(asked.where((m) => m.contains('fee')), hasLength(feesAsked), reason: 'the fee is not looked up again');

    node.override['*'] = 503;
    await tester.runAsync(() => hideAndShow(r));
    await tester.tap(find.text('Assets').first);
    await online(() => steps(12));
    expect(find.text('COULD NOT REFRESH'), findsOneWidget);
    expect(find.textContaining('3.50'), findsWidgets);
    await tester.pumpWidget(const SizedBox());
  });
}

Future<http.Response> _forward(FakeNode node, http.Request req) async {
  final sent = http.Request(req.method, req.url)
    ..headers.addAll(req.headers)
    ..body = req.body;
  return http.Response.fromStream(await node.client.send(sent));
}
