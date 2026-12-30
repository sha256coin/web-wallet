import 'dart:async';
import 'dart:convert';

import 'rpc_errors.dart';

typedef RpcCall = Future<Map<String, dynamic>?> Function(String method, List<dynamic> params);

/// A signed payment, written down before it is broadcast. While it is on the
/// list nobody knows yet whether the network has it. Holds no keys.
class PendingPayment {
  final String txid;
  final String rawTx;

  /// Wallet addresses that show this payment and wait for it.
  final List<String> owners;
  final String toAddress;
  final int amountSats;
  final int feeSats;
  final int changeSats;

  /// Spent coins as "txid:vout".
  final List<String> inputs;
  final DateTime createdAt;

  /// Block height at which one of the coins was first seen spent by another
  /// confirmed payment.
  final int? conflictHeight;

  const PendingPayment({
    required this.txid,
    required this.rawTx,
    required this.owners,
    required this.toAddress,
    required this.amountSats,
    required this.feeSats,
    required this.changeSats,
    required this.inputs,
    required this.createdAt,
    this.conflictHeight,
  });

  double get amount => amountSats / 1e8;
  double get fee => feeSats / 1e8;
  double get change => changeSats / 1e8;

  PendingPayment withConflictHeight(int? height) => PendingPayment(
        txid: txid,
        rawTx: rawTx,
        owners: owners,
        toAddress: toAddress,
        amountSats: amountSats,
        feeSats: feeSats,
        changeSats: changeSats,
        inputs: inputs,
        createdAt: createdAt,
        conflictHeight: height,
      );

  Map<String, dynamic> toJson() => {
        'txid': txid,
        'rawTx': rawTx,
        'owners': owners,
        'toAddress': toAddress,
        'amountSats': amountSats,
        'feeSats': feeSats,
        'changeSats': changeSats,
        'inputs': inputs,
        'createdAt': createdAt.millisecondsSinceEpoch,
        if (conflictHeight != null) 'conflictHeight': conflictHeight,
      };

  factory PendingPayment.fromJson(Map<String, dynamic> j) => PendingPayment(
        txid: j['txid'] as String,
        rawTx: j['rawTx'] as String,
        owners: (j['owners'] as List).cast<String>(),
        toAddress: j['toAddress'] as String,
        amountSats: j['amountSats'] as int,
        feeSats: j['feeSats'] as int,
        changeSats: j['changeSats'] as int,
        inputs: (j['inputs'] as List).cast<String>(),
        createdAt: DateTime.fromMillisecondsSinceEpoch(j['createdAt'] as int),
        conflictHeight: j['conflictHeight'] as int?,
      );
}

/// Where the list is kept, so that it survives a closed app or browser tab.
abstract class PendingPaymentStore {
  Future<String?> read();

  /// False when the device did not store it.
  Future<bool> write(String json);
}

/// Payments with an unknown status, for all wallets on this device.
class PendingPayments {
  final PendingPaymentStore _store;

  /// Whether a payment may go out when it cannot be stored first (browsers
  /// that block site data). It is then remembered only while the page is open.
  final bool allowMemoryOnly;

  List<PendingPayment> _memory = [];
  bool _storeWorks = true;
  Future<void> _last = Future.value();

  PendingPayments(this._store, {this.allowMemoryOnly = false});

  // One change at a time: two of them must not overwrite each other.
  Future<T> _locked<T>(Future<T> Function() job) {
    final result = _last.then((_) => job());
    _last = result.then((_) {}, onError: (_) {});
    return result;
  }

  Future<List<PendingPayment>> _load() async {
    if (!_storeWorks) return _memory;
    final json = await _store.read();
    if (json == null || json.isEmpty) return _memory = [];
    try {
      return _memory = [
        for (final j in jsonDecode(json) as List) PendingPayment.fromJson(j as Map<String, dynamic>),
      ];
    } catch (_) {
      return _memory; // damaged: it cannot be repaired and must not block sending forever
    }
  }

  Future<bool> _save(List<PendingPayment> list) async {
    final stored = await _store.write(jsonEncode([for (final p in list) p.toJson()]));
    if (!stored && !allowMemoryOnly) return false;
    _storeWorks = stored;
    _memory = list;
    return true;
  }

  Future<List<PendingPayment>> forAddress(String address) =>
      _locked(() async => (await _load()).where((p) => p.owners.contains(address)).toList());

  /// False when it could not be stored: the payment must not be broadcast.
  Future<bool> add(PendingPayment payment) => _locked(() async =>
      _save([...(await _load()).where((p) => p.txid != payment.txid), payment]));

  Future<void> remove(String txid) =>
      _locked(() async => _save((await _load()).where((p) => p.txid != txid).toList()));

  Future<void> update(PendingPayment payment) => _locked(() async =>
      _save([for (final p in await _load()) p.txid == payment.txid ? payment : p]));
}

enum PaymentStatus {
  /// In the mempool or in a block.
  accepted,

  /// Nobody can tell yet.
  unknown,

  /// Its coins were spent by another payment, [PaymentChecker.conflictDepth]
  /// blocks ago or more.
  cannotConfirm,

  /// Refused before it could reach the network.
  rejected,
}

class PaymentResult {
  final PaymentStatus status;

  /// Why it was refused, as a text for the user.
  final String? reason;
  const PaymentResult(this.status, [this.reason]);
}

/// Broadcasts a signed payment and finds out what became of it.
class PaymentChecker {
  static const int conflictDepth = 6;

  final RpcCall _rpc;
  final PendingPayments _payments;
  PaymentChecker(this._rpc, this._payments);

  /// First broadcast. [payment] must already be on the list.
  Future<PaymentResult> send(PendingPayment payment) => _broadcast(payment, first: true);

  /// Sends the same signed payment again. It can never pay twice.
  Future<PaymentResult> resend(PendingPayment payment) async {
    final before = await check(payment);
    if (before.status != PaymentStatus.unknown) return before;
    return _broadcast(payment, first: false);
  }

  Future<PaymentResult> _broadcast(PendingPayment payment, {required bool first}) async {
    String? reason;
    try {
      final reply = await _rpc('sendrawtransaction', [payment.rawTx]);
      if (reply?['result'] == payment.txid) return await _settled(payment, PaymentStatus.accepted);

      final error = reply?['error'];
      if (error is Map && error['message'] is String) {
        reason = error['message'] as String;
        if (_alreadyThere(error['code'], reason)) return await _settled(payment, PaymentStatus.accepted);
        // "Inputs missing" is also the answer when this very payment is
        // already in a block, so that one is looked up below.
        if (first && !reason.contains('missingorspent')) {
          return await _settled(payment, PaymentStatus.rejected, _refused(reason));
        }
        if (first && await _nodeNeverSaw(payment)) {
          return await _settled(payment, PaymentStatus.rejected, _refused(reason));
        }
      }
    } on RpcHttpException catch (e) {
      if (first && e.neverReachedNode) {
        return await _settled(payment, PaymentStatus.rejected, friendlyError(e));
      }
    } catch (_) {
      // No answer, or one that makes no sense: the node may have it anyway.
    }
    return await check(payment);
  }

  static String _refused(String nodeText) => 'The network refused this payment: $nodeText';

  static bool _alreadyThere(Object? code, String message) {
    final m = message.toLowerCase();
    return code == -27 ||
        m.contains('txn-already-in-mempool') ||
        m.contains('txn-already-known') ||
        m.contains('already in block chain') ||
        m.contains('already in utxo set');
  }

  Future<bool> _nodeNeverSaw(PendingPayment payment) async {
    try {
      final reply = await _rpc('getrawtransaction', [payment.txid, true]);
      return _isDefiniteNo(reply);
    } catch (_) {
      return false;
    }
  }

  // Only a node with a full transaction index can say this for certain.
  static bool _isDefiniteNo(Map<String, dynamic>? reply) {
    final error = reply?['error'];
    return error is Map &&
        error['code'] == -5 &&
        '${error['message']}'.contains('No such mempool or blockchain transaction');
  }

  /// Looks the payment up. Takes it off the list once its fate is certain.
  Future<PaymentResult> check(PendingPayment payment) async {
    try {
      final reply = await _rpc('getrawtransaction', [payment.txid, true]);
      final tx = reply?['result'];
      if (tx is Map && tx['txid'] == payment.txid) return await _settled(payment, PaymentStatus.accepted);

      if (!_isDefiniteNo(reply)) {
        // No index on this node: an unspent output of it is proof as well.
        for (var vout = 0; vout < 3; vout++) {
          final out = await _rpc('gettxout', [payment.txid, vout, true]);
          if (out?['error'] == null && out?['result'] is Map) {
            return await _settled(payment, PaymentStatus.accepted);
          }
        }
        return const PaymentResult(PaymentStatus.unknown);
      }

      // Never seen. It is lost for good only when a block spends one of its
      // coins, and that block is deep enough not to be undone.
      final height = (rpcResult(await _rpc('getblockcount', [])) as num).toInt();
      var conflict = false;
      for (final input in payment.inputs) {
        final at = input.lastIndexOf(':');
        final out = await _rpc(
            'gettxout', [input.substring(0, at), int.parse(input.substring(at + 1)), false]);
        if (out == null || !out.containsKey('result') || out['error'] != null) {
          return const PaymentResult(PaymentStatus.unknown);
        }
        if (out['result'] == null) {
          conflict = true;
          break;
        }
      }
      if (!conflict) {
        if (payment.conflictHeight != null) await _payments.update(payment.withConflictHeight(null));
      } else if (payment.conflictHeight == null || height < payment.conflictHeight!) {
        await _payments.update(payment.withConflictHeight(height));
      } else if (height - payment.conflictHeight! >= conflictDepth) {
        return await _settled(payment, PaymentStatus.cannotConfirm);
      }
    } catch (_) {
      // The lookup itself failed.
    }
    return const PaymentResult(PaymentStatus.unknown);
  }

  Future<PaymentResult> _settled(PendingPayment payment, PaymentStatus status, [String? reason]) async {
    try {
      await _payments.remove(payment.txid);
    } catch (_) {
      // Still listed: the next check settles it again.
    }
    return PaymentResult(status, reason);
  }
}
