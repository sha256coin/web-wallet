// The help texts of the Android and the web wallet. This file is the same in
// both, and it needs no connection.

/// Under the receive address of a seed phrase wallet.
const String addressNote =
    'Your address may change after you send coins. This is normal and keeps your '
    'coins safer. Your old addresses still work, and your recovery phrase covers '
    'all of them.';

/// While this device could never ask the explorer which addresses were used.
const String incompleteBalanceNote =
    'Your balance may be incomplete until the explorer answers. This device could '
    'not look up all addresses of your wallet yet. Your coins are safe. Please '
    'refresh again in a few minutes.';

const String olderPaymentsNote =
    'Older payments not shown. Your balance includes them.';

String historyUnavailableNote({required bool balanceIncomplete}) => balanceIncomplete
    ? 'The explorer cannot be reached right now.'
    : 'The explorer cannot be reached right now. Your balance does not depend on it.';

/// Question and answer.
const List<(String, String)> faq = [
  (
    'Why did my address change?',
    'You sent coins from the old one. A fresh address protects you better.',
  ),
  (
    'Do my old addresses still work?',
    'Yes, always. Coins sent there show up in your balance.',
  ),
  (
    'Do I need a new backup?',
    'No. The same recovery phrase (your 12 or 24 words, also called seed phrase) '
        'restores everything.',
  ),
  (
    'Why does the explorer show less than my wallet?',
    'It shows one address at a time. Your wallet adds them all up.',
  ),
  (
    'Why is my balance lower on another device?',
    'Update the app there. Older versions check only the first address.',
  ),
  (
    'I use a private key (WIF), what changes?',
    'Your wallet keeps its single address.',
  ),
  (
    'Is my private key (WIF) enough as a backup of a recovery phrase wallet?',
    'No. It covers only one address, so keep the recovery phrase.',
  ),
  (
    'It says "status unknown" after sending. What now?',
    'Don\'t create a new payment. The app checks whether the first one went through.',
  ),
  (
    'Can I restore in another wallet app?',
    'Only in one that supports S256 and lets you enter the paths yourself. Keep your '
        'coins here until you see the right balance there.\n\n'
        'Receiving: m/44\'/0\'/0\'/0/n\n'
        'Change: m/44\'/0\'/0\'/1/n\n'
        'Address type: native SegWit (P2WPKH, bech32), starting with s2\n'
        'Recovery phrase: BIP39, without a passphrase\n\n'
        'Many apps use m/84\' for this address type. With that path they show an '
        'empty wallet.',
  ),
];
