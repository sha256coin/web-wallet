import 'dart:async';
import 'dart:convert';

import 'rpc_errors.dart';

typedef RpcCall = Future<Map<String, dynamic>?> Function(String method, List<dynamic> params);

/// The signed transaction that sends the coins of a payment back to the wallet.
class PaymentCancel {
  final String txid;
  final String rawTx;
  final int feeSats;
  const PaymentCancel({required this.txid, required this.rawTx, required this.feeSats});

  double get fee => feeSats / 1e8;
}

/// Which of a payment and its cancel a block confirmed.
enum Outcome { open, paid, cancelled }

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

  /// What each of those coins is worth.
  final List<int> inputSats;

  /// The wallet address each of those coins was on.
  final List<String> inputAddresses;

  /// Where the change went, and where the coins go when it is cancelled.
  final String changeAddress;
  final DateTime createdAt;

  /// Block height at which one of the coins was first seen spent by another
  /// confirmed payment.
  final int? conflictHeight;

  /// Set once the user tried to cancel. From then on only a block decides:
  /// whichever of the two it confirms.
  final PaymentCancel? cancel;

  /// Only for a payment with a [cancel]. Decided from the first confirmation
  /// on, and watched until [PaymentChecker.finalDepth]: a chain
  /// reorganisation can still change it.
  final Outcome outcome;
  final int confirmations;

  /// The outcome the user was told. Differs from [outcome] after a
  /// reorganisation, until the user has read it.
  final Outcome told;

  PendingPayment({
    required this.txid,
    required this.rawTx,
    required this.owners,
    required this.toAddress,
    required this.amountSats,
    required this.feeSats,
    required this.changeSats,
    required this.inputs,
    required this.inputSats,
    List<String>? inputAddresses,
    String? changeAddress,
    required this.createdAt,
    this.conflictHeight,
    this.cancel,
    this.outcome = Outcome.open,
    this.confirmations = 0,
    this.told = Outcome.open,
  })  : inputAddresses = inputAddresses ?? List.filled(inputs.length, owners.first),
        changeAddress = changeAddress ?? owners.first;

  /// Nobody knows yet whether it goes through: new payments wait.
  bool get isOpen => outcome == Outcome.open;

  /// The network took back what the user was told.
  bool get undone => told != Outcome.open && told != outcome;

  double get amount => amountSats / 1e8;
  double get fee => feeSats / 1e8;
  double get change => changeSats / 1e8;

  /// What the network gets: change too small to pay out is part of the fee.
  int get paidFeeSats => feeSats + (changeSats <= 546 ? changeSats : 0);

  PendingPayment withConflictHeight(int? height) => _copy(height, cancel, outcome, confirmations, told);
  PendingPayment withCancel(PaymentCancel? c) => _copy(conflictHeight, c, outcome, confirmations, told);
  PendingPayment withOutcome(Outcome o, int depth) =>
      _copy(conflictHeight, cancel, o, depth, told == Outcome.open ? o : told);
  PendingPayment withRead() => _copy(conflictHeight, cancel, outcome, confirmations, outcome);

  PendingPayment _copy(int? height, PaymentCancel? c, Outcome o, int depth, Outcome t) => PendingPayment(
        txid: txid,
        rawTx: rawTx,
        owners: owners,
        toAddress: toAddress,
        amountSats: amountSats,
        feeSats: feeSats,
        changeSats: changeSats,
        inputs: inputs,
        inputSats: inputSats,
        inputAddresses: inputAddresses,
        changeAddress: changeAddress,
        createdAt: createdAt,
        conflictHeight: height,
        cancel: c,
        outcome: o,
        confirmations: depth,
        told: t,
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
        'inputSats': inputSats,
        'inputAddresses': inputAddresses,
        'changeAddress': changeAddress,
        'createdAt': createdAt.millisecondsSinceEpoch,
        if (conflictHeight != null) 'conflictHeight': conflictHeight,
        if (cancel != null)
          'cancel': {'txid': cancel!.txid, 'rawTx': cancel!.rawTx, 'feeSats': cancel!.feeSats},
        'outcome': outcome.name,
        'confirmations': confirmations,
        'told': told.name,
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
        inputSats: (j['inputSats'] as List).cast<int>(),
        inputAddresses: (j['inputAddresses'] as List?)?.cast<String>(),
        changeAddress: j['changeAddress'] as String?,
        createdAt: DateTime.fromMillisecondsSinceEpoch(j['createdAt'] as int),
        conflictHeight: j['conflictHeight'] as int?,
        cancel: switch (j['cancel']) {
          final Map<String, dynamic> c => PaymentCancel(
              txid: c['txid'] as String, rawTx: c['rawTx'] as String, feeSats: c['feeSats'] as int),
          _ => null,
        },
        outcome: Outcome.values.byName(j['outcome'] as String? ?? 'open'),
        confirmations: j['confirmations'] as int? ?? 0,
        told: Outcome.values.byName(j['told'] as String? ?? 'open'),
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

  Future<PendingPayment?> find(String txid) => _locked(() async =>
      (await _load()).where((p) => p.txid == txid).firstOrNull);

  /// False when it stays on the list because a cancel was added meanwhile
  /// (another browser tab) that the caller did not know about.
  Future<bool> remove(String txid, {String? cancelTxid}) => _locked(() async {
        final list = await _load();
        if (list.any((p) => p.txid == txid && p.cancel?.txid != cancelTxid)) return false;
        await _save(list.where((p) => p.txid != txid).toList());
        return true;
      });

  /// Changes the entry as it is stored now. False when it is gone or could not
  /// be stored.
  Future<bool> change(String txid, PendingPayment Function(PendingPayment) edit) =>
      _locked(() async {
        final list = await _load();
        if (!list.any((p) => p.txid == txid)) return false;
        return _save([for (final p in list) p.txid == txid ? edit(p) : p]);
      });
}

enum PaymentStatus {
  /// In the mempool or in a block.
  accepted,

  /// Nobody can tell yet.
  unknown,

  /// Its coins were spent by another payment, [PaymentChecker.conflictDepth]
  /// blocks ago or more.
  cannotConfirm,

  /// The coins went back to the wallet instead, confirmed in a block.
  cancelled,

  /// Refused before it could reach the network.
  rejected,
}

class PaymentResult {
  final PaymentStatus status;

  /// Why it was refused, as a text for the user.
  final String? reason;
  const PaymentResult(this.status, [this.reason]);
}

enum _Seen { inBlock, inMempool, never, unknown }

/// Broadcasts a signed payment and finds out what became of it.
class PaymentChecker {
  static const int conflictDepth = 6;

  /// Confirmations after which the outcome of a cancel counts as final.
  static const int finalDepth = 6;

  final RpcCall _rpc;
  final PendingPayments _payments;
  PaymentChecker(this._rpc, this._payments);

  /// First broadcast. [payment] must already be on the list.
  Future<PaymentResult> send(PendingPayment payment) => _broadcast(payment, first: true);

  /// Sends the same signed payment again. It can never pay twice.
  Future<PaymentResult> resend(PendingPayment payment) async {
    final before = await check(payment);
    if (before.status != PaymentStatus.unknown) return before;
    final cancel = (await _current(payment)).cancel;
    if (cancel == null) return _broadcast(payment, first: false);
    try {
      await _rpc('sendrawtransaction', [cancel.rawTx]);
    } catch (_) {
      // The check below tells.
    }
    return check(payment);
  }

  /// Tries to get [cancel] confirmed instead of [payment]. It is stored before
  /// it is broadcast. [PaymentStatus.unknown] means: on its way, and the
  /// original may still go through. [PaymentStatus.rejected]: nothing changed.
  Future<PaymentResult> cancel(PendingPayment payment, PaymentCancel cancel) async {
    if ((await _look(payment.txid)).seen == _Seen.inBlock) {
      return await _settled(payment, PaymentStatus.accepted);
    }
    var stored = false;
    try {
      stored = await _payments.change(payment.txid, (p) => p.cancel == null ? p.withCancel(cancel) : p);
    } catch (_) {}
    if (!stored) {
      return const PaymentResult(PaymentStatus.rejected,
          'The cancel could not be saved on this device, so it was not sent. Free some storage and try again.');
    }
    final current = await _current(payment);
    if (current.cancel?.txid != cancel.txid) return check(current); // cancelled in another tab

    String? refused;
    try {
      final reply = await _rpc('sendrawtransaction', [cancel.rawTx]);
      final error = reply?['error'];
      if (error is Map && error['message'] is String) {
        final text = error['message'] as String;
        if (!_alreadyThere(error['code'], text) && (await _look(cancel.txid)).seen == _Seen.never) {
          refused = 'The network did not accept the cancel. The original payment may still go through.';
        }
      }
    } on RpcHttpException catch (e) {
      if (e.neverReachedNode) refused = friendlyError(e);
    } catch (_) {
      // No answer: the node may have it anyway.
    }
    if (refused != null) {
      await _payments.change(
          payment.txid, (p) => p.cancel?.txid == cancel.txid ? p.withCancel(null) : p);
    }
    final now = await check(current);
    return refused != null && now.status == PaymentStatus.unknown
        ? PaymentResult(PaymentStatus.rejected, refused)
        : now;
  }

  Future<PendingPayment> _current(PendingPayment payment) async =>
      await _payments.find(payment.txid) ?? payment;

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
        if (first && (await _look(payment.txid)).seen == _Seen.never) {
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

  // Only a node with a full transaction index can say this for certain.
  static bool _isDefiniteNo(Map<String, dynamic>? reply) {
    final error = reply?['error'];
    return error is Map &&
        error['code'] == -5 &&
        '${error['message']}'.contains('No such mempool or blockchain transaction');
  }

  Future<({_Seen seen, int depth})> _look(String txid) async {
    ({_Seen seen, int depth}) at(Object? confirmations) =>
        confirmations is num && confirmations > 0
            ? (seen: _Seen.inBlock, depth: confirmations.toInt())
            : (seen: _Seen.inMempool, depth: 0);
    try {
      final reply = await _rpc('getrawtransaction', [txid, true]);
      final tx = reply?['result'];
      if (tx is Map && tx['txid'] == txid) {
        // In a block that the network has dropped, and not in the mempool.
        if (tx['blockhash'] is String && tx['confirmations'] == 0) return (seen: _Seen.never, depth: 0);
        return at(tx['confirmations']);
      }
      if (_isDefiniteNo(reply)) return (seen: _Seen.never, depth: 0);

      // No index on this node: an unspent output of it is proof as well.
      for (var vout = 0; vout < 3; vout++) {
        final out = await _rpc('gettxout', [txid, vout, true]);
        final coin = out?['result'];
        if (out?['error'] == null && coin is Map) return at(coin['confirmations']);
      }
    } catch (_) {
      // The lookup itself failed.
    }
    return (seen: _Seen.unknown, depth: 0);
  }

  /// Looks the payment up. Takes it off the list once its fate is certain.
  Future<PaymentResult> check(PendingPayment listed) async {
    try {
      final payment = await _current(listed);
      final cancel = payment.cancel;
      final (seen: original, :depth) = await _look(payment.txid);
      if (cancel == null) {
        if (original == _Seen.inBlock || original == _Seen.inMempool) {
          return await _settled(payment, PaymentStatus.accepted);
        }
      } else {
        // The mempool proves nothing here: either can replace the other.
        if (original == _Seen.inBlock) return await _decided(payment, Outcome.paid, depth);
        final (seen: back, depth: backDepth) = await _look(cancel.txid);
        if (back == _Seen.inBlock) return await _decided(payment, Outcome.cancelled, backDepth);
        if (original == _Seen.unknown || back == _Seen.unknown) return _asKnown(payment);
        if (!payment.isOpen) {
          // A reorganisation dropped the block that had decided it.
          await _payments.change(payment.txid, (p) => p.withOutcome(Outcome.open, 0));
        }
        if (back != _Seen.never) return const PaymentResult(PaymentStatus.unknown);
      }
      if (original != _Seen.never) return const PaymentResult(PaymentStatus.unknown);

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
        if (payment.conflictHeight != null) {
          await _payments.change(payment.txid, (p) => p.withConflictHeight(null));
        }
      } else if (payment.conflictHeight == null || height < payment.conflictHeight!) {
        await _payments.change(payment.txid, (p) => p.withConflictHeight(height));
      } else if (height - payment.conflictHeight! >= conflictDepth) {
        return await _settled(payment, PaymentStatus.cannotConfirm);
      }
    } catch (_) {
      // The lookup itself failed.
    }
    return const PaymentResult(PaymentStatus.unknown);
  }

  static PaymentResult _asKnown(PendingPayment payment) => PaymentResult(switch (payment.outcome) {
        Outcome.open => PaymentStatus.unknown,
        Outcome.paid => PaymentStatus.accepted,
        Outcome.cancelled => PaymentStatus.cancelled,
      });

  /// A block confirmed one of the two, [depth] blocks deep.
  Future<PaymentResult> _decided(PendingPayment payment, Outcome outcome, int depth) async {
    final now = payment.withOutcome(outcome, depth);
    // After a reorganisation it stays until the user has read it.
    if (depth >= finalDepth && !now.undone) {
      return _settled(payment, _asKnown(now).status);
    }
    if (payment.outcome != outcome || payment.confirmations != depth) {
      await _payments.change(payment.txid, (p) => p.withOutcome(outcome, depth));
    }
    return _asKnown(now);
  }

  Future<PaymentResult> _settled(PendingPayment payment, PaymentStatus status, [String? reason]) async {
    try {
      if (!await _payments.remove(payment.txid, cancelTxid: payment.cancel?.txid)) {
        return const PaymentResult(PaymentStatus.unknown);
      }
    } catch (_) {
      // Still listed: the next check settles it again.
    }
    return PaymentResult(status, reason);
  }
}
