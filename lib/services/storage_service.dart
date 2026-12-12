import 'package:web/web.dart' as web;

import 'session_vault.dart';

/// The browser's localStorage. Wallet keys are only ever stored through
/// [SessionVault], locked with the user's password.
class StorageService implements VaultStore {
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
}
