@TestOn('browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:hex/hex.dart';
import 'package:http/http.dart' as http;
import 'package:web/web.dart' as web;

import 'package:s256_web_wallet/models/wallet_model.dart';
import 'package:s256_web_wallet/providers/wallet_provider.dart';
import 'package:s256_web_wallet/services/s256_signer.dart';
import 'package:s256_web_wallet/services/wallet_service.dart';

import 'package:s256_web_wallet/services/session_vault.dart';

import '../helpers/fake_node.dart';

// The web wallet as the screens see it, with the browser's real storage. A
// new provider stands for a reloaded tab.
// Run with: flutter test --platform chrome test/browser
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final service = WalletService();
  final wallet = service.generateNewWallet();
  final wif = wallet['privateKey']!;
  final script = HEX.encode(S256Signer.scriptFromAddress(wallet['address']!));
  final other = service.generateNewWallet()['address']!;
  late FakeNode node;
  final open = <WalletProvider>[];

  setUp(() {
    web.window.localStorage.clear();
    node = FakeNode()
      ..addCoin('01' * 32, 1.0, script)
      ..addCoin('02' * 32, 0.5, script);
  });
  tearDown(() {
    for (final p in open) {
      p.logout();
    }
    open.clear();
    web.window.localStorage.clear();
  });

  Future<T> online<T>(Future<T> Function() body) => http.runWithClient(body, () => node.client);

  Future<WalletProvider> openTab() async {
    final p = WalletProvider();
    open.add(p);
    expect(await online(() => p.loadWifWallet(wif)), isTrue, reason: p.message);
    return p;
  }

  for (final failure in <Object>[503, 'offline', '{"result":null,"error":null}']) {
    test('a refresh fails ($failure): the last balance stays, in plain words', () async {
      final p = await openTab();
      expect(p.wallet!.totalBalance, 1.5);
      node.override['scantxoutset'] = failure;
      expect(await online(p.refreshBalance), isFalse);
      expect(p.wallet!.totalBalance, 1.5);
      expect(p.message, contains('last known balance'));
      expect(p.message, isNot(matches(RegExp('HTTP|Exception|[0-9]{3}'))));
    });
  }

  test('the balance cannot be read at first: "unavailable", then the real one', () async {
    node.override['scantxoutset'] = 503;
    final p = await openTab();
    expect(p.wallet!.balanceKnown, isFalse);
    expect(p.message, contains('balance unavailable. Server is busy, please try again in a moment.'));
    node.override.clear();
    expect(await online(p.refreshBalance), isTrue);
    expect(p.wallet!.balanceKnown, isTrue);
    expect(p.wallet!.totalBalance, 1.5);
    expect(p.message, isEmpty);
  });

  test('tab closed during a send: the next one finds the payment and blocks others', () async {
    final before = await openTab();
    node.broadcast = Broadcast.replyLost;
    node.override['getrawtransaction'] = 'offline';
    final sent = await online(
        () => before.sendTransaction(other, 0.7, manualFeeRateCoinPerKb: 0.00002));
    expect(sent['statusUnknown'], isTrue, reason: '$sent');

    // The mempool is readable again, the lookup of our payment still is not.
    node.override.clear();
    node.override['getrawtransaction'] = '{"result":null,"error":{"code":-5,"message":"x"}}';
    final after = await openTab();
    expect(after.unknownPayments.single.txid, sent['txid']);
    expect((await online(() => after.sendTransaction(other, 0.1)))['blocked'], isTrue);
    expect(node.received, hasLength(1));

    node.override.clear();
    await online(after.checkUnknownPayments);
    expect(after.unknownPayments, isEmpty);
    expect(node.received, hasLength(1));
    expect(web.window.localStorage.getItem('s256_pending_payments_v1'), isNull);
  });

  test('cancel: offered after "Check now", survives a reload, confirmed by a block', () async {
    final p = await openTab();
    node.broadcast = Broadcast.requestLost;
    await online(() => p.sendTransaction(other, 0.7, manualFeeRateCoinPerKb: 0.00002));
    node.broadcast = Broadcast.ok;
    final payment = p.unknownPayments.single;
    await online(p.checkUnknownPayments); // the timer
    expect(p.canCancel(payment), isFalse);
    await online(p.checkPaymentsNow); // the button
    expect(p.canCancel(payment), isTrue);

    final quote = await online(() => p.quoteCancel(payment));
    await online(() => p.cancelPayment(payment, quote));
    final cancel = p.unknownPayments.single.cancel!;
    expect(node.mempool.keys, [cancel.txid]);
    expect(p.message, isNot(contains('Cancelled')));
    final blocked = await online(() => p.sendTransaction(other, 0.1));
    expect(blocked['message'], startsWith('Cancelling. The original payment may still go through.'));

    final after = await openTab();
    expect(after.unknownPayments.single.cancel!.txid, cancel.txid);
    node.mine([cancel.txid]);
    await online(after.checkUnknownPayments);
    expect(after.unknownPayments, isEmpty);
    expect(after.message, startsWith('✅ Cancelled.'));

    // A reorganisation: the original is in the new chain.
    node.reorg(1);
    node.mempool[payment.txid] = payment.inputs;
    node.mine([payment.txid]);
    final later = await openTab();
    // Opening the wallet checks it at once, not only after a minute.
    for (var i = 0; i < 50 && !later.watchedPayments.single.undone; i++) {
      await Future.delayed(const Duration(milliseconds: 100));
    }
    final told = later.watchedPayments.single;
    expect(told.undone, isTrue);
    expect(WalletProvider.reorgText(told), contains('The original payment went through after all'));
    await later.markPaymentRead(later.watchedPayments.single);
    expect(later.watchedPayments.single.undone, isFalse);
    expect(later.message, isNot(contains('changed its last blocks')));
  });

  test('a batch that stops never goes on as a single payment', () async {
    node.coins.clear();
    for (var i = 1; i <= 121; i++) {
      node.addCoin(i.toRadixString(16).padLeft(64, '0'), 1.0, script);
    }
    final p = await openTab();
    p.addListener(() {
      if (p.message.contains('batch 2/2')) node.override['scantxoutset'] = 503;
    });
    final result = await online(
        () => p.sendTransaction(other, 121.0, manualFeeRateCoinPerKb: 0.00002));
    expect(result['success'], isFalse);
    expect(result['completedBatches'], 1, reason: '$result');
    expect(node.received, hasLength(1));
  }, timeout: const Timeout(Duration(minutes: 3))); // 120 signatures, slow in debug mode

  test('seed phrase: capitals and spaces do not matter, a wrong one is named as such', () async {
    final phrase = '${'abandon ' * 11}about';
    final p = WalletProvider();
    open.add(p);
    expect(await online(() => p.loadSeedWallet('Abandon\n  ${phrase.substring(8)} ')), isTrue);
    expect(p.wallet!.address, 's21qmxrw6qdh5g3ztfcwm0et5l8mvws4eva20fdh95');
    expect(p.wallet!.mnemonic, phrase);

    final q = WalletProvider();
    open.add(q);
    expect(await online(() => q.loadSeedWallet(phrase.replaceFirst('about', 'ability'))), isFalse);
    expect(q.message, contains('This seed phrase is wrong'));
    expect(await online(() => q.loadWifWallet(phrase)), isFalse);
    expect(q.message, contains('looks like a seed phrase'));
    expect(await online(() => q.loadWifWallet(wif.toLowerCase())), isFalse);
    expect(q.message, contains('Invalid WIF Private Key'));
    expect(q.wallet, isNull);
  });

  group('switching to a seed phrase', () {
    test('lost reply: the new seed is kept and shown, the payment can be repeated', () async {
      final p = await openTab();
      node.broadcast = Broadcast.requestLost;
      expect(await online(() => p.migrateToSeed(oldKeySaved: true)), isTrue);
      expect(p.wallet!.type, WalletType.seed);
      expect(p.wallet!.mnemonic, isNotEmpty);
      expect(p.message, contains('Back up the new seed now'));
      final payment = p.unknownPayments.single;
      expect(payment.toAddress, p.wallet!.address);

      node.broadcast = Broadcast.ok;
      await online(p.resendUnknownPayments);
      expect(node.mempool.keys, [payment.txid]);
      expect(p.unknownPayments, isEmpty);
    });

    test('old key not confirmed as saved: nothing is sent or replaced', () async {
      final p = await openTab();
      expect(await online(() => p.migrateToSeed(oldKeySaved: false)), isFalse);
      expect(p.wallet!.address, wallet['address']);
      expect(p.wallet!.privateKey, wif);
      expect(node.received, isEmpty);
    });

    for (final full in [false, true]) {
      test('remembered: the new seed ${full ? 'is not kept, Remember goes off and says so' : 'takes the place of the old key'}',
          () async {
        node = FakeNode(); // no coins, nothing to send
        final storage = web.window.localStorage;
        final p = await openTab();
        await p.enableRemember('a long password');
        final copy = storage.getItem(SessionVault.storageKey);
        var filler = full ? 'x' * (1 << 20) : '';
        for (var i = 0; filler.isNotEmpty; i++) {
          try {
            storage.setItem('filler$i', filler);
          } catch (_) {
            filler = filler.substring(0, filler.length ~/ 2);
          }
        }
        expect(await online(() => p.migrateToSeed(oldKeySaved: true)), isTrue, reason: p.message);
        for (var i = 0; i < 40 && p.rememberFailed != full; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        await Future<void>.delayed(const Duration(milliseconds: 200));
        expect(p.rememberFailed, full);
        expect(p.rememberSessionEnabled, !full);
        if (full) {
          expect(storage.getItem(SessionVault.storageKey), copy);
        } else {
          final next = WalletProvider();
          open.add(next);
          final r = await online(() => next.unlockRememberedWallet('a long password'));
          expect((r as Unlocked).value, p.wallet!.mnemonic);
        }
      });
    }

    test('balance not readable: nothing changes', () async {
      final p = await openTab();
      node.override['scantxoutset'] = 503;
      expect(await online(() => p.migrateToSeed(oldKeySaved: true)), isFalse);
      expect(p.wallet!.privateKey, wif);
      expect(p.message, contains('could not be checked'));
      expect(node.received, isEmpty);
    });

    test('mining rewards that cannot move yet: nothing changes', () async {
      node.addCoin('03' * 32, 50.0, script, coinbase: true);
      final p = await openTab();
      expect(await online(() => p.migrateToSeed(oldKeySaved: true)), isFalse);
      expect(p.wallet!.privateKey, wif);
      expect(p.message, contains('mining rewards'));
    });
  });
}
