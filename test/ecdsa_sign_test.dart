import 'dart:typed_data';

import 'package:bip32/bip32.dart' as bip32;
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:s256_web_wallet/services/ecdsa_sign.dart';

void main() {
  final key = Uint8List.fromList(sha256.convert([1]).bytes);
  final node = bip32.BIP32.fromPrivateKey(key, Uint8List(32));
  Uint8List hash(int seed, int i) =>
      Uint8List.fromList(sha256.convert([seed, i & 255, (i >> 8) & 255, i >> 16]).bytes);

  test('the same bytes as bip32 for ordinary signatures', () {
    for (var i = 0; i < 300; i++) {
      expect(ecdsaSign(hash(9, i), key), node.sign(hash(9, i)));
    }
  });

  // Found by signing 73,783 hashes: bip32 throws on each of these.
  for (final (seed, i) in [(3, 8685), (4, 3130), (5, 8062), (5, 9329)]) {
    test('an r or s starting with two zero bytes ($seed, $i)', () {
      expect(() => node.sign(hash(seed, i)), throwsStateError);
      final signature = ecdsaSign(hash(seed, i), key);
      expect(node.verify(hash(seed, i), signature), isTrue);
    });
  }
}
