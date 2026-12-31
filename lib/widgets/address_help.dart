import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../providers/wallet_provider.dart';
import '../services/hd_addresses.dart';
import '../services/help_texts.dart';
import '../services/seed_phrase.dart';
import '../theme/s256_theme.dart';
import 'hud.dart';

// Everything about the several addresses of a seed phrase wallet that is only
// there to be read. Apart from the imports and the background this file is the
// same in the Android and the web wallet.

void openHelp(BuildContext context) =>
    Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const HelpView()));

void openMyAddresses(BuildContext context) =>
    Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const MyAddressesView()));

/// Under the receive address. Empty for a wallet with one address.
class AddressNote extends StatelessWidget {
  const AddressNote({super.key});

  @override
  Widget build(BuildContext context) {
    final own = context.watch<WalletProvider>().ownAddresses;
    if (own == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        children: [
          if (own.usesNewAddresses)
            const Text(
              addressNote,
              textAlign: TextAlign.center,
              style: TextStyle(color: S256Colors.textLight, fontSize: 13, height: 1.4),
            ),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            children: [
              TextButton.icon(
                onPressed: () => openMyAddresses(context),
                icon: const Icon(Icons.list_alt_rounded, size: 18),
                label: const Text('My addresses'),
              ),
              TextButton.icon(
                onPressed: () => openHelp(context),
                icon: const Icon(Icons.help_outline_rounded, size: 18),
                label: const Text('Help'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Next to the private key of a seed phrase wallet.
class WifWarning extends StatelessWidget {
  const WifWarning({super.key});

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        margin: const EdgeInsets.symmetric(vertical: 10),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: S256Colors.danger.withValues(alpha: 0.1),
          borderRadius: S256Theme.borderRadius,
          border: Border.all(color: S256Colors.danger.withValues(alpha: 0.3)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.warning_amber_rounded, color: S256Colors.danger, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                privateKeyBackupNote(hasSeedPhrase: true),
                style: const TextStyle(color: S256Colors.text, fontSize: 13, height: 1.4),
              ),
            ),
          ],
        ),
      );
}

Widget _page(String title, Widget body) => Scaffold(
      appBar: AppBar(title: Text(title), centerTitle: true),
      body: GridBackground(
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 760), child: body),
          ),
        ),
      ),
    );

class HelpView extends StatelessWidget {
  const HelpView({super.key});

  @override
  Widget build(BuildContext context) => _page(
        'Help',
        ListView(
          padding: const EdgeInsets.all(20),
          children: [
            const HudLabel('Questions and answers'),
            const SizedBox(height: 14),
            for (final (question, answer) in faq)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: HudCard(
                  child: SizedBox(
                    width: double.infinity,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(question,
                            style: const TextStyle(
                                color: S256Colors.text, fontSize: 15, fontWeight: FontWeight.w600)),
                        const SizedBox(height: 6),
                        SelectableText(answer,
                            style: const TextStyle(
                                color: S256Colors.textLight, fontSize: 14, height: 1.45)),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      );
}

class MyAddressesView extends StatefulWidget {
  const MyAddressesView({super.key});

  @override
  State<MyAddressesView> createState() => _MyAddressesViewState();
}

class _MyAddressesViewState extends State<MyAddressesView> {
  List<({OwnAddress own, int? sats})>? _list;

  Future<void> _load(WalletAddresses? wallet) async {
    final list = await wallet?.overview();
    if (mounted) setState(() => _list = list);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Again whenever the wallet reports something new.
    _load(context.watch<WalletProvider>().ownAddresses);
  }

  @override
  Widget build(BuildContext context) {
    final incomplete = context.watch<WalletProvider>().balanceIncomplete;
    final list = _list;
    if (list == null) {
      return _page('My addresses', const Center(child: CircularProgressIndicator()));
    }
    return _page(
      'My addresses',
      ListView.builder(
        padding: const EdgeInsets.all(20),
        itemCount: list.length + 1,
        itemBuilder: (context, i) => i == 0
            ? Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'All of these belong to your wallet and keep working. '
                      'Your balance is the sum of them.',
                      style: TextStyle(color: S256Colors.textLight, fontSize: 13, height: 1.4),
                    ),
                    if (incomplete) ...[
                      const SizedBox(height: 8),
                      const Text(incompleteBalanceNote,
                          style: TextStyle(color: S256Colors.accent, fontSize: 13, height: 1.4)),
                    ],
                  ],
                ),
              )
            : _tile(list[i - 1], current: i == 1),
      ),
    );
  }

  Widget _tile(({OwnAddress own, int? sats}) entry, {required bool current}) {
    final address = entry.own.address;
    final sats = entry.sats;
    return Padding(
      key: ValueKey(address),
      padding: const EdgeInsets.only(bottom: 10),
      child: HudCard(
        borderColor: current ? S256Colors.primary : null,
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    current
                        ? 'Current address'
                        : entry.own.chain == Chain.receive
                            ? entry.own.index < _list!.first.own.index ? 'Old address' : 'Other address'
                            : 'Change (coins that came back after a payment)',
                    style: TextStyle(
                        color: current ? S256Colors.primary : S256Colors.textLight, fontSize: 12),
                  ),
                  const SizedBox(height: 4),
                  Text(address,
                      style: const TextStyle(
                          fontFamily: S256Theme.mono, color: S256Colors.text, fontSize: 13)),
                  const SizedBox(height: 4),
                  Text(
                    sats == null
                        ? 'Balance unavailable'
                        : '${(sats / 1e8).toStringAsFixed(8)} S256',
                    style: TextStyle(
                        fontFamily: S256Theme.mono,
                        color: (sats ?? 0) > 0 ? S256Colors.accent : S256Colors.textLight,
                        fontSize: 13),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Copy address',
              icon: const Icon(Icons.copy_rounded, size: 18, color: S256Colors.primary),
              onPressed: () {
                Clipboard.setData(ClipboardData(text: address));
                ScaffoldMessenger.of(context)
                    .showSnackBar(const SnackBar(content: Text('Address copied')));
              },
            ),
          ],
        ),
      ),
    );
  }
}
