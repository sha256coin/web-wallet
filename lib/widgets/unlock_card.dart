import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../providers/wallet_provider.dart';
import '../services/session_vault.dart';
import '../theme/s256_theme.dart';
import 'hud.dart';

/// Deletes the remembered wallet when the user confirms it.
Future<void> confirmForget(BuildContext context) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Forget the remembered wallet?'),
      content: const Text(
        'This deletes it from this browser. Your coins are not affected: you can open the wallet again '
        'with its seed phrase or private key.',
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        TextButton(
          onPressed: () => Navigator.pop(ctx, true),
          style: TextButton.styleFrom(foregroundColor: S256Colors.danger),
          child: const Text('Forget it'),
        ),
      ],
    ),
  );
  if (ok == true && context.mounted) context.read<WalletProvider>().forgetRememberedWallet();
}

/// Start screen card for a remembered wallet: its password opens it.
class UnlockCard extends StatefulWidget {
  const UnlockCard({super.key});

  @override
  State<UnlockCard> createState() => _UnlockCardState();
}

class _UnlockCardState extends State<UnlockCard> {
  final _password = TextEditingController();
  bool _busy = false;
  bool _hidden = true;
  String? _error;

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  Future<void> _unlock() async {
    if (_busy || _password.text.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final provider = context.read<WalletProvider>();
    final result = await provider.unlockRememberedWallet(_password.text);
    if (!mounted) return;
    switch (result) {
      case Unlocked():
        break; // the dashboard replaces this screen
      case WrongPassword(:final triesLeft):
        _password.clear();
        setState(() {
          _busy = false;
          _error = triesLeft == 1 ? 'Wrong password. One try left.' : 'Wrong password. $triesLeft tries left.';
        });
      case NotChecked():
        setState(() {
          _busy = false;
          _error = 'The password could not be checked. This did not count as a try. Try again, or reload the page.';
        });
      case Unusable():
        setState(() {
          _busy = false;
          _error = 'The password is right, but this version can\'t open the stored wallet. Nothing was '
              'deleted. Open it with your seed phrase or private key.';
        });
      case Forgotten():
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'The remembered wallet was deleted from this browser. Open it with your seed phrase or private key.',
            ),
          ),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final left = context.watch<WalletProvider>().unlockTriesLeft;
    return HudCard(
      brackets: true,
      padding: const EdgeInsets.all(20),
      borderColor: S256Colors.lineStrong,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const HudLabel('Remembered wallet'),
          const SizedBox(height: 8),
          const Text(
            'Unlock your wallet',
            style: TextStyle(
              fontFamily: S256Theme.display,
              color: S256Colors.text,
              fontWeight: FontWeight.w600,
              fontSize: 18,
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            'This browser remembers a wallet. Type the password you chose for it.',
            style: TextStyle(color: S256Colors.textLight, fontSize: 13, height: 1.5),
          ),
          if (left <= 2) ...[
            const SizedBox(height: 10),
            Text(
              '${left == 1 ? 'After one more wrong password' : 'After $left more wrong passwords'} the remembered '
              'wallet is deleted from this browser. You then need its seed phrase or private key to open it, so '
              'make sure you have it before you try again.',
              style: const TextStyle(color: S256Colors.danger, fontSize: 13, height: 1.5),
            ),
          ],
          const SizedBox(height: 14),
          AutofillGroup(
            child: TextField(
              controller: _password,
              obscureText: _hidden,
              enabled: !_busy,
              autofocus: true,
              autofillHints: const [AutofillHints.password],
              onSubmitted: (_) => _unlock(),
              decoration: InputDecoration(
                labelText: 'Password',
                errorText: _error,
                errorMaxLines: 5,
                suffixIcon: IconButton(
                  tooltip: _hidden ? 'Show password' : 'Hide password',
                  color: S256Colors.text, // black after a wrong password otherwise
                  icon: Icon(_hidden ? Icons.visibility_rounded : Icons.visibility_off_rounded),
                  onPressed: () => setState(() => _hidden = !_hidden),
                ),
              ),
            ),
          ),
          const SizedBox(height: 14),
          ElevatedButton.icon(
            onPressed: _busy ? null : _unlock,
            icon: _busy
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.lock_open_rounded),
            label: const Text('Unlock'),
          ),
          const SizedBox(height: 6),
          TextButton(
            onPressed: _busy ? null : () => confirmForget(context),
            style: TextButton.styleFrom(foregroundColor: S256Colors.textLight),
            child: const Text('Forget it and use a different wallet'),
          ),
        ],
      ),
    );
  }
}
