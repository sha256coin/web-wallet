@TestOn('browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:hex/hex.dart';
import 'package:http/http.dart' as http;
import 'package:web/web.dart' as web;

import 'package:s256_web_wallet/models/transaction_model.dart';
import 'package:s256_web_wallet/providers/wallet_provider.dart';
import 'package:s256_web_wallet/services/hd_addresses.dart';
import 'package:s256_web_wallet/services/s256_signer.dart';
import 'package:s256_web_wallet/services/wallet_service.dart';

import '../helpers/fake_chain.dart';

const seed = 'abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about';

// Several addresses as the web wallet's screens see them, with the browser's
// real storage. A new provider stands for a reloaded tab.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final service = WalletService();
  final keys = HdKeys.fromMnemonic(seed);
  String receive(int i) => keys.at(Chain.receive, i).address;
  String change(int i) => keys.at(Chain.change, i).address;
  final main = keys.at(Chain.receive, 0);
  final other = service.generateNewWallet()['address']!;
  late FakeChain chain;
  final open = <WalletProvider>[];

  setUp(() {
    web.window.localStorage.clear();
    chain = FakeChain((a) => HEX.encode(S256Signer.scriptFromAddress(a)));
    for (var i = 0; i < 10; i++) {
      chain.known[keys.at(Chain.receive, i).script] = receive(i);
      chain.known[keys.at(Chain.change, i).script] = change(i);
    }
    chain.known[HEX.encode(S256Signer.scriptFromAddress(other))] = other;
  });
  tearDown(() {
    for (final p in open) {
      p.logout();
    }
    open.clear();
    web.window.localStorage.clear();
  });

  Future<T> online<T>(Future<T> Function() body) => http.runWithClient(body, () => chain.client);
  Future<WalletProvider> openTab() async {
    final p = WalletProvider();
    open.add(p);
    expect(await online(() => p.loadSeedWallet(seed)), isTrue, reason: p.message);
    return p;
  }

  test('send: change to a new address, next receive address, one history', () async {
    chain.fund(main.address, 5);
    chain.fund(change(0), 1);
    final p = await openTab();
    expect(p.wallet!.balance, 6);
    expect(p.receiveAddress, receive(0));
    final r = await online(() => p.sendTransaction(other, 2, manualFeeRateCoinPerKb: 0.00001));
    expect(r['success'], isTrue, reason: '$r');
    expect([for (final c in chain.sent.single.outputs) chain.addressOf(c.script)], [other, change(1)]);
    expect(p.receiveAddress, receive(1));
    chain.mine();
    final moved = await online(() => p.sendTransaction(receive(1), 1, manualFeeRateCoinPerKb: 0.00001));
    expect(moved['success'], isTrue, reason: '$moved');
    chain.mine();
    await online(p.refreshBalance);
    await online(p.fetchTransactions);
    expect(p.wallet!.balance, closeTo(4, 0.0001));
    expect(p.transactions.map((t) => t.direction), [
      TxDirection.selfTransfer, TxDirection.sent, TxDirection.received, TxDirection.received]);
    expect(p.transactions[0].amount, lessThan(0.00001));
    expect(p.transactions[1].amount, closeTo(2, 0.0001));
    expect(p.transactions[1].backToWallet, closeTo(3, 0.0001));

    // a new tab with the explorer down still knows the address
    chain.explorerDown = true;
    final again = await openTab();
    await online(again.fetchTransactions);
    expect(again.receiveAddress, receive(1));
    expect(again.wallet!.balance, closeTo(4, 0.0001));
    expect(again.historyUnavailable, isTrue);
    expect(web.window.localStorage.getItem('s256_used_addresses_v1'), isNot(contains('s21')));
  });

  test('a private key wallet keeps its one address', () async {
    chain.fund(main.address, 5);
    chain.fund(change(0), 1);
    final p = WalletProvider();
    open.add(p);
    await online(() => p.loadWifWallet(keys.wifOf(main)));
    expect(p.wallet!.balance, 5);
    await online(() => p.sendTransaction(other, 2, manualFeeRateCoinPerKb: 0.00001));
    expect(chain.addressOf(chain.sent.single.outputs.last.script), main.address);
    expect(p.receiveAddress, main.address);
    expect(chain.scans.every((s) => s.length == 1), isTrue);
    expect(chain.explorerRequests, isEmpty);

    // the same key's seed phrase, opened after it, brings the others
    await online(() => p.loadSeedWallet(seed));
    expect(p.isOwnAddress(change(0)), isTrue);
  });

  test('restored while the explorer is down: marked until it answers', () async {
    chain.fund(main.address, 1);
    chain.explorerDown = true;
    final p = await openTab();
    expect(p.wallet!.balance, 1);
    expect(p.balanceIncomplete, isTrue);
    expect(p.historyUnavailable || p.isLoadingTxs, isTrue);
    chain.explorerDown = false;
    await online(p.refreshBalance);
    expect(p.balanceIncomplete, isFalse);
    expect([for (final e in await p.ownAddresses!.overview()) (e.own.address, e.sats)],
        [(main.address, 100000000)]);
    expect(p.olderNotShown, isFalse);
  });

  test('coin control: the note about coins that stay behind', () async {
    chain.fund(main.address, 1);
    chain.fund(main.address, 2);
    final p = await openTab();
    await online(p.fetchUtxosForCoinControl);
    final c = p.availableUtxos.first;
    p.toggleUtxo('${c['txid']}:${c['vout']}');
    expect(p.addressesLeftBehindCount, 1);
    p.selectAllUtxos();
    expect(p.addressesLeftBehindCount, 0);
  });
}
