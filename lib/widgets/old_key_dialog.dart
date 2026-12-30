import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../theme/s256_theme.dart';

/// Shows the private key of the wallet that is about to be replaced. True only
/// when the user confirmed that it is saved.
Future<bool> showOldKeyDialog(BuildContext context,
    {required String address, required String privateKey}) async {
  final saved = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _OldKeyDialog(address: address, privateKey: privateKey),
  );
  return saved ?? false;
}

class _OldKeyDialog extends StatefulWidget {
  final String address;
  final String privateKey;
  const _OldKeyDialog({required this.address, required this.privateKey});

  @override
  State<_OldKeyDialog> createState() => _OldKeyDialogState();
}

class _OldKeyDialogState extends State<_OldKeyDialog> {
  bool _saved = false;
  bool _copied = false;

  @override
  Widget build(BuildContext context) {
    const mono = TextStyle(fontFamily: S256Theme.mono, color: S256Colors.text, fontSize: 13);
    const label = TextStyle(color: S256Colors.primary, fontWeight: FontWeight.bold);
    return AlertDialog(
      title: const Text('Save your old private key'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Coins sent later to your old address can only be reached with this key. '
              'The new seed phrase does not cover it, and this wallet will not keep it.',
            ),
            const SizedBox(height: 16),
            const Text('Old address', style: label),
            SelectableText(widget.address, style: mono),
            const SizedBox(height: 12),
            const Text('Old private key (WIF)', style: label),
            SelectableText(widget.privateKey, style: mono),
            TextButton.icon(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: widget.privateKey));
                if (mounted) setState(() => _copied = true);
              },
              icon: const Icon(Icons.copy_rounded, size: 16),
              label: Text(_copied ? 'Copied' : 'Copy key'),
            ),
            const Text('Never share this key. Nothing has been sent or changed yet.'),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: _saved,
              onChanged: (v) => setState(() => _saved = v ?? false),
              title: const Text('I saved my old private key.'),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        TextButton(
          onPressed: _saved ? () => Navigator.pop(context, true) : null,
          child: const Text('Continue'),
        ),
      ],
    );
  }
}
