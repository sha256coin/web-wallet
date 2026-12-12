import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../providers/wallet_provider.dart';
import '../services/session_vault.dart';
import '../theme/s256_theme.dart';
import 'hud.dart';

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
          _error = triesLeft == 1
              ? 'Wrong password. One try left, then the remembered wallet is deleted from this browser.'
              : 'Wrong password. $triesLeft tries left.';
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

  Future<void> _forget() async {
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
    if (ok == true && mounted) context.read<WalletProvider>().forgetRememberedWallet();
  }

  @override
  Widget build(BuildContext context) {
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
                errorMaxLines: 3,
                suffixIcon: IconButton(
                  tooltip: _hidden ? 'Show password' : 'Hide password',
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
            onPressed: _busy ? null : _forget,
            style: TextButton.styleFrom(foregroundColor: S256Colors.textLight),
            child: const Text('Forget it and use a different wallet'),
          ),
        ],
      ),
    );
  }
}
