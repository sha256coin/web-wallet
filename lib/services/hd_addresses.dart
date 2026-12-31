import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:bech32/bech32.dart';
import 'package:bip32/bip32.dart' as bip32;
import 'package:bip39/bip39.dart' as bip39;
import 'package:crypto/crypto.dart';
import 'package:hex/hex.dart';
import 'package:http/http.dart' as http;
import 'package:pointycastle/digests/ripemd160.dart';

import 'fast_derive.dart';
import 'pending_payment.dart';
import 's256_signer.dart';

// The addresses of a seed phrase wallet: m/44'/0'/0'/0/n to receive and
// m/44'/0'/0'/1/n for change. This file is the same in the Android and the web
// wallet, so that one seed phrase gives the same addresses in both.

/// Off: the wallet shows and uses only its first address again. Coins on the
/// other addresses are still found and spent.
const bool useNewAddresses = bool.fromEnvironment('NEW_ADDRESSES', defaultValue: true);

enum Chain { receive, change }

class OwnAddress {
  final Chain chain;
  final int index;
  final String address;

  /// scriptPubKey as hex.
  final String script;
  const OwnAddress(this.chain, this.index, this.address, this.script);
}

(String, Uint8List)? _seedForLater;

/// The seed of a phrase takes long in a browser. Opening a wallet needs it
/// twice, so the first result waits for the second use, and only for that.
Uint8List seedOf(String mnemonic, {bool keepForNextUse = false}) {
  final kept = _seedForLater;
  _seedForLater = null;
  final seed = kept != null && kept.$1 == mnemonic ? kept.$2 : bip39.mnemonicToSeed(mnemonic);
  if (keepForNextUse) _seedForLater = (mnemonic, seed);
  return seed;
}

/// Derives the addresses of one seed phrase.
class HdKeys {
  final Map<Chain, bip32.BIP32> _parents;
  late final Map<Chain, FastDerive> _fast = {
    for (final p in _parents.entries) p.key: FastDerive(p.value.publicKey, p.value.chainCode),
  };
  final Map<Chain, List<OwnAddress>> _known = {for (final c in Chain.values) c: []};
  final Map<String, OwnAddress> _byScript = {};
  final Map<String, String> _wifs = {};

  HdKeys._(this._parents);

  factory HdKeys.fromMnemonic(String mnemonic) {
    final account = bip32.BIP32.fromSeed(seedOf(mnemonic)).derivePath("m/44'/0'/0'");
    return HdKeys._({Chain.receive: account.derive(0), Chain.change: account.derive(1)});
  }

  OwnAddress at(Chain chain, int index) {
    final list = _known[chain]!;
    while (list.length <= index) {
      final own = _fromKey(chain, list.length, _fast[chain]!.child(list.length));
      list.add(own);
      _byScript[own.script] = own;
    }
    return list[index];
  }

  /// Derives the first [count] addresses. Every one takes a few milliseconds,
  /// so the screen gets a turn in between.
  Future<void> prepare(Chain chain, int count) async {
    final pause = Stopwatch()..start();
    for (var i = _known[chain]!.length; i < count; i++) {
      at(chain, i);
      if (pause.elapsedMilliseconds > 12) {
        await Future<void>.delayed(Duration.zero);
        pause.reset();
      }
    }
  }

  /// The address with this scriptPubKey, among those derived so far.
  OwnAddress? ofScript(String script) => _byScript[script.toLowerCase()];

  /// The private key of [own], derived again by the bip32 package. Throws when
  /// it does not belong to the address: coins sent there would be lost.
  String wifOf(OwnAddress own) => _wifs[own.script] ??= () {
        final node = _parents[own.chain]!.derive(own.index);
        final again = _fromKey(own.chain, own.index, node.publicKey);
        if (again.script != own.script || again.address != own.address) {
          throw StateError('This address could not be verified. Nothing was sent.');
        }
        return _wif(node.privateKey!);
      }();

  static OwnAddress _fromKey(Chain chain, int index, List<int> publicKey) {
    final hash = RIPEMD160Digest().process(Uint8List.fromList(sha256.convert(publicKey).bytes));
    final address = const Bech32Codec().encode(Bech32(S256Signer.addressPrefix, [0, ..._fiveBits(hash)]));
    return OwnAddress(chain, index, address, HEX.encode([0x00, 0x14, ...hash]));
  }

  static List<int> _fiveBits(List<int> bytes) {
    final out = <int>[];
    var acc = 0, bits = 0;
    for (final b in bytes) {
      acc = ((acc << 8) | b) & 0xfff;
      bits += 8;
      while (bits >= 5) {
        bits -= 5;
        out.add((acc >> bits) & 31);
      }
    }
    return out; // 20 bytes are exactly 32 groups
  }

  static String _wif(List<int> key) {
    final body = [S256Signer.networkPrefix, ...key, 0x01];
    final check = sha256.convert(sha256.convert(body).bytes).bytes.sublist(0, 4);
    return S256Signer.base58.encode(Uint8List.fromList([...body, ...check]));
  }
}

/// Where the wallet remembers which addresses it has used. Holds numbers only:
/// no keys and no addresses.
abstract class AddressMemory {
  Future<String?> read();
  Future<void> write(String json);
}

class HistoryUnavailable implements Exception {
  const HistoryUnavailable();
}

/// One transaction of the wallet, over all its addresses together.
class HistoryEntry {
  final String txid;
  final int timestamp;
  final int confirmations;

  /// What the wallet gained (above 0) or paid, fee included.
  final int netSats;

  /// Nothing left the wallet but the fee.
  final bool moved;

  /// The part of a payment that came back as change.
  final int backSats;
  const HistoryEntry(
      this.txid, this.timestamp, this.confirmations, this.netSats, this.moved, this.backSats);
}

/// Knows which addresses of the wallet were used, and picks the next ones.
class WalletAddresses {
  /// Unused addresses in a row after which nothing more is expected.
  static const int gap = 20;

  /// Searched per chain while the history could never be read: coins can then
  /// lie behind a longer row of emptied addresses.
  static const int blindGap = 100;

  /// As many addresses as the explorer takes in one request.
  static const int historyLimit = 2000;

  /// As many transactions as it answers with.
  static const int _pageLimit = 100;
  static const int _maxIndex = 20000;

  final HdKeys _keys;
  final AddressMemory _memory;
  final String _explorerUrl;
  final bool _useNew;

  // Only ever grow: what was used once is never used as new again.
  final Map<Chain, int> _lastUsed = {Chain.receive: -1, Chain.change: -1};
  final Set<int> _spent = {}; // receive addresses that ever paid
  int _shown = 0;
  bool _historyRead = false;
  Map<String, int>? _coins; // address -> satoshis

  /// The last search for coins ran without knowing how far the wallet went.
  bool balanceIncomplete = false;

  /// Whether the last look at the history worked.
  bool historyAvailable = false;

  WalletAddresses._(this._keys, this._memory, this._explorerUrl, this._useNew);

  /// Null for a wallet that has just its one address: a private key wallet, or
  /// one whose stored address is not the first one of its seed phrase.
  static Future<WalletAddresses?> open({
    required String? mnemonic,
    required String mainAddress,
    required AddressMemory memory,
    required String explorerUrl,
    bool useNew = useNewAddresses,
  }) async {
    if (mnemonic == null || !bip39.validateMnemonic(mnemonic)) return null;
    final HdKeys keys;
    try {
      keys = HdKeys.fromMnemonic(mnemonic);
      if (keys.at(Chain.receive, 0).address != mainAddress) return null;
      keys.wifOf(keys.at(Chain.receive, 0));
    } catch (_) {
      return null;
    }
    final own = WalletAddresses._(keys, memory, explorerUrl, useNew);
    await own._load();
    return own;
  }

  OwnAddress get main => _keys.at(Chain.receive, 0);

  /// The address to show for receiving: the first one that never paid.
  String get receiveAddress {
    if (!_useNew) return main.address;
    final own = _keys.at(Chain.receive, _shown);
    _keys.wifOf(own); // checked before anybody pays to it
    return own.address;
  }

  /// Off: the wallet stays on its first address (build switch).
  bool get usesNewAddresses => _useNew;

  String wifOf(OwnAddress own) => _keys.wifOf(own);

  OwnAddress? ofScript(String script) => _keys.ofScript(script);

  OwnAddress? ofAddress(String address) {
    try {
      return _keys.ofScript(HEX.encode(S256Signer.scriptFromAddress(address)));
    } catch (_) {
      return null;
    }
  }

  /// Every address coins may be on.
  Future<List<OwnAddress>> searched() => _first(_historyRead ? gap : blindGap);

  Future<List<OwnAddress>> _first(int unused) async {
    final list = <OwnAddress>[];
    for (final chain in Chain.values) {
      final count = _lastUsed[chain]! + 1 + unused;
      await _keys.prepare(chain, count);
      list.addAll([for (var i = 0; i < count; i++) _keys.at(chain, i)]);
    }
    return list;
  }

  /// A search over [searched] is done.
  void noteSearch() => balanceIncomplete = !_historyRead;

  /// The coins found last, each with the 'address' it is on.
  void noteCoins(Iterable<Map<String, dynamic>> coins) {
    final sums = <String, int>{};
    for (final c in coins) {
      if (c['address'] case final String a) {
        sums[a] = (sums[a] ?? 0) + ((c['amount'] as num) * 1e8).round();
      }
    }
    _coins = sums;
  }

  /// The addresses of the wallet so far, for the user: the one to give out
  /// first, then the older ones, then those for change. [sats] is null while
  /// the balance is not known.
  Future<List<({OwnAddress own, int? sats})>> overview() async {
    final receive = max(_lastUsed[Chain.receive]!, _useNew ? _shown : 0);
    final change = _lastUsed[Chain.change]!;
    await _keys.prepare(Chain.receive, receive + 1);
    await _keys.prepare(Chain.change, change + 1);
    final shown = _keys.at(Chain.receive, _useNew ? _shown : 0);
    final coins = _coins;
    return [
      for (final own in [
        shown,
        for (var i = receive; i >= 0; i--)
          if (i != shown.index) _keys.at(Chain.receive, i),
        for (var i = change; i >= 0; i--) _keys.at(Chain.change, i),
      ])
        (own: own, sats: coins == null ? null : coins[own.address] ?? 0),
    ];
  }

  /// Coins arrived here once.
  void noteUsed(Iterable<OwnAddress> list) {
    for (final a in list) {
      if (a.index > _lastUsed[a.chain]!) _lastUsed[a.chain] = a.index;
    }
  }

  /// A payment from here may have reached the network.
  void noteSpent(Iterable<OwnAddress> list) {
    noteUsed(list);
    _spent.addAll([for (final a in list) if (a.chain == Chain.receive) a.index]);
  }

  /// Picks the address to show and remembers what is known now.
  Future<void> settle() async {
    if (historyAvailable) {
      var next = 0;
      while (_spent.contains(next)) {
        next++;
      }
      _shown = next;
    }
    await _save();
  }

  /// Payments of this wallet that are still on the list of the device: they may
  /// have reached the network, whatever became of the answer.
  Future<void> notePayments(Iterable<PendingPayment> payments) async {
    if (payments.isEmpty) return;
    await searched();
    for (final p in payments) {
      noteSpent([for (final a in p.inputAddresses) ofAddress(a)].nonNulls);
      noteUsed([ofAddress(p.changeAddress)].nonNulls);
    }
    await settle();
  }

  /// Where change goes: the next unused change address, or the main address
  /// when the history cannot tell which one that is. Throws when deriving it
  /// again gives something else.
  OwnAddress changeTarget() {
    final target =
        _useNew && historyAvailable ? _keys.at(Chain.change, _lastUsed[Chain.change]! + 1) : main;
    _keys.wifOf(target);
    return target;
  }

  // ---------- History (explorer) ----------

  /// Asks which addresses were used, until [gap] unused ones follow. Never
  /// throws: [historyAvailable] tells whether it worked.
  Future<void> refreshHistory() async {
    try {
      final asked = <String>{};
      while (true) {
        final open = [
          for (final a in await _first(gap))
            if (asked.add(a.address)) a,
        ];
        if (open.isEmpty) break;
        for (var i = 0; i < open.length; i += historyLimit) {
          await _ask(open.sublist(i, min(i + historyLimit, open.length)), 0, 1);
        }
      }
      _historyRead = true;
      historyAvailable = true;
    } catch (_) {
      historyAvailable = false;
    }
  }

  /// A page of the history of all addresses together, newest first. [older]:
  /// there are more payments than the explorer can put into one list.
  Future<({List<HistoryEntry> entries, int total, bool older})> history(
      {required int offset, required int limit}) async {
    if (!_historyRead) await refreshHistory();
    if (!_historyRead) throw const HistoryUnavailable();
    try {
      final list = await _first(gap);
      if (list.length > historyLimit) return await _newest(list, offset, limit);
      final reply = await _ask(list, offset, limit);
      return (
        total: reply['total'] as int,
        entries: [
          for (final t in _transactions(reply))
            _entry(t, t['received'] as int, t['sent'] as int, moved: t['internal'] as bool),
        ],
        older: false,
      );
    } catch (_) {
      throw const HistoryUnavailable();
    }
  }

  static List<Map<String, dynamic>> _transactions(Map<String, dynamic> reply) =>
      (reply['transactions'] as List).cast<Map<String, dynamic>>();

  static HistoryEntry _entry(Map<String, dynamic> t, int received, int sent, {required bool moved}) =>
      HistoryEntry(t['txid'] as String, t['timestamp'] as int, t['confirmations'] as int,
          received - sent, moved, sent != 0 && !moved ? received : 0);

  /// The history of more addresses than fit into one request. Each request
  /// tells what one part of the addresses received and paid; a payment can
  /// touch several parts, so their amounts are added up. Only payments that
  /// every part has reported are listed: one with a part missing would show a
  /// wrong amount.
  Future<({List<HistoryEntry> entries, int total, bool older})> _newest(
      List<OwnAddress> list, int offset, int limit) async {
    for (var attempt = 0; attempt < 3; attempt++) {
      final replies = [
        for (var i = 0; i < list.length; i += historyLimit)
          await _ask(list.sublist(i, min(i + historyLimit, list.length)), 0, _pageLimit),
      ];
      // A block in between: the parts do not fit together.
      if ({for (final r in replies) r['height']}.length != 1) continue;
      var complete = -1; // above this height every part told everything
      final parts = <String, List<Map<String, dynamic>>>{};
      for (final reply in replies) {
        final page = _transactions(reply);
        if (page.length < (reply['total'] as int)) {
          complete = max(complete, page.last['height'] as int);
        }
        for (final t in page) {
          (parts[t['txid'] as String] ??= []).add(t);
        }
      }
      final all = [
        for (final p in parts.values)
          if ((p.first['height'] as int) > complete) p,
      ]..sort((a, b) {
          final byHeight = (b.first['height'] as int).compareTo(a.first['height'] as int);
          return byHeight != 0
              ? byHeight
              : (a.first['txid'] as String).compareTo(b.first['txid'] as String);
        });
      return (
        total: all.length,
        entries: [for (final p in all.skip(offset).take(limit)) _added(p)],
        older: complete >= 0,
      );
    }
    throw const HistoryUnavailable();
  }

  static HistoryEntry _added(List<Map<String, dynamic>> parts) {
    int sum(String key) => parts.fold(0, (s, t) => s + (t[key] as int));
    final received = sum('received'), sent = sum('sent');
    // What did not come back is exactly the fee: nothing went to others.
    final fee = parts.first['fee'];
    return _entry(parts.first, received, sent, moved: sent > 0 && sent - received == fee);
  }

  /// Sends plain addresses, never anything they could be derived from.
  Future<Map<String, dynamic>> _ask(List<OwnAddress> list, int offset, int limit) async {
    final response = await http
        .post(
          Uri.parse('$_explorerUrl/api/wallet/history'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'addresses': [for (final a in list) a.address],
            'offset': offset,
            'limit': limit,
          }),
        )
        .timeout(const Duration(seconds: 15));
    if (response.statusCode != 200) throw const HistoryUnavailable();
    final reply = jsonDecode(response.body) as Map<String, dynamic>;
    final asked = {for (final a in list) a.address: a};
    List<OwnAddress> known(String key) =>
        [for (final a in reply[key] as List) if (asked.containsKey(a)) asked[a]!];
    final used = known('used'), spent = known('spent');
    if (used.any((a) => a.index > _maxIndex)) throw const HistoryUnavailable();
    noteUsed(used);
    noteSpent(spent);
    return reply;
  }

  // ---------- Memory ----------

  // Not the address itself: on a shared computer the entry stays behind.
  late final String _id =
      sha256.convert(utf8.encode('s256-addresses:${main.address}')).toString().substring(0, 16);

  Future<Map<String, dynamic>> _all() async {
    try {
      return jsonDecode(await _memory.read() ?? '{}') as Map<String, dynamic>;
    } catch (_) {
      return {}; // damaged: everything in it can be found again
    }
  }

  Future<void> _load() async {
    try {
      final saved = (await _all())[_id];
      if (saved is! Map) return;
      final receive = saved['receive'] as int, change = saved['change'] as int;
      final shown = saved['shown'] as int;
      final spent = (saved['spent'] as List).cast<int>().toSet();
      if (receive > _maxIndex || change > _maxIndex || shown < 0 || shown > receive + 1) return;
      _lastUsed[Chain.receive] = receive;
      _lastUsed[Chain.change] = change;
      _spent.addAll(spent);
      _shown = shown;
      _historyRead = saved['read'] == true;
    } catch (_) {}
  }

  Future<void> _save() async {
    try {
      final all = await _all();
      final mine = {
        'receive': _lastUsed[Chain.receive],
        'change': _lastUsed[Chain.change],
        'spent': _spent.toList()..sort(),
        'shown': _shown,
        'read': _historyRead,
      };
      if (jsonEncode(all[_id]) == jsonEncode(mine)) return;
      all[_id] = mine;
      await _memory.write(jsonEncode(all));
    } catch (_) {
      // Found again from the history next time.
    }
  }
}
