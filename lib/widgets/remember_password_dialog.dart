import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../providers/wallet_provider.dart';
import '../services/session_vault.dart';
import '../theme/s256_theme.dart';
import 'replace_remembered_dialog.dart';

/// Asks for the password that locks the remembered wallet, then turns
/// "Remember" on. Returns true when it was turned on.
///
/// [moving] is for a wallet remembered by 3.1.x: the dialog cannot be
/// dismissed, and its second button turns "Remember" off instead.
///
/// When another copy would be replaced, the user is asked first.
Future<bool> showRememberPasswordDialog(BuildContext context, {bool moving = false}) async {
  final provider = context.read<WalletProvider>();
  final replacing = provider.otherRememberedCopy;
  if (replacing != null) {
    if (!await confirmReplaceRemembered(context, provider.remembered) || !context.mounted) return false;
  }
  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: !moving,
    builder: (_) => _RememberPasswordDialog(moving: moving, replacing: replacing),
  );
  return result ?? false;
}

class _RememberPasswordDialog extends StatefulWidget {
  final bool moving;
  final String? replacing;

  const _RememberPasswordDialog({required this.moving, this.replacing});

  @override
  State<_RememberPasswordDialog> createState() => _RememberPasswordDialogState();
}

class _RememberPasswordDialogState extends State<_RememberPasswordDialog> {
  final _password = TextEditingController();
  final _repeat = TextEditingController();
  bool _busy = false;
  bool _hidden = true;
  String? _error;

  @override
  void dispose() {
    _password.dispose();
    _repeat.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final p = _password.text;
    if (p.length < SessionVault.minPasswordLength) {
      setState(() => _error = 'Use at least ${SessionVault.minPasswordLength} characters.');
      return;
    }
    if (p != _repeat.text) {
      setState(() => _error = 'The two passwords are not the same.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await context.read<WalletProvider>().enableRemember(p, replacing: widget.replacing);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = switch (e) {
            NotSaved() => 'The wallet was not saved: the storage of this browser may be full or blocked. '
                '"Remember" stays off.',
            CopyExists() => 'Another tab has just saved a wallet in this browser. Nothing was replaced, and '
                '"Remember" stays off here.',
            _ => 'This browser could not lock the wallet. "Remember" stays off.',
          };
        });
      }
    }
  }

  void _cancel() {
    if (widget.moving) context.read<WalletProvider>().disableRemember();
    Navigator.pop(context, false);
  }

  @override
  Widget build(BuildContext context) {
    const body = TextStyle(color: S256Colors.textLight, fontSize: 13, height: 1.5);
    // Moving a 3.1.x copy over: no Escape or back, only the two buttons.
    return PopScope(
      canPop: !widget.moving,
      child: AlertDialog(
        title: Text(widget.moving ? 'Remember now needs a password' : 'Choose a password for this device'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (widget.moving) ...[
                  const Text(
                    'This browser remembers your wallet from an earlier version. That copy was locked with a key '
                    'built into the web wallet, so it was not well protected. From now on a remembered wallet is '
                    'locked with a password that only you know.',
                    style: body,
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    'Choose a password to keep remembering it, or turn "Remember" off. Either way the old copy '
                    'is deleted. Before you choose, make sure your seed phrase or private key is written down '
                    '(Settings, Backup Wallet).',
                    style: body,
                  ),
                ] else
                  const Text(
                    'Your wallet will be kept in this browser, locked with this password. After a reload or '
                    'when you come back, you type the password instead of your seed phrase or private key.',
                    style: body,
                  ),
                const SizedBox(height: 10),
                const Text(
                  'The password is not sent anywhere and cannot be recovered. If you forget it, open the wallet '
                  'with your seed phrase or private key. Logging out deletes the remembered wallet.',
                  style: body,
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _password,
                  obscureText: _hidden,
                  autofocus: true,
                  enabled: !_busy,
                  autofillHints: const [AutofillHints.newPassword],
                  decoration: InputDecoration(
                    labelText: 'Password',
                    helperText: 'At least ${SessionVault.minPasswordLength} characters. Longer is safer.',
                    suffixIcon: IconButton(
                      tooltip: _hidden ? 'Show password' : 'Hide password',
                      icon: Icon(_hidden ? Icons.visibility_rounded : Icons.visibility_off_rounded),
                      onPressed: () => setState(() => _hidden = !_hidden),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _repeat,
                  obscureText: _hidden,
                  enabled: !_busy,
                  autofillHints: const [AutofillHints.newPassword],
                  decoration: const InputDecoration(labelText: 'Repeat the password'),
                  onSubmitted: (_) => _busy ? null : _save(),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(_error!, style: const TextStyle(color: S256Colors.danger, fontSize: 13)),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : _cancel,
            child: Text(widget.moving ? 'Turn Remember off' : 'Cancel'),
          ),
          ElevatedButton(
            onPressed: _busy ? null : _save,
            child: _busy
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Text('Remember with password'),
          ),
        ],
      ),
    );
  }
}
