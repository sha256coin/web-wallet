import 'dart:math';

import 'package:bip32/bip32.dart' as bip32;
import 'package:bip39/bip39.dart' as bip39;
import 'package:flutter_test/flutter_test.dart';
import 'package:hex/hex.dart';
import 'package:http/http.dart' as http;

import 'package:s256_web_wallet/services/fast_derive.dart';
import 'package:s256_web_wallet/services/hd_addresses.dart';
import 'package:s256_web_wallet/services/payment_cancel.dart';
import 'package:s256_web_wallet/services/pending_payment.dart';
import 'package:s256_web_wallet/services/s256_signer.dart';
import 'package:s256_web_wallet/services/wallet_service.dart';

import 'helpers/fake_chain.dart';

class _Memory implements AddressMemory, PendingPaymentStore {
  String? json;
  @override
  Future<String?> read() async => json;
  @override
  Future<bool> write(String j) async {
    json = j;
    return true;
  }
}

const seed = 'abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about';
const url = 'http://127.0.0.1/rpc';

// New addresses from the same seed phrase, against a chain that tells
// addresses apart.
void main() {
  final service = WalletService();
  final keys = HdKeys.fromMnemonic(seed);
  String receive(int i) => keys.at(Chain.receive, i).address;
  String change(int i) => keys.at(Chain.change, i).address;
  final main = receive(0);
  final other = service.generateNewWallet()['address']!;

  late FakeChain chain;
  late _Memory memory;
  late PendingPayments payments;

  setUp(() {
    chain = FakeChain((a) => HEX.encode(S256Signer.scriptFromAddress(a)));
    for (final a in [for (var i = 0; i < 160; i++) ...[receive(i), change(i)], other]) {
      chain.known[HEX.encode(S256Signer.scriptFromAddress(a))] = a;
    }
    memory = _Memory();
    payments = PendingPayments(_Memory());
  });

  Future<T> online<T>(Future<T> Function() body) => http.runWithClient(body, () => chain.client);

  /// The app starting: it knows the seed phrase and what [memory] holds.
  Future<WalletAddresses> start({bool useNew = true}) async => (await WalletAddresses.open(
        mnemonic: seed,
        mainAddress: main,
        memory: memory,
        explorerUrl: 'http://127.0.0.1',
        useNew: useNew,
      ))!;

  Future<List<Map<String, dynamic>>> coins(WalletAddresses own) =>
      online(() => service.getUtxos(url, '', '', main, own: own));
  Future<double> balance(WalletAddresses own) async => service.calculateBalance(await coins(own));

  Future<Map<String, dynamic>> send(WalletAddresses own, double amount,
          {String? to, List<Map<String, dynamic>>? picked}) =>
      online(() => service.sendTransaction(url, '', '', 'unused', main, to ?? other, amount,
          manualFeeRateCoinPerKb: 0.00001, payments: payments, own: own, preSelectedUtxos: picked));

  Future<ChainTx> sendOk(WalletAddresses own, double amount,
      {String? to, List<Map<String, dynamic>>? picked}) async {
    final r = await send(own, amount, to: to, picked: picked);
    expect(r['success'], isTrue, reason: '$r');
    return chain.sent.last;
  }

  List<String> paidTo(ChainTx t) => [for (final c in t.outputs) chain.addressOf(c.script)!];

  group('derivation', () {
    // Computed with a separate implementation in another language.
    test('the known addresses of two seed phrases', () {
      List<String> of(HdKeys k, Chain c) => [for (final i in [0, 1, 19, 137]) k.at(c, i).address];
      expect(of(keys, Chain.receive), [
        's21qmxrw6qdh5g3ztfcwm0et5l8mvws4eva20fdh95',
        's21qdtsnq885fjjj2agaza36cnl0ztg32wvx6hzsdh',
        's21qtau0zr6thkgtd70hlm30nrqklt4nlvl7ps5k2y',
        's21qcwxwq4zqt293vetrctmxuvvgduuz02zpj9a0s2',
      ]);
      expect(of(keys, Chain.change), [
        's21qht5nernlk6pyytfy0q935y492rhlg28jdh7mm2',
        's21qyqrp7k29mppkq8s9x2y0u0t0sl3kz2w42q03z6',
        's21qjg05vuuqhc4j70uc24m3gzyesctqd9jmn5jduj',
        's21qxnm00sk5twjqmcyuu7ltu64kqm62ad2943857e',
      ]);
      final second =
          HdKeys.fromMnemonic('legal winner thank year wave sausage worth useful legal winner thank yellow');
      expect(of(second, Chain.receive), [
        's21qjz5ml4u2rmrsdc5ms8vvjf2pfzls3eclvt2zae',
        's21q3f3z9n3uva5dg6ascu84f6xsgqvtdx9y666cxm',
        's21q5xlcyd2nfvyejz68kt4jem6rd5zrafr0dnl3mn',
        's21qxc9s4zevx7s432tl2a794gvcx3gxdgy3l5csxy',
      ]);
      expect(of(second, Chain.change), [
        's21qy06eadqs04730lhkzhyd46xpwg2pgnt84pzh8n',
        's21qnsmplv2wrrlv3dh5clj7x4dd428aar8vjqprjm',
        's21qu6ckkv5e7j3kpd8wclv9dtsz0gmcj94rujlenm',
        's21qxed4x6l42kme3vrey3tr54r8xrlemsvdm0umqd',
      ]);
    });

    test('the quick search derives what the bip32 package derives', () {
      final random = Random(7);
      for (var s = 0; s < 6; s++) {
        final phrase = bip39.generateMnemonic();
        for (final path in ["m/44'/0'/0'/0", "m/44'/0'/0'/1"]) {
          final parent = bip32.BIP32.fromSeed(bip39.mnemonicToSeed(phrase)).derivePath(path);
          final fast = FastDerive(parent.publicKey, parent.chainCode);
          for (var i = 0; i < 25; i++) {
            final index = i < 5 ? i : random.nextInt(0x7fffffff);
            expect(HEX.encode(fast.child(index)), HEX.encode(parent.derive(index).publicKey),
                reason: '$path/$index');
          }
        }
      }
    });

    test('the key of an address opens that address', () {
      for (final c in Chain.values) {
        for (final i in [0, 1, 42]) {
          final own = keys.at(c, i);
          expect(service.getAddressFromWif(keys.wifOf(own)), own.address);
        }
      }
    });

    test('a wallet without a phrase, or with another first address, has one address', () async {
      Future<WalletAddresses?> open(String? phrase, String address) => WalletAddresses.open(
          mnemonic: phrase, mainAddress: address, memory: memory, explorerUrl: 'http://127.0.0.1');
      expect(await open(null, main), isNull);
      expect(await open('', main), isNull);
      expect(await open(seed, other), isNull);
      expect(await open(seed, main), isNotNull);
    });
  });

  group('receive address', () {
    test('stays when coins arrive, changes after a send from it', () async {
      final own = await start();
      expect(own.receiveAddress, receive(0));
      chain.fund(main, 1);
      chain.fund(main, 1, confirmed: false);
      expect(await balance(own), 1);
      expect(own.receiveAddress, receive(0));

      await sendOk(own, 0.3);
      expect(own.receiveAddress, receive(1));
      chain.mine();
      // a payment to the new one, and one to the old one
      chain.fund(receive(1), 2);
      chain.fund(main, 5);
      expect(await balance(own), closeTo(2 + 5 + 1 + 0.7, 0.0001));
      expect(own.receiveAddress, receive(1));
    });

    test('a payment that only used change does not move it', () async {
      chain.fund(change(0), 3);
      final own = await start();
      await sendOk(own, 1);
      chain.mine();
      await coins(own);
      expect(own.receiveAddress, receive(0));
    });

    test('a spend of another device counts, also in the mempool', () async {
      final coin = chain.fund(main, 1);
      final own = await start();
      await coins(own);
      expect(own.receiveAddress, receive(0));
      chain.spend(coin, other, confirmed: false);
      await coins(own);
      expect(own.receiveAddress, receive(1));
    });

    test('coins of a pending payment: in no balance, but known for the chart', () async {
      final coin = chain.fund(main, 1);
      chain.fund(change(0), 2);
      final own = await start();
      expect(await balance(own), 3);
      expect(service.coinsBeingSpent(main), 0);
      chain.spend(coin, other, confirmed: false);
      expect(await balance(own), 2);
      expect(service.coinsBeingSpent(main), 1);
      expect(service.coinsBeingSpent(other), 0);
      chain.mine();
      expect(await balance(own), 2);
      expect(service.coinsBeingSpent(main), 0);
    });

    test('history unavailable: the last shown one stays, also after a restart', () async {
      final c = chain.fund(main, 1);
      chain.spend(c, other);
      expect((await start()).receiveAddress, receive(0)); // nothing known yet
      final own = await start();
      await coins(own);
      expect(own.receiveAddress, receive(1));

      chain.explorerDown = true;
      final again = await start();
      expect(again.receiveAddress, receive(1));
      chain.fund(receive(1), 1);
      await sendOk(again, 0.5);
      expect(again.receiveAddress, receive(1));
      chain.explorerDown = false;
      chain.mine();
      await coins(again);
      expect(again.receiveAddress, receive(2));
    });

    test('a refused payment does not move it', () async {
      chain.fund(main, 1);
      final own = await start();
      chain.rejectNext = true;
      expect((await send(own, 0.5))['success'], isFalse);
      await coins(own);
      expect(own.receiveAddress, receive(0));
      expect(own.changeTarget().address, change(0));
    });

    test('app killed during a send: the payment on the list counts', () async {
      chain.fund(main, 1);
      final own = await start();
      await coins(own);
      final before = memory.json;
      chain.loseReplies = true;
      await send(own, 0.5);
      memory.json = before; // killed before it could be written down
      final again = await start();
      final id = chain.sent.last;
      await again.notePayments([
        PendingPayment(
          txid: id.txid, rawTx: '', owners: [main], toAddress: other, amountSats: 1, feeSats: 1,
          changeSats: 1, inputs: id.inputs, inputSats: [100000000], inputAddresses: [main],
          changeAddress: change(0), createdAt: DateTime.now()),
      ]);
      await coins(again);
      expect(again.receiveAddress, receive(1));
      expect(again.changeTarget().address, change(1));
    });
  });

  group('change', () {
    test('goes to the next unused change address every time', () async {
      chain.fund(main, 10);
      final own = await start();
      for (var i = 0; i < 4; i++) {
        final t = await sendOk(own, 1);
        expect(paidTo(t), [other, change(i)]);
        chain.mine();
      }
      expect(await balance(own), closeTo(6, 0.0001));
      expect(own.receiveAddress, receive(1));
    });

    test('goes to the first address while the history is unavailable', () async {
      chain.fund(main, 10);
      final own = await start();
      chain.explorerDown = true;
      expect(paidTo(await sendOk(own, 1)), [other, main]);
      chain.mine();
      chain.explorerDown = false;
      chain.explorerOld = true;
      expect(paidTo(await sendOk(own, 1)), [other, main]);
      expect(await balance(own), 0); // unconfirmed
      chain.mine();
      expect(await balance(own), closeTo(8, 0.0001));
    });

    test('another device already used it: the next one is taken', () async {
      chain.fund(main, 1);
      chain.fund(change(0), 1);
      chain.fund(change(2), 1, confirmed: false);
      final own = await start();
      expect(paidTo(await sendOk(own, 2.5 - 1)).last, change(3));
    });

    test('build switch off: old address only, coins on new ones still found and spent', () async {
      chain.fund(receive(3), 1);
      chain.fund(change(2), 1);
      final own = await start(useNew: false);
      expect(await balance(own), 2);
      final t = await sendOk(own, 1.5);
      expect(paidTo(t), [other, main]);
      expect(own.receiveAddress, main);
    });
  });

  group('finding coins', () {
    test('restore: both chains, with used and empty addresses in between', () async {
      // 60 emptied change addresses, coins only on the last one
      for (var i = 0; i < 60; i++) {
        chain.spend(chain.fund(change(i), 1), other);
      }
      chain.fund(change(60), 4);
      chain.fund(receive(19), 2);
      chain.fund(receive(39), 1);
      final own = await start();
      expect(await balance(own), 7);
      expect(own.changeTarget().address, change(61));
      expect(own.receiveAddress, receive(0));
      await sendOk(own, 6.5);
      expect(chain.satsOn(change(61)), greaterThan(40000000));
    });

    test('restore while the explorer is down: up to 100 addresses deep', () async {
      chain.explorerDown = true;
      chain.fund(change(99), 1);
      chain.fund(receive(99), 1);
      chain.fund(receive(130), 1); // found because 99 was
      final own = await start();
      expect(await balance(own), 3);
      expect(own.historyAvailable, isFalse);
    });

    test('restore while the explorer is down: the balance says it may be incomplete', () async {
      for (var i = 0; i < 150; i++) {
        chain.spend(chain.fund(change(i), 1), other);
      }
      chain.fund(change(150), 4);
      chain.fund(main, 1);
      chain.explorerDown = true;
      final own = await start();
      expect(own.balanceIncomplete, isFalse, reason: 'there is no balance yet');
      expect(await balance(own), 1);
      expect(own.balanceIncomplete, isTrue);
      // the explorer answers a question about the history first
      chain.explorerDown = false;
      await online(() => own.history(offset: 0, limit: 10));
      expect(own.balanceIncomplete, isTrue, reason: 'the balance is still the old one');
      expect(await balance(own), 5);
      expect(own.balanceIncomplete, isFalse);
      // known from now on, also after a restart without the explorer
      chain.explorerDown = true;
      final again = await start();
      expect(await balance(again), 5);
      expect(again.balanceIncomplete, isFalse);
    });

    test('normally one scan, with every address in it', () async {
      final own = await start();
      await coins(own);
      chain.scans.clear();
      await coins(own);
      expect(chain.scans.single.toSet(),
          {for (var i = 0; i < 20; i++) ...[receive(i), change(i)]});
    });

    test('more than 500 addresses: several scans, never across a new block', () async {
      chain.fund(receive(0), 1);
      chain.fund(change(300), 1);
      for (var i = 0; i < 300; i += 19) {
        chain.fund(change(i), 0.01);
        chain.fund(receive(i), 0.01);
      }
      final own = await start();
      expect(await balance(own), closeTo(2.32, 1e-9));
      expect(chain.scans.every((s) => s.length <= 500), isTrue);
      chain.scans.clear();
      chain.blocksBetweenScans = 1;
      expect(await balance(own), closeTo(2.32, 1e-9));
      expect(chain.scans.length, 4); // two, and both again
      chain.blocksBetweenScans = 99;
      await expectLater(coins(own), throwsException);
    });

    test('node down: an error, never a balance of 0', () async {
      chain.fund(main, 1);
      chain.nodeDown = true;
      await expectLater(coins(await start()), throwsException);
    });

    test('explorer down: the balance is still right', () async {
      chain.fund(main, 1);
      chain.fund(change(0), 1);
      final own = await start();
      await coins(own);
      chain.explorerDown = true;
      expect(await balance(own), 2);
    });

    test('mining rewards of all addresses wait for 201 confirmations', () async {
      chain.fund(receive(2), 50, coinbase: true, at: chain.height - 199);
      chain.fund(change(1), 50, coinbase: true, at: chain.height - 200);
      final list = await coins(await start());
      expect(service.calculateBalance(list), 50);
      expect(service.calculateImmatureBalance(list), 50);
    });

    test('a damaged memory is ignored', () async {
      chain.fund(change(5), 1);
      for (final bad in ['{', '[]', '{"x":1}', '']) {
        memory.json = bad;
        expect(await balance(await start()), 1);
      }
    });

    test('the memory holds no address', () async {
      chain.fund(main, 2);
      final own = await start();
      await sendOk(own, 1);
      expect(memory.json, isNot(contains('s21')));
      expect(memory.json, contains('"receive"'));
    });
  });

  group('spending', () {
    test('one key per input, from both chains', () async {
      chain.fund(main, 1);
      chain.fund(receive(4), 1);
      chain.fund(change(3), 1);
      final own = await start();
      final t = await sendOk(own, 2.9);
      expect(t.inputs, hasLength(3));
      expect(paidTo(t).last, change(4));
    });

    test('everything at once leaves nothing behind', () async {
      for (var i = 0; i < 5; i++) {
        chain.fund(receive(i), 1);
      }
      final own = await start();
      final t = await sendOk(own, 5);
      expect(t.outputs, hasLength(1));
      expect(await balance(own), 0);
    });

    test('an address that pays is emptied, others are left alone', () async {
      for (var i = 0; i < 6; i++) {
        chain.fund(main, 1);
      }
      chain.fund(change(0), 20);
      final own = await start();
      final t = await sendOk(own, 0.5);
      expect(t.inputs, hasLength(6));
      expect(chain.satsOn(main), 0);
      expect(chain.satsOn(change(0)), 2000000000);
    });

    test('an address with more than 120 coins is not emptied', () async {
      for (var i = 0; i < 130; i++) {
        chain.fund(main, 1);
      }
      final t = await sendOk(await start(), 2.5);
      expect(t.inputs, hasLength(3));
    });

    test('coin control: exactly the picked coins', () async {
      chain.fund(main, 1);
      chain.fund(main, 2);
      chain.fund(change(0), 4);
      final own = await start();
      final all = await coins(own);
      final picked = all.where((c) => c['amount'] != 2.0).toList();
      final t = await sendOk(own, 4.5, picked: picked);
      expect(t.inputs, hasLength(2));
      expect(chain.satsOn(main), 200000000);
      expect(paidTo(t).last, change(1));
      expect(own.receiveAddress, receive(1));
    });

    test('a coin of a foreign address is refused before signing', () async {
      final own = await start();
      final foreign = {
        'txid': 'ab' * 32, 'vout': 0, 'amount': 1.0, 'confirmations': 5,
        'scriptPubKey': HEX.encode(S256Signer.scriptFromAddress(other)),
      };
      final r = await send(own, 0.5, picked: [foreign]);
      expect(r['success'], isFalse);
      expect(r['message'], contains('not on an address of this wallet'));
      expect(chain.sent, isEmpty);
    });

    test('the signer refuses a key of another address', () {
      expect(
          () => S256Signer.signTransaction(inputs: [
                S256TxInput(
                    txid: 'ab' * 32, vout: 0, satoshis: 1000,
                    scriptPubKey: S256Signer.scriptFromAddress(receive(1)),
                    wif: keys.wifOf(keys.at(Chain.receive, 2))),
              ], outputs: []),
          throwsException);
    });

    test('cancel: coins of several addresses come back to a change address', () async {
      chain.fund(main, 1);
      chain.fund(receive(1), 1);
      final own = await start();
      chain.loseReplies = true;
      await send(own, 1.5);
      final p = (await payments.forAddress(main)).firstOrNull ??
          PendingPayment.fromJson(PendingPayment(
            txid: chain.sent.last.txid, rawTx: '00', owners: [main], toAddress: other,
            amountSats: 150000000, feeSats: 209, changeSats: 49999791,
            inputs: chain.sent.last.inputs, inputSats: [100000000, 100000000],
            inputAddresses: [
              for (final i in chain.sent.last.inputs)
                chain.addressOf(chain.txs[i.split(':')[0]]!.outputs[0].script)!,
            ],
            changeAddress: change(0), createdAt: DateTime.now(),
          ).toJson());
      chain.loseReplies = false;
      final cancel = signCancel(p, CancelQuote.of(p, feeRate: 0.00001, incrementalRate: 0.00001),
          (a) => own.wifOf(own.ofAddress(a)!));
      final reply = await online(() => service.rpcRequest(url, '', '', 'sendrawtransaction', [cancel.rawTx]));
      expect(reply!['result'], cancel.txid, reason: '$reply');
      expect(paidTo(chain.sent.last), [change(0)]);
    });

    test('payments stored by the version before this one still load', () {
      final old = PendingPayment(
        txid: 'a', rawTx: 'b', owners: [main], toAddress: other, amountSats: 1, feeSats: 1,
        changeSats: 1, inputs: ['x:0', 'y:1'], inputSats: [1, 2], createdAt: DateTime.now(),
      ).toJson()
        ..remove('inputAddresses')
        ..remove('changeAddress');
      final p = PendingPayment.fromJson(old);
      expect(p.inputAddresses, [main, main]);
      expect(p.changeAddress, main);
    });
  });

  group('my addresses', () {
    test('current one first, then old ones and change, with balances that add up', () async {
      final own = await start();
      expect([for (final e in await own.overview()) (e.own.address, e.sats)], [(main, null)]);
      chain.fund(main, 5);
      chain.fund(receive(2), 1);
      await coins(own);
      await sendOk(own, 5.5);
      chain.fund(main, 0.25, confirmed: false); // an old address still works
      final total = await coins(own);
      final list = await own.overview();
      expect([for (final e in list) e.own.address], [receive(1), receive(2), receive(0), change(0)]);
      expect(list[2].sats, 25000000);
      expect(list[3].sats, chain.satsOn(change(0)));
      expect(list.fold(0, (s, e) => s + e.sats!),
          total.fold(0, (int s, c) => s + ((c['amount'] as num) * 1e8).round()));
    });

    test('build switch off: the first address stays the current one', () async {
      chain.fund(main, 1);
      chain.fund(receive(1), 2);
      chain.fund(change(0), 3);
      final own = await start(useNew: false);
      await coins(own);
      expect(own.usesNewAddresses, isFalse);
      expect([for (final e in await own.overview()) (e.own.address, e.sats)],
          [(main, 100000000), (receive(1), 200000000), (change(0), 300000000)]);
    });
  });

  group('history', () {
    test('one list over all addresses: change, and coins moved within the wallet', () async {
      chain.fund(main, 5);
      final own = await start();
      final paid = await sendOk(own, 1);
      chain.mine();
      final moved = await sendOk(own, 1, to: receive(1));
      chain.mine();
      await coins(own);
      final page = await online(() => own.history(offset: 0, limit: 50));
      expect(page.total, 3);
      expect(page.entries.map((e) => e.txid).take(2), [moved.txid, paid.txid]);
      expect(page.entries[0].moved, isTrue);
      expect(page.entries[0].netSats, inInclusiveRange(-300, -100)); // the fee
      expect(page.entries[1].moved, isFalse);
      expect(page.entries[1].netSats, inInclusiveRange(-100000300, -100000100));
      expect(page.entries[1].backSats, closeTo(400000000, 300));
      expect(page.entries[2].netSats, 500000000);
      expect(page.entries.fold(0, (s, e) => s + e.netSats) / 1e8, closeTo(await balance(own), 1e-8));
    });

    test('more addresses than one request takes: the newest payments, with right amounts', () async {
      // 2,100 payments, each with its own change address. The addresses go to
      // the explorer in two parts, and some payments touch both.
      const n = 2100;
      final script = chain.scriptOf(other);
      chain.height = 9000;
      var last = chain.fund(receive(0), 5000, at: 1);
      var out = 0;
      final expected = <String, int>{}; // txid -> what the wallet gained
      ChainTx pay(int height, List<Coin> outputs, int gained) {
        final t = ChainTx('${height.toString().padLeft(8, '0')}${'a' * 56}', ['${last.txid}:$out'],
            outputs, height: height);
        chain.txs[t.txid] = last = t;
        out = outputs.length - 1;
        expected[t.txid] = gained;
        return t;
      }

      int left() => last.outputs[out].sats;
      for (var i = 0; i < n; i++) {
        pay(10 + i, [Coin(script, 100000000), Coin(keys.at(Chain.change, i).script, left() - 100000200)],
            -100000200);
      }
      // everything back to an address of the first part: only the fee is gone
      final moved = pay(3000, [Coin(keys.at(Chain.receive, 7).script, left() - 300)], -300);
      final arrived = chain.fund(receive(3), 2, at: 3001); // an old address still in use
      expected[arrived.txid] = 200000000;

      final own = await start();
      final total = (5000 - n + 2) * 100000000 - n * 200 - 300;
      expect((await balance(own) * 1e8).round(), total);
      // used and spent from: complete
      expect(own.changeTarget().address, change(n));
      expect(own.receiveAddress, receive(1));
      expect(chain.explorerRequests.every((r) => (r['addresses'] as List).length <= 2000), isTrue);

      chain.blocksBetweenHistory = 1; // between the two parts: asked again
      final page = await online(() => own.history(offset: 0, limit: 5000));
      expect(page.older, isTrue);
      expect(page.total, page.entries.length);
      expect(page.total, greaterThanOrEqualTo(100));
      expect(page.entries[0].txid, arrived.txid);
      expect(page.entries[1].txid, moved.txid);
      expect(page.entries[1].moved, isTrue);
      expect(page.entries.where((e) => e.moved), hasLength(1));
      for (final e in page.entries) {
        expect(e.netSats, expected[e.txid], reason: e.txid);
      }
      // the newest ones, none left out in between
      expect(page.entries.skip(2).map((e) => e.txid),
          [for (var i = n - 1; i >= n - page.total + 2; i--) '${(10 + i).toString().padLeft(8, '0')}${'a' * 56}']);
      // page by page the same list
      final paged = [
        for (var at = 0; at < page.total; at += 40)
          ...(await online(() => own.history(offset: at, limit: 40))).entries.map((e) => e.txid),
      ];
      expect(paged, page.entries.map((e) => e.txid));

      // and it can pay: change goes to an address that was never used
      chain.known[keys.at(Chain.change, n).script] = change(n);
      expect(paidTo(await sendOk(own, 1000)), [other, change(n)]);
      expect(own.receiveAddress, receive(1));
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('up to 2,000 addresses nothing is left out', () async {
      chain.fund(main, 1);
      final own = await start();
      await coins(own);
      expect((await online(() => own.history(offset: 0, limit: 10))).older, isFalse);
    });

    test('unavailable is an error, not an empty list', () async {
      final own = await start();
      for (final broken in [() => chain.explorerDown = true, () => chain.explorerOld = true]) {
        broken();
        await expectLater(online(() => own.history(offset: 0, limit: 10)), throwsA(isA<HistoryUnavailable>()));
      }
    });

    test('the explorer gets plain addresses and nothing else', () async {
      final own = await start();
      await coins(own);
      expect(chain.explorerRequests, isNotEmpty);
      for (final r in chain.explorerRequests) {
        expect(r.keys.toSet(), {'addresses', 'offset', 'limit'});
        expect((r['addresses'] as List).every((a) => (a as String).startsWith('s21q')), isTrue);
      }
    });
  });
}
