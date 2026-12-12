// The vault's cipher in plain Dart (pointycastle): PBKDF2-SHA256 and
// AES-256-GCM with the tag appended, the same format Web Crypto writes. The VM
// tests run the vault on it, and the browser test checks that Web Crypto and
// this one open each other's data.
import 'dart:convert';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';
import 'package:s256_web_wallet/services/session_vault.dart';

class ReferenceVaultCipher implements VaultCipher {
  @override
  Future<Object> deriveKey(String password, Uint8List salt, int iterations) async {
    final kdf = PBKDF2KeyDerivator(HMac(SHA256Digest(), 64))
      ..init(Pbkdf2Parameters(salt, iterations, 32));
    return kdf.process(Uint8List.fromList(utf8.encode(password)));
  }

  Uint8List _gcm(bool encrypt, Object key, Uint8List nonce, Uint8List input) {
    final cipher = GCMBlockCipher(AESEngine())
      ..init(encrypt, AEADParameters(KeyParameter(key as Uint8List), 128, nonce, Uint8List(0)));
    final out = Uint8List(cipher.getOutputSize(input.length));
    final n = cipher.processBytes(input, 0, input.length, out, 0);
    final len = n + cipher.doFinal(out, n);
    return out.sublist(0, len);
  }

  @override
  Future<Uint8List> seal(Object key, Uint8List nonce, Uint8List plaintext) async =>
      _gcm(true, key, nonce, plaintext);

  @override
  Future<Uint8List?> open(Object key, Uint8List nonce, Uint8List ciphertext) async {
    try {
      return _gcm(false, key, nonce, ciphertext);
    } catch (_) {
      return null;
    }
  }
}

class MemoryStore implements VaultStore {
  final Map<String, String> data = {};

  @override
  String? read(String key) => data[key];

  @override
  void write(String key, String value) => data[key] = value;

  @override
  void remove(String key) => data.remove(key);
}

/// A copy as 3.1.x wrote it: AES-256-GCM with the built-in key, envelope v1.
String legacyBlob(String secretHex, Map<String, String> payload, {List<int>? nonce}) {
  final key = Uint8List(32);
  for (var i = 0; i < 32; i++) {
    key[i] = int.parse(secretHex.substring(i * 2, i * 2 + 2), radix: 16);
  }
  final iv = Uint8List.fromList(nonce ?? List.generate(12, (i) => i + 1));
  final cipher = GCMBlockCipher(AESEngine())
    ..init(true, AEADParameters(KeyParameter(key), 128, iv, Uint8List(0)));
  final input = Uint8List.fromList(utf8.encode(jsonEncode(payload)));
  final out = Uint8List(cipher.getOutputSize(input.length));
  final n = cipher.processBytes(input, 0, input.length, out, 0);
  final len = n + cipher.doFinal(out, n);
  return jsonEncode({'v': 1, 'n': base64Encode(iv), 'c': base64Encode(out.sublist(0, len))});
}
