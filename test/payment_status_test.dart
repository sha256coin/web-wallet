import 'package:flutter_test/flutter_test.dart';
import 'package:hex/hex.dart';
import 'package:http/http.dart' as http;

import 'package:s256_web_wallet/services/pending_payment.dart';
import 'package:s256_web_wallet/services/rpc_errors.dart';
import 'package:s256_web_wallet/services/s256_signer.dart';
import 'package:s256_web_wallet/services/wallet_service.dart';

import 'helpers/fake_node.dart';

class MemoryStore implements PendingPaymentStore {
  String? json;
  bool broken = false;
  @override
  Future<String?> read() async => json;
  @override
  Future<bool> write(String value) async {
    if (broken) return false;
    json = value;
    return true;
  }
}

// What happens to a payment, and to the balance, when the server fails.
void main() {
  const url = 'http://127.0.0.1/rpc';
  final service = WalletService();
  final wallet = service.generateNewWallet();
  final address = wallet['address']!;
  final script = HEX.encode(S256Signer.scriptFromAddress(address));
  final other = service.generateNewWallet()['address']!;
  late FakeNode node;
  late MemoryStore store;
  late PendingPayments payments;

  setUp(() {
    node = FakeNode();
    for (var i = 1; i <= 3; i++) {
      node.addCoin(i.toRadixString(16).padLeft(64, '0'), 1.0, script);
    }
    store = MemoryStore();
    payments = PendingPayments(store);
  });

  Future<T> online<T>(Future<T> Function() body) => http.runWithClient(body, () => node.client);
  Future<Map<String, dynamic>> send([double amount = 0.5]) => online(() => service.sendTransaction(
        url, '', '', wallet['privateKey']!, address, other, amount,
        manualFeeRateCoinPerKb: 0.00002, payments: payments));
  Future<List<Map<String, dynamic>>> coins() => online(() => service.getUtxos(url, '', '', address));
  PaymentChecker checker() => service.paymentChecker(url, '', '', payments);
  Future<PaymentStatus> check() async {
    final list = await payments.forAddress(address);
    return (await online(() => checker().check(list.single))).status;
  }

  group('sending', () {
    test('a normal payment reports our own txid and leaves nothing on the list', () async {
      final result = await send();
      expect(result['success'], isTrue, reason: '$result');
      expect(result['txid'], FakeNode.decode(node.received.single).txid);
      expect(await payments.forAddress(address), isEmpty);
    });

    test('the signed payment is stored before it is broadcast', () async {
      node.broadcast = Broadcast.requestLost;
      await send();
      final stored = (await PendingPayments(store).forAddress(address)).single;
      expect(FakeNode.decode(stored.rawTx).txid, stored.txid);
      expect(stored.toAddress, other);
      expect(stored.amount, 0.5);
      expect(store.json, isNot(contains(wallet['privateKey']!)));
    });

    test('nothing is broadcast when it cannot be stored', () async {
      store.broken = true;
      final result = await send();
      expect(result['success'], isFalse);
      expect(node.received, isEmpty);
    });

    test('a browser without storage still sends, and remembers a lost reply', () async {
      store.broken = true;
      payments = PendingPayments(store, allowMemoryOnly: true);
      node.broadcast = Broadcast.requestLost;
      expect((await send())['statusUnknown'], isTrue);
      expect(await payments.forAddress(address), hasLength(1));
    });

    for (final lost in [Broadcast.replyLost, Broadcast.gatewayTimeout]) {
      test('${lost.name}, but the node has it: found and reported as sent', () async {
        node.broadcast = lost;
        final result = await send();
        expect(result['success'], isTrue, reason: '$result');
        expect(node.mempool.keys, [result['txid']]);
        expect(await payments.forAddress(address), isEmpty);
      });
    }

    test('lost reply and lookup down: unknown, not failed; new payments wait', () async {
      node.broadcast = Broadcast.replyLost;
      node.override['getrawtransaction'] = 503;
      final result = await send();
      expect(result['statusUnknown'], isTrue);
      expect(result['message'], contains("Don't create a new payment"));

      node.broadcast = Broadcast.ok;
      final second = await send(0.25);
      expect(second['blocked'], isTrue);
      expect(node.received, hasLength(1));

      node.override.clear();
      expect(await check(), PaymentStatus.accepted);
      expect(await payments.forAddress(address), isEmpty);
    });

    test('a retry sends the very same payment, and it is paid once', () async {
      node.broadcast = Broadcast.requestLost;
      expect((await send())['statusUnknown'], isTrue);
      final stored = (await payments.forAddress(address)).single;
      expect(await check(), PaymentStatus.unknown);

      node.broadcast = Broadcast.ok;
      final result = await online(() => checker().resend(stored));
      expect(result.status, PaymentStatus.accepted);
      expect(node.received, [stored.rawTx]);
      // once more, as if two devices retried
      expect((await online(() => checker().resend(stored))).status, PaymentStatus.accepted);
      expect(node.mempool, hasLength(1));
    });

    for (final (code, message) in [
      (-27, 'Transaction outputs already in utxo set'),
      (-26, 'txn-already-in-mempool'),
      (-26, 'txn-already-known'),
    ]) {
      test('"$message" counts as sent', () async {
        node
          ..broadcast = Broadcast.reject
          ..rejectCode = code
          ..rejectMessage = message;
        expect((await send())['success'], isTrue);
      });
    }

    test('a clear refusal is a failure and does not block the next payment', () async {
      node.broadcast = Broadcast.reject;
      final result = await send();
      expect(result['success'], isFalse);
      expect(result['statusUnknown'], isNull);
      expect(result['message'], 'The network refused this payment: min relay fee not met');
      node.broadcast = Broadcast.ok;
      expect((await send())['success'], isTrue);
    });

    test('rate limited before the node: a failure, not unknown', () async {
      node.override['sendrawtransaction'] = 429;
      final result = await send();
      expect(result['statusUnknown'], isNull);
      expect(await payments.forAddress(address), isEmpty);
    });

    for (final answer in ['{"result":null,"error":null}', '<html>', '[]', '{"result":"${'ab' * 32}"}']) {
      test('a broadcast answer that makes no sense is unknown: $answer', () async {
        node.override['sendrawtransaction'] = answer;
        expect((await send())['statusUnknown'], isTrue);
      });
    }

    test('already in a block, also without a transaction index', () async {
      node.broadcast = Broadcast.replyLost;
      node.override['getrawtransaction'] = 503;
      await send();
      node.override.clear();
      node.mine(node.mempool.keys);
      node.txIndex = false;
      expect(await check(), PaymentStatus.accepted);
    });
  });

  group('a payment that can never confirm', () {
    late PendingPayment lost;
    setUp(() async {
      node.broadcast = Broadcast.requestLost;
      await send();
      lost = (await payments.forAddress(address)).single;
    });

    test('is released only 6 blocks after its coin was spent elsewhere', () async {
      expect(await check(), PaymentStatus.unknown);
      node.coins.remove(lost.inputs.first); // another device spent it, confirmed
      expect(await check(), PaymentStatus.unknown);
      node.height += 5;
      expect(await check(), PaymentStatus.unknown);
      node.height += 1;
      expect(await check(), PaymentStatus.cannotConfirm);
      expect(await payments.forAddress(address), isEmpty);
      node.broadcast = Broadcast.ok;
      expect((await send())['success'], isTrue);
    });

    test('is not released when that block was undone', () async {
      final coin = node.coins.remove(lost.inputs.first)!;
      await check();
      node.coins[lost.inputs.first] = coin;
      node.height += 10;
      expect(await check(), PaymentStatus.unknown);
      node.coins.remove(lost.inputs.first);
      expect(await check(), PaymentStatus.unknown);
    });

    test('is never released while its coins are free, however long it takes', () async {
      node.height += 10000;
      expect(await check(), PaymentStatus.unknown);
    });

    test('is never released on the word of a node without a transaction index', () async {
      node.txIndex = false;
      node.coins.remove(lost.inputs.first);
      await check();
      node.height += 100;
      expect(await check(), PaymentStatus.unknown);
    });
  });

  group('balance', () {
    test('mining rewards are spendable from 201 confirmations', () async {
      node.coins.clear();
      node.addCoin('aa' * 32, 5.0, script, at: node.height - 199, coinbase: true); // 200 conf.
      node.addCoin('bb' * 32, 7.0, script, at: node.height - 200, coinbase: true); // 201 conf.
      final utxos = await coins();
      expect(service.calculateBalance(utxos), 7.0);
      expect(service.calculateImmatureBalance(utxos), 5.0);
      final sent = await send(6.0);
      expect(sent['success'], isTrue, reason: '$sent');
      expect(FakeNode.decode(node.received.single).inputs, ['${'bb' * 32}:0']);
    });

    test('only young rewards: a clear message', () async {
      node.coins.clear();
      node.addCoin('aa' * 32, 5.0, script, at: node.height, coinbase: true);
      expect((await send(1.0))['message'], contains('201 confirmations'));
    });

    for (final answer in <Object>[
      503,
      429,
      'offline',
      '<html>',
      '{"result":null,"error":{"code":-8,"message":"Scan already in progress"}}',
      '{"result":{"success":false,"height":1000,"unspents":[]},"error":null}',
      '{"result":{"success":true,"height":1000},"error":null}',
      '{"result":null,"error":null}',
    ]) {
      test('scan answer "$answer" is an error, never an empty wallet', () async {
        node.override['scantxoutset'] = answer;
        Object? error;
        try {
          await coins();
        } catch (e) {
          error = e;
        }
        expect(error, isNotNull);
        final text = friendlyError(error!);
        expect(text, isNot(matches(RegExp('HTTP|Exception|[0-9]{3}'))));
        if (answer == 503) expect(text, 'Server is busy, please try again in a moment.');
      });
    }

    test('without the mempool a coin just spent would look free: an error too', () async {
      node.override['getrawmempool'] = '{"result":null,"error":{"code":-1,"message":"x"}}';
      expect(coins(), throwsA(isA<RpcReplyException>()));
    });

    test('an empty wallet is still a real zero', () async {
      node.coins.clear();
      expect(service.calculateBalance(await coins()), 0.0);
    });
  });

  test('a damaged list does not block sending forever', () async {
    store.json = '{broken';
    expect((await send())['success'], isTrue);
  });
}
