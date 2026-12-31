// The remembered wallet's cipher in the browser: Web Crypto, so the 600,000
// PBKDF2 rounds run natively, and the key is a non-extractable CryptoKey
// that never appears as bytes in the page.
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'session_vault.dart';

class WebCryptoCipher implements VaultCipher {
  web.SubtleCrypto get _subtle => web.window.crypto.subtle;

  JSObject _obj(Map<String, JSAny> fields) {
    final o = JSObject();
    fields.forEach((k, v) => o.setProperty(k.toJS, v));
    return o;
  }

  JSArray<JSString> _uses(List<String> uses) => uses.map((u) => u.toJS).toList().toJS;

  @override
  Future<Object> deriveKey(String password, Uint8List salt, int iterations) async {
    final base = await _subtle
        .importKey(
          'raw',
          Uint8List.fromList(utf8.encode(password)).toJS,
          _obj({'name': 'PBKDF2'.toJS}),
          false,
          _uses(['deriveKey']),
        )
        .toDart;
    final key = await _subtle
        .deriveKey(
          _obj({
            'name': 'PBKDF2'.toJS,
            'salt': salt.toJS,
            'iterations': iterations.toJS,
            'hash': 'SHA-256'.toJS,
          }),
          base,
          _obj({'name': 'AES-GCM'.toJS, 'length': 256.toJS}),
          false,
          _uses(['encrypt', 'decrypt']),
        )
        .toDart;
    return key as web.CryptoKey;
  }

  @override
  Future<Uint8List> seal(Object key, Uint8List nonce, Uint8List plaintext) async {
    final out = await _subtle
        .encrypt(
          _obj({'name': 'AES-GCM'.toJS, 'iv': nonce.toJS}),
          key as web.CryptoKey,
          plaintext.toJS,
        )
        .toDart;
    return (out as JSArrayBuffer).toDart.asUint8List();
  }

  @override
  Future<Uint8List?> open(Object key, Uint8List nonce, Uint8List ciphertext) async {
    try {
      final out = await _subtle
          .decrypt(
            _obj({'name': 'AES-GCM'.toJS, 'iv': nonce.toJS}),
            key as web.CryptoKey,
            ciphertext.toJS,
          )
          .toDart;
      return (out as JSArrayBuffer).toDart.asUint8List();
    } catch (e) {
      // Wrong password or changed data. Anything else is no answer.
      if ('$e'.contains('OperationError')) return null;
      rethrow;
    }
  }
}
