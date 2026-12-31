// The vault of the web wallet 3.2.0, unchanged (commit 3a8c1bd). Only for the tests:
// copies saved by 3.2.0 and by the current version must open in both.
// "Remember Wallet On This Device": the wallet's seed phrase or WIF is kept in
// the browser, locked with a password the user chooses. The key that opens it
// is made from that password (PBKDF2-SHA256, 600,000 rounds, a random salt per
// device) and exists only in memory while the wallet is open; nothing in the
// app's code can open the stored copy.
//
// Plain Dart: the storage and the cipher are passed in, so the rules here
// (expiry, wrong passwords, moving old copies over) run in the VM tests. The
// browser uses localStorage and Web Crypto (web_crypto_cipher.dart).
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

/// Where the locked copy is kept (localStorage in the browser).
abstract class VaultStore {
  String? read(String key);
  void write(String key, String value);
  void remove(String key);
}

/// PBKDF2-SHA256 and AES-256-GCM (16-byte tag appended to the ciphertext).
abstract class VaultCipher {
  Future<Object> deriveKey(String password, Uint8List salt, int iterations);
  Future<Uint8List> seal(Object key, Uint8List nonce, Uint8List plaintext);

  /// Null when the key is wrong or the data was changed.
  Future<Uint8List?> open(Object key, Uint8List nonce, Uint8List ciphertext);
}

enum VaultState {
  /// Nothing remembered.
  none,

  /// A locked copy that a password opens.
  locked,

  /// A copy saved by 3.1.x and earlier, locked with the key that was built
  /// into the app. Opened once more to move it to a password.
  legacy,
}

sealed class UnlockResult {
  const UnlockResult();
}

class Unlocked extends UnlockResult {
  final String type; // 'seed' or 'wif'
  final String value;
  const Unlocked(this.type, this.value);
}

class WrongPassword extends UnlockResult {
  final int triesLeft;
  const WrongPassword(this.triesLeft);
}

/// Too many wrong passwords, expired, or unreadable: the copy was deleted.
class Forgotten extends UnlockResult {
  const Forgotten();
}

class SessionVault {
  static const String storageKey = 's256_persistent_session';
  // Set to '1' by 3.1.x while "Remember" was on. Read once, then removed.
  static const String legacyFlagKey = 's256_persistent_session_enabled';

  static const int defaultIterations = 600000;
  static const Duration ttl = Duration(days: 7);
  static const int maxFailures = 5;
  static const int minPasswordLength = 8;

  final VaultStore _store;
  final VaultCipher _cipher;
  final DateTime Function() _now;
  final Random _random;
  final int _iterations;

  Object? _key;
  Uint8List? _salt;
  int _keyIterations = 0;

  SessionVault(
    this._store,
    this._cipher, {
    DateTime Function()? now,
    Random? random,
    int iterations = defaultIterations,
  })  : _now = now ?? DateTime.now,
        _random = random ?? Random.secure(),
        _iterations = iterations;

  /// The wallet is open and its copy can be updated without the password.
  bool get isOpen => _key != null;

  /// What is stored now. An expired or unreadable copy is deleted here.
  VaultState get state {
    final raw = _store.read(storageKey);
    if (raw == null || raw.isEmpty) return VaultState.none;
    final env = _parse(raw);
    if (env == null) {
      forget();
      return VaultState.none;
    }
    final v = env['v'];
    if (v == 1) return VaultState.legacy;
    if (v == 2 && _envelopeValid(env) && !_expired(env)) return VaultState.locked;
    forget();
    return VaultState.none;
  }

  /// Locks [type]/[value] with [password], replacing whatever was stored.
  Future<void> lock(String type, String value, String password) async {
    final salt = _bytes(16);
    final key = await _cipher.deriveKey(password, salt, _iterations);
    _key = key;
    _salt = salt;
    _keyIterations = _iterations;
    await _write(type, value);
    _store.remove(legacyFlagKey);
  }

  /// Opens the stored copy. Wrong passwords are counted; after [maxFailures]
  /// the copy is deleted.
  Future<UnlockResult> unlock(String password) async {
    if (state != VaultState.locked) return const Forgotten();
    final env = _parse(_store.read(storageKey)!)!;
    final salt = base64Decode(env['s'] as String);
    final iterations = env['i'] as int;
    final key = await _cipher.deriveKey(password, salt, iterations);
    final plain = await _cipher.open(
      key,
      base64Decode(env['n'] as String),
      base64Decode(env['c'] as String),
    );
    if (plain == null) {
      final failures = ((env['f'] as int?) ?? 0) + 1;
      if (failures >= maxFailures) {
        forget();
        return const Forgotten();
      }
      env['f'] = failures;
      _store.write(storageKey, jsonEncode(env));
      return WrongPassword(maxFailures - failures);
    }
    final payload = _payload(plain);
    if (payload == null) {
      forget();
      return const Forgotten();
    }
    _key = key;
    _salt = Uint8List.fromList(salt);
    _keyIterations = iterations;
    // Sliding expiry and a fresh failure count: written again, same key.
    await _write(payload.type, payload.value);
    return payload;
  }

  /// Stores [type]/[value] with the key of the open wallet (after a wallet
  /// migration, for example). False when no wallet is open.
  Future<bool> update(String type, String value) async {
    if (_key == null) return false;
    await _write(type, value);
    return true;
  }

  /// Deletes the stored copy (and an old 3.1.x one) and closes the key.
  void forget() {
    _key = null;
    _salt = null;
    _store.remove(storageKey);
    _store.remove(legacyFlagKey);
  }

  /// Closes the key but keeps the stored copy (back to the unlock screen).
  void close() {
    _key = null;
    _salt = null;
  }

  /// Opens a copy saved by 3.1.x with the key that was built into the app.
  /// Null when there is none, "Remember" was off, it expired or it cannot be
  /// read; the caller then forgets it.
  Unlocked? readLegacy(String secretHex) {
    if (_store.read(legacyFlagKey) != '1') return null;
    if (!RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(secretHex)) return null;
    final raw = _store.read(storageKey);
    if (raw == null) return null;
    final env = _parse(raw);
    if (env == null || env['v'] != 1) return null;
    try {
      final key = Uint8List(32);
      for (var i = 0; i < 32; i++) {
        key[i] = int.parse(secretHex.substring(i * 2, i * 2 + 2), radix: 16);
      }
      final nonce = base64Decode(env['n'] as String);
      final input = base64Decode(env['c'] as String);
      final gcm = GCMBlockCipher(AESEngine())
        ..init(false, AEADParameters(KeyParameter(key), 128, nonce, Uint8List(0)));
      final out = Uint8List(gcm.getOutputSize(input.length));
      final n = gcm.processBytes(input, 0, input.length, out, 0);
      final len = n + gcm.doFinal(out, n);
      final decoded = jsonDecode(utf8.decode(out.sublist(0, len)));
      if (decoded is! Map) return null;
      final savedAt = DateTime.tryParse('${decoded['savedAt']}');
      if (savedAt == null || _now().difference(savedAt) > ttl) return null;
      final type = decoded['type'];
      final value = decoded['value'];
      if ((type != 'seed' && type != 'wif') || value is! String || value.isEmpty) {
        return null;
      }
      return Unlocked(type as String, value);
    } catch (_) {
      return null;
    }
  }

  // ---------- internals ----------

  Future<void> _write(String type, String value) async {
    final nonce = _bytes(12);
    final plain = Uint8List.fromList(utf8.encode(jsonEncode({'type': type, 'value': value})));
    final sealed = await _cipher.seal(_key!, nonce, plain);
    _store.write(
      storageKey,
      jsonEncode({
        'v': 2,
        'kdf': 'PBKDF2-SHA256',
        'i': _keyIterations,
        's': base64Encode(_salt!),
        'n': base64Encode(nonce),
        'c': base64Encode(sealed),
        't': _now().millisecondsSinceEpoch,
        'f': 0,
      }),
    );
  }

  Unlocked? _payload(Uint8List plain) {
    try {
      final decoded = jsonDecode(utf8.decode(plain));
      if (decoded is! Map) return null;
      final type = decoded['type'];
      final value = decoded['value'];
      if ((type != 'seed' && type != 'wif') || value is! String || value.isEmpty) {
        return null;
      }
      return Unlocked(type as String, value);
    } catch (_) {
      return null;
    }
  }

  Map<String, dynamic>? _parse(String raw) {
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  bool _envelopeValid(Map<String, dynamic> env) {
    final i = env['i'];
    // A stored round count is never trusted below what this app writes (the
    // tests write fewer) or so high that unlocking would hang the page.
    final minRounds = _iterations < 100000 ? _iterations : 100000;
    if (env['kdf'] != 'PBKDF2-SHA256' || i is! int || i < minRounds || i > 10000000) {
      return false;
    }
    if (env['s'] is! String || env['n'] is! String || env['c'] is! String) return false;
    if (env['t'] is! int || (env['f'] != null && env['f'] is! int)) return false;
    try {
      return base64Decode(env['s']).length == 16 && base64Decode(env['n']).length == 12;
    } catch (_) {
      return false;
    }
  }

  bool _expired(Map<String, dynamic> env) {
    final savedAt = DateTime.fromMillisecondsSinceEpoch(env['t'] as int);
    return _now().difference(savedAt) > ttl;
  }

  Uint8List _bytes(int n) {
    final out = Uint8List(n);
    for (var i = 0; i < n; i++) {
      out[i] = _random.nextInt(256);
    }
    return out;
  }
}
