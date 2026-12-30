import 'dart:typed_data';

import 'package:bip32/bip32.dart' as bip32;
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hex/hex.dart';

import 'package:s256_web_wallet/services/ecdsa_sign.dart';
import 'package:s256_web_wallet/services/s256_signer.dart';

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

  // The transaction the released wallets (Android 1.7.2, web 3.2.0) cannot sign.
  // S256 Core 3.1.0 verified these bytes: signrawtransactionwithkey <raw> [] with
  // the coin below as prevtx answers "complete": true.
  test('a whole transaction whose signature has a short s', () {
    const raw =
      '0100000000010111111111111111111111111111111111111111111111111111111111111111110000000000ff'
      'ffffff010aa0f505000000001600146bc51b33e9f3626944eb879147e18111581f8f9b024530420220785448fb'
      'e1407a0340dff42a8af737c6d4d2450eed3c1f8ef62730ad7648170c021e23c07b60f36ec4dc159ee440c464c5'
      'ce7e3fa022a054c41efc74f5849af1012102d415b187c6e7ce9da46ac888d20df20737d6f16a41639e68ea0553'
      '11e1535dd900000000';
    final body = [S256Signer.networkPrefix, ...key, 1];
    final check = sha256.convert(sha256.convert(body).bytes).bytes.sublist(0, 4);
    final wif = S256Signer.base58.encode(Uint8List.fromList([...body, ...check]));
    final script = Uint8List.fromList(HEX.decode('00146bc51b33e9f3626944eb879147e18111581f8f9b'));
    String sign() => S256Signer.signTransaction(
          inputs: [S256TxInput(txid: '11' * 32, vout: 0, scriptPubKey: script, satoshis: 100000000)],
          outputs: [S256TxOutput(scriptPubKey: script, satoshis: 99990000 - 6630)],
          wif: wif,
        );
    expect(sign(), raw);
  });
}
