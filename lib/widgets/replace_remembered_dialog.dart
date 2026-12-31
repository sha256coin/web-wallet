import 'package:material_ui/material_ui.dart';

import '../services/session_vault.dart';
import '../theme/s256_theme.dart';

/// Asked before "Remember" replaces a copy that is not known to be of the open
/// wallet. True when the user agrees.
Future<bool> confirmReplaceRemembered(BuildContext context, VaultState there) async {
  final what = switch (there) {
    VaultState.newer => 'This browser already remembers a wallet, saved by a newer version of the web wallet.',
    VaultState.locked =>
      'This browser already remembers a wallet. Without its password the web wallet can\'t tell whether it is '
          'the one you have open now or another one.',
    _ => 'This browser already remembers a wallet, but the stored copy can\'t be read.',
  };
  var agreed = false;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) => AlertDialog(
        title: const Text('Replace the remembered wallet?'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '$what\n\nOnly one can be remembered. The old copy is deleted once the open wallet is saved. '
                  'After that you need the seed phrase or private key of the old wallet to open it.',
                  style: const TextStyle(color: S256Colors.textLight, fontSize: 13, height: 1.5),
                ),
                const SizedBox(height: 10),
                Material(
                  type: MaterialType.transparency,
                  child: CheckboxListTile(
                    value: agreed,
                    onChanged: (v) => setState(() => agreed = v ?? false),
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    title: const Text(
                      'I have the seed phrase or private key of the remembered wallet, or I don\'t need it.',
                      style: TextStyle(fontSize: 13),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep the old one')),
          TextButton(
            onPressed: agreed ? () => Navigator.pop(ctx, true) : null,
            style: TextButton.styleFrom(foregroundColor: S256Colors.danger),
            child: const Text('Replace it'),
          ),
        ],
      ),
    ),
  );
  return ok ?? false;
}
