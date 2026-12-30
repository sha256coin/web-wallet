import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:hex/hex.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// What the node does with a broadcast.
enum Broadcast {
  ok,

  /// Accepts the payment, but the answer never arrives.
  replyLost,

  /// The request itself never arrives.
  requestLost,

  /// Accepts it, but the proxy in between answers 504.
  gatewayTimeout,
  reject,
}

/// A small S256 node behind HTTP: enough to follow a payment from broadcast to
/// block, with a mempool, a transaction index and spent coins.
class FakeNode {
  int height = 1000;
  final Map<String, Map<String, dynamic>> coins = {}; // "txid:vout" -> scan entry
  final Map<String, List<String>> mempool = {}; // txid -> inputs
  final Map<String, int> confirmed = {}; // txid -> block height
  final Map<String, Map<String, Map<String, dynamic>>> _spent = {}; // txid -> its coins
  final Map<String, int> fees = {}; // txid -> sats
  bool txIndex = true;

  Broadcast broadcast = Broadcast.ok;
  String rejectMessage = 'min relay fee not met';
  int rejectCode = -26;

  /// Answers for a method, instead of the normal one: an HTTP status or a body.
  final Map<String, Object> override = {};
  final Map<String, int> calls = {};
  final List<String> received = []; // raw payments that reached the node

  void addCoin(String txid, double amount, String script, {int? at, bool coinbase = false}) {
    coins['$txid:0'] = {
      'txid': txid,
      'vout': 0,
      'scriptPubKey': script,
      'amount': amount,
      'coinbase': coinbase,
      'height': at ?? height - 10,
    };
  }

  /// A block with these payments.
  void mine(Iterable<String> txids) {
    height++;
    for (final id in txids.toList()) {
      for (final input in mempool.remove(id) ?? const <String>[]) {
        final coin = coins.remove(input);
        if (coin != null) (_spent[id] ??= {})[input] = coin;
      }
      confirmed[id] = height;
    }
  }

  /// A chain reorganisation drops the last [blocks] blocks. Their payments are
  /// not in the new chain, and not in the mempool either.
  void reorg(int blocks) {
    height -= blocks;
    for (final id in [...confirmed.keys]) {
      if (confirmed[id]! <= height) continue;
      confirmed.remove(id);
      coins.addAll(_spent.remove(id) ?? {});
    }
  }

  int _depth(String id) => confirmed.containsKey(id) ? height - confirmed[id]! + 1 : 0;

  http.Client get client => MockClient(_handle);

  Future<http.Response> _handle(http.Request req) async {
    if (!req.url.path.endsWith('/rpc')) return http.Response('not found', 404);
    final body = jsonDecode(req.body) as Map<String, dynamic>;
    final method = body['method'] as String;
    final params = body['params'] as List<dynamic>;
    calls[method] = (calls[method] ?? 0) + 1;

    switch (override[method] ?? override['*']) {
      case final int status:
        return http.Response('{"error":"The server is busy"}', status);
      case final String text:
        if (text == 'offline') throw http.ClientException('no connection');
        return http.Response(text, 200);
    }
    if (method == 'sendrawtransaction') return _send(params[0] as String);
    return _reply(method, params);
  }

  http.Response _ok(Object? result) =>
      http.Response(jsonEncode({'result': result, 'error': null, 'id': 1}), 200);
  http.Response _error(int code, String message) => http.Response(
      jsonEncode({'result': null, 'error': {'code': code, 'message': message}, 'id': 1}), 200);

  http.Response _reply(String method, List<dynamic> params) {
    switch (method) {
      case 'scantxoutset':
        return _ok({'success': true, 'height': height, 'unspents': coins.values.toList()});
      case 'getblockcount':
        return _ok(height);
      case 'getrawmempool':
        return _ok(mempool.keys.toList());
      case 'getrawtransaction':
        final id = params[0] as String;
        if (mempool.containsKey(id) || (txIndex && confirmed.containsKey(id))) {
          return _ok({
            'txid': id,
            if (confirmed.containsKey(id)) 'confirmations': _depth(id),
            'vin': [
              for (final i in mempool[id] ?? const <String>[])
                {'txid': i.split(':')[0], 'vout': int.parse(i.split(':')[1])},
            ],
            'vout': <Object>[],
          });
        }
        return _error(-5, txIndex
            ? 'No such mempool or blockchain transaction. Use gettransaction for wallet transactions.'
            : 'No such mempool transaction. Use -txindex or provide a block hash to enable blockchain transaction queries.');
      case 'gettxout':
        final id = params[0] as String;
        if (params[2] == true && params[1] == 0 && (mempool.containsKey(id) || confirmed.containsKey(id))) {
          return _ok({'value': 1.0, 'confirmations': _depth(id)});
        }
        final coin = coins['$id:${params[1]}'];
        return _ok(coin == null ? null : {'value': coin['amount'], 'scriptPubKey': {'hex': coin['scriptPubKey']}});
      case 'validateaddress':
        return _ok({'isvalid': true});
      case 'getblockchaininfo':
        return _ok({'blocks': height});
      case 'getnetworkinfo':
        return _ok({'version': 310000, 'relayfee': 0.00001, 'incrementalfee': 0.00001});
      case 'getmempoolinfo':
        return _ok({'mempoolminfee': 0.00001, 'incrementalrelayfee': 0.00001});
      default:
        return _ok(null);
    }
  }

  http.Response _send(String raw) {
    if (broadcast == Broadcast.requestLost) throw http.ClientException('connection closed');
    received.add(raw);
    if (broadcast == Broadcast.reject) return _error(rejectCode, rejectMessage);

    final tx = decode(raw);
    if (!mempool.containsKey(tx.txid)) {
      if (confirmed.containsKey(tx.txid)) {
        return _error(-27, 'Transaction outputs already in utxo set');
      }
      if (tx.inputs.any((i) => !coins.containsKey(i))) {
        return _error(-25, 'bad-txns-inputs-missingorspent');
      }
      // Replacement as in S256 Core 3.1 (full RBF): the fee of what it
      // replaces, plus the relay fee for its own size.
      final fee = tx.inputs.fold<int>(
              0, (sum, i) => sum + ((coins[i]!['amount'] as double) * 1e8).round()) -
          tx.outSats;
      final size = 11 + tx.inputs.length * 68 + 31;
      final replaced = [
        for (final e in mempool.entries)
          if (e.value.any(tx.inputs.contains)) e.key,
      ];
      if (replaced.isNotEmpty && fee < replaced.fold<int>(size, (sum, id) => sum + fees[id]!)) {
        return _error(-26, 'insufficient fee, rejecting replacement');
      }
      replaced.forEach(mempool.remove);
      fees[tx.txid] = fee;
      mempool[tx.txid] = tx.inputs;
    }
    return switch (broadcast) {
      Broadcast.replyLost => throw http.ClientException('connection reset'),
      Broadcast.gatewayTimeout => http.Response('{"error":"RPC timeout"}', 504),
      _ => _ok(tx.txid),
    };
  }

  /// Reads a signed SegWit payment, independently of the wallet's own code.
  static ({String txid, List<String> inputs, int outSats}) decode(String raw) {
    final b = Uint8List.fromList(HEX.decode(raw));
    var p = 6; // version, marker, flag
    int varInt() {
      final v = b[p++];
      if (v < 0xfd) return v;
      p += 2;
      return b[p - 2] | (b[p - 1] << 8);
    }

    final inputs = <String>[];
    for (var n = varInt(); n > 0; n--) {
      final id = HEX.encode(b.sublist(p, p + 32).reversed.toList());
      final vout = b[p + 32] | (b[p + 33] << 8);
      p += 36;
      final script = varInt();
      p += script;
      p += 4;
      inputs.add('$id:$vout');
    }
    var outSats = 0;
    for (var n = varInt(); n > 0; n--) {
      for (var i = 7, sats = 0; i >= 0; i--) {
        sats = sats * 256 + b[p + i];
        if (i == 0) outSats += sats;
      }
      p += 8;
      final script = varInt();
      p += script;
    }
    final stripped = [...b.sublist(0, 4), ...b.sublist(6, p), ...b.sublist(b.length - 4)];
    final hash = sha256.convert(sha256.convert(stripped).bytes).bytes;
    return (txid: HEX.encode(hash.reversed.toList()), inputs: inputs, outSats: outSats);
  }
}
