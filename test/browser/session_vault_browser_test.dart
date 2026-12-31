// The remembered wallet in a real browser: Web Crypto at the full 600,000
// PBKDF2 rounds, checked against the plain-Dart reference cipher, and the
// wallet's flows (remember, reload, unlock, wrong password, log out, a copy
// saved by 3.1.x) on localStorage, against the local mock node:
//
//   node tool/mock_rpc_server.mjs &
//   flutter test --platform chrome test/browser/session_vault_browser_test.dart \
//     --dart-define=SESSION_ENCRYPTION_SECRET_HEX=<64 hex characters, any>
//
// Without the define the 3.1.x test is skipped. Every HTTP request goes
// through a guard client: only 127.0.0.1 is reached.
@TestOn('browser')
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/browser_client.dart';
import 'package:http/http.dart' as http;
import 'package:web/web.dart' as web;
import 'package:s256_web_wallet/config.dart';
import 'package:s256_web_wallet/providers/wallet_provider.dart';
import 'package:s256_web_wallet/services/session_vault.dart';
import 'package:s256_web_wallet/services/storage_service.dart';
import 'package:s256_web_wallet/services/web_crypto_cipher.dart';

import '../helpers/reference_vault_cipher.dart';
import '../helpers/session_vault_3_2_0.dart' as live;

const mock = 'http://127.0.0.1:19911';
const seed =
    'abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about';
const otherSeed =
    'legal winner thank year wave sausage worth useful legal winner thank yellow';

class GuardedClient extends http.BaseClient {
  final http.Client _inner = BrowserClient();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final host = request.url.host;
    if (host == '127.0.0.1' || host == 'localhost') return _inner.send(request);
    return Future.value(http.StreamedResponse(Stream.value(utf8.encode('{}')), 404, request: request));
  }
}

Future<T> guarded<T>(Future<T> Function() body) => http.runWithClient(body, () => GuardedClient());

// Version 3.2.0 on the same browser storage and Web Crypto.
class _LiveStore implements live.VaultStore {
  final _s = StorageService();
  @override
  String? read(String key) => _s.read(key);
  @override
  void write(String key, String value) => _s.write(key, value);
  @override
  void remove(String key) => _s.remove(key);
}

class _LiveCipher implements live.VaultCipher {
  final _c = WebCryptoCipher();
  @override
  Future<Object> deriveKey(String p, Uint8List salt, int i) => _c.deriveKey(p, salt, i);
  @override
  Future<Uint8List> seal(Object key, Uint8List n, Uint8List d) => _c.seal(key, n, d);
  @override
  Future<Uint8List?> open(Object key, Uint8List n, Uint8List d) => _c.open(key, n, d);
}

web.Storage get storage => web.window.localStorage;
String? get stored => storage.getItem(SessionVault.storageKey);

Future<void> until(bool Function() done, String what) async {
  for (var i = 0; i < 200 && !done(); i++) {
    await Future.delayed(const Duration(milliseconds: 25));
  }
  expect(done(), isTrue, reason: what);
}

void main() {
  setUp(() => storage.clear());
  tearDown(() => storage.clear());

  group('Web Crypto cipher', () {
    final salt = Uint8List.fromList(List.generate(16, (i) => i * 7));
    final nonce = Uint8List.fromList(List.generate(12, (i) => 100 + i));
    final plain = Uint8List.fromList(utf8.encode('{"type":"seed","value":"$seed"}'));

    test('the full 600,000 rounds run natively', () async {
      final watch = Stopwatch()..start();
      await WebCryptoCipher().deriveKey('pässword 1', salt, SessionVault.defaultIterations);
      // ignore: avoid_print
      print('Web Crypto PBKDF2, 600,000 rounds: ${watch.elapsedMilliseconds} ms');
      expect(watch.elapsed, lessThan(const Duration(seconds: 10)));
    });

    // Fewer rounds: the reference cipher is slow when compiled to JavaScript.
    test('matches the reference cipher both ways', () async {
      final web = WebCryptoCipher();
      final ref = ReferenceVaultCipher();
      final webKey = await web.deriveKey('pässword 1', salt, 10000);
      final refKey = await ref.deriveKey('pässword 1', salt, 10000);

      final sealedByWeb = await web.seal(webKey, nonce, plain);
      expect(sealedByWeb, await ref.seal(refKey, nonce, plain));
      expect(await ref.open(refKey, nonce, sealedByWeb), plain);

      final sealedByRef = await ref.seal(refKey, nonce, plain);
      expect(await web.open(webKey, nonce, sealedByRef), plain);
    });

    test('a wrong password or changed data does not open', () async {
      final web = WebCryptoCipher();
      final key = await web.deriveKey('right one', salt, 1000);
      final wrong = await web.deriveKey('wrong one', salt, 1000);
      final sealed = await web.seal(key, nonce, plain);
      expect(await web.open(wrong, nonce, sealed), isNull);
      sealed[5] ^= 1;
      expect(await web.open(key, nonce, sealed), isNull);
      await expectLater(web.open(Object(), nonce, sealed), throwsA(anything), reason: 'an error is no answer');
    });
  });

  group('the wallet', () {
    Future<WalletProvider> opened(String mnemonic) async {
      await http.get(Uri.parse('$mock/__reset'));
      final p = WalletProvider();
      expect(await p.setCustomEndpoint('$mock/ok'), isNull);
      expect(await p.loadSeedWallet(mnemonic, showLoadedMessage: false), isTrue, reason: p.message);
      return p;
    }

    test('remember, reload, wrong password, unlock, log out', () => guarded(() async {
          final p = await opened(seed);
          final address = p.wallet!.address;
          expect(p.rememberSessionEnabled, isFalse);
          expect(stored, isNull);

          await p.enableRemember('a long password');
          expect(p.rememberSessionEnabled, isTrue);
          final env = jsonDecode(stored!) as Map<String, dynamic>;
          expect(env['v'], 2);
          expect(env['i'], 600000);
          expect(stored, isNot(contains('abandon')));

          // Reload: the start screen asks for the password.
          final page2 = WalletProvider();
          expect(page2.hasLockedWallet, isTrue);
          expect(page2.isLoaded, isFalse);

          final bad = await page2.unlockRememberedWallet('not it');
          expect(bad, isA<WrongPassword>());
          expect((bad as WrongPassword).triesLeft, 4);
          expect(page2.isLoaded, isFalse);

          expect(await page2.unlockRememberedWallet('a long password'), isA<Unlocked>());
          expect(page2.isLoaded, isTrue);
          expect(page2.wallet!.address, address);
          expect(page2.wallet!.mnemonic, seed);
          expect(page2.rememberSessionEnabled, isTrue);
          expect(page2.hasLockedWallet, isFalse);

          page2.logout();
          expect(stored, isNull);
          expect(WalletProvider().hasLockedWallet, isFalse);
        }));

    test('the setup screen back arrow keeps it; Remember off deletes it', () => guarded(() async {
          final p = await opened(seed);
          await p.enableRemember('a long password');

          final page2 = WalletProvider();
          page2.logout(forgetRemembered: false);
          expect(stored, isNotNull);
          expect(WalletProvider().hasLockedWallet, isTrue);

          p.disableRemember();
          expect(p.rememberSessionEnabled, isFalse);
          expect(stored, isNull);
        }));

    test('another wallet opened by hand: the remembered one stays, also after logging out', () => guarded(() async {
          final p = await opened(seed);
          await p.enableRemember('a long password');
          final copy = stored;
          final page2 = WalletProvider();
          expect(page2.hasLockedWallet, isTrue);
          expect(await page2.loadSeedWallet(otherSeed, showLoadedMessage: false), isTrue);
          expect(page2.rememberSessionEnabled, isFalse);
          expect(page2.otherRememberedCopy, copy);

          // Not without the user's yes.
          await expectLater(page2.enableRemember('another password'), throwsA(isA<CopyExists>()));
          expect(stored, copy);
          expect(page2.rememberSessionEnabled, isFalse);
          page2.logout();
          expect(stored, copy);
          expect(page2.hasLockedWallet, isTrue);

          expect(await page2.loadSeedWallet(otherSeed, showLoadedMessage: false), isTrue);
          await page2.enableRemember('another password', replacing: page2.otherRememberedCopy);
          expect(page2.rememberSessionEnabled, isTrue);
          expect(p.rememberSessionEnabled, isFalse, reason: 'the first tab: its copy is gone');
          p.logout();
          expect(stored, isNotNull, reason: 'it is not the copy of the first tab');
          final page3 = WalletProvider();
          expect(await page3.unlockRememberedWallet('another password'), isA<Unlocked>());
          expect(page3.wallet!.mnemonic, otherSeed);
        }));

    test('a damaged or newer copy stays and is named; then it is replaced on request', () => guarded(() async {
          for (final (raw, state) in [('not json', VaultState.damaged), ('{"v":3}', VaultState.newer)]) {
            storage.setItem(SessionVault.storageKey, raw);
            final start = WalletProvider();
            expect(start.remembered, state);
            expect(start.hasUnreadableWallet, isTrue);
            expect(start.hasLockedWallet, isFalse);
            final p = await opened(seed);
            p.logout();
            expect(stored, raw);
            expect(await p.loadSeedWallet(seed, showLoadedMessage: false), isTrue);
            await p.enableRemember('a long password', replacing: p.otherRememberedCopy);
            expect(WalletProvider().hasLockedWallet, isTrue);
            storage.clear();
          }
        }));

    test('the storage of the browser is full: Remember stays off', () => guarded(() async {
          final p = await opened(seed);
          var filler = 'x' * (1 << 20);
          for (var i = 0; filler.isNotEmpty; i++) {
            try {
              storage.setItem('filler$i', filler);
            } catch (_) {
              filler = filler.substring(0, filler.length ~/ 2);
            }
          }
          await expectLater(p.enableRemember('a long password'), throwsA(isA<NotSaved>()));
          expect(p.rememberSessionEnabled, isFalse);
          expect(stored, isNull);
        }));

    test('a copy deleted by another tab: Remember shows as off', () => guarded(() async {
          final p = await opened(seed);
          await p.enableRemember('a long password');
          final copy = stored;
          // Another tab forgets the copy: this one shows it as off.
          storage.removeItem(SessionVault.storageKey);
          expect(p.rememberSessionEnabled, isFalse);
          storage.setItem(SessionVault.storageKey, copy!);
          expect(p.rememberSessionEnabled, isTrue);
        }));

    test('five wrong passwords delete it', () => guarded(() async {
          final p = await opened(seed);
          await p.enableRemember('a long password');
          final page2 = WalletProvider();
          for (var i = 0; i < 4; i++) {
            expect(await page2.unlockRememberedWallet('nope'), isA<WrongPassword>());
          }
          expect(await page2.unlockRememberedWallet('nope'), isA<Forgotten>());
          expect(page2.hasLockedWallet, isFalse);
          expect(stored, isNull);
        }));

    test('a wallet remembered by 3.1.x opens once, then moves to a password',
        skip: Config.sessionEncryptionSecretHex.isEmpty
            ? 'needs --dart-define=SESSION_ENCRYPTION_SECRET_HEX'
            : false,
        () => guarded(() async {
          await http.get(Uri.parse('$mock/__reset'));
          storage.setItem('s256_rpc_endpoint', '$mock/ok');
          storage.setItem(
              SessionVault.storageKey,
              legacyBlob(Config.sessionEncryptionSecretHex, {
                'type': 'seed',
                'value': seed,
                'savedAt': DateTime.now().subtract(const Duration(days: 1)).toIso8601String(),
              }));
          storage.setItem(SessionVault.legacyFlagKey, '1');

          final p = WalletProvider();
          await until(() => p.isLoaded, 'the old copy opens the wallet');
          expect(p.wallet!.mnemonic, seed);
          expect(p.legacyMigrationPending, isTrue);
          expect(p.rememberSessionEnabled, isFalse);

          await p.enableRemember('a long password');
          expect(p.legacyMigrationPending, isFalse);
          expect(jsonDecode(stored!)['v'], 2);
          expect(storage.getItem(SessionVault.legacyFlagKey), isNull);
          expect(WalletProvider().hasLockedWallet, isTrue);

          // Or "Turn Remember off": the old copy is deleted.
          storage.setItem(SessionVault.storageKey,
              legacyBlob(Config.sessionEncryptionSecretHex, {
                'type': 'seed',
                'value': seed,
                'savedAt': DateTime.now().toIso8601String(),
              }));
          storage.setItem(SessionVault.legacyFlagKey, '1');
          final q = WalletProvider();
          await until(() => q.isLoaded, 'the old copy opens the wallet');
          q.disableRemember();
          expect(stored, isNull);
          expect(storage.getItem(SessionVault.legacyFlagKey), isNull);
        }));

    test('a 3.1.x copy without its flag, or expired, is deleted', () => guarded(() async {
          const key = '00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff';
          storage.setItem(SessionVault.storageKey,
              legacyBlob(key, {'type': 'seed', 'value': seed, 'savedAt': DateTime.now().toIso8601String()}));
          final p = WalletProvider();
          await until(() => stored == null, 'deleted');
          expect(p.isLoaded, isFalse);
          expect(p.hasLockedWallet, isFalse);
        }));

    test('the live version 3.2.0 and this one open each other\'s copy', () async {
      const wif = 'KwDiBf89QgGbjEhKnhXJuH7LrciVrZi3qYjgd9M7rFU73sVHnoWn';
      live.SessionVault old() => live.SessionVault(_LiveStore(), _LiveCipher());
      SessionVault now() => SessionVault(StorageService(), WebCryptoCipher());
      await old().lock('seed', seed, 'secret words');
      expect(((await now().unlock('secret words')) as Unlocked).value, seed);
      expect(((await old().unlock('secret words')) as live.Unlocked).value, seed);
      storage.clear();
      await now().lock('wif', wif, 'secret words');
      expect(await old().unlock('wrong'), isA<live.WrongPassword>());
      expect(((await old().unlock('secret words')) as live.Unlocked).value, wif);
      expect(((await now().unlock('secret words')) as Unlocked).value, wif);
    });

    test('the real localStorage vault opens on a new page', () async {
      final v = SessionVault(StorageService(), WebCryptoCipher());
      await v.lock('wif', 'KwDiBf89QgGbjEhKnhXJuH7LrciVrZi3qYjgd9M7rFU73sVHnoWn', 'secret words');
      final r = await SessionVault(StorageService(), WebCryptoCipher()).unlock('secret words');
      expect((r as Unlocked).value, 'KwDiBf89QgGbjEhKnhXJuH7LrciVrZi3qYjgd9M7rFU73sVHnoWn');
    });
  });
}
