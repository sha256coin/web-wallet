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

  /// Null when the key is wrong or the data was changed. Any other problem
  /// throws: it is not a wrong password.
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

  /// A copy that cannot be read. Kept until the user deletes or replaces it.
  damaged,

  /// A copy saved by a newer version of the web wallet. Kept as well.
  newer,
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

/// Too many wrong passwords, or expired: the copy was deleted.
class Forgotten extends UnlockResult {
  const Forgotten();
}

/// The password was right, but the copy holds no wallet this version can open.
/// The copy stays.
class Unusable extends UnlockResult {
  const Unusable();
}

/// The password could not be checked. The copy stays and no try is counted.
class NotChecked extends UnlockResult {
  const NotChecked();
}

/// The browser did not keep what was written (storage full or blocked).
class NotSaved implements Exception {
  const NotSaved();
}

/// There is a copy that the user was not asked about. Nothing was replaced.
class CopyExists implements Exception {
  const CopyExists();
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

  /// The stored copy as it is, or null. Shown to the user as "a remembered
  /// wallet" and handed to [lock] when it may be replaced.
  String? get stored {
    final raw = _store.read(storageKey);
    return raw == null || raw.isEmpty ? null : raw;
  }

  /// The stored copy is the one of the open wallet: it was saved or opened here
  /// and no other tab has deleted or replaced it since.
  bool get isOpen {
    if (_key == null) return false;
    final raw = stored;
    return raw != null && _parse(raw)?['s'] == base64Encode(_salt!);
  }

  /// What is stored now. Only an expired copy is deleted here.
  VaultState get state {
    final raw = stored;
    if (raw == null) return VaultState.none;
    final env = _parse(raw);
    final v = env?['v'];
    if (v == 1) return VaultState.legacy;
    if (v is int && v > 2) return VaultState.newer;
    if (v != 2 || !_envelopeValid(env!)) return VaultState.damaged;
    if (!_expired(env)) return VaultState.locked;
    forget();
    return VaultState.none;
  }

  /// Wrong passwords left before a locked copy is deleted.
  int get triesLeft => maxFailures - _failures(stored == null ? null : _parse(stored!));

  /// Locks [type]/[value] with [password] and checks that it was kept. A copy
  /// that is not the one of the open wallet is replaced only when it is
  /// [replacing], the one the user agreed to replace: otherwise [CopyExists].
  /// Throws [NotSaved] when the browser did not keep it.
  Future<void> lock(String type, String value, String password, {String? replacing}) async {
    final salt = _bytes(16);
    final key = await _cipher.deriveKey(password, salt, _iterations);
    final sealed = await _seal(type, value, key, salt, _iterations);
    final there = stored;
    if (there != null && there != replacing && !isOpen) throw const CopyExists();
    if (!_keep(sealed)) throw const NotSaved();
    _key = key;
    _salt = salt;
    _keyIterations = _iterations;
    _store.remove(legacyFlagKey);
  }

  /// Opens the stored copy. Wrong passwords are counted; after [maxFailures]
  /// the copy is deleted.
  Future<UnlockResult> unlock(String password) async {
    if (state != VaultState.locked) {
      return stored == null ? const Forgotten() : const Unusable();
    }
    final asked = _parse(stored!)!;
    final salt = base64Decode(asked['s'] as String);
    final iterations = asked['i'] as int;
    final Object key;
    final Uint8List? plain;
    try {
      key = await _cipher.deriveKey(password, salt, iterations);
      plain = await _cipher.open(
        key,
        base64Decode(asked['n'] as String),
        base64Decode(asked['c'] as String),
      );
    } catch (_) {
      return const NotChecked();
    }
    // Another tab may have written meanwhile. Its copy is neither counted
    // against nor overwritten.
    final raw = stored;
    final env = raw == null ? null : _parse(raw);
    final same = env != null && env['c'] == asked['c'];
    if (plain == null) {
      if (raw == null) return const Forgotten();
      if (!same) return const NotChecked();
      final failures = _failures(env) + 1;
      if (failures >= maxFailures) {
        forget();
        return const Forgotten();
      }
      env['f'] = failures;
      _store.write(storageKey, jsonEncode(env));
      return WrongPassword(maxFailures - failures);
    }
    final payload = _payload(plain);
    if (payload == null) return const Unusable();
    _key = key;
    _salt = Uint8List.fromList(salt);
    _keyIterations = iterations;
    // Sliding expiry and a fresh failure count: written again, same key. The
    // old copy is still good when this fails.
    if (same) await update(payload.type, payload.value);
    return payload;
  }

  /// Stores [type]/[value] with the key of the open wallet (after a wallet
  /// migration, for example). False when it was not kept, or when the stored
  /// copy is not the one of the open wallet.
  Future<bool> update(String type, String value) async {
    if (!isOpen) return false;
    try {
      final sealed = await _seal(type, value, _key!, _salt!, _keyIterations);
      return isOpen && _keep(sealed);
    } catch (_) {
      return false;
    }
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
  /// [Forgotten], and deleted, when "Remember" was off or it expired;
  /// [Unusable] when it cannot be read.
  UnlockResult readLegacy(String secretHex) {
    if (_store.read(legacyFlagKey) != '1') return _forgotten();
    if (!RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(secretHex)) return const Unusable();
    final raw = stored;
    if (raw == null) return const Forgotten();
    final env = _parse(raw);
    if (env == null || env['v'] != 1) return const Unusable();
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
      if (decoded is! Map) return const Unusable();
      final savedAt = DateTime.tryParse('${decoded['savedAt']}');
      if (savedAt == null) return const Unusable();
      if (_now().difference(savedAt) > ttl) return _forgotten();
      final type = decoded['type'];
      final value = decoded['value'];
      if ((type != 'seed' && type != 'wif') || value is! String || value.isEmpty) {
        return const Unusable();
      }
      return Unlocked(type as String, value);
    } catch (_) {
      return const Unusable();
    }
  }

  Forgotten _forgotten() {
    forget();
    return const Forgotten();
  }

  // ---------- internals ----------

  Future<String> _seal(String type, String value, Object key, Uint8List salt, int iterations) async {
    final nonce = _bytes(12);
    final plain = Uint8List.fromList(utf8.encode(jsonEncode({'type': type, 'value': value})));
    final sealed = await _cipher.seal(key, nonce, plain);
    // Opened once before it replaces anything.
    final opened = await _cipher.open(key, nonce, sealed);
    final back = opened == null ? null : _payload(opened);
    if (back == null || back.type != type || back.value != value) throw const NotSaved();
    return jsonEncode({
      'v': 2,
      'kdf': 'PBKDF2-SHA256',
      'i': iterations,
      's': base64Encode(salt),
      'n': base64Encode(nonce),
      'c': base64Encode(sealed),
      't': _now().millisecondsSinceEpoch,
      'f': 0,
    });
  }

  bool _keep(String sealed) {
    _store.write(storageKey, sealed);
    return _store.read(storageKey) == sealed;
  }

  int _failures(Map<String, dynamic>? env) => switch (env?['f']) { final int f => f, _ => 0 };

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
      return base64Decode(env['s']).length == 16 &&
          base64Decode(env['n']).length == 12 &&
          base64Decode(env['c']).length > 16; // the tag alone is 16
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
