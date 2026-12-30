import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import '../providers/wallet_provider.dart';
import '../theme/s256_theme.dart';
import 'hud.dart';

/// Shown while nobody knows yet whether a payment went through. New payments
/// wait until this one is settled.
class PaymentStatusCard extends StatelessWidget {
  const PaymentStatusCard({super.key});

  Future<void> _resend(BuildContext context, WalletProvider provider) async {
    final messenger = ScaffoldMessenger.of(context);
    await provider.resendUnknownPayments();
    if (provider.unknownPayments.isEmpty) return;
    messenger.showSnackBar(const SnackBar(
        content: Text('Still not confirmed. Nothing was paid twice, and the check goes on.')));
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<WalletProvider>();
    final payments = provider.unknownPayments;
    if (payments.isEmpty) return const SizedBox.shrink();
    final busy = provider.isCheckingPayments;

    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 8),
      child: HudCard(
        borderColor: S256Colors.accent,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const HudLabel('Payment status unknown'),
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
              const SizedBox(height: 8),
            ],
            const Text(
              "The server did not confirm this payment. It may have gone through. "
              "Don't create a new payment: the wallet keeps checking this one.",
              style: TextStyle(color: S256Colors.textLight, fontSize: 13),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 12,
              runSpacing: 8,
              children: [
                OutlinedButton(
                  onPressed: busy ? null : provider.checkUnknownPayments,
                  child: Text(busy ? 'Checking...' : 'Check now'),
                ),
                ElevatedButton(
                  onPressed: busy ? null : () => _resend(context, provider),
                  child: const Text('Send again'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            const Text(
              '"Send again" repeats the same payment. It can never be paid twice.',
              style: TextStyle(color: S256Colors.textLight, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }

  static String _short(String a) =>
      a.length <= 16 ? a : '${a.substring(0, 8)}...${a.substring(a.length - 6)}';
}
