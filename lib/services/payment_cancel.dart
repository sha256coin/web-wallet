import 'dart:math';

import 'pending_payment.dart';
import 's256_signer.dart';

/// What cancelling a payment costs, shown before the user decides.
class CancelQuote {
  final int feeSats;
  final int backSats;

  /// Why it cannot be cancelled, as a text for the user.
  final String? problem;
  const CancelQuote(this.feeSats, this.backSats, [this.problem]);

  double get fee => feeSats / 1e8;
  double get back => backSats / 1e8;

  /// [feeRate] and [incrementalRate] are in S256/kvB. A node takes the cancel
  /// in place of the payment only when it pays the payment's fee and, on top,
  /// the incremental rate for its own size.
  factory CancelQuote.of(PendingPayment payment,
      {required double feeRate, required double incrementalRate}) {
    final vbytes = 11 + payment.inputs.length * 68 + 31;
    int cost(double rate) => (rate * vbytes * 1e5).ceil();
    // Nodes of other versions may ask for up to 1 sat/vB.
    final fee = max(cost(feeRate), payment.paidFeeSats + cost(max(incrementalRate, 0.00001)));
    final back = payment.inputSats.fold<int>(0, (sum, v) => sum + v) - fee;
    if (back <= 546) {
      return CancelQuote(fee, back,
          'This payment is too small to cancel: its coins cannot cover the network fee for it.');
    }
    // The rates come from the server: never above 1000 sat/vB, and above
    // 40 sat/vB never more than a tenth of what comes back.
    if (fee > 1000 * vbytes || (fee > 40 * vbytes && fee * 10 > back)) {
      return CancelQuote(fee, back,
          'This payment cannot be cancelled: the network fee for it would be above the safety limit.');
    }
    return CancelQuote(fee, back);
  }
}

/// Signs the transaction that sends the same coins back to the wallet, to the
/// address its change was for. [wifOf] gives the key of a wallet address.
PaymentCancel signCancel(
    PendingPayment payment, CancelQuote quote, String Function(String address) wifOf) {
  final inputs = [
    for (var i = 0; i < payment.inputs.length; i++)
      S256TxInput(
        txid: payment.inputs[i].split(':')[0],
        vout: int.parse(payment.inputs[i].split(':')[1]),
        scriptPubKey: S256Signer.scriptFromAddress(payment.inputAddresses[i]),
        satoshis: payment.inputSats[i],
        wif: wifOf(payment.inputAddresses[i]),
      ),
  ];
  wifOf(payment.changeAddress); // the coins must come back to an address of ours
  final outputs = [
    S256TxOutput(
        scriptPubKey: S256Signer.scriptFromAddress(payment.changeAddress), satoshis: quote.backSats),
  ];
  final raw = S256Signer.signTransaction(inputs: inputs, outputs: outputs);
  return PaymentCancel(
    txid: S256Signer.transactionId(inputs: inputs, outputs: outputs),
    rawTx: raw,
    feeSats: quote.feeSats,
  );
}
