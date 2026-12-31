// The remembered wallet's rules: locked with a password, wrong passwords
// counted, 7-day sliding expiry, and a copy saved by 3.1.x moved over once.
// Runs on the VM with the reference cipher and few PBKDF2 rounds; the browser
// test checks the real Web Crypto cipher.
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:s256_web_wallet/services/session_vault.dart';

import 'helpers/reference_vault_cipher.dart';
import 'helpers/session_vault_3_2_0.dart' as live;

const seed =
    'abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about';
const secret = '00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff';

/// The storage of the browser when it is full, or keeps something else.
class BadStore extends MemoryStore {
  bool full = false, garbles = false;
  @override
  void write(String key, String value) {
    if (!full) super.write(key, garbles ? value.substring(1) : value);
  }
}

class BadCipher extends ReferenceVaultCipher {
  bool noKeys = false, noOpen = false;
  void Function()? whileOpening; // another tab
  @override
  Future<Object> deriveKey(String password, Uint8List salt, int iterations) =>
      noKeys ? throw StateError('no Web Crypto') : super.deriveKey(password, salt, iterations);
  @override
  Future<Uint8List?> open(Object key, Uint8List nonce, Uint8List ciphertext) {
    whileOpening?.call();
    return noOpen ? throw StateError('out of memory') : super.open(key, nonce, ciphertext);
  }
}

class LiveCipher implements live.VaultCipher {
  final _c = ReferenceVaultCipher();
  @override
  Future<Object> deriveKey(String password, Uint8List salt, int iterations) => _c.deriveKey(password, salt, iterations);
  @override
  Future<Uint8List> seal(Object key, Uint8List nonce, Uint8List plaintext) => _c.seal(key, nonce, plaintext);
  @override
  Future<Uint8List?> open(Object key, Uint8List nonce, Uint8List ciphertext) => _c.open(key, nonce, ciphertext);
}

class LiveStore implements live.VaultStore {
  final MemoryStore s;
  LiveStore(this.s);
  @override
  String? read(String key) => s.read(key);
  @override
  void write(String key, String value) => s.write(key, value);
  @override
  void remove(String key) => s.remove(key);
}

void main() {
  late MemoryStore store;
  late DateTime now;

  SessionVault vault() => SessionVault(
        store,
        ReferenceVaultCipher(),
        now: () => now,
        random: Random(7),
        iterations: 1000,
      );

  Map<String, dynamic> envelope() => jsonDecode(store.data[SessionVault.storageKey]!);

  setUp(() {
    store = MemoryStore();
    now = DateTime.utc(2026, 12, 12, 12);
  });

  test('nothing stored', () {
    expect(vault().state, VaultState.none);
  });

  test('lock, then a new page unlocks it with the password', () async {
    final v = vault();
    await v.lock('seed', seed, 'correct horse');
    expect(v.isOpen, isTrue);

    final raw = store.data[SessionVault.storageKey]!;
    expect(raw, isNot(contains('abandon')));
    final env = envelope();
    expect(env['v'], 2);
    expect(env['kdf'], 'PBKDF2-SHA256');
    expect(env['i'], 1000);
    expect(base64Decode(env['s']), hasLength(16));
    expect(base64Decode(env['n']), hasLength(12));
    expect(env['f'], 0);

    final page2 = vault();
    expect(page2.isOpen, isFalse);
    expect(page2.state, VaultState.locked);
    final r = await page2.unlock('correct horse');
    expect(r, isA<Unlocked>());
    expect((r as Unlocked).type, 'seed');
    expect(r.value, seed);
    expect(page2.isOpen, isTrue);
  });

  test('each lock uses a new salt and nonce', () async {
    final v = vault();
    await v.lock('wif', 'KwDiBf89QgGbjEhKnhXJuH7LrciVrZi3qYjgd9M7rFU73sVHnoWn', 'password1');
    final a = envelope();
    await v.lock('wif', 'KwDiBf89QgGbjEhKnhXJuH7LrciVrZi3qYjgd9M7rFU73sVHnoWn', 'password1');
    final b = envelope();
    expect(a['s'], isNot(b['s']));
    expect(a['n'], isNot(b['n']));
    expect(a['c'], isNot(b['c']));
  });

  test('wrong passwords are counted; the fifth deletes the copy', () async {
    await vault().lock('seed', seed, 'correct horse');
    final v = vault();
    for (var left = 4; left >= 1; left--) {
      final r = await v.unlock('wrong');
      expect(r, isA<WrongPassword>());
      expect((r as WrongPassword).triesLeft, left);
      expect(v.isOpen, isFalse);
    }
    expect(await v.unlock('wrong'), isA<Forgotten>());
    expect(store.data, isEmpty);
    expect(v.state, VaultState.none);
    expect(await v.unlock('correct horse'), isA<Forgotten>());
  });

  test('the right password resets the count', () async {
    await vault().lock('seed', seed, 'correct horse');
    final v = vault();
    await v.unlock('wrong');
    await v.unlock('wrong');
    expect(envelope()['f'], 2);
    expect(await v.unlock('correct horse'), isA<Unlocked>());
    expect(envelope()['f'], 0);
  });

  test('expires 7 days after it was last opened', () async {
    await vault().lock('seed', seed, 'pw-12345');
    now = now.add(const Duration(days: 6));
    expect(await vault().unlock('pw-12345'), isA<Unlocked>()); // renews
    now = now.add(const Duration(days: 6)); // 12 days after locking
    expect(vault().state, VaultState.locked);
    now = now.add(const Duration(days: 1, minutes: 1));
    expect(vault().state, VaultState.none);
    expect(store.data, isEmpty);
  });

  test('update follows a changed wallet with the open key', () async {
    final v = vault();
    expect(await v.update('wif', 'x'), isFalse);
    await v.lock('seed', seed, 'pw-12345');
    final salt = envelope()['s'];
    expect(await v.update('seed', 'legal winner thank'), isTrue);
    expect(envelope()['s'], salt);
    final r = await vault().unlock('pw-12345') as Unlocked;
    expect(r.value, 'legal winner thank');
  });

  test('close keeps the copy, forget deletes it', () async {
    final v = vault();
    await v.lock('seed', seed, 'pw-12345');
    v.close();
    expect(v.isOpen, isFalse);
    expect(v.state, VaultState.locked);
    store.data[SessionVault.legacyFlagKey] = '1';
    v.forget();
    expect(store.data, isEmpty);
  });

  test('damaged copies and copies of a newer version stay, and are named', () async {
    await vault().lock('seed', seed, 'pw-12345');
    final hang = jsonEncode(envelope()..['i'] = 50000000); // would hang the page
    final short = jsonEncode(envelope()..['c'] = 'AAAA');
    for (final (raw, state) in [
      ('not json', VaultState.damaged),
      ('[]', VaultState.damaged),
      ('{"v":"2"}', VaultState.damaged),
      ('{"v":2,"kdf":"PBKDF2-SHA256","i":1000,"s":"AA==","n":"AA==","c":"AA==","t":0}', VaultState.damaged),
      (hang, VaultState.damaged),
      (short, VaultState.damaged),
      ('{"v":3}', VaultState.newer),
    ]) {
      store.data[SessionVault.storageKey] = raw;
      final v = vault();
      expect(v.state, state, reason: raw);
      expect(await v.unlock('pw-12345'), isA<Unusable>(), reason: raw);
      v.close();
      expect(store.data[SessionVault.storageKey], raw, reason: raw);
    }
  });

  test('the right password on a copy without a usable wallet: it stays, no try is counted', () async {
    await vault().lock('future type', seed, 'pw-12345').then((_) {}, onError: (Object _) {});
    expect(store.data, isEmpty, reason: 'this version does not write such a copy itself');
    final cipher = ReferenceVaultCipher();
    await vault().lock('seed', seed, 'pw-12345');
    final env = envelope();
    final key = await cipher.deriveKey('pw-12345', base64Decode(env['s']), 1000);
    env['c'] = base64Encode(await cipher.seal(
        key, base64Decode(env['n']), utf8.encode('{"type":"future","value":"x"}')));
    final raw = store.data[SessionVault.storageKey] = jsonEncode(env);
    expect(await vault().unlock('pw-12345'), isA<Unusable>());
    expect(store.data[SessionVault.storageKey], raw);
  });

  test('an error is not a wrong password', () async {
    await vault().lock('seed', seed, 'correct horse');
    final raw = store.data[SessionVault.storageKey];
    final cipher = BadCipher();
    final v = SessionVault(store, cipher, now: () => now, iterations: 1000);
    for (var i = 0; i < 6; i++) {
      cipher
        ..noKeys = i.isEven
        ..noOpen = i.isOdd;
      expect(await v.unlock('correct horse'), isA<NotChecked>());
    }
    expect(store.data[SessionVault.storageKey], raw);
    cipher.noKeys = cipher.noOpen = false;
    expect(await v.unlock('correct horse'), isA<Unlocked>());
  });

  test('tries left are known before a password is typed', () async {
    expect(vault().triesLeft, 5);
    await vault().lock('seed', seed, 'correct horse');
    for (var i = 0; i < 3; i++) {
      await vault().unlock('wrong');
    }
    expect(vault().triesLeft, 2);
  });

  group('saving', () {
    test('storage full or garbled: not on, and the copy before it stays', () async {
      final bad = BadStore();
      SessionVault v() => SessionVault(bad, ReferenceVaultCipher(), now: () => now, iterations: 1000);
      bad.full = true;
      final first = v();
      await expectLater(first.lock('seed', seed, 'pw-12345'), throwsA(isA<NotSaved>()));
      expect(first.isOpen, isFalse);
      bad.full = false;
      await v().lock('seed', seed, 'pw-12345');
      final old = bad.data[SessionVault.storageKey];
      bad.full = true;
      final second = v();
      await expectLater(second.lock('wif', 'x', 'other-pw', replacing: old), throwsA(isA<NotSaved>()));
      expect(second.isOpen, isFalse);
      expect(bad.data[SessionVault.storageKey], old);
      bad
        ..full = false
        ..garbles = true;
      await expectLater(v().lock('wif', 'x', 'other-pw', replacing: old), throwsA(isA<NotSaved>()));
    });

    test('an update that is not kept says so', () async {
      final bad = BadStore();
      final v = SessionVault(bad, ReferenceVaultCipher(), now: () => now, iterations: 1000);
      await v.lock('seed', seed, 'pw-12345');
      bad.full = true;
      expect(await v.update('seed', 'legal winner thank'), isFalse);
    });

    test('opening works although the renewal is not kept', () async {
      final bad = BadStore();
      SessionVault v() => SessionVault(bad, ReferenceVaultCipher(), now: () => now, iterations: 1000);
      await v().lock('seed', seed, 'pw-12345');
      bad.full = true;
      final next = v();
      expect(await next.unlock('pw-12345'), isA<Unlocked>());
      expect(next.isOpen, isTrue);
    });
  });

  group('another copy', () {
    test('is replaced only when it is the one that was agreed to', () async {
      await vault().lock('seed', seed, 'pw-12345');
      final first = store.data[SessionVault.storageKey]!;
      await expectLater(vault().lock('wif', 'x', 'other-pw'), throwsA(isA<CopyExists>()));
      await expectLater(vault().lock('wif', 'x', 'other-pw', replacing: 'seen before'), throwsA(isA<CopyExists>()));
      expect(store.data[SessionVault.storageKey], first);
      store.data[SessionVault.storageKey] = 'damaged';
      await expectLater(vault().lock('wif', 'x', 'other-pw'), throwsA(isA<CopyExists>()));
      await vault().lock('wif', 'x', 'other-pw', replacing: 'damaged');
      expect(await vault().unlock('other-pw'), isA<Unlocked>());
    });

    test('saved by another tab: this one is off, and does not overwrite it', () async {
      final a = vault();
      await a.lock('seed', seed, 'pw-12345');
      await SessionVault(store, ReferenceVaultCipher(), now: () => now, iterations: 1000)
          .lock('wif', 'x', 'other-pw', replacing: store.data[SessionVault.storageKey]);
      final other = store.data[SessionVault.storageKey];
      expect(a.isOpen, isFalse);
      expect(await a.update('seed', 'y'), isFalse);
      expect(store.data[SessionVault.storageKey], other);
    });

    test('saved while a password is being checked: neither counted against nor overwritten', () async {
      for (final password in ['pw-12345', 'wrong']) {
        store = MemoryStore();
        await vault().lock('seed', seed, 'pw-12345');
        final cipher = BadCipher()
          ..whileOpening = () => store.data[SessionVault.storageKey] = '{"v":2,"c":"of the other tab"}';
        final v = SessionVault(store, cipher, now: () => now, iterations: 1000);
        expect(await v.unlock(password), password == 'wrong' ? isA<NotChecked>() : isA<Unlocked>());
        expect(store.data[SessionVault.storageKey], '{"v":2,"c":"of the other tab"}');
        expect(v.isOpen, isFalse);
      }
    });
  });

  group('the live version 3.2.0', () {
    live.SessionVault old() =>
        live.SessionVault(LiveStore(store), LiveCipher(), now: () => now, random: Random(9), iterations: 1000);

    for (final (type, value) in [('seed', seed), ('wif', 'KwDiBf89QgGbjEhKnhXJuH7LrciVrZi3qYjgd9M7rFU73sVHnoWn')]) {
      test('$type: each opens the copy of the other, and what the other made of it', () async {
        await old().lock(type, value, 'correct horse');
        expect(vault().state, VaultState.locked);
        expect(((await vault().unlock('correct horse')) as Unlocked).value, value);
        expect(old().state, live.VaultState.locked); // written again by the new version
        final r = await old().unlock('correct horse') as live.Unlocked;
        expect((r.type, r.value), (type, value));

        store = MemoryStore();
        await vault().lock(type, value, 'correct horse');
        final keys = envelope().keys.toList();
        expect(((await old().unlock('correct horse')) as live.Unlocked).value, value);
        expect(envelope().keys.toList(), keys);
        expect(((await vault().unlock('correct horse')) as Unlocked).value, value);
      });
    }

    test('both count wrong passwords in the same place', () async {
      await old().lock('seed', seed, 'correct horse');
      await old().unlock('wrong');
      await vault().unlock('wrong');
      expect(((await old().unlock('wrong')) as live.WrongPassword).triesLeft, 2);
      expect(vault().triesLeft, 2);
    });
  });

  test('a changed ciphertext does not open', () async {
    await vault().lock('seed', seed, 'pw-12345');
    final env = envelope();
    final c = base64Decode(env['c']);
    c[0] ^= 1;
    env['c'] = base64Encode(c);
    store.data[SessionVault.storageKey] = jsonEncode(env);
    expect(await vault().unlock('pw-12345'), isA<WrongPassword>());
  });

  group('a copy saved by 3.1.x', () {
    void saveLegacy({String? savedAt, bool flag = true, String type = 'seed'}) {
      store.data[SessionVault.storageKey] = legacyBlob(secret, {
        'type': type,
        'value': seed,
        'savedAt': savedAt ?? now.subtract(const Duration(days: 2)).toIso8601String(),
      });
      if (flag) store.data[SessionVault.legacyFlagKey] = '1';
    }

    test('is recognised and opened with the built-in key', () {
      saveLegacy();
      final v = vault();
      expect(v.state, VaultState.legacy);
      final r = v.readLegacy(secret) as Unlocked;
      expect(r.type, 'seed');
      expect(r.value, seed);
    });

    test('choosing a password replaces it and clears the old flag', () async {
      saveLegacy();
      final v = vault();
      await v.lock('seed', (v.readLegacy(secret) as Unlocked).value, 'new password', replacing: v.stored);
      expect(envelope()['v'], 2);
      expect(store.data.containsKey(SessionVault.legacyFlagKey), isFalse);
      expect(await vault().unlock('new password'), isA<Unlocked>());
    });

    test('is deleted when Remember was off or it expired', () {
      saveLegacy(flag: false);
      expect(vault().readLegacy(secret), isA<Forgotten>());
      expect(store.data, isEmpty);

      saveLegacy(savedAt: now.subtract(const Duration(days: 8)).toIso8601String());
      expect(vault().readLegacy(secret), isA<Forgotten>());
      expect(store.data, isEmpty);
    });

    test('stays when it cannot be read', () {
      for (final key in ['ff' * 32, '']) {
        saveLegacy();
        expect(vault().readLegacy(key), isA<Unusable>());
        expect(store.data, hasLength(2));
      }
      saveLegacy(type: 'other');
      expect(vault().readLegacy(secret), isA<Unusable>());
      saveLegacy(savedAt: 'no date');
      expect(vault().readLegacy(secret), isA<Unusable>());
      expect(store.data, hasLength(2));
    });
  });
}
