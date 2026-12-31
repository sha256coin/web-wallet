import 'dart:async';

import 'package:flutter/foundation.dart';

import '../services/app_activity.dart';
import '../services/browser_tab.dart';
import '../services/price_service.dart';
import 'wallet_provider.dart';

/// Refreshes balance, history, payments and price together: when the tab is
/// shown again and with the refresh button. Also keeps the price.
class AppRefresher with ChangeNotifier {
  AppRefresher(this._wallet, {DateTime Function()? now, PriceService? prices})
      : _now = now ?? DateTime.now,
        _prices = prices ?? PriceService();

  /// Coming back this soon after a complete refresh does not start another.
  static const Duration fresh = Duration(seconds: 10);
  static const Duration priceEvery = Duration(minutes: 5);

  final WalletProvider _wallet;
  final DateTime Function() _now;
  final PriceService _prices;

  Future<String?>? _running;
  String? _problem;
  DateTime? _problemAt;
  String? _problemFor;
  DateTime? _doneAt;
  String? _doneFor;
  PriceData? _price;
  bool _priceAsked = false;
  bool _watching = false;
  Timer? _priceTimer;
  void Function()? _stopListening;

  bool get updating => _running != null;

  /// What the last refresh could not get. Null when it got everything, or when
  /// the balance was read some other way since.
  String? get problem {
    final at = _problemAt, sync = _wallet.lastSync;
    if (_problemFor != _wallet.wallet?.address) return null;
    return at != null && sync != null && sync.isAfter(at) ? null : _problem;
  }

  /// The last known price.
  PriceData? get price => _price;
  bool get priceAsked => _priceAsked;

  void start() {
    appInBackground.value = tabHidden;
    _stopListening = onTabVisibility(tabChanged);
  }

  @override
  void dispose() {
    _stopListening?.call();
    _priceTimer?.cancel();
    super.dispose();
  }

  /// The wallet is on screen: have a price, and keep it up to date.
  void watchPrice() {
    _watching = true;
    unawaited(_loadPrice());
    _setPriceTimer();
  }

  void stopWatching() {
    _watching = false;
    _priceTimer?.cancel();
  }

  void _setPriceTimer() {
    _priceTimer?.cancel();
    if (_watching && !appInBackground.value) {
      _priceTimer = Timer.periodic(priceEvery, (_) => _loadPrice());
    }
  }

  Future<bool> _loadPrice() async {
    final price = await onlyOnScreen(_prices.getS256Price);
    _price = price ?? _price; // a failed refresh keeps the last known one
    _priceAsked = true;
    notifyListeners();
    return price != null;
  }

  @visibleForTesting
  void tabChanged(bool hidden) {
    if (appInBackground.value == hidden) return;
    appInBackground.value = hidden;
    _setPriceTimer();
    if (!hidden) unawaited(_returned());
  }

  bool get _isFresh {
    final at = _doneAt;
    if (at == null || _doneFor != _wallet.wallet?.address || _wallet.needsRefresh) return false;
    final age = _now().difference(at);
    return !age.isNegative && age < fresh;
  }

  Future<void> _returned() async {
    // One that was cut off by hiding the tab ends at once.
    await _running;
    if (appInBackground.value) return;
    if (_isFresh) {
      await onlyOnScreen(_wallet.checkPending, unless: () => _wallet.isSending);
    } else {
      await refresh();
    }
  }

  /// Refreshes everything, and says what it could not get. There is never more
  /// than one at a time: a second call gets the result of the first.
  Future<String?> refresh() {
    final running = _running;
    if (running != null) return running;
    final address = _wallet.wallet?.address;
    if (address == null) return Future.value(); // no wallet, nothing to ask
    final now = _running = _refresh(address);
    notifyListeners();
    return now;
  }

  Future<String?> _refresh(String address) async {
    try {
      final [balance, history, price] = await onlyOnScreen(
        () => Future.wait([
          _wallet.refreshBalance(quiet: true),
          _wallet.fetchTransactions(),
          _loadPrice(),
        ]),
        unless: () => _wallet.isSending,
      );
      if (balance && history && price && _wallet.wallet?.address == address) {
        _doneAt = _now();
        _doneFor = address;
      }
      if (appInBackground.value) return _problem; // cut off, not failed
      _problemAt = _now();
      _problemFor = address;
      return _problem = !balance
          ? 'Could not refresh'
          : switch ((history, price)) {
              (true, true) => null,
              (false, true) => 'Could not refresh the history',
              (true, false) => 'Could not refresh the price',
              (false, false) => 'Could not refresh the history and price',
            };
    } finally {
      _running = null;
      notifyListeners();
    }
  }
}
