// The remembered wallet's rules: locked with a password, wrong passwords
// counted, 7-day sliding expiry, and a copy saved by 3.1.x moved over once.
// Runs on the VM with the reference cipher and few PBKDF2 rounds; the browser
// test checks the real Web Crypto cipher.
import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:s256_web_wallet/services/session_vault.dart';

import 'helpers/reference_vault_cipher.dart';

const seed =
    'abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about';
const secret = '00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff';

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

  test('unreadable or changed copies are deleted', () async {
    for (final bad in [
      'not json',
      '[]',
      '{"v":3}',
      '{"v":2,"kdf":"PBKDF2-SHA256","i":1000,"s":"AA==","n":"AA==","c":"AA==","t":0}',
    ]) {
      store.data[SessionVault.storageKey] = bad;
      expect(vault().state, VaultState.none, reason: bad);
      expect(store.data, isEmpty, reason: bad);
    }
    await vault().lock('seed', seed, 'pw-12345');
    final env = envelope()..['i'] = 50000000; // would hang the page
    store.data[SessionVault.storageKey] = jsonEncode(env);
    expect(vault().state, VaultState.none);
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
      final r = v.readLegacy(secret)!;
      expect(r.type, 'seed');
      expect(r.value, seed);
    });

    test('choosing a password replaces it and clears the old flag', () async {
      saveLegacy();
      final v = vault();
      await v.lock('seed', v.readLegacy(secret)!.value, 'new password');
      expect(envelope()['v'], 2);
      expect(store.data.containsKey(SessionVault.legacyFlagKey), isFalse);
      expect(await vault().unlock('new password'), isA<Unlocked>());
    });

    test('is not used when Remember was off, expired, or the key differs', () {
      saveLegacy(flag: false);
      expect(vault().readLegacy(secret), isNull);

      saveLegacy(savedAt: now.subtract(const Duration(days: 8)).toIso8601String());
      expect(vault().readLegacy(secret), isNull);

      saveLegacy();
      expect(vault().readLegacy('ff' * 32), isNull);
      expect(vault().readLegacy(''), isNull);

      saveLegacy(type: 'other');
      expect(vault().readLegacy(secret), isNull);
    });
  });
}
