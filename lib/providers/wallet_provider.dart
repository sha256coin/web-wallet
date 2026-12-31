import 'dart:async';
import 'package:material_ui/material_ui.dart';
import '../models/wallet_model.dart';
import '../models/transaction_model.dart';
import '../services/app_activity.dart';
import '../services/browser_tab.dart';
import '../services/coin_choice.dart';
import '../services/hd_addresses.dart';
import '../services/payment_cancel.dart';
import '../services/pending_payment.dart';
import '../services/rpc_errors.dart';
import '../services/wallet_service.dart';
import '../services/storage_service.dart';
import '../services/session_vault.dart';
import '../services/web_crypto_cipher.dart';
import '../services/rpc_endpoint.dart';
import '../services/rpc_endpoint_verifier.dart';
import '../services/reachability_probe.dart';
import '../config.dart';
import '../services/seed_phrase.dart';

class WalletProvider with ChangeNotifier {
  final WalletService _walletService = WalletService();
  final StorageService _storage = StorageService();
  late final SessionVault _vault = SessionVault(_storage, WebCryptoCipher());
  static const int _maxMigrationSweepInputs = 120;
  static const int _maxMigrationSweepVbytes = 90000;
  static const int _maxCoinControlUtxos = 1500;

  // Payments whose fate is not known yet. Kept in the browser, so they are
  // still here after the tab was closed in the middle of a send.
  late final PendingPayments _payments =
      PendingPayments(_storage.pendingPayments, allowMemoryOnly: true);
  List<PendingPayment> _unknownPayments = [];
  List<PendingPayment> _watchedPayments = [];
  final Set<String> _checkedPayments = {};
  bool _isCheckingPayments = false;
  bool _isSending = false;
  bool _isCancelling = false;
  bool _isMigrating = false;
  Timer? _paymentTimer;
  late final void Function() _stopListening;

  // When the balance was read last, and whether it is known to be old.
  DateTime? _lastSync;
  bool _needsRefresh = false;
  int _balanceNo = 0, _balanceShown = 0, _historyNo = 0, _historyShown = 0;
  String? _historyOf; // the wallet the list belongs to

  DateTime? get lastSync => _lastSync;
  bool get needsRefresh => _needsRefresh;

  /// A payment is on its way to the network.
  bool get isSending => _isSending || _isCancelling || _isMigrating;

  WalletModel? _wallet;

  // The addresses of a seed phrase wallet. Null for a wallet with one address.
  WalletAddresses? _own;
  String? _ownKey;
  Future<WalletAddresses?>? _opening;

  Future<WalletAddresses?> _openAddresses(String address, String? mnemonic) {
    final key = '$address $mnemonic';
    if (_ownKey == key) return _opening!;
    _closeAddresses();
    _ownKey = key;
    return _opening = WalletAddresses.open(
      mnemonic: mnemonic,
      mainAddress: address,
      memory: _storage.usedAddresses,
      explorerUrl: Config.explorerUrl,
    ).then((own) {
      if (_ownKey == key) _own = own;
      return own;
    });
  }

  void _closeAddresses() {
    _own = null;
    _ownKey = null;
    _opening = null;
  }

  Future<WalletAddresses?> _addresses() async {
    final w = _wallet;
    return w == null ? null : _openAddresses(w.address, w.mnemonic);
  }

  /// The address to give to others. The wallet itself is still known by its
  /// first address, [WalletModel.address].
  String? get receiveAddress => _own?.receiveAddress ?? _wallet?.address;

  /// All addresses of the open wallet. Null for a wallet with one address.
  WalletAddresses? get ownAddresses => _own;

  /// The explorer has never answered, and the balance was looked up without it.
  bool get balanceIncomplete => _own?.balanceIncomplete ?? false;

  /// Whether [address] belongs to this wallet.
  bool isOwnAddress(String address) =>
      address == _wallet?.address || _own?.ofAddress(address) != null;

  /// Coin control: addresses that keep coins although they pay.
  int get addressesLeftBehindCount =>
      _own == null ? 0 : addressesLeftBehind(_availableUtxos, _selectedUtxoKeys);

  /// How many coins a payment takes, or null when the wallet has one address
  /// or cannot pay it.
  int? inputsForPayment(double amount) => _own == null
      ? null
      : chooseCoins(
          _availableUtxos.where(WalletService.isSpendable).toList(),
          amountSats: (amount * 1e8).round(),
          feeFor: (n) => (_feeRate * (11 + n * 68 + 62) / 1000 * 1e8).round(),
          feeOk: (_) => true,
        )?.length;

  /// The key of an address of this wallet.
  Future<String Function(String)> _walletKeys() async {
    final own = await _addresses();
    await own?.searched(); // derives them
    final main = _wallet!;
    return (address) {
      if (address == main.address) return main.privateKey;
      final a = own?.ofAddress(address);
      if (a == null) throw StateError('not an address of this wallet');
      return own!.wifOf(a);
    };
  }

  bool _isLoading = false;
  String _message = '';
  final Set<String> _localPendingTxs = {};

  List<TransactionModel> _transactions = [];
  bool _isLoadingTxs = false;
  int _txCount = 0;
  bool _historyUnavailable = false;
  bool _olderNotShown = false;
  // The remembered wallet, as the start screen shows it.
  VaultState _remembered = VaultState.none;
  // "Remember" went off by itself: the new wallet was not kept.
  bool _rememberFailed = false;
  // A wallet remembered by 3.1.x was opened with the old built-in key and
  // waits for the user to choose a password or turn "Remember" off.
  bool _legacyMigrationPending = false;
  
  // RPC Config. The endpoint changes only through setCustomEndpoint and
  // resetRpcEndpoint (settings UI). Credentials are never used.
  String _rpcUrl = Config.defaultRpcUrl;
  static const String _rpcUser = '';
  static const String _rpcPassword = '';
  int _endpointEpoch = 0; // bumped on every switch, to drop stale responses
  bool _isCheckingEndpoint = false;
  // The last wallet load stopped because the server could not be reached.
  bool _rpcUnavailable = false;

  bool get rpcUnavailable => _rpcUnavailable;

  String get rpcUrl => _rpcUrl;
  bool get usingCustomEndpoint => !RpcEndpointUrl.isDefault(_rpcUrl);
  String get rpcHostLabel => RpcEndpointUrl.hostLabel(_rpcUrl);
  bool get isCheckingEndpoint => _isCheckingEndpoint;

  List<PendingPayment> get unknownPayments => _unknownPayments;

  /// Confirmed or cancelled, but not deep enough yet to be final.
  List<PendingPayment> get watchedPayments => _watchedPayments;
  bool get isCheckingPayments => _isCheckingPayments;

  WalletService get walletService => _walletService;
  WalletModel? get wallet => _wallet;
  bool get isLoading => _isLoading;
  String get message => _message;
  bool get isLoaded => _wallet != null;
  bool get rememberSessionEnabled => _wallet != null && _vault.isOpen;
  /// A remembered wallet waits behind its password (start screen).
  bool get hasLockedWallet => _wallet == null && _remembered == VaultState.locked;

  /// There is a remembered wallet that this version cannot open.
  bool get hasUnreadableWallet =>
      _wallet == null &&
      switch (_remembered) {
        VaultState.damaged || VaultState.newer || VaultState.legacy => true,
        VaultState.locked || VaultState.none => false,
      };
  VaultState get remembered => _remembered;
  int get unlockTriesLeft => _vault.triesLeft;
  bool get rememberFailed => _rememberFailed;

  /// The remembered copy that turning "Remember" on for the open wallet would
  /// replace and that is not known to be of the same wallet. The user is asked.
  String? get otherRememberedCopy =>
      _vault.isOpen || _legacyMigrationPending ? null : _vault.stored;
  bool get legacyMigrationPending => _legacyMigrationPending;
  List<TransactionModel> get transactions => _transactions;
  List<TransactionModel> get visibleTransactions => _transactions;
  bool get hasMoreTransactions => _transactions.length < _txCount;
  bool get isLoadingTxs => _isLoadingTxs;

  /// The explorer could not be asked. The balance does not depend on it.
  bool get historyUnavailable => _historyUnavailable;

  /// The list ends before the first payment of the wallet.
  bool get olderNotShown => _olderNotShown && !hasMoreTransactions;
  // Coin control state
  List<Map<String, dynamic>> _availableUtxos = [];
  Set<String> _selectedUtxoKeys = {}; // "txid:vout"
  bool _isLoadingUtxos = false;
  int _utxoPage = 0;
  int _coinControlTruncatedCount = 0;
  static const int _utxosPerPage = 15;

  double _feeRate = 0.00001;
  bool _isFetchingFeeRate = false;
  bool _feeRateReady = false;
  bool _usingManualFeeRate = false;
  String _feeRateSource = 'unavailable';
  double? _feeBaselineRate;
  double? _feeEstimatedRate;
  double? _feeSanityCeiling;
  String _feeRateStatusMessage = 'Fee estimate not requested yet.';
  List<Map<String, dynamic>> get availableUtxos => _availableUtxos;
  Set<String> get selectedUtxoKeys => _selectedUtxoKeys;
  bool get isLoadingUtxos => _isLoadingUtxos;
  bool get isFetchingFeeRate => _isFetchingFeeRate;
  double get feeRate => _feeRate;
  bool get feeRateReady => _feeRateReady;
  bool get usingManualFeeRate => _usingManualFeeRate;
  String get feeRateSource => _feeRateSource;
  double? get feeBaselineRate => _feeBaselineRate;
  double? get feeEstimatedRate => _feeEstimatedRate;
  double? get feeSanityCeiling => _feeSanityCeiling;
  String get feeRateStatusMessage => _feeRateStatusMessage;
  int get utxoPage => _utxoPage;
  int get coinControlTruncatedCount => _coinControlTruncatedCount;
  int get utxoPageCount => (_availableUtxos.isEmpty) ? 1 : (_availableUtxos.length / _utxosPerPage).ceil();
  int get selectedUtxoCount => _selectedUtxoKeys.length;
  // Typical 1-in 2-out tx = 10 + 148 + 68 = 226 bytes
  double get estimatedSimpleFee => double.parse((_feeRate * 226 / 1000).toStringAsFixed(8));
  
  double get selectedUtxoTotal => _availableUtxos
      .where((u) => _selectedUtxoKeys.contains('${u['txid']}:${u['vout']}'))
      .fold(0.0, (sum, u) => sum + (u['amount'] as num).toDouble());

  List<Map<String, dynamic>> get selectedUtxoList => _availableUtxos
      .where((u) => _selectedUtxoKeys.contains('${u['txid']}:${u['vout']}'))
      .toList();  

  List<Map<String, dynamic>> get currentPageUtxos {
    final start = _utxoPage * _utxosPerPage;
    final end = (start + _utxosPerPage).clamp(0, _availableUtxos.length);
    return _availableUtxos.sublist(start, end);
  }

  double get estimatedFee {
    if (_selectedUtxoKeys.isEmpty) return 0.0;
    final inputCount = _selectedUtxoKeys.length;
    final txSize = 10 + (inputCount * 148) + 2 * 34;
    return double.parse((_feeRate * txSize / 1000).toStringAsFixed(8));
  }

  double get estimatedNetSend {
    final net = selectedUtxoTotal - estimatedFee;
    return net > 0 ? net : 0.0;
  }

  Future<void> fetchFeeRate() async {
    final epoch = _endpointEpoch;
    _isFetchingFeeRate = true;
    _feeRateReady = false;
    _usingManualFeeRate = false;
    _feeRateSource = 'fetching';
    _feeBaselineRate = null;
    _feeEstimatedRate = null;
    _feeSanityCeiling = null;
    _feeRateStatusMessage = 'Fetching fee estimate from node...';
    notifyListeners();

    try {
      final feeResult = await _walletService.resolveFeeRate(
        _rpcUrl,
        _rpcUser,
        _rpcPassword,
      );
      if (epoch != _endpointEpoch) return; // endpoint changed meanwhile
      if (feeResult['success'] == true) {
        _feeRate = (feeResult['feeRate'] as num).toDouble();
        _feeRateReady = true;
        _feeRateSource = (feeResult['source'] as String?) ?? 'estimated';
        _feeBaselineRate = (feeResult['baselineFeeRate'] as num?)?.toDouble();
        _feeEstimatedRate = (feeResult['estimatedFeeRate'] as num?)?.toDouble();
        _feeSanityCeiling = (feeResult['sanityCeiling'] as num?)?.toDouble();
        switch (_feeRateSource) {
          case 'clamped':
            _feeRateStatusMessage =
                (feeResult['message'] as String?) ??
                'Smart fee outlier detected. Using node baseline fee.';
            break;
          case 'baseline':
            _feeRateStatusMessage =
                (feeResult['message'] as String?) ??
                'Using node baseline fee.';
            break;
          case 'manual':
            _feeRateStatusMessage =
                'Using manual fee rate (${_feeRate.toStringAsFixed(8)} S256/kvB).';
            break;
          case 'estimated':
          default:
            _feeRateStatusMessage = 'Fee estimate ready from node.';
            break;
        }
      } else {
        _feeRate = 0.0;
        _feeRateReady = false;
        _feeRateSource = 'unavailable';
        _feeBaselineRate = null;
        _feeEstimatedRate = null;
        _feeSanityCeiling = null;
        _feeRateStatusMessage = (feeResult['message'] as String?) ??
            'Fee estimation unavailable. Manual fee required.';
      }
    } catch (_) {
      if (epoch != _endpointEpoch) return;
      _feeRate = 0.0;
      _feeRateReady = false;
      _feeRateSource = 'unavailable';
      _feeBaselineRate = null;
      _feeEstimatedRate = null;
      _feeSanityCeiling = null;
      _feeRateStatusMessage =
          'Fee estimation unavailable. Enter a manual fee when sending.';
    } finally {
      if (epoch == _endpointEpoch) _isFetchingFeeRate = false;
      notifyListeners();
    }
  }

  void setManualFeeRate(double feeRateCoinPerKb) {
    _feeRate = feeRateCoinPerKb;
    _feeRateReady = true;
    _usingManualFeeRate = true;
    _feeRateSource = 'manual';
    _feeBaselineRate = null;
    _feeEstimatedRate = null;
    _feeSanityCeiling = null;
    _feeRateStatusMessage =
        'Using manual fee rate (${feeRateCoinPerKb.toStringAsFixed(8)} S256/kvB).';
    notifyListeners();
  }

  Future<void> loadMoreTransactions() async {
    if (_wallet == null || _isLoadingTxs || !hasMoreTransactions) return;
    
    _isLoadingTxs = true;
    notifyListeners();

    try {
      final page = await _historyPage(_transactions.length);
      final known = {for (final t in _transactions) t.txid};
      _txCount = page.total;
      _olderNotShown = page.older;
      _transactions.addAll(page.list.where((t) => !known.contains(t.txid)));
      _historyUnavailable = false;
    } catch (_) {
      _historyUnavailable = true;
    } finally {
      _isLoadingTxs = false;
      notifyListeners();
    }
  }

  /// Ten transactions, newest first, over all addresses of the wallet.
  Future<({List<TransactionModel> list, int total, bool older})> _historyPage(int offset) async {
    final own = await _addresses();
    if (own != null) {
      final page = await own.history(offset: offset, limit: 10);
      return (
        total: page.total,
        older: page.older,
        list: [
          for (final e in page.entries)
            TransactionModel(
              txid: e.txid,
              amount: e.netSats.abs() / 1e8,
              direction: e.moved
                  ? TxDirection.selfTransfer
                  : e.netSats < 0
                      ? TxDirection.sent
                      : TxDirection.received,
              confirmations: e.confirmations,
              timestamp: e.timestamp > 0
                  ? DateTime.fromMillisecondsSinceEpoch(e.timestamp * 1000)
                  : null,
              backToWallet: e.backSats / 1e8,
            ),
        ],
      );
    }
    final data =
        await _walletService.getTransactions(_wallet!.address, offset: offset, limit: 10);
    return (
      total: data['txCount'] as int,
      older: false,
      list: [
        for (final m in data['transactions'] as List<Map<String, dynamic>>)
          TransactionModel(
            txid: m['txid'] as String,
            amount: (m['amount'] as num).toDouble(),
            direction: m['direction'] == 'sent' ? TxDirection.sent : TxDirection.received,
            confirmations: m['confirmations'] as int,
            timestamp: m['timestamp'] != null
                ? DateTime.fromMillisecondsSinceEpoch((m['timestamp'] as int) * 1000)
                : null,
          ),
      ],
    );
  }

  WalletProvider() {
    appInBackground.addListener(_tabChanged);
    final payments = onStoredElsewhere(StorageService.pendingPaymentsKey, _loadUnknownPayments);
    final remembered = onStoredElsewhere(SessionVault.storageKey, _lookAtRemembered);
    _stopListening = () {
      payments();
      remembered();
    };
    _loadRpcEndpoint();
    _initializeSessionPersistence();
  }

  void _opened({required bool balanceKnown}) {
    _balanceShown = ++_balanceNo; // answers for the wallet before are too late
    _lastSync = balanceKnown ? DateTime.now() : null;
    _needsRefresh = !balanceKnown;
  }

  // A hidden tab asks nothing; AppRefresher looks when it is shown again.
  void _tabChanged() {
    if (appInBackground.value) _paymentTimer?.cancel();
  }

  Future<void> _initializeSessionPersistence() async {
    if (_vault.state == VaultState.legacy) {
      final old = _vault.readLegacy(Config.sessionEncryptionSecretHex);
      if (old is Unlocked) {
        // Set before the wallet opens, so the dashboard sees it on its first frame.
        _legacyMigrationPending = true;
        _legacyMigrationPending = await _restoreWalletFromPersistentSession(old.type, old.value);
      }
    }
    _lookAtRemembered();
  }

  void _lookAtRemembered() {
    _remembered = _vault.state;
    notifyListeners();
  }

  /// Opens the remembered wallet with its password.
  Future<UnlockResult> unlockRememberedWallet(String password) async {
    final result = await _vault.unlock(password);
    if (result is Unlocked) {
      if (!await _restoreWalletFromPersistentSession(result.type, result.value)) {
        _vault.close();
        _lookAtRemembered();
        return const Unusable();
      }
      _message = '✅ Wallet unlocked.';
      notifyListeners();
      Future.delayed(const Duration(seconds: 5), () {
        if (_message == '✅ Wallet unlocked.') {
          _message = '';
          notifyListeners();
        }
      });
      return result;
    }
    _lookAtRemembered();
    return result;
  }

  /// Deletes the remembered wallet from this browser (start screen).
  void forgetRememberedWallet() {
    _vault.forget();
    _lookAtRemembered();
  }

  /// Turns "Remember" on for the open wallet, locked with [password].
  /// [replacing] is the [otherRememberedCopy] the user agreed to replace.
  /// Throws [NotSaved] or [CopyExists] when nothing was saved.
  Future<void> enableRemember(String password, {String? replacing}) async {
    final payload = _sessionPayload();
    if (payload == null) return;
    await _vault.lock(payload.type, payload.value, password,
        replacing: _legacyMigrationPending ? _vault.stored : replacing);
    _legacyMigrationPending = false;
    _rememberFailed = false;
    _lookAtRemembered();
  }

  /// Turns "Remember" off: the stored copy is deleted.
  void disableRemember() {
    _forgetOwnCopy();
    _lookAtRemembered();
  }

  // Not the copy of another wallet, and not one that cannot be read.
  void _forgetOwnCopy() {
    if (_vault.isOpen || _legacyMigrationPending) _vault.forget();
    _vault.close();
    _legacyMigrationPending = false;
    _rememberFailed = false;
  }

  Future<bool> _restoreWalletFromPersistentSession(String type, String value) async {
    try {
      if (type == 'seed') {
        final walletData = await _walletService.getWalletFromMnemonic(value);
        if (walletData == null) return false;

        await _openAddresses(walletData['address']!, walletData['mnemonic']);
        _wallet = WalletModel(
          address: walletData['address']!,
          privateKey: walletData['privateKey']!,
          mnemonic: walletData['mnemonic'],
          type: WalletType.seed,
        );
      } else if (type == 'wif') {
        final address = _walletService.getAddressFromWif(value);
        if (address == null) return false;

        _wallet = WalletModel(
          address: address,
          privateKey: value,
          type: WalletType.wif,
        );
      } else {
        return false;
      }

      _isLoading = false;
      _message = '';
      // Loaded first, so that the refresh checks them right away.
      _loadUnknownPayments().whenComplete(refreshBalance);
      fetchTransactions();
      return true;
    } catch (_) {
      return false;
    }
  }

  Unlocked? _sessionPayload() {
    final w = _wallet;
    if (w == null) return null;
    final seed = w.type == WalletType.seed && (w.mnemonic?.isNotEmpty ?? false);
    return Unlocked(seed ? 'seed' : 'wif', seed ? w.mnemonic! : w.privateKey);
  }

  /// The open wallet changed (a migration to a new seed): the remembered copy
  /// follows it, with the key already in memory.
  Future<void> _persistCurrentSession() async {
    final payload = _sessionPayload();
    if (payload == null || !_vault.isOpen) return;
    if (await _vault.update(payload.type, payload.value)) return;
    _vault.close();
    _rememberFailed = true;
    _message = '$_message "Remember" is off now: this browser could not store the new wallet.'.trim();
    _lookAtRemembered();
  }

  /// A wallet typed in or created by hand. A remembered one stays as it is
  /// until the user turns "Remember" on for this wallet and agrees to replace it.
  void _startFreshSession() {
    _vault.close();
    _legacyMigrationPending = false;
    _rememberFailed = false;
    _remembered = _vault.state;
  }

  // The stored endpoint is checked against the same rules as typed input, so a
  // tampered value falls back to the default.
  void _loadRpcEndpoint() {
    final stored = _storage.loadCustomRpcEndpoint();
    if (stored == null) return;
    final result = RpcEndpointUrl.normalize(stored);
    if (result.isValid && !RpcEndpointUrl.isDefault(result.url!)) {
      _rpcUrl = result.url!;
    }
  }

  /// Checks and saves a custom endpoint. Returns null on success, otherwise a
  /// readable error; on any error the previous setting is kept.
  Future<String?> setCustomEndpoint(String input) async {
    if (_isCheckingEndpoint) return 'Already checking an address. Please wait.';

    final parsed = RpcEndpointUrl.normalize(input);
    if (!parsed.isValid) return parsed.error;
    final url = parsed.url!;

    if (RpcEndpointUrl.isDefault(url)) {
      resetRpcEndpoint();
      return null;
    }
    if (url == _rpcUrl) return null;

    final epoch = _endpointEpoch;
    _isCheckingEndpoint = true;
    notifyListeners();
    try {
      final check = await RpcEndpointVerifier(probe: probeReachable).verify(url);
      if (!check.ok) return check.message;
      if (epoch != _endpointEpoch) {
        return 'The connection settings changed while checking. Please try again.';
      }
      if (!_storage.saveCustomRpcEndpoint(url)) {
        return 'This browser did not allow the wallet to save the setting. '
            'Check that site data is allowed.';
      }
      _applyEndpoint(url);
      return null;
    } finally {
      _isCheckingEndpoint = false;
      notifyListeners();
    }
  }

  /// Restores the default endpoint. Always safe to call.
  void resetRpcEndpoint() {
    _storage.clearCustomRpcEndpoint();
    if (_rpcUrl != Config.defaultRpcUrl) {
      _applyEndpoint(Config.defaultRpcUrl);
    }
  }

  void _applyEndpoint(String url) {
    _rpcUrl = url;
    _endpointEpoch++;

    // Nothing fetched from the previous endpoint may be reused.
    resetCoinControl();
    _feeRate = 0.00001;
    _isFetchingFeeRate = false;
    _feeRateReady = false;
    _usingManualFeeRate = false;
    _feeRateSource = 'unavailable';
    _feeBaselineRate = null;
    _feeEstimatedRate = null;
    _feeSanityCeiling = null;
    _feeRateStatusMessage = 'Fee estimate not requested yet.';
    _message = '';
    _rpcUnavailable = false;
    notifyListeners();

    unawaited(refreshBalance());
  }

  void clearMessage() {
    _message = '';
    _rpcUnavailable = false;
    notifyListeners();
  }

  /// Private helper to verify RPC availability before making blocking network calls
  Future<bool> _isRpcAvailable() async {
    try {
      final info = await getNetworkInfo();
      
      // Ensure we got a valid map response, and verify a key that ONLY exists on successful nodes
      // Example: 'version', 'blocks', or 'protocolversion'
      if (info != null && (info.containsKey('version') || info.containsKey('blocks'))) {
        return true;
      }
      
      return false;
    } catch (_) {
      return false;
    }
  }

  /// Private helper to fetch UTXOs and calculate balances, reducing code duplication
  Future<Map<String, dynamic>> _fetchAndPopulateWalletBalances(
      String address, WalletAddresses? own) async {
    final utxos =
        await _walletService.getUtxos(_rpcUrl, _rpcUser, _rpcPassword, address, own: own);
    return {
      'balance': _walletService.calculateBalance(utxos),
      'immatureBalance': _walletService.calculateImmatureBalance(utxos),
      'unconfirmedBalance': _walletService.calculateUnconfirmedBalance(utxos),
      'isPending': utxos.any((u) => u['confirmations'] == 0),
    };
  }

  /// True when the balance is up to date. On a failure the last one is kept.
  /// With [quiet] neither a message on failure nor the history.
  Future<bool> refreshBalance({bool quiet = false}) async {
      if (_wallet == null) return false;
      await _loadUnknownPayments(); // another tab may have changed them
      if (_unknownPayments.isNotEmpty || _watchedPayments.isNotEmpty) await checkUnknownPayments();
      if (_wallet == null) return false;

      final epoch = _endpointEpoch;
      final address = _wallet!.address;
      final no = ++_balanceNo;
      try {
        final fresh = await _fetchAndPopulateWalletBalances(address, await _addresses());
        if (epoch != _endpointEpoch || _wallet?.address != address) return false;
        // An answer to a later question is on screen already.
        if (no < _balanceShown) return true;
        _balanceShown = no;
        _lastSync = DateTime.now();
        _needsRefresh = false;

        final hasMempoolActivity = fresh['isPending'] as bool;
        if (!hasMempoolActivity) {
          _localPendingTxs.clear();
        }

        _wallet = _wallet!.copyWith(
          balanceKnown: true,
          balance: fresh['balance'] as double,
          immatureBalance: fresh['immatureBalance'] as double,
          unconfirmedBalance: fresh['unconfirmedBalance'] as double,
          isPending: hasMempoolActivity || _localPendingTxs.isNotEmpty,
        );

        if (_message.startsWith('⚠️ Could not refresh')) _message = '';
        notifyListeners();

        // Refresh transaction history in background
        if (!quiet) fetchTransactions();
        return true;
      } catch (e) {
        if (quiet || epoch != _endpointEpoch || _wallet?.address != address) return false;
        _message = _wallet!.balanceKnown
            ? '⚠️ Could not refresh, showing the last known balance. ${friendlyError(e)}'
            : '⚠️ Could not refresh, balance unavailable. ${friendlyError(e)}';
        notifyListeners();
        return false;
      }
  }

  /// Only what became of payments, also of those another tab has sent.
  Future<void> checkPending() async {
    await _loadUnknownPayments();
    if (_localPendingTxs.isNotEmpty) {
      // Checks the others too.
      await Future.wait([refreshBalance(quiet: true), fetchTransactions()]);
    } else if (_unknownPayments.isNotEmpty || _watchedPayments.isNotEmpty) {
      await checkUnknownPayments();
    }
  }

  /// An unknown payment is a warning, not a failure.
  static String _failure(String text) =>
      '${text.contains(WalletService.statusUnknownMessage) ? '⚠️' : '❌'} $text';

  Future<void> _loadUnknownPayments() async {
    final address = _wallet?.address;
    if (address == null) return;
    final list = await _payments.forAddress(address);
    await (await _addresses())?.notePayments(list);
    if (_wallet?.address != address) return;
    _unknownPayments = list.where((p) => p.isOpen).toList();
    _watchedPayments = list.where((p) => !p.isOpen).toList();
    _paymentTimer?.cancel();
    if (list.isNotEmpty && !appInBackground.value) {
      _paymentTimer = Timer(Duration(seconds: _unknownPayments.isEmpty ? 60 : 20),
          () => onlyOnScreen(checkUnknownPayments, unless: () => isSending));
    }
    notifyListeners();
  }

  /// What a chain reorganisation did to a payment that was settled before.
  static String reorgText(PendingPayment p) => switch (p.outcome) {
        Outcome.paid => 'The network changed its last blocks. The original payment went through '
            'after all, so it is not cancelled. If you paid again in the meantime, the '
            'recipient may get both payments.',
        Outcome.cancelled => 'The network changed its last blocks. The payment was cancelled after '
            'all, and the recipient did not get it. The coins are back in your wallet.',
        Outcome.open => 'The network changed its last blocks, so nothing is decided anymore. '
            'The original payment may still go through.',
      };

  /// Asks the network about payments with an unknown status.
  Future<void> checkUnknownPayments() => _settlePayments((checker, p) => checker.check(p));

  /// "Check now". Only after it can a payment be cancelled.
  Future<void> checkPaymentsNow() async {
    await checkUnknownPayments();
    _checkedPayments.addAll(_unknownPayments.map((p) => p.txid));
    notifyListeners();
  }

  bool canCancel(PendingPayment p) =>
      p.cancel == null && _checkedPayments.contains(p.txid) && p.owners.first == _wallet?.address;

  /// What cancelling [p] costs, or why it is not possible right now.
  Future<CancelQuote> quoteCancel(PendingPayment p) async {
    try {
      return await _walletService.cancelQuote(_rpcUrl, _rpcUser, _rpcPassword, p);
    } catch (e) {
      return CancelQuote(0, 0, friendlyError(e));
    }
  }

  /// Tries to send the coins of [p] back to this wallet instead.
  Future<void> cancelPayment(PendingPayment p, CancelQuote quote) async {
    if (!canCancel(p) || quote.problem != null || _isCancelling) return;
    _isCancelling = true;
    try {
      final done = await _alone(() async {
        // Another tab may have cancelled it, or seen it go through.
        await _loadUnknownPayments();
        final now = _unknownPayments.where((q) => q.txid == p.txid).firstOrNull;
        if (now == null || now.cancel != null) return true;
        final wifOf = await _walletKeys();
        // The timer may just be checking; the tap must not get lost.
        while (_isCheckingPayments) {
          await Future.delayed(const Duration(milliseconds: 100));
        }
        await _settlePayments((checker, q) =>
            q.txid == p.txid ? checker.cancel(q, signCancel(q, quote, wifOf)) : checker.check(q));
        return true;
      }, busy: false);
      if (!done) _message = '⚠️ $_busyElsewhere';
    } finally {
      _isCancelling = false;
      notifyListeners();
    }
  }

  static const String _busyElsewhere =
      'Another tab with this wallet is just sending a payment. Wait until it is done, then try again.';

  // Two tabs must not send at the same time: neither would know of the other's
  // payment yet.
  Future<T> _alone<T>(Future<T> Function() job, {required T busy}) =>
      inOneTabOnly('s256_payment', job, busy: busy);

  /// The user has read that a reorganisation changed the outcome.
  Future<void> markPaymentRead(PendingPayment p) async {
    await _payments.change(p.txid, (q) => q.outcome == p.outcome ? q.withRead() : q);
    if (_message.contains(reorgText(p))) _message = '';
    await _loadUnknownPayments();
  }

  /// Sends the same signed payments again; they can never pay twice.
  Future<void> resendUnknownPayments() => _settlePayments((checker, p) => checker.resend(p));

  Future<void> _settlePayments(
      Future<PaymentResult> Function(PaymentChecker, PendingPayment) step) async {
    if (_wallet == null || _isCheckingPayments || _isSending) return;
    final address = _wallet!.address;
    _isCheckingPayments = true;
    notifyListeners();
    var settled = false;
    try {
      if (_message.contains(WalletService.statusUnknownMessage)) _message = '';
      final checker =
          _walletService.paymentChecker(_rpcUrl, _rpcUser, _rpcPassword, _payments);
      for (final p in await _payments.forAddress(address)) {
        final result = await step(checker, p);
        if (_wallet?.address != address) return;
        final now = await _payments.find(p.txid);
        if (now != null && now.undone && now.outcome != p.outcome) {
          settled = true; // the coins changed
          _message = '⚠️ ${reorgText(now)}';
        } else if (!p.isOpen) {
          // Told already; it is only watched.
          if (now != null && now.outcome != p.outcome) settled = true;
        } else if (result.status == PaymentStatus.accepted) {
          settled = true;
          _localPendingTxs.add(p.txid);
          final tried = p.cancel != null;
          _message = '✅ Your payment went through${tried ? ' before it could be cancelled' : ''}. '
              'TXID: ${p.txid}';
        } else if (result.status == PaymentStatus.cancelled) {
          settled = true;
          _message = '✅ Cancelled. The coins are back in your wallet, minus the network fee.';
        } else if (result.status == PaymentStatus.rejected) {
          _message = '⚠️ ${result.reason}';
        } else if (result.status == PaymentStatus.cannotConfirm) {
          settled = true;
          _message = '❌ Your payment was not made: its coins were used by another payment. '
              'You can send again.';
        }
      }
    } catch (_) {
      // Still unknown; the timer tries again.
    } finally {
      _isCheckingPayments = false;
      await _loadUnknownPayments();
      notifyListeners();
    }
    if (settled) {
      _needsRefresh = true;
      if (!appInBackground.value) unawaited(refreshBalance());
    }
  }

  @override
  void dispose() {
    appInBackground.removeListener(_tabChanged);
    _stopListening();
    _paymentTimer?.cancel();
    super.dispose();
  }

    /// The newest page of the history. Older pages that were loaded stay.
    /// False when the explorer could not be asked.
    Future<bool> fetchTransactions() async {
      if (_wallet == null) return false;
      final no = ++_historyNo;
      _isLoadingTxs = true;
      notifyListeners();

      final address = _wallet!.address;
      try {
        final page = await _historyPage(0);
        if (_wallet?.address != address) return false;
        if (no < _historyShown) return true;
        _historyShown = no;
        final before = _historyOf == address ? _transactions : const <TransactionModel>[];
        final now = {for (final t in page.list) t.txid};
        // Without a common payment there would be a gap in between.
        final joined = before.length > page.list.length && before.any((t) => now.contains(t.txid));
        _transactions = [
          ...page.list,
          if (joined) ...before.where((t) => !now.contains(t.txid)),
        ];
        _historyOf = address;
        _txCount = page.total;
        if (!joined) _olderNotShown = page.older;
        _historyUnavailable = false;
        return true;
      } catch (_) {
        // What is on screen stays. Cut off by hiding the tab is not a failure.
        if (!appInBackground.value) _historyUnavailable = true;
        return false;
      } finally {
        if (no == _historyNo) _isLoadingTxs = false;
        notifyListeners();
      }
    }

    Future<Map<String, dynamic>> sendTransaction(
      String toAddress,
      double amount, {
      double? manualFeeRateCoinPerKb,
      bool preferBatchSend = true,
      String? message,
    }) async {
      if (_wallet == null) {
        return {
          'success': false,
          'message': 'Wallet not loaded.',
        };
      }

      if (isSending) {
        return {'success': false, 'message': 'Transaction already in progress. Please wait.'};
      }
      _isSending = true;
      try {
        return await _alone(() async {
          await _loadUnknownPayments(); // also those of other tabs
          if (_unknownPayments.isNotEmpty) {
            return {
              'success': false,
              'blocked': true,
              'message': WalletService.blockedMessage(_unknownPayments),
            };
          }
          return _send(
            toAddress,
            amount,
            manualFeeRateCoinPerKb: manualFeeRateCoinPerKb,
            preferBatchSend: preferBatchSend,
            message: message,
          );
        }, busy: {'success': false, 'message': _busyElsewhere});
      } finally {
        _isSending = false;
        await _loadUnknownPayments();
      }
    }

    Future<Map<String, dynamic>> _send(
      String toAddress,
      double amount, {
      double? manualFeeRateCoinPerKb,
      bool preferBatchSend = true,
      String? message,
    }) async {
      _isLoading = true;
      _message = '⏳ Sending transaction...';
      notifyListeners();

      try {
        final hasExplicitSelection = _selectedUtxoKeys.isNotEmpty;
        final confirmedUtxos = hasExplicitSelection
            ? selectedUtxoList
                .where(WalletService.isSpendable)
                .toList()
            : (await _walletService.getUtxos(
                _rpcUrl,
                _rpcUser,
                _rpcPassword,
                _wallet!.address,
                own: await _addresses(),
              ))
                .where(WalletService.isSpendable)
                .toList();

        final confirmedTotal = confirmedUtxos.fold<double>(
          0.0,
          (sum, u) => sum + (u['amount'] as num).toDouble(),
        );
        final nearSweep = amount >= (confirmedTotal - 0.00001);
        final estimatedSweepVbytes = 11 + (confirmedUtxos.length * 68) + 31;
        final tooLargeForSingleSweep =
            confirmedUtxos.length > _maxMigrationSweepInputs ||
                estimatedSweepVbytes > _maxMigrationSweepVbytes;

        final hasMessage = message != null && message.trim().isNotEmpty;
        if (!hasMessage &&
            preferBatchSend &&
            nearSweep &&
            tooLargeForSingleSweep &&
            confirmedUtxos.isNotEmpty) {
          final batchResult = await _sendSweepInBatches(
            toAddress,
            confirmedUtxos,
            manualFeeRateCoinPerKb: manualFeeRateCoinPerKb,
          );

          _isLoading = false;
          if (batchResult['success'] == true) {
            final txids = (batchResult['batchTxids'] as List<dynamic>? ?? [])
                .map((e) => e.toString())
                .toList();
            _message =
                '✅ Batch send complete: ${txids.length} transaction${txids.length == 1 ? '' : 's'} broadcasted.';
            await refreshBalance();
            notifyListeners();

            Future.delayed(const Duration(seconds: 5), () {
              if (_message.contains('✅')) _message = '';
              notifyListeners();
            });
            return batchResult;
          }

          _message = _failure('${batchResult['message']}');
          notifyListeners();
          return batchResult;
        }
      } catch (e) {
        // Never go on to a single payment from here: part of a batch may be out.
        final text = friendlyError(e);
        _isLoading = false;
        _message = _failure(text);
        notifyListeners();
        return {'success': false, 'message': text};
      }

      Map<String, dynamic> result;
      try {
        result = await _walletService.sendTransaction(
          _rpcUrl,
          _rpcUser,
          _rpcPassword,
          _wallet!.privateKey,
          _wallet!.address,
          toAddress,
          amount,
          manualFeeRateCoinPerKb: manualFeeRateCoinPerKb,
          preSelectedUtxos: _selectedUtxoKeys.isNotEmpty ? selectedUtxoList : null,
          message: message,
          payments: _payments,
          own: await _addresses(),
        );
      } catch (e) {
        _isLoading = false;
        _message = '❌ ${friendlyError(e)}';
        notifyListeners();
        return {
          'success': false,
          'message': _message.replaceFirst('❌ ', ''),
        };
      }

      _isLoading = false;
      if (result['success']) {
        final txid = result['txid'] as String;
        _localPendingTxs.add(txid);

        _message = '✅ Sent! TXID: $txid';
        await refreshBalance();
        notifyListeners();

        Future.delayed(const Duration(seconds: 5), () {
          if (_message.contains('✅')) _message = '';
          notifyListeners();
        });
        return result;
      } else {
        _message = _failure('${result['message']}');
        notifyListeners();
        return result;
      }
    }

    Future<Map<String, dynamic>> assessBatchSendCandidate(
      String toAddress,
      double amount, {
      double? manualFeeRateCoinPerKb,
    }) async {
      if (_wallet == null || amount <= 0) {
        return {
          'isCandidate': false,
          'reason': 'invalid-state',
        };
      }

      final hasExplicitSelection = _selectedUtxoKeys.isNotEmpty;
      final confirmedUtxos = hasExplicitSelection
          ? selectedUtxoList
              .where(WalletService.isSpendable)
              .toList()
          : (await _walletService.getUtxos(
              _rpcUrl,
              _rpcUser,
              _rpcPassword,
              _wallet!.address,
              own: await _addresses(),
            ))
              .where(WalletService.isSpendable)
              .toList();

      if (confirmedUtxos.isEmpty) {
        return {
          'isCandidate': false,
          'reason': 'no-utxos',
        };
      }

      final confirmedTotal = confirmedUtxos.fold<double>(
        0.0,
        (sum, u) => sum + (u['amount'] as num).toDouble(),
      );
      final nearSweep = amount >= (confirmedTotal - 0.00001);

      final sortedAmounts = confirmedUtxos
          .map((u) => (u['amount'] as num).toDouble())
          .toList()
        ..sort((a, b) => b.compareTo(a));

      int toSats(double v) => (v * 1e8).round();
      int estimateFeeSats(double feeRate, int vbytes) =>
          (feeRate * vbytes / 1000 * 1e8).round();

      final feeRate = manualFeeRateCoinPerKb ?? (this.feeRate > 0 ? this.feeRate : 0.00001);
      final isDestLegacy = !toAddress.toLowerCase().startsWith('s2');
      final destOutputSize = isDestLegacy ? 34 : 31;
      final changeOutputSize = 31;

      int predictedInputCount;
      int predictedVbytes;

      if (nearSweep) {
        predictedInputCount = sortedAmounts.length;
        predictedVbytes = 11 + (predictedInputCount * 68) + destOutputSize;
      } else {
        final targetSats = toSats(amount);
        var used = 0;
        var inputSumSats = 0;
        while (used < sortedAmounts.length) {
          inputSumSats += toSats(sortedAmounts[used]);
          used += 1;
          final txSize = 11 + (used * 68) + destOutputSize + changeOutputSize;
          final feeSats = estimateFeeSats(feeRate, txSize);
          if (inputSumSats >= targetSats + feeSats) {
            break;
          }
        }
        predictedInputCount = used;
        predictedVbytes = 11 + (predictedInputCount * 68) + destOutputSize + changeOutputSize;
      }

      final exceedsInputs = predictedInputCount > _maxMigrationSweepInputs;
      final exceedsVbytes = predictedVbytes > _maxMigrationSweepVbytes;
      final sweepTrigger = nearSweep &&
          (sortedAmounts.length > _maxMigrationSweepInputs ||
              (11 + (sortedAmounts.length * 68) + 31) > _maxMigrationSweepVbytes);
      // Batch send implementation is sweep-oriented in this flow, so only
      // suggest batch when the request is effectively a near-sweep transfer.
      final isCandidate = nearSweep && (sweepTrigger || exceedsInputs || exceedsVbytes);

      final chunkSize = _maxSweepInputsPerBatchTx();
      final estimatedBatchCount =
          predictedInputCount <= 0 ? 1 : ((predictedInputCount + chunkSize - 1) ~/ chunkSize);
      final singleFee = feeRate * predictedVbytes / 1000;
      final estimatedTotalBatchFee = singleFee * estimatedBatchCount;

      final reason = sweepTrigger
          ? 'sweep-too-large'
          : exceedsInputs
              ? 'input-count'
              : exceedsVbytes
                  ? 'tx-size'
                  : 'none';

      return {
        'isCandidate': isCandidate,
        'reason': reason,
        'nearSweep': nearSweep,
        'predictedInputCount': predictedInputCount,
        'predictedVbytes': predictedVbytes,
        'estimatedBatchCount': estimatedBatchCount,
        'estimatedSingleFee': double.parse(singleFee.toStringAsFixed(8)),
        'estimatedTotalBatchFee': double.parse(estimatedTotalBatchFee.toStringAsFixed(8)),
        'estimatedNetDelivered':
            double.parse((amount - estimatedTotalBatchFee).toStringAsFixed(8)),
        'confirmedUtxoCount': confirmedUtxos.length,
        'confirmedTotal': double.parse(confirmedTotal.toStringAsFixed(8)),
      };
    }

    int _maxSweepInputsPerBatchTx() {
      final maxByVbytes = ((_maxMigrationSweepVbytes - 42) ~/ 68);
      if (maxByVbytes <= 0) return 1;
      return maxByVbytes < _maxMigrationSweepInputs
          ? maxByVbytes
          : _maxMigrationSweepInputs;
    }

    List<List<Map<String, dynamic>>> _chunkUtxosForSweep(
      List<Map<String, dynamic>> confirmedUtxos,
    ) {
      final chunkSize = _maxSweepInputsPerBatchTx();
      final sorted = List<Map<String, dynamic>>.from(confirmedUtxos)
        ..sort((a, b) => ((b['amount'] as num).toDouble())
            .compareTo((a['amount'] as num).toDouble()));

      final chunks = <List<Map<String, dynamic>>>[];
      for (var i = 0; i < sorted.length; i += chunkSize) {
        final end = (i + chunkSize < sorted.length) ? i + chunkSize : sorted.length;
        chunks.add(sorted.sublist(i, end));
      }
      return chunks;
    }

    Future<Map<String, dynamic>> _sendSweepInBatches(
      String toAddress,
      List<Map<String, dynamic>> confirmedUtxos, {
      double? manualFeeRateCoinPerKb,
    }) async {
      if (_wallet == null) {
        return {
          'success': false,
          'message': 'Wallet not loaded.',
        };
      }

      final chunks = _chunkUtxosForSweep(confirmedUtxos);
      if (chunks.isEmpty) {
        return {
          'success': false,
          'message': 'No confirmed UTXOs available for batch send.',
        };
      }

      final txids = <String>[];
      double totalFee = 0.0;
      double grossSent = 0.0;

      for (var i = 0; i < chunks.length; i++) {
        final chunk = chunks[i];
        final chunkAmount = chunk.fold<double>(
          0.0,
          (sum, u) => sum + (u['amount'] as num).toDouble(),
        );

        _message = '⏳ Broadcasting batch ${i + 1}/${chunks.length}...';
        notifyListeners();

        Map<String, dynamic> result;
        try {
          result = await _walletService.sendTransaction(
            _rpcUrl,
            _rpcUser,
            _rpcPassword,
            _wallet!.privateKey,
            _wallet!.address,
            toAddress,
            chunkAmount,
            manualFeeRateCoinPerKb: manualFeeRateCoinPerKb,
            preSelectedUtxos: chunk,
            payments: _payments,
            own: await _addresses(),
          );
        } catch (e) {
          // Before the broadcast, so this batch did not go out.
          result = {'success': false, 'message': friendlyError(e)};
        }

        if (result['success'] != true) {
          final baseMessage = (result['message'] as String?) ??
              'Unknown error while broadcasting batch ${i + 1}.';
          return {
            'success': false,
            'batched': true,
            'batchTxids': txids,
            'completedBatches': txids.length,
            'totalBatches': chunks.length,
            'requiresManualFee': result['requiresManualFee'] == true,
            'feeEstimationFailed': result['feeEstimationFailed'] == true,
            'statusUnknown': result['statusUnknown'] == true,
            'message': result['statusUnknown'] == true
                ? 'Batch ${i + 1} of ${chunks.length}: $baseMessage '
                    '${txids.length} sent before it, ${chunks.length - i - 1} not sent.'
                : 'Batch ${i + 1}/${chunks.length} failed after '
                    '${txids.length} successful batch(es). $baseMessage',
          };
        }

        final txid = (result['txid'] as String?) ?? '';
        if (txid.isNotEmpty) {
          txids.add(txid);
          _localPendingTxs.add(txid);
        }

        final fee = (result['fee'] as num?)?.toDouble() ?? 0.0;
        totalFee += fee;
        grossSent += chunkAmount;
      }

      return {
        'success': true,
        'batched': true,
        'batchTxids': txids,
        'batchCount': chunks.length,
        'grossAmount': grossSent,
        'fee': totalFee,
        'netAmount': grossSent - totalFee,
      };
    }

    Future<void> fetchUtxosForCoinControl() async {
      if (_wallet == null) return;
      final epoch = _endpointEpoch;
      _isLoadingUtxos = true;
      _availableUtxos = [];
      _selectedUtxoKeys = {};
      _utxoPage = 0;
      _coinControlTruncatedCount = 0;
      notifyListeners();

      try {
        final all = await _walletService.getUtxos(
          _rpcUrl, _rpcUser, _rpcPassword, _wallet!.address,
          own: await _addresses(),
        );
        if (epoch != _endpointEpoch) return;
        _availableUtxos = all
            .where(WalletService.isSpendable)
            .toList();
        _availableUtxos.sort((a, b) =>
            (b['amount'] as num).toDouble().compareTo((a['amount'] as num).toDouble()));

        if (_availableUtxos.length > _maxCoinControlUtxos) {
          _coinControlTruncatedCount = _availableUtxos.length - _maxCoinControlUtxos;
          _availableUtxos = _availableUtxos.sublist(0, _maxCoinControlUtxos);
        }

        await fetchFeeRate();
      } catch (_) {
      } finally {
        if (epoch == _endpointEpoch) _isLoadingUtxos = false;
        notifyListeners();
      }
    }

    void toggleUtxo(String key) {
      if (_selectedUtxoKeys.contains(key)) {
        _selectedUtxoKeys.remove(key);
      } else {
        _selectedUtxoKeys.add(key);
      }
      notifyListeners();
    }

    void selectAllUtxos() {
      _selectedUtxoKeys = _availableUtxos
          .map((u) => '${u['txid']}:${u['vout']}')
          .toSet();
      notifyListeners();
    }

    void clearUtxoSelection() {
      _selectedUtxoKeys = {};
      notifyListeners();
    }

    void setUtxoPage(int page) {
      _utxoPage = page;
      notifyListeners();
    }

    // Call this when send view closes, to reset state
    void resetCoinControl() {
      _availableUtxos = [];
      _selectedUtxoKeys = {};
      _utxoPage = 0;
      _isLoadingUtxos = false;
      _coinControlTruncatedCount = 0;
    }

    Future<bool> validateAddress(String address) async {
      if (address.isEmpty) return false;
      try {
        final result = await _walletService.rpcRequest(
          _rpcUrl, _rpcUser, _rpcPassword, 'validateaddress', [address]);
        return result != null &&
            result['result'] != null &&
            result['result']['isvalid'] == true;
      } catch (_) {
        return false;
      }
    }

    Future<Map<String, dynamic>?> getNetworkInfo() async {
      return await _walletService.getNetworkInfo(_rpcUrl, _rpcUser, _rpcPassword);
    }

    /// Closes the wallet and deletes its remembered copy from this browser.
    /// [forgetRemembered] false only resets the screen state (the setup
    /// screen's back arrow), leaving a remembered wallet behind its password.
    void logout({bool forgetRemembered = true}) {
      _wallet = null;
      _lastSync = null;
      _closeAddresses();
      _historyUnavailable = false;
      _unknownPayments = [];
      _watchedPayments = [];
      _paymentTimer?.cancel();
      _isLoading = false;
      _message = '';
      _localPendingTxs.clear();
      _transactions = [];
      _isLoadingTxs = false;
      if (forgetRemembered) {
        _forgetOwnCopy();
      }
      _lookAtRemembered();
    }

    // Changed from Future<void> to Future<bool>
    Future<bool> loadSeedWallet(
      String mnemonic, {
      bool persistSession = true,
      bool showLoadedMessage = true,
    }) async {
      final problem = seedPhraseProblem(mnemonic);
      if (problem != null) {
        _message = '❌ $problem';
        notifyListeners();
        return false;
      }
      _isLoading = true;
      _message = '⏳ Loading wallet...';
      _rpcUnavailable = false;
      notifyListeners();

      // Give the UI a moment to render the spinner
      await Future.delayed(const Duration(milliseconds: 500));

      // 1. Validate the RPC Connection first
      if (!await _isRpcAvailable()) {
        _message = '❌ Could not reach the server. Check your internet connection and try again.';
        _rpcUnavailable = true;
        _isLoading = false;
        notifyListeners();
        return false;
      }

      final walletData = await _walletService.getWalletFromMnemonic(mnemonic);
      if (walletData == null) {
        _message = '❌ This seed phrase is wrong.';
        _isLoading = false;
        notifyListeners();
        return false;
      }

      final address = walletData['address']!;
      final wif = walletData['privateKey']!;

      try {
        // 2. Fetch network balances using the shared helper
        // The wallet still opens when this fails: balance "unavailable", never 0.
        Map<String, dynamic>? walletBalances;
        String? balanceError;
        try {
          walletBalances = await _fetchAndPopulateWalletBalances(
              address, await _openAddresses(address, walletData['mnemonic']));
        } catch (e) {
          balanceError =
              '⚠️ Could not refresh, balance unavailable. ${friendlyError(e)}';
        }

        _wallet = WalletModel(
          address: address,
          privateKey: wif,
          mnemonic: walletData['mnemonic'],
          type: WalletType.seed,
          balanceKnown: walletBalances != null,
          balance: walletBalances?['balance'] ?? 0.0,
          immatureBalance: walletBalances?['immatureBalance'] ?? 0.0,
          unconfirmedBalance: walletBalances?['unconfirmedBalance'] ?? 0.0,
          isPending: walletBalances?['isPending'] ?? false,
        );
        _opened(balanceKnown: walletBalances != null);

        _isLoading = false;
        _message = balanceError ??
            (showLoadedMessage ? '✅ Wallet loaded successfully!' : '');
        if (persistSession) {
          _startFreshSession();
        }
        notifyListeners();

        // Auto-clear success message
        if (showLoadedMessage) {
          Future.delayed(const Duration(seconds: 5), () {
            if (_message.contains('✅')) _message = '';
            notifyListeners();
          });
        }

        await _loadUnknownPayments();
        // Load transaction history in background
        fetchTransactions();

        return true;
      } catch (e) {
        _message = '❌ ${friendlyError(e)}';
        _isLoading = false;
        notifyListeners();
        return false;
      }
    }

    // Changed from Future<void> to Future<bool>
    Future<bool> loadWifWallet(
      String wif, {
      bool persistSession = true,
      bool showLoadedMessage = true,
    }) async {
      _isLoading = true;
      _message = '⏳ Loading wallet...';
      _rpcUnavailable = false;
      notifyListeners();

      await Future.delayed(const Duration(milliseconds: 500));

      // 1. Validate the RPC Connection first
      if (!await _isRpcAvailable()) {
        _message = '❌ Could not reach the server. Check your internet connection and try again.';
        _rpcUnavailable = true;
        _isLoading = false;
        notifyListeners();
        return false;
      }

      try {
        final address = _walletService.getAddressFromWif(wif);
        if (address == null) {
          _message = looksLikeSeedPhrase(wif)
              ? '❌ This looks like a seed phrase. Go back and choose "Seed Phrase Wallet".'
              : '❌ Invalid WIF Private Key';
          _isLoading = false;
          notifyListeners();
          return false;
        }

        // 2. Fetch network balances using the shared helper
        // The wallet still opens when this fails: balance "unavailable", never 0.
        Map<String, dynamic>? walletBalances;
        String? balanceError;
        try {
          walletBalances = await _fetchAndPopulateWalletBalances(address, null);
        } catch (e) {
          balanceError =
              '⚠️ Could not refresh, balance unavailable. ${friendlyError(e)}';
        }

        _wallet = WalletModel(
          address: address,
          privateKey: wif,
          type: WalletType.wif,
          balanceKnown: walletBalances != null,
          balance: walletBalances?['balance'] ?? 0.0,
          immatureBalance: walletBalances?['immatureBalance'] ?? 0.0,
          unconfirmedBalance: walletBalances?['unconfirmedBalance'] ?? 0.0,
          isPending: walletBalances?['isPending'] ?? false,
        );
        _opened(balanceKnown: walletBalances != null);

        _isLoading = false;
        _message = balanceError ??
            (showLoadedMessage ? '✅ Wallet loaded successfully!' : '');
        if (persistSession) {
          _startFreshSession();
        }
        notifyListeners();

        // Auto-clear success message
        if (showLoadedMessage) {
          Future.delayed(const Duration(seconds: 5), () {
            if (_message.contains('✅')) _message = '';
            notifyListeners();
          });
        }

        await _loadUnknownPayments();
        // Load transaction history in background
        fetchTransactions();

        return true;
      } catch (e) {
        _message = '❌ ${friendlyError(e)}';
        _isLoading = false;
        notifyListeners();
        return false;
      }
    }

    Future<List<Map<String, dynamic>>> _getConfirmedMigrationUtxos(
      String sourceAddress,
    ) async {
      final allUtxos = await _walletService.getUtxos(
        _rpcUrl,
        _rpcUser,
        _rpcPassword,
        sourceAddress,
      );

      return allUtxos
          .where(WalletService.isSpendable)
          .toList();
    }

    Future<String?> _validateMigrationSweepGate(
      List<Map<String, dynamic>> confirmedUtxos,
      double confirmedBalance,
    ) async {
      try {
        if (confirmedUtxos.isEmpty) {
          return 'Migration blocked: no confirmed inputs are available.';
        }

        final inputCount = confirmedUtxos.length;
        final estimatedVbytes = inputCount > _maxMigrationSweepInputs
            ? 11 + (_maxMigrationSweepInputs * 68) + 31
            : 11 + (inputCount * 68) + 31;

        final feeResolution = await _walletService.resolveFeeRate(
          _rpcUrl,
          _rpcUser,
          _rpcPassword,
        );

        if (feeResolution['success'] != true) {
          final detail =
              (feeResolution['message'] as String?) ?? 'Smart fee unavailable.';
          return 'Migration blocked: $detail';
        }

        final feeRate = (feeResolution['feeRate'] as num).toDouble();
        final estimatedFee = double.parse(
          (feeRate * estimatedVbytes / 1000).toStringAsFixed(8),
        );

        if (confirmedBalance <= estimatedFee + 0.00000546) {
          return 'Migration blocked: confirmed balance '
              '(${confirmedBalance.toStringAsFixed(8)} S256) is too low after '
              'estimated fee (${estimatedFee.toStringAsFixed(8)} S256).';
        }

        return null;
      } catch (_) {
        return 'Migration blocked: preflight safety checks failed due to a network or node error.';
      }
    }

    Future<Map<String, dynamic>> assessMigrationBatchCandidate() async {
      if (_wallet == null || _wallet!.type != WalletType.wif) {
        return {
          'isCandidate': false,
          'reason': 'invalid-wallet',
        };
      }

      final confirmedUtxos = await _getConfirmedMigrationUtxos(_wallet!.address);
      final inputCount = confirmedUtxos.length;
      final estimatedVbytes = 11 + (inputCount * 68) + 31;
      final isCandidate = inputCount > _maxMigrationSweepInputs ||
          estimatedVbytes > _maxMigrationSweepVbytes;

      final chunkSize = _maxSweepInputsPerBatchTx();
      final estimatedBatchCount =
          inputCount <= 0 ? 1 : ((inputCount + chunkSize - 1) ~/ chunkSize);

      final confirmedTotal = confirmedUtxos.fold<double>(
        0.0,
        (sum, u) => sum + (u['amount'] as num).toDouble(),
      );

      String reason;
      if (inputCount > _maxMigrationSweepInputs) {
        reason = 'input-count';
      } else if (estimatedVbytes > _maxMigrationSweepVbytes) {
        reason = 'tx-size';
      } else {
        reason = 'none';
      }

      return {
        'isCandidate': isCandidate,
        'reason': reason,
        'inputCount': inputCount,
        'estimatedVbytes': estimatedVbytes,
        'estimatedBatchCount': estimatedBatchCount,
        'confirmedTotal': double.parse(confirmedTotal.toStringAsFixed(8)),
      };
    }

    Future<bool> migrateToSeed({
      int words = 12,
      bool skipSweep = false,
      bool preferBatchSweep = false,
      required bool oldKeySaved,
    }) async {
      if (_wallet == null || _wallet!.type != WalletType.wif) return false;
      if (!oldKeySaved || isSending) return false;
      _isMigrating = true;
      try {
        final done = await _alone<bool?>(
            () => _migrateToSeed(
                words: words, skipSweep: skipSweep, preferBatchSweep: preferBatchSweep),
            busy: null);
        if (done == null) {
          _message = '❌ $_busyElsewhere';
          notifyListeners();
        }
        return done ?? false;
      } finally {
        _isMigrating = false;
      }
    }

    Future<bool> _migrateToSeed({
      required int words,
      required bool skipSweep,
      required bool preferBatchSweep,
    }) async {

      _isLoading = true;
      _message = '⏳ Generating new seed phrase...';
      notifyListeners();

      await Future.delayed(const Duration(milliseconds: 500));

      final oldWif = _wallet!.privateKey;
      final oldAddress = _wallet!.address;

      final balanceFresh = await refreshBalance();
      final latestWallet = _wallet;
      if (latestWallet == null) {
        _isLoading = false;
        _message = '❌ Migration failed: wallet state unavailable.';
        notifyListeners();
        return false;
      }

      final String? blocked = _unknownPayments.isNotEmpty
          ? 'a payment with an unknown status has to be settled first.'
          : !balanceFresh || !latestWallet.balanceKnown
              ? 'your balance could not be checked. Please try again in a moment.'
              : _watchedPayments.isNotEmpty
              ? 'a cancelled payment is not final yet. Try again in a few blocks.'
              : latestWallet.immatureBalance > 0
                  ? 'you have ${latestWallet.immatureBalance.toStringAsFixed(8)} S256 in mining '
                      'rewards that cannot be moved yet. Try again when they are spendable.'
                  : null;
      if (blocked != null) {
        _isLoading = false;
        _message = '❌ Migration blocked: $blocked';
        notifyListeners();
        return false;
      }

      if (latestWallet.hasPending) {
        _isLoading = false;
        _message =
            '❌ Migration blocked: pending transactions detected. Wait for confirmations and retry.';
        notifyListeners();
        return false;
      }

      final currentBalance = latestWallet.balance;
      List<Map<String, dynamic>> migrationUtxos = const [];

      if (currentBalance > 0.00001 && !skipSweep) {
        try {
          migrationUtxos = await _getConfirmedMigrationUtxos(oldAddress);
        } catch (e) {
          _isLoading = false;
          _message = '❌ Migration blocked: ${friendlyError(e)}';
          notifyListeners();
          return false;
        }
        final migrationGateReason = await _validateMigrationSweepGate(
          migrationUtxos,
          currentBalance,
        );
        if (migrationGateReason != null) {
          _isLoading = false;
          _message = '❌ $migrationGateReason';
          notifyListeners();
          return false;
        }
      }

      final walletData = await _walletService.generateNewSeedWallet(words: words);
      final mnemonic = walletData['mnemonic']!;
      final newAddress = walletData['address']!;
      final newWif = walletData['privateKey']!;

      if (currentBalance > 0.00001 && !skipSweep) {
        final estimatedSweepVbytes = 11 + (migrationUtxos.length * 68) + 31;
        final useChunkedSweep = migrationUtxos.length > _maxMigrationSweepInputs ||
            estimatedSweepVbytes > _maxMigrationSweepVbytes;

        if (useChunkedSweep) {
          if (!preferBatchSweep) {
            _isLoading = false;
            _message =
                '❌ Migration blocked: this wallet requires multiple sweep transactions. '
                'Enable batch migration and retry.';
            notifyListeners();
            return false;
          }

          final batchResult = await _sendMigrationSweepInBatches(
            destinationAddress: newAddress,
            sourceWif: oldWif,
            sourceAddress: oldAddress,
            confirmedUtxos: migrationUtxos,
          );

          final batchTxids = (batchResult['batchTxids'] as List<dynamic>? ?? [])
              .map((e) => e.toString())
              .where((txid) => txid.isNotEmpty)
              .toList();
          for (final txid in batchTxids) {
            _localPendingTxs.add(txid);
          }

          if (batchResult['success'] == true) {
            _wallet = WalletModel(
              address: newAddress,
              privateKey: newWif,
              mnemonic: mnemonic,
              type: WalletType.seed,
              balance: 0.0,
            );

            _isLoading = false;
            _message =
                '✅ Batch migration successful! ${batchTxids.length} transaction${batchTxids.length == 1 ? '' : 's'} broadcasted.';
            notifyListeners();
            _persistCurrentSession();

            Future.delayed(const Duration(seconds: 5), () {
              if (_message.contains('✅')) _message = '';
              notifyListeners();
            });

            refreshBalance();
            return true;
          }

          // Also with a status unknown: the coins may be in the new wallet, so
          // its seed must be kept and shown.
          final batchUnknown = batchResult['statusUnknown'] == true;
          if (batchTxids.isNotEmpty || batchUnknown) {
            _wallet = WalletModel(
              address: newAddress,
              privateKey: newWif,
              mnemonic: mnemonic,
              type: WalletType.seed,
              balance: 0.0,
            );

            _isLoading = false;
            _message =
                '⚠️ Migration partially completed (${batchTxids.length}/${(batchResult['totalBatches'] as int?) ?? 0} batches). '
                'Some funds were already moved to the new wallet. Back up the new seed now.';
            notifyListeners();
            _persistCurrentSession();
            await _loadUnknownPayments();
            refreshBalance();
            return true;
          }

          _isLoading = false;
          _message = '❌ Migration failed: ${batchResult['message']}';
          notifyListeners();
          return false;
        } else {
          _message = '⏳ Sweeping funds to new address...';
          notifyListeners();

          final migrationFeeResolution = await _walletService.resolveFeeRate(
            _rpcUrl,
            _rpcUser,
            _rpcPassword,
          );
          if (migrationFeeResolution['success'] != true) {
            _isLoading = false;
            _message = '❌ Migration failed: could not establish a safe fee rate.';
            notifyListeners();
            return false;
          }

          final migrationFeeSource =
              (migrationFeeResolution['source'] as String?) ?? 'unavailable';
          const allowedNodeSources = {'estimated', 'baseline', 'clamped'};
          if (!allowedNodeSources.contains(migrationFeeSource)) {
            _isLoading = false;
            _message =
                '❌ Migration failed: node fee estimate unavailable (source: $migrationFeeSource).';
            notifyListeners();
            return false;
          }

          final migrationFeeRate =
              (migrationFeeResolution['feeRate'] as num).toDouble();

          Map<String, dynamic> result;
          try {
            result = await _walletService.sendTransaction(
              _rpcUrl,
              _rpcUser,
              _rpcPassword,
              oldWif,
              oldAddress,
              newAddress,
              currentBalance,
              manualFeeRateCoinPerKb: migrationFeeRate,
              payments: _payments,
              alsoShowFor: [newAddress],
            );
          } catch (e) {
            result = {'success': false, 'message': friendlyError(e)};
          }

          if (result['statusUnknown'] == true) {
            // The coins may be in the new wallet already: switch to it and
            // have its seed backed up. The payment is checked from there.
            _wallet = WalletModel(
              address: newAddress,
              privateKey: newWif,
              mnemonic: mnemonic,
              type: WalletType.seed,
            );
            _isLoading = false;
            _message = '⚠️ The transfer to the new wallet is not confirmed yet. '
                'Back up the new seed now, and keep your old private key until the coins arrive.';
            notifyListeners();
            _persistCurrentSession();
            await _loadUnknownPayments();
            return true;
          }

          if (!result['success']) {
            _isLoading = false;
            _message = '❌ Migration failed: ${result['message']}';
            notifyListeners();
            return false;
          }
          _localPendingTxs.add(result['txid'] as String);
        }
      }

      _wallet = WalletModel(
        address: newAddress,
        privateKey: newWif,
        mnemonic: mnemonic,
        type: WalletType.seed,
        balance: 0.0,
      );

      _isLoading = false;
      _message = currentBalance > 0
          ? '✅ Migration successful! Funds swept.'
          : '✅ Migration successful! (Empty wallet)';
      notifyListeners();
      _persistCurrentSession();

      Future.delayed(const Duration(seconds: 5), () {
        if (_message.contains('✅')) _message = '';
        notifyListeners();
      });

      refreshBalance();
      return true;
    }

    Future<Map<String, dynamic>> _sendMigrationSweepInBatches({
      required String destinationAddress,
      required String sourceWif,
      required String sourceAddress,
      required List<Map<String, dynamic>> confirmedUtxos,
    }) async {
      final chunks = _chunkUtxosForSweep(confirmedUtxos);
      if (chunks.isEmpty) {
        return {
          'success': false,
          'message': 'No confirmed UTXOs available for migration batch sweep.',
        };
      }

      final feeResolution = await _walletService.resolveFeeRate(
        _rpcUrl,
        _rpcUser,
        _rpcPassword,
      );

      if (feeResolution['success'] != true) {
        return {
          'success': false,
          'message': 'Could not establish safe fee rate for batch migration.',
        };
      }

      final migrationFeeSource =
          (feeResolution['source'] as String?) ?? 'unavailable';
      const allowedNodeSources = {'estimated', 'baseline', 'clamped'};
      if (!allowedNodeSources.contains(migrationFeeSource)) {
        return {
          'success': false,
          'message':
              'Node fee estimate unavailable for batch migration (source: $migrationFeeSource).',
        };
      }

      final migrationFeeRate = (feeResolution['feeRate'] as num).toDouble();

      final txids = <String>[];
      for (var i = 0; i < chunks.length; i++) {
        final chunk = chunks[i];
        final chunkAmount = chunk.fold<double>(
          0.0,
          (sum, u) => sum + (u['amount'] as num).toDouble(),
        );

        _message = '⏳ Migrating batch ${i + 1}/${chunks.length}...';
        notifyListeners();

        Map<String, dynamic> result;
        try {
          result = await _walletService.sendTransaction(
            _rpcUrl,
            _rpcUser,
            _rpcPassword,
            sourceWif,
            sourceAddress,
            destinationAddress,
            chunkAmount,
            manualFeeRateCoinPerKb: migrationFeeRate,
            preSelectedUtxos: chunk,
            payments: _payments,
            alsoShowFor: [destinationAddress],
          );
        } catch (e) {
          result = {'success': false, 'message': friendlyError(e)};
        }

        if (result['success'] != true) {
          return {
            'success': false,
            'statusUnknown': result['statusUnknown'] == true,
            'batchTxids': txids,
            'completedBatches': txids.length,
            'totalBatches': chunks.length,
            'message': result['message'] ??
                'Batch migration failed at ${i + 1}/${chunks.length}.',
          };
        }

        final txid = (result['txid'] as String?) ?? '';
        if (txid.isNotEmpty) {
          txids.add(txid);
        }
      }

      return {
        'success': true,
        'batchTxids': txids,
        'totalBatches': chunks.length,
      };
    }
  }