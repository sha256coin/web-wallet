import 'package:web/web.dart' as web;

import 'pending_payment.dart';
import 'session_vault.dart';

/// The browser's localStorage. Wallet keys are only ever stored through
/// [SessionVault], locked with the user's password.
class StorageService implements VaultStore {
  static const String _pendingPaymentsKey = 's256_pending_payments_v1';
  static const String _keyPrefix = 's256_';
  static const String _customRpcEndpointKey = '${_keyPrefix}rpc_endpoint';
  static const String _addressBookKey = '${_keyPrefix}addressbook_v1';

  // ---------- VaultStore ----------

  @override
  String? read(String key) {
    try {
      return web.window.localStorage.getItem(key);
    } catch (_) {
      return null;
    }
  }

  @override
  void write(String key, String value) {
    try {
      web.window.localStorage.setItem(key, value);
    } catch (_) {}
  }

  @override
  void remove(String key) {
    try {
      web.window.localStorage.removeItem(key);
    } catch (_) {}
  }

  // Custom RPC endpoint: a device setting kept apart from wallet and session keys.
  // Callers must validate what they read back (see RpcEndpointUrl).
  bool saveCustomRpcEndpoint(String url) {
    try {
      web.window.localStorage.setItem(_customRpcEndpointKey, url);
      return true;
    } catch (_) {
      return false;
    }
  }

  String? loadCustomRpcEndpoint() => read(_customRpcEndpointKey);

  void clearCustomRpcEndpoint() => remove(_customRpcEndpointKey);

  // Address book: device data shared by every wallet opened in this browser,
  // like the Android app. Returns false when storage is blocked or full.
  bool saveAddressBook(String json) {
    try {
      web.window.localStorage.setItem(_addressBookKey, json);
      return true;
    } catch (_) {
      return false;
    }
  }

  String? loadAddressBook() => read(_addressBookKey);

  /// Payments with an unknown status: signed transactions, no keys.
  PendingPaymentStore get pendingPayments => _BrowserPaymentStore(this);
}

class _BrowserPaymentStore implements PendingPaymentStore {
  final StorageService _storage;
  _BrowserPaymentStore(this._storage);

  @override
  Future<String?> read() async => _storage.read(StorageService._pendingPaymentsKey);

  @override
  Future<bool> write(String json) async {
    if (json == '[]') {
      _storage.remove(StorageService._pendingPaymentsKey);
      return _storage.read(StorageService._pendingPaymentsKey) == null;
    }
    _storage.write(StorageService._pendingPaymentsKey, json);
    return _storage.read(StorageService._pendingPaymentsKey) == json;
  }
}
