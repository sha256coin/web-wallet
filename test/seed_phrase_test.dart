import 'package:flutter_test/flutter_test.dart';
import 'package:s256_web_wallet/services/seed_phrase.dart';
import 'package:s256_web_wallet/services/wallet_service.dart';

void main() {
  final service = WalletService();
  final phrase = '${'abandon ' * 11}about';
  const address = 's21qmxrw6qdh5g3ztfcwm0et5l8mvws4eva20fdh95';

  final typed = {
    'as is': phrase,
    'capital first letter': phrase.replaceFirst('a', 'A'),
    'all capitals': phrase.toUpperCase(),
    'extra spaces': '  ${phrase.replaceAll(' ', '   ')}  ',
    'line breaks and tabs': '\n${phrase.replaceFirst(' ', '\r\n').replaceFirst(' ', '\t')}\n',
  };
  typed.forEach((name, input) {
    test('$name: the same address, and the tidied phrase is kept', () async {
      expect(looksLikeSeedPhrase(input), isTrue);
      expect(seedPhraseProblem(input), isNull);
      final wallet = await service.getWalletFromMnemonic(input);
      expect(wallet!['address'], address);
      expect(wallet['mnemonic'], phrase);
    });
  });

  test('wrong phrases are still refused, each with its reason', () async {
    final wrong = {
      phrase.replaceFirst('about', 'abuot'): 'word 12 is not a seed phrase word',
      phrase.replaceFirst('about', 'ability'): 'wrong order', // the checksum
      '${'abandon ' * 10}about': 'has 11 words',
      '$phrase about': 'has 13 words',
      'abandon': 'has 1 word.',
    };
    for (final MapEntry(key: input, value: reason) in wrong.entries) {
      expect(looksLikeSeedPhrase(input), isTrue, reason: input);
      expect(seedPhraseProblem(input), allOf(startsWith('This seed phrase is wrong'), contains(reason)));
      expect(await service.getWalletFromMnemonic(input), isNull, reason: input);
    }
  });

  test('a private key is never taken for a seed phrase, also not when broken', () {
    for (var i = 0; i < 200; i++) {
      final wif = service.generateNewWallet()['privateKey']!;
      expect(looksLikeSeedPhrase(wif), isFalse);
      expect(looksLikeSeedPhrase('${wif.substring(0, 26)} ${wif.substring(26)}'), isFalse);
    }
  });

  test('only a wallet with a seed phrase is told that the seed is the backup', () {
    expect(privateKeyBackupNote(hasSeedPhrase: true), contains('Seed Phrase is the primary backup'));
    expect(privateKeyBackupNote(hasSeedPhrase: false),
        allOf(contains('no seed phrase'), contains('only backup'), isNot(contains('derived'))));
  });
}
