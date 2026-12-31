import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../providers/wallet_provider.dart';
import '../services/session_vault.dart';
import '../theme/s256_theme.dart';
import 'hud.dart';
import 'unlock_card.dart';

/// Start screen card for a remembered wallet that cannot be opened. The copy
/// stays until the user deletes it or replaces it.
class UnreadableCard extends StatelessWidget {
  final void Function(bool useSeed) onRestore;
  const UnreadableCard({super.key, required this.onRestore});

  @override
  Widget build(BuildContext context) {
    final newer = context.watch<WalletProvider>().remembered == VaultState.newer;
    const body = TextStyle(color: S256Colors.textLight, fontSize: 13, height: 1.5);
    return HudCard(
      brackets: true,
      padding: const EdgeInsets.all(20),
      borderColor: S256Colors.lineStrong,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const HudLabel('Remembered wallet'),
          const SizedBox(height: 8),
          Text(
            newer ? 'Saved by a newer version' : 'The remembered wallet can\'t be read',
            style: const TextStyle(
              fontFamily: S256Theme.display,
              color: S256Colors.text,
              fontWeight: FontWeight.w600,
              fontSize: 18,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            newer
                ? 'This browser remembers a wallet, but a newer version of the web wallet saved it, and this '
                    'version can\'t open it. Reload the page to get the newest version.'
                : 'This browser remembers a wallet, but the stored copy is damaged.',
            style: body,
          ),
          const SizedBox(height: 8),
          const Text(
            'Nothing was deleted, and your coins are safe on the blockchain. You can open the wallet with its '
            'seed phrase or private key.',
            style: body,
          ),
          const SizedBox(height: 14),
          ElevatedButton.icon(
            onPressed: () => onRestore(true),
            icon: const Icon(Icons.vpn_key_rounded),
            label: const Text('Restore with seed phrase'),
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: () => onRestore(false),
            icon: const Icon(Icons.account_balance_wallet_rounded),
            label: const Text('Restore with private key'),
          ),
          const SizedBox(height: 6),
          TextButton(
            onPressed: () => confirmForget(context),
            style: TextButton.styleFrom(foregroundColor: S256Colors.textLight),
            child: const Text('Delete the stored copy'),
          ),
        ],
      ),
    );
  }
}
