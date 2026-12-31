import 'package:bip39/bip39.dart' as bip39;
// ignore: implementation_imports
import 'package:bip39/src/wordlists/english.dart' show WORDLIST;

/// A typed seed phrase as BIP39 wants it: small letters, one space between
/// words. Never use this on a private key, where capitals matter.
String normalizeSeedPhrase(String input) =>
    input.trim().toLowerCase().split(RegExp(r'\s+')).join(' ');

/// Whether [input] was meant as a seed phrase and not as a private key: words,
/// and no long piece of a key.
bool looksLikeSeedPhrase(String input) {
  final words = input.trim().split(RegExp(r'\s+'));
  if (words.any((w) => w.length > 20)) return false;
  return words.length > 1 || RegExp(r'^[a-zA-Z]+$').hasMatch(words.single);
}

/// What is wrong with a seed phrase, in simple words, or null when it is right.
String? seedPhraseProblem(String input) {
  final phrase = normalizeSeedPhrase(input);
  final words = phrase.isEmpty ? <String>[] : phrase.split(' ');
  if (!const [12, 15, 18, 21, 24].contains(words.length)) {
    return 'This seed phrase is wrong: it has ${words.length} ${words.length == 1 ? 'word' : 'words'}. '
        'A seed phrase has 12 or 24 words.';
  }
  final wrong = words.indexWhere((w) => !WORDLIST.contains(w));
  if (wrong >= 0) {
    return 'This seed phrase is wrong: word ${wrong + 1} is not a seed phrase word. Check its spelling.';
  }
  if (!bip39.validateMnemonic(phrase)) {
    return 'This seed phrase is wrong: a word is not the right one, or the words are in the wrong order.';
  }
  return null;
}

/// What the private key is worth as a backup.
String privateKeyBackupNote({required bool hasSeedPhrase}) => hasSeedPhrase
    ? 'This private key (WIF) is not enough as a backup. It covers only the first address '
        'of your wallet, and your coins can be on others. Keep your seed phrase.'
    : 'This wallet has no seed phrase. The private key is its only backup: '
        'if you lose it, nobody can recover your coins.';
