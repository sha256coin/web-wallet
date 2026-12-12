// Known-answer and golden tests for everything the wallet takes from
// pointycastle (directly and through bip32/bip39): RIPEMD-160, AES-GCM, PBKDF2 /
// HMAC-SHA512 / secp256k1 / ECDSA. The golden file was recorded with
// pointycastle 3.9.1, the version live when this was written; a newer
// pointycastle must give byte-identical results.
//
// Runs on the VM and in a real browser (the wallet itself runs as JavaScript,
// where integer maths differs):
//   flutter test test/crypto_golden_test.dart
//   flutter test --platform chrome test/crypto_golden_test.dart
// To re-record (only after deciding the old values were wrong), print the new
// values with --dart-define=GOLDEN_PRINT=true and paste them into
// test/golden/crypto_golden.dart.
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hex/hex.dart';
import 'package:bip39/bip39.dart' as bip39;
import 'package:pointycastle/export.dart';
import 'package:s256_web_wallet/services/s256_signer.dart';
import 'package:s256_web_wallet/services/wallet_service.dart';

import 'golden/crypto_golden.dart';

const _mnemonics = [
  'abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about',
  'legal winner thank year wave sausage worth useful legal winner thank yellow',
  'letter advice cage absurd amount doctor acoustic avoid letter advice cage absurd amount doctor acoustic avoid letter advice cage absurd amount doctor acoustic bless',
];

// The AES-GCM calls behind remembered wallets (session_vault.dart; 3.1.x copies).
Uint8List _gcm(bool encrypt, Uint8List key, Uint8List nonce, Uint8List input) {
  final cipher = GCMBlockCipher(AESEngine())
    ..init(encrypt, AEADParameters(KeyParameter(key), 128, nonce, Uint8List(0)));
  final out = Uint8List(cipher.getOutputSize(input.length));
  final n = cipher.processBytes(input, 0, input.length, out, 0);
  final len = n + cipher.doFinal(out, n);
  return out.sublist(0, len);
}

Uint8List _h(String hex) => Uint8List.fromList(HEX.decode(hex));

Future<Map<String, String>> _compute() async {
  final out = <String, String>{};
  final ws = WalletService();

  for (var i = 0; i < _mnemonics.length; i++) {
    out['seed$i'] = bip39.mnemonicToSeedHex(_mnemonics[i]);
    final w = (await ws.getWalletFromMnemonic(_mnemonics[i]))!;
    out['wif$i'] = w['privateKey']!;
    out['address$i'] = w['address']!;
    out['addressFromWif$i'] = ws.getAddressFromWif(w['privateKey']!)!;
  }

  // A fully signed transaction (ECDSA, RFC 6979): deterministic.
  final w0 = (await ws.getWalletFromMnemonic(_mnemonics[0]))!;
  final w1 = (await ws.getWalletFromMnemonic(_mnemonics[1]))!;
  final inputs = [
    S256TxInput(
      txid: 'aa' * 32,
      vout: 0,
      scriptPubKey: S256Signer.scriptFromAddress(w0['address']!),
      satoshis: 250000000,
    ),
    S256TxInput(
      txid: '0123456789abcdef' * 4,
      vout: 3,
      scriptPubKey: S256Signer.scriptFromAddress(w0['address']!),
      satoshis: 125000000,
    ),
  ];
  final outputs = [
    S256TxOutput(scriptPubKey: S256Signer.scriptFromAddress(w1['address']!), satoshis: 300000000),
    S256TxOutput(scriptPubKey: S256Signer.scriptFromAddress(w0['address']!), satoshis: 74990000),
  ];
  out['signedTx'] = S256Signer.signTransaction(inputs: inputs, outputs: outputs, wif: w0['privateKey']!);

  // The remembered-session cipher with a fixed key and nonce.
  final key = _h('${'00112233445566778899aabbccddeeff' * 2}');
  final nonce = _h('000102030405060708090a0b');
  final sealed = _gcm(true, key, nonce, Uint8List.fromList(utf8.encode('{"wif":"example","address":"s2example"}')));
  out['gcmSealed'] = HEX.encode(sealed);
  out['gcmOpened'] = utf8.decode(_gcm(false, key, nonce, sealed));
  return out;
}

void main() {
  group('known answers', () {
    test('RIPEMD-160 official vectors', () {
      String r(String s) => HEX.encode(RIPEMD160Digest().process(Uint8List.fromList(utf8.encode(s))));
      expect(r(''), '9c1185a5c5e9fc54612808977ee8f548b2258d31');
      expect(r('abc'), '8eb208f7e05d987a9b044a8e98c6b087f15a0bfc');
      expect(r('message digest'), '5d0689ef49d2fae572b881b123a85ffa21595f36');
    });

    test('AES-256-GCM, NIST test case 14', () {
      final sealed = _gcm(true, Uint8List(32), Uint8List(12), Uint8List(16));
      expect(HEX.encode(sealed), 'cea7403d4d606b6e074ec5d3baf39d18d0d1c8a799996bf0265b98b5d48ab919');
      expect(_gcm(false, Uint8List(32), Uint8List(12), sealed), Uint8List(16));
    });

    test('a tampered GCM message is rejected', () {
      final sealed = _gcm(true, Uint8List(32), Uint8List(12), Uint8List(16));
      sealed[3] ^= 1;
      expect(() => _gcm(false, Uint8List(32), Uint8List(12), sealed), throwsA(anything));
    });

    test('BIP39 seed (PBKDF2-HMAC-SHA512), checked against Python hashlib', () {
      expect(
        bip39.mnemonicToSeedHex(_mnemonics[0]),
        '5eb00bbddcf069084889a8ab9155568165f5c453ccb85e70811aaed6f6da5fc19a5ac40b389cd370d086206dec8aa6c43daea6690f20ad3d8d48b2d2ce9e38e4',
      );
    });
  });

  test('wallet outputs match the recorded golden values', () async {
    final now = await _compute();
    if (const bool.fromEnvironment('GOLDEN_PRINT')) {
      // ignore: avoid_print
      print('GOLDEN:${jsonEncode(now)}');
    }
    expect(now.keys.toSet(), cryptoGolden.keys.toSet());
    for (final k in cryptoGolden.keys) {
      expect(now[k], cryptoGolden[k], reason: k);
    }
  });
}
