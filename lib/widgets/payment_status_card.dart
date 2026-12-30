import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import '../providers/wallet_provider.dart';
import '../services/pending_payment.dart';
import '../theme/s256_theme.dart';
import 'hud.dart';

/// Shown while nobody knows yet whether a payment went through. New payments
/// wait until this one is settled.
class PaymentStatusCard extends StatelessWidget {
  const PaymentStatusCard({super.key});

  Future<void> _resend(BuildContext context, WalletProvider provider) async {
    final messenger = ScaffoldMessenger.of(context);
    await provider.resendUnknownPayments();
    messenger.showSnackBar(SnackBar(
        content: Text(provider.unknownPayments.isEmpty
            ? provider.message
            : 'Still not confirmed. Nothing was paid twice, and the check goes on.')));
  }

  Future<void> _check(BuildContext context, WalletProvider provider) async {
    final messenger = ScaffoldMessenger.of(context);
    await provider.checkPaymentsNow();
    messenger.showSnackBar(SnackBar(
        content: Text(provider.unknownPayments.isEmpty
            ? provider.message
            : 'Checked: not confirmed yet.')));
  }

  Future<void> _cancel(BuildContext context, WalletProvider provider, PendingPayment p) async {
    final messenger = ScaffoldMessenger.of(context);
    final quote = await provider.quoteCancel(p);
    if (quote.problem != null) {
      messenger.showSnackBar(SnackBar(content: Text(quote.problem!)));
      return;
    }
    if (!context.mounted) return;
    final yes = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Try to cancel this payment?'),
        content: SingleChildScrollView(
          child: Text(
            'The wallet sends the same coins back to your own address, with a higher fee. '
            'Only one of the two can ever be confirmed.\n\n'
            'If yours is confirmed first, the payment is cancelled. The original payment may '
            'still go through first. Then it counts as paid.\n\n'
            'Network fee: ${quote.fee.toStringAsFixed(8)} S256\n'
            'Back to you: ${quote.back.toStringAsFixed(8)} S256\n\n'
            'Other payments you already sent are not changed.',
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Go back')),
          TextButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Try to cancel')),
        ],
      ),
    );
    if (yes != true) return;
    await provider.cancelPayment(p, quote);
    final open = provider.unknownPayments.where((q) => q.txid == p.txid).firstOrNull;
    if (open?.cancel == null && provider.message.isNotEmpty) {
      messenger.showSnackBar(SnackBar(content: Text(provider.message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<WalletProvider>();
    final payments = provider.unknownPayments;
    final watched = [for (final p in provider.watchedPayments) _watchedCard(provider, p)];
    if (payments.isEmpty) return Column(children: watched);
    final busy = provider.isCheckingPayments;
    final cancelling = payments.any((p) => p.cancel != null);

    final card = Padding(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 8),
      child: HudCard(
        borderColor: S256Colors.accent,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            HudLabel(cancelling ? 'Cancelling' : 'Payment status unknown'),
            const SizedBox(height: 10),
            for (final p in payments) ...[
              Text(
                '${p.amount.toStringAsFixed(8)} S256 to ${_short(p.toAddress)}',
                style: const TextStyle(color: S256Colors.text, fontSize: 14, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 2),
              SelectableText(
                'TXID: ${p.txid}',
                style: const TextStyle(fontFamily: S256Theme.mono, color: S256Colors.textLight, fontSize: 10),
              ),
              if (provider.canCancel(p))
                TextButton(
                  onPressed: busy ? null : () => _cancel(context, provider, p),
                  child: const Text('Cancel payment'),
                ),
              const SizedBox(height: 8),
            ],
            Text(
              cancelling
                  ? 'Cancelling. The original payment may still go through. '
                      'The next blocks decide, and the wallet keeps checking.'
                  : "The server did not confirm this payment. It may have gone through. "
              "Don't create a new payment: the wallet keeps checking this one.",
              style: const TextStyle(color: S256Colors.textLight, fontSize: 13),
            ),
            for (final p in payments)
              if (p.undone) _reorgNote(p),
            const SizedBox(height: 12),
            Wrap(
              spacing: 12,
              runSpacing: 8,
              children: [
                OutlinedButton(
                  onPressed: busy ? null : () => _check(context, provider),
                  child: Text(busy ? 'Checking...' : 'Check now'),
                ),
                ElevatedButton(
                  onPressed: busy ? null : () => _resend(context, provider),
                  child: Text(cancelling ? 'Send cancel again' : 'Send again'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              cancelling
                  ? '"Send cancel again" repeats the same cancel. It costs no second fee.'
                  : '"Send again" repeats the same payment. It can never be paid twice.',
              style: const TextStyle(color: S256Colors.textLight, fontSize: 12),
            ),
          ],
        ),
      ),
    );
    return Column(children: [card, ...watched]);
  }

  static Widget _reorgNote(PendingPayment p) => Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(
          WalletProvider.reorgText(p),
          style: const TextStyle(color: S256Colors.accent, fontSize: 13, fontWeight: FontWeight.w600),
        ),
      );

  Widget _watchedCard(WalletProvider provider, PendingPayment p) {
    final cancelled = p.outcome == Outcome.cancelled;
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 8),
      child: HudCard(
        borderColor: p.undone ? S256Colors.accent : S256Colors.lineStrong,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            HudLabel(cancelled ? 'Cancelled' : 'Paid'),
            const SizedBox(height: 10),
            Text(
              '${p.amount.toStringAsFixed(8)} S256 to ${_short(p.toAddress)}',
              style: const TextStyle(color: S256Colors.text, fontSize: 14, fontWeight: FontWeight.w600),
            ),
            if (p.undone)
              _reorgNote(p)
            else ...[
              const SizedBox(height: 8),
              Text(
                cancelled
                    ? 'The coins are back in your wallet, minus the network fee. You can send again.'
                    : 'The payment went through before it could be cancelled. You can send again.',
                style: const TextStyle(color: S256Colors.textLight, fontSize: 13),
              ),
            ],
            const SizedBox(height: 8),
            Text(
              p.confirmations >= PaymentChecker.finalDepth
                  ? 'This is final.'
                  : '${p.confirmations} of ${PaymentChecker.finalDepth} confirmations. '
                      'The wallet keeps watching until then.',
              style: const TextStyle(color: S256Colors.textLight, fontSize: 12),
            ),
            if (p.undone)
              TextButton(
                onPressed: () => provider.markPaymentRead(p),
                child: const Text('I understand'),
              ),
          ],
        ),
      ),
    );
  }

  static String _short(String a) =>
      a.length <= 16 ? a : '${a.substring(0, 8)}...${a.substring(a.length - 6)}';
}
