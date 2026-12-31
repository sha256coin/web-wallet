import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:hex/hex.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pointycastle/digests/ripemd160.dart';

class Coin {
  final String script;
  final int sats;
  Coin(this.script, this.sats);
}

class ChainTx {
  final String txid;
  final List<String> inputs;
  final List<Coin> outputs;
  final bool coinbase;
  int? height;
  ChainTx(this.txid, this.inputs, this.outputs, {this.coinbase = false, this.height});
}

/// A chain that tells addresses apart, with a node and an explorer in front of
/// it. It refuses an input whose key does not belong to the coin's address.
class FakeChain {
  FakeChain(this.scriptOf);

  /// scriptPubKey (hex) of an address.
  final String Function(String address) scriptOf;

  int height = 1000;
  final Map<String, ChainTx> txs = {};
  bool nodeDown = false;
  bool explorerDown = false;
  bool explorerOld = false; // without the wallet history endpoint
  bool rejectNext = false;
  bool loseReplies = false;
  bool lookupDown = false; // nobody can tell what became of a payment

  /// Blocks that arrive between two scans.
  int blocksBetweenScans = 0;

  /// Blocks that arrive between two questions to the explorer.
  int blocksBetweenHistory = 0;

  final List<List<String>> scans = []; // addresses of every scan
  final List<Map<String, dynamic>> explorerRequests = [];
  final List<ChainTx> sent = [];
  int _n = 0;

  ChainTx fund(String address, double coins, {bool coinbase = false, bool confirmed = true, int? at}) {
    final id = sha256.convert(utf8.encode('fund ${_n++}')).toString();
    return txs[id] = ChainTx(id, [], [Coin(scriptOf(address), (coins * 1e8).round())],
        coinbase: coinbase, height: confirmed ? at ?? height - 5 : null);
  }

  /// Somebody else's payment, or one of another device with the same seed.
  ChainTx spend(ChainTx from, String to, {bool confirmed = true}) {
    final id = sha256.convert(utf8.encode('spend ${_n++}')).toString();
    return txs[id] = ChainTx(id, ['${from.txid}:0'], [Coin(scriptOf(to), from.outputs[0].sats - 1000)],
        height: confirmed ? height : null);
  }

  void mine() {
    height++;
    for (final t in txs.values) {
      t.height ??= height;
    }
  }

  Coin? _output(String outpoint) {
    final at = outpoint.lastIndexOf(':');
    return txs[outpoint.substring(0, at)]?.outputs[int.parse(outpoint.substring(at + 1))];
  }

  bool _isSpent(String outpoint, {required bool mempool}) => txs.values
      .any((t) => (mempool || t.height != null) && t.inputs.contains(outpoint));

  /// What is on [address], confirmed or not.
  int satsOn(String address) {
    final script = scriptOf(address);
    var sum = 0;
    for (final t in txs.values) {
      for (var i = 0; i < t.outputs.length; i++) {
        if (t.outputs[i].script == script && !_isSpent('${t.txid}:$i', mempool: true)) {
          sum += t.outputs[i].sats;
        }
      }
    }
    return sum;
  }

  http.Client get client => MockClient((req) async {
        if (req.url.path.endsWith('/api/wallet/history')) return _history(req);
        if (!req.url.path.endsWith('/rpc')) return http.Response('not found', 404);
        if (nodeDown) throw http.ClientException('no connection');
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        return _rpc(body['method'] as String, body['params'] as List);
      });

  http.Response _ok(Object? result) =>
      http.Response(jsonEncode({'result': result, 'error': null, 'id': 1}), 200);
  http.Response _error(int code, String message) => http.Response(
      jsonEncode({'result': null, 'error': {'code': code, 'message': message}, 'id': 1}), 200);

  http.Response _rpc(String method, List params) {
    switch (method) {
      case 'scantxoutset':
        final wanted = [
          for (final d in params[1] as List)
            RegExp(r'^addr\((.+)\)$').firstMatch((d as Map)['desc'] as String)![1]!,
        ];
        if (wanted.length > 500) return http.Response('{"error":"too many addresses"}', 400);
        scans.add(wanted);
        final scripts = {for (final a in wanted) scriptOf(a)};
        final reply = _ok({
          'success': true,
          'height': height,
          'bestblock': 'block $height',
          'unspents': [
            for (final t in txs.values)
              for (var i = 0; i < t.outputs.length; i++)
                if (t.height != null &&
                    scripts.contains(t.outputs[i].script) &&
                    !_isSpent('${t.txid}:$i', mempool: false))
                  {
                    'txid': t.txid,
                    'vout': i,
                    'scriptPubKey': t.outputs[i].script,
                    'amount': t.outputs[i].sats / 1e8,
                    'coinbase': t.coinbase,
                    'height': t.height,
                  },
          ],
        });
        if (blocksBetweenScans > 0) {
          blocksBetweenScans--;
          height++;
        }
        return reply;
      case 'getblockcount':
        return _ok(height);
      case 'getrawmempool':
        return _ok([for (final t in txs.values) if (t.height == null) t.txid]);
      case 'getrawtransaction':
        // The mempool is read this way too; only the lookup of payments fails.
        if (lookupDown && sent.any((t) => t.txid == params[0])) return http.Response('{}', 503);
        final t = txs[params[0]];
        if (t == null) return _error(-5, 'No such mempool or blockchain transaction');
        return _ok({
          'txid': t.txid,
          if (t.height != null) 'confirmations': height - t.height! + 1,
          'vin': [
            for (final i in t.inputs)
              {'txid': i.split(':')[0], 'vout': int.parse(i.split(':')[1])},
          ],
          'vout': [
            for (var i = 0; i < t.outputs.length; i++)
              {
                'n': i,
                'value': t.outputs[i].sats / 1e8,
                'scriptPubKey': {'hex': t.outputs[i].script, 'address': addressOf(t.outputs[i].script)},
              },
          ],
        });
      case 'gettxout':
        if (lookupDown) return http.Response('{}', 503);
        final c = _output('${params[0]}:${params[1]}');
        return _ok(c == null || _isSpent('${params[0]}:${params[1]}', mempool: false)
            ? null
            : {'value': c.sats / 1e8, 'confirmations': 1, 'scriptPubKey': {'hex': c.script}});
      case 'getnetworkinfo':
        return _ok({'version': 310000, 'relayfee': 0.00001, 'incrementalfee': 0.00001});
      case 'getblockchaininfo':
        return _ok({'blocks': height});
      case 'getmempoolinfo':
        return _ok({'mempoolminfee': 0.00001, 'incrementalrelayfee': 0.00001});
      case 'sendrawtransaction':
        if (rejectNext) {
          rejectNext = false;
          return _error(-26, 'min relay fee not met');
        }
        final problem = _accept(params[0] as String);
        if (problem != null) return _error(-26, problem);
        if (loseReplies) throw http.ClientException('connection reset');
        return _ok(sent.last.txid);
      default:
        return _ok(null);
    }
  }

  /// Address of a script, for every address this chain was asked about.
  final Map<String, String> known = {};
  String? addressOf(String script) => known[script];

  String? _accept(String raw) {
    final (:tx, :keys) = _decode(raw);
    var sum = 0;
    for (var i = 0; i < tx.inputs.length; i++) {
      final coin = _output(tx.inputs[i]);
      if (coin == null || _isSpent(tx.inputs[i], mempool: false)) return 'missing inputs';
      final hash = RIPEMD160Digest().process(Uint8List.fromList(sha256.convert(keys[i]).bytes));
      if (coin.script != '0014${HEX.encode(hash)}') return 'Witness program hash mismatch';
      sum += coin.sats;
    }
    final out = tx.outputs.fold(0, (s, c) => s + c.sats);
    if (sum - out < tx.inputs.length * 68) return 'min relay fee not met';
    // A cancel takes the place of the payment that spends the same coins.
    txs.removeWhere((_, t) => t.height == null && t.inputs.any(tx.inputs.contains));
    txs[tx.txid] = tx;
    sent.add(tx);
    return null;
  }

  http.Response _history(http.Request req) {
    if (explorerDown) throw http.ClientException('no connection');
    if (explorerOld) return http.Response('not found', 404);
    final body = jsonDecode(req.body) as Map<String, dynamic>;
    explorerRequests.add(body);
    final addresses = (body['addresses'] as List).cast<String>();
    if (addresses.length > 2000) return http.Response('{"error":"too many"}', 400);
    final scripts = {for (final a in addresses) scriptOf(a): a};
    final confirmed = txs.values.where((t) => t.height != null).toList()
      ..sort((a, b) =>
          b.height != a.height ? b.height!.compareTo(a.height!) : a.txid.compareTo(b.txid));
    final used = <String>{}, spent = <String>{};
    final list = <Map<String, dynamic>>[];
    for (final t in confirmed) {
      final ins = [for (final i in t.inputs) _output(i)!];
      int own(List<Coin> l) =>
          l.where((c) => scripts.containsKey(c.script)).fold(0, (s, c) => s + c.sats);
      used.addAll([for (final c in t.outputs) if (scripts[c.script] != null) scripts[c.script]!]);
      spent.addAll([for (final c in ins) if (scripts[c.script] != null) scripts[c.script]!]);
      if (own(ins) == 0 && own(t.outputs) == 0) continue;
      list.add({
        'txid': t.txid,
        'height': t.height,
        'confirmations': height - t.height! + 1,
        'timestamp': 1796000000 + t.height!,
        'coinbase': t.coinbase,
        'received': own(t.outputs),
        'sent': own(ins),
        'fee': ins.isEmpty
            ? null
            : ins.fold(0, (s, c) => s + c.sats) - t.outputs.fold(0, (s, c) => s + c.sats),
        'internal': ins.isNotEmpty &&
            [...ins, ...t.outputs].every((c) => scripts.containsKey(c.script)),
      });
    }
    final tip = height;
    if (blocksBetweenHistory > 0) {
      blocksBetweenHistory--;
      height++;
    }
    return http.Response(
        jsonEncode({
          'total': list.length,
          'height': tip,
          'used': used.toList(),
          'spent': spent.toList(),
          'transactions': list.skip(body['offset'] as int).take(body['limit'] as int).toList(),
        }),
        200);
  }

  /// Reads a signed SegWit payment, independently of the wallet's own code.
  static ({ChainTx tx, List<List<int>> keys}) _decode(String raw) {
    final b = HEX.decode(raw);
    var p = 6;
    int varInt() {
      final v = b[p++];
      if (v < 0xfd) return v;
      p += 2;
      return b[p - 2] | (b[p - 1] << 8);
    }

    final inputs = <String>[];
    for (var n = varInt(); n > 0; n--) {
      inputs.add('${HEX.encode(b.sublist(p, p + 32).reversed.toList())}:${b[p + 32] | (b[p + 33] << 8)}');
      p += 41;
    }
    final outputs = <Coin>[];
    for (var n = varInt(); n > 0; n--) {
      var sats = 0;
      for (var i = 7; i >= 0; i--) {
        sats = sats * 256 + b[p + i];
      }
      p += 8;
      final len = varInt();
      outputs.add(Coin(HEX.encode(b.sublist(p, p + len)), sats));
      p += len;
    }
    final stripped = [...b.sublist(0, 4), ...b.sublist(6, p), ...b.sublist(b.length - 4)];
    final keys = <List<int>>[];
    for (var i = 0; i < inputs.length; i++) {
      varInt(); // two items: signature and key
      final signature = varInt();
      p += signature;
      final len = varInt();
      keys.add(b.sublist(p, p + len));
      p += len;
    }
    final hash = sha256.convert(sha256.convert(stripped).bytes).bytes;
    return (tx: ChainTx(HEX.encode(hash.reversed.toList()), inputs, outputs), keys: keys);
  }
}
