import 'dart:convert';
import 'dart:typed_data';
import 'dart:math';
import 'package:http/http.dart' as http;
import 'package:pointycastle/digests/ripemd160.dart';
import 'package:bip32/bip32.dart' as bip32;
import 'package:crypto/crypto.dart';
import 'package:bech32/bech32.dart';
import 'package:base_x/base_x.dart';
import 'package:bip39/bip39.dart' as bip39;
import 'package:hex/hex.dart';
import '../config.dart';
import 'coin_choice.dart';
import 'hd_addresses.dart';
import 'payment_cancel.dart';
import 'pending_payment.dart';
import '../services/s256_signer.dart';
import 'rpc_errors.dart';
import '../services/fee_guard.dart';
import 'seed_phrase.dart';

class WalletService {
  // Confirmed coins that a pending payment spends, by wallet address.
  final Map<String, double> _beingSpent = {};

  /// Not part of any balance, but the confirmed history still counts them: the
  /// balance chart starts from both. As of the last [getUtxos].
  double coinsBeingSpent(String address) => _beingSpent[address] ?? 0;

  /// Mining rewards can be spent from this many confirmations, the same
  /// moment as in the S256 Core wallet.
  static const int coinbaseSpendableAt = 201;

  // Longer than the server's own limits, so that its answer comes first.
  static const Duration _rpcTimeout = Duration(seconds: 65);

  final BaseXCodec base58 = BaseXCodec('123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz');

  static const String addressPrefix = 's2';
  static const int networkPrefix = 0xBF;

  // Generate a new wallet
  Map<String, String> generateNewWallet() {
    final random = Random.secure();
    final privateKeyBytes = Uint8List(32);
      for (int i = 0; i < 32; i++) {
        privateKeyBytes[i] = random.nextInt(256);
      }

    final wif = privateKeyToWif(privateKeyBytes);
    final address = getAddressFromWif(wif);
    return {
        'privateKey': wif,
        'address': address ?? '',
      };
    }

    // Generate a new Seed Phrase wallet
    Future<Map<String, String>> generateNewSeedWallet({int words = 12}) async {
    final int strength = words == 24 ? 256 : 128;
    final mnemonic = bip39.generateMnemonic(strength: strength);
    return (await getWalletFromMnemonic(mnemonic))!;
    }

    /// The returned phrase is the tidied one; that is the one to keep.
    Future<Map<String, String>?> getWalletFromMnemonic(String input) async {
    final mnemonic = normalizeSeedPhrase(input);
    if (!bip39.validateMnemonic(mnemonic)) return null;

    final seed = seedOf(mnemonic, keepForNextUse: true);
    final root = bip32.BIP32.fromSeed(seed);

    final child = root.derivePath("m/44'/0'/0'/0/0");
    final privateKey = child.privateKey!;

    final wif = privateKeyToWif(privateKey);
    final address = getAddressFromWif(wif);

    return {
      'mnemonic': mnemonic,
      'privateKey': wif,
      'address': address ?? '',
    };
  }

  // Convert private key to WIF
  String privateKeyToWif(Uint8List privateKey) {
    final extended = Uint8List(1 + privateKey.length + 1);
    extended[0] = networkPrefix;
    extended.setRange(1, 1 + privateKey.length, privateKey);
    extended[extended.length - 1] = 0x01; // Compressed flag

    final checksum = _calculateChecksum(extended);
    final withChecksum = Uint8List(extended.length + checksum.length);
    withChecksum.setRange(0, extended.length, extended);
    withChecksum.setRange(extended.length, withChecksum.length, checksum);

    return base58.encode(withChecksum);
  }

  // Get address from WIF private key
  String? getAddressFromWif(String wifPrivateKey) {
    try {
      final privateKey = wifToPrivateKey(wifPrivateKey);
      final node = bip32.BIP32.fromPrivateKey(privateKey, Uint8List(32));
      final pubKey = node.publicKey;
      final pubKeyHash = _pubKeyToP2WPKH(pubKey);
      return _encodeBech32Address(addressPrefix, 0, pubKeyHash);
    } catch (e) {
      return null;
    }
  }

  Uint8List wifToPrivateKey(String wif) {
    final bytes = base58.decode(wif);
    final keyWithChecksum = bytes.sublist(0, bytes.length - 4);
    final checksum = bytes.sublist(bytes.length - 4);

    final calculatedChecksum = _calculateChecksum(keyWithChecksum);
    if (!_listEquals(checksum, calculatedChecksum)) {
      throw Exception('Invalid WIF checksum');
    }

    if (keyWithChecksum[0] != networkPrefix) {
      throw Exception('Incompatible WIF prefix: 0x${keyWithChecksum[0].toRadixString(16).toUpperCase()}. S256 uses 0x${networkPrefix.toRadixString(16).toUpperCase()} (Check your WIF prefix and ensure you are using a compatible wallet).');
    }

    return Uint8List.fromList(keyWithChecksum.sublist(
        1, keyWithChecksum.length - (keyWithChecksum.length > 32 ? 1 : 0)));
  }

  Uint8List _calculateChecksum(Uint8List data) {
    final sha256_1 = sha256.convert(data).bytes;
    final sha256_2 = sha256.convert(Uint8List.fromList(sha256_1)).bytes;
    return Uint8List.fromList(sha256_2.sublist(0, 4));
  }

  Uint8List _pubKeyToP2WPKH(List<int> pubKey) {
    final sha256Hash = sha256.convert(pubKey).bytes;
    final ripemd160Hash = RIPEMD160Digest().process(Uint8List.fromList(sha256Hash));
    return Uint8List.fromList(ripemd160Hash);
  }

  String _encodeBech32Address(String hrp, int version, Uint8List program) {
    final converted = _convertBits(program, 8, 5, true);
    final data = [version] + converted;
    return const Bech32Codec().encode(Bech32(hrp, data));
  }

  List<int> _convertBits(List<int> data, int from, int to, bool pad) {
    int acc = 0, bits = 0;
    final ret = <int>[];
    final maxv = (1 << to) - 1;

    for (final value in data) {
      if (value < 0 || (value >> from) != 0) throw Exception('Invalid value');
      acc = (acc << from) | value;
      bits += from;
      while (bits >= to) {
        bits -= to;
        ret.add((acc >> bits) & maxv);
      }
    }

    if (pad && bits > 0) ret.add((acc << (to - bits)) & maxv);
    if (!pad && (bits >= from || ((acc << (to - bits)) & maxv) != 0)) {
      throw Exception('Invalid padding');
    }
    return ret;
  }

  bool _listEquals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  // RPC calls
  Future<Map<String, dynamic>?> rpcRequest(
    String rpcUrl,
    String rpcUser,
    String rpcPassword,
    String method,
    [List<dynamic>? params]
  ) async {
    final headers = <String, String>{
      'Content-Type': 'application/json',
    };

    if (rpcUser.isNotEmpty || rpcPassword.isNotEmpty) {
      final auth = 'Basic ${base64Encode(utf8.encode('$rpcUser:$rpcPassword'))}';
      headers['Authorization'] = auth;
    }

    final body = jsonEncode({
      'jsonrpc': '1.0',
      'id': 'web',
      'method': method,
      'params': params ?? [],
    });

    final response = await http
        .post(Uri.parse(rpcUrl), headers: headers, body: body)
        .timeout(_rpcTimeout);

    if (response.statusCode != 200) {
      // A node without the proxy reports its own errors with an HTTP error
      // status and a JSON body.
      try {
        final decoded = jsonDecode(response.body);
        if (decoded is Map<String, dynamic> && decoded['error'] is Map) return decoded;
      } on FormatException catch (_) {}
      throw RpcHttpException(response.statusCode);
    }

    final dynamic decoded = jsonDecode(response.body);
    if (decoded is Map<String, dynamic>) {
      return decoded;
    }

    throw const RpcReplyException('not a JSON object');
  }

  /// One scan over [addresses]. Anything but a complete one throws: "could not
  /// look" must never be read as "no coins".
  Future<({int height, Object? block, List<Map<String, dynamic>> coins})> _scan(
    String rpcUrl,
    String rpcUser,
    String rpcPassword,
    List<String> addresses,
  ) async {
    final scan = rpcResult(await rpcRequest(rpcUrl, rpcUser, rpcPassword, 'scantxoutset', [
      'start',
      [
        for (final a in addresses) {'desc': 'addr($a)'}
      ]
    ]));
    if (scan is! Map || scan['success'] != true || scan['unspents'] is! List) {
      throw const RpcReplyException('incomplete scan');
    }

    // The height the scan was made at; older nodes leave it out.
    final height = scan['height'] ??
        rpcResult(await rpcRequest(rpcUrl, rpcUser, rpcPassword, 'getblockcount'));
    final int currentHeight = (height as num).toInt();

    // scantxoutset already returns each output's scriptPubKey. Keeping it
    // saves sendTransaction one gettxout round trip per UTXO, which made a
    // send from a wallet with hundreds of UTXOs take tens of seconds. Only
    // the scripts of these addresses are accepted: addr(<address>) can't match
    // any other, so anything else from the server is dropped and looked up.
    final owners = <String, String>{};
    for (final a in addresses) {
      try {
        owners[HEX.encode(S256Signer.scriptFromAddress(a))] = a;
      } catch (_) {}
    }
    final List<Map<String, dynamic>> coins = [];
    for (final u in scan['unspents'] as List) {
      final int utxoHeight = (u['height'] as num).toInt();
      final int conf = utxoHeight > 0 && currentHeight >= utxoHeight
          ? currentHeight - utxoHeight + 1
          : 1;
      final script = u['scriptPubKey'];
      final amount = u['amount'];
      final owner = script is String ? owners[script.toLowerCase()] : null;
      if (owner == null && addresses.length > 1) {
        // Nobody could tell which address, and so which key, it belongs to.
        throw const RpcReplyException('a coin without its address');
      }
      coins.add({
        'txid': u['txid'] as String,
        'vout': (u['vout'] as num).toInt(),
        'amount': amount is num ? amount.toDouble() : double.parse(amount as String),
        'height': utxoHeight,
        'confirmations': conf,
        'address': owner ?? addresses.single,
        if (u['coinbase'] == true) 'coinbase': true,
        if (owner != null) 'scriptPubKey': (script as String).toLowerCase(),
      });
    }
    return (height: currentHeight, block: scan['bestblock'], coins: coins);
  }

  /// The RPC proxy takes at most this many addresses in one scan.
  static const int _scanLimit = 500;

  /// The confirmed coins of all addresses of a seed wallet. Normally one scan;
  /// more only when it turns out that the wallet used later addresses.
  Future<List<Map<String, dynamic>>> _scanAll(
      String rpcUrl, String rpcUser, String rpcPassword, WalletAddresses own) async {
    final history = own.refreshHistory();
    var waited = false;
    for (var attempt = 0; attempt < 4; attempt++) {
      final coins = <Map<String, dynamic>>[];
      final done = <String>{};
      final tips = <Object?>{};
      while (true) {
        final open = [
          for (final a in await own.searched())
            if (!done.contains(a.address)) a.address,
        ];
        if (open.isEmpty) {
          if (waited) break;
          await history;
          waited = true;
          continue;
        }
        final part = open.sublist(0, min(_scanLimit, open.length));
        final scan = await _scan(rpcUrl, rpcUser, rpcPassword, part);
        done.addAll(part);
        coins.addAll(scan.coins);
        tips.add(scan.block ?? scan.height);
        own.noteUsed([for (final c in scan.coins) own.ofAddress(c['address'] as String)!]);
      }
      // A block between two scans could move a coin from one to the other, and
      // it would count twice or not at all.
      if (tips.length == 1) {
        own.noteSearch();
        return coins;
      }
    }
    throw const RpcReplyException('new blocks during every scan');
  }

  /// The coins of [address], or of all addresses of the wallet when [own] is
  /// given. Each one carries the 'address' it is on.
  Future<List<Map<String, dynamic>>> getUtxos(
    String rpcUrl,
    String rpcUser,
    String rpcPassword,
    String address, {
    WalletAddresses? own,
  }) async {
    // 1. Get confirmed UTXOs from the chain.
    final confirmedUtxos = own == null
        ? (await _scan(rpcUrl, rpcUser, rpcPassword, [address])).coins
        : await _scanAll(rpcUrl, rpcUser, rpcPassword, own);
    bool isOurs(Object? a) =>
        a is String && (own == null ? a == address : own.ofAddress(a) != null);

    // 2. Get the mempool. Without it a coin that was just spent would look
    // spendable, so a failure here fails the whole refresh too.
    final List<Map<String, dynamic>> decodedMempool = [];
    final txids = rpcResult(
        await rpcRequest(rpcUrl, rpcUser, rpcPassword, 'getrawmempool', [false])) as List;
    for (final txid in txids) {
      final rawTx = await rpcRequest(
          rpcUrl, rpcUser, rpcPassword, 'getrawtransaction', [txid, true]);
      final error = rawTx?['error'];
      // -5: it left the mempool since the list was read
      if (error is Map && error['code'] == -5) continue;
      decodedMempool.add(rpcResult(rawTx) as Map<String, dynamic>);
    }

    final List<Map<String, dynamic>> finalUtxos = [];
    bool hasMempoolActivity = false;

    // 3. Process Decoded Mempool (Detect spends and incoming)
    final spentInMempool = <String>{};
    final incomingFromMempool = <Map<String, dynamic>>[];

    for (var data in decodedMempool) {
      final String txid = data['txid'] ?? '';
      
      // Check inputs (detect our coins being spent)
      final vins = data['vin'] as List<dynamic>? ?? [];
      for (var vin in vins) {
        // Handle both RPC (txid/vout) and Explorer (prev_txid/prev_vout or similar) formats
        final String? vinTxid = vin['txid'] ?? vin['prev_txid'];
        final dynamic vinVout = vin['vout'] ?? vin['prev_vout'];
        if (vinTxid != null && vinVout != null) {
          spentInMempool.add('$vinTxid:$vinVout');
        }
      }

      // Check outputs (detect new funds or change)
      final vouts = data['vout'] as List<dynamic>? ?? [];
      for (var vout in vouts) {
        final scriptPubKey = vout['scriptPubKey'] as Map<String, dynamic>? ?? {};
        final addresses = scriptPubKey['addresses'] as List<dynamic>? ?? [];
        final String? singleAddr = scriptPubKey['address'] as String?;
        
        final owner = [singleAddr, ...addresses].where(isOurs).firstOrNull;
        if (owner != null) {
          // --- Safe Numeric Parsing ---
          double parsedAmount = 0.0;
          final rawValue = vout['value'];
          if (rawValue is num) {
            parsedAmount = rawValue.toDouble();
          } else if (rawValue is String) {
            parsedAmount = double.tryParse(rawValue) ?? 0.0;
          }
          incomingFromMempool.add({
            'txid': txid,
            'vout': vout['n'] ?? 0,
            'amount': parsedAmount, // Safely parsed amount
            'address': owner as String,
            'confirmations': 0,
          });
          hasMempoolActivity = true;
        }
      }
    } 

    // An unconfirmed coin that is spent again already is not ours to count.
    incomingFromMempool.removeWhere(
        (u) => spentInMempool.contains('${u['txid']}:${u['vout']}'));
    if (own != null) {
      own.noteUsed([for (final u in incomingFromMempool) own.ofAddress(u['address'] as String)!]);
      own.noteSpent([
        for (final u in confirmedUtxos)
          if (spentInMempool.contains('${u['txid']}:${u['vout']}'))
            own.ofAddress(u['address'] as String)!,
      ]);
      await own.settle();
    }

    // 4. Merge Confirmed and Mempool
    for (var utxo in confirmedUtxos) {
      final outpoint = '${utxo['txid']}:${utxo['vout']}';
      if (spentInMempool.contains(outpoint)) {
        hasMempoolActivity = true; // Flag that a confirmed coin is being spent
      } else {
        finalUtxos.add(utxo);
      }
    }
    _beingSpent[address] = _sum(confirmedUtxos.where(
        (u) => spentInMempool.contains('${u['txid']}:${u['vout']}')));
    finalUtxos.addAll(incomingFromMempool);
    own?.noteCoins(finalUtxos);

    // 5. Final Force-Yellow logic
    if (hasMempoolActivity && !finalUtxos.any((u) => u['confirmations'] == 0)) {
      finalUtxos.add({
        'txid': 'pending_marker',
        'amount': 0.0,
        'confirmations': 0,
      });
    }

    return finalUtxos;
  }

  double? _parsePositiveFeeRate(dynamic value) {
    if (value is num) {
      final parsed = value.toDouble();
      return parsed > 0 ? parsed : null;
    }
    if (value is String) {
      final parsed = double.tryParse(value);
      if (parsed != null && parsed > 0) return parsed;
    }
    return null;
  }

  Future<double> _resolveNodeBaselineFee(
    String rpcUrl,
    String rpcUser,
    String rpcPassword,
  ) async {
    const hardFloor = 0.00001;
    double relayFee = hardFloor;
    double incrementalFee = hardFloor;
    double mempoolMinFee = hardFloor;

    try {
      final netInfo = await rpcRequest(
        rpcUrl,
        rpcUser,
        rpcPassword,
        'getnetworkinfo',
      );
      final relay = _parsePositiveFeeRate(netInfo?['result']?['relayfee']);
      final incremental =
          _parsePositiveFeeRate(netInfo?['result']?['incrementalfee']);
      if (relay != null) relayFee = relay;
      if (incremental != null) incrementalFee = incremental;
    } catch (_) {}

    try {
      final mempoolInfo = await rpcRequest(
        rpcUrl,
        rpcUser,
        rpcPassword,
        'getmempoolinfo',
      );
      final mempoolMin =
          _parsePositiveFeeRate(mempoolInfo?['result']?['mempoolminfee']);
      if (mempoolMin != null) mempoolMinFee = mempoolMin;
    } catch (_) {}

    return max(hardFloor, max(relayFee, max(incrementalFee, mempoolMinFee)));
  }

  // Rates reported by the endpoint are untrusted: refuse anything above the
  // fixed ceiling. Manual rates are checked right before signing.
  Future<Map<String, dynamic>> resolveFeeRate(
    String rpcUrl,
    String rpcUser,
    String rpcPassword, {
    double? manualFeeRateCoinPerKb,
  }) async {
    final result = await _resolveFeeRateUnchecked(
      rpcUrl,
      rpcUser,
      rpcPassword,
      manualFeeRateCoinPerKb: manualFeeRateCoinPerKb,
    );
    if (result['success'] == true && result['source'] != 'manual') {
      final rate = (result['feeRate'] as num).toDouble();
      if (FeeGuard.isRateAboveCeiling(rate)) {
        return {
          'success': false,
          'reason': 'fee-rate-too-high',
          'message': FeeGuard.rateAboveCeilingMessage(rate),
        };
      }
    }
    return result;
  }

  Future<Map<String, dynamic>> _resolveFeeRateUnchecked(
    String rpcUrl,
    String rpcUser,
    String rpcPassword, {
    double? manualFeeRateCoinPerKb,
  }) async {
    if (manualFeeRateCoinPerKb != null) {
      if (manualFeeRateCoinPerKb <= 0) {
        return {
          'success': false,
          'message': 'Manual fee rate must be greater than zero.',
          'reason': 'invalid-manual-fee',
        };
      }
      return {
        'success': true,
        'feeRate': manualFeeRateCoinPerKb,
        'source': 'manual',
      };
    }

    try {
      final baselineFeeRate = await _resolveNodeBaselineFee(
        rpcUrl,
        rpcUser,
        rpcPassword,
      );
      final response = await rpcRequest(
        rpcUrl,
        rpcUser,
        rpcPassword,
        'estimatesmartfee',
        [6],
      );

      if (response?['error'] != null) {
        return {
          'success': true,
          'feeRate': baselineFeeRate,
          'baselineFeeRate': baselineFeeRate,
          'source': 'baseline',
          'message': 'Smart fee unavailable. Using node baseline fee.',
        };
      }

      final double? feeRate =
          _parsePositiveFeeRate(response?['result']?['feerate']);

      if (feeRate == null || feeRate <= 0) {
        return {
          'success': true,
          'feeRate': baselineFeeRate,
          'baselineFeeRate': baselineFeeRate,
          'source': 'baseline',
          'message':
              'Estimator returned no usable value. Using node baseline fee.',
        };
      }

      final sanityCeiling = baselineFeeRate * 50;
      if (feeRate > sanityCeiling) {
        return {
          'success': true,
          'feeRate': baselineFeeRate,
          'baselineFeeRate': baselineFeeRate,
          'estimatedFeeRate': feeRate,
          'sanityCeiling': sanityCeiling,
          'source': 'clamped',
          'message':
              'Estimator outlier (${feeRate.toStringAsFixed(8)} S256/kvB). '
                  'Using baseline ${baselineFeeRate.toStringAsFixed(8)} S256/kvB.',
        };
      }

      return {
        'success': true,
        'feeRate': feeRate,
        'baselineFeeRate': baselineFeeRate,
        'source': 'estimated',
      };
    } catch (_) {
      final baselineFeeRate = await _resolveNodeBaselineFee(
        rpcUrl,
        rpcUser,
        rpcPassword,
      );
      return {
        'success': true,
        'feeRate': baselineFeeRate,
        'baselineFeeRate': baselineFeeRate,
        'source': 'baseline',
        'message': 'Fee estimation request failed. Using node baseline fee.',
      };
    }
  }

  /// Size of a payment with change, in vbytes.
  static int _paymentSize(int inputs, String toAddress) =>
      11 + inputs * 68 + (toAddress.toLowerCase().startsWith('s2') ? 31 : 34) + 31;

  // Send transaction
  Future<Map<String, dynamic>> sendTransaction(
    String rpcUrl,
    String rpcUser,
    String rpcPassword,
    String privateKeyWif,
    String fromAddress,
    String toAddress,
    double amount, {
    double? manualFeeRateCoinPerKb,
    List<Map<String, dynamic>>? preSelectedUtxos,
    String? message,
    required PendingPayments payments,
    List<String> alsoShowFor = const [],
    WalletAddresses? own,
  }) async {
    int toSats(num coins) => (coins.toDouble() * 1e8).round();
    double toCoins(int sats) => sats / 1e8;
    int estimateFeeSats(double feeRateCoinPerKb, int vbytes) {
      final feeCoins = feeRateCoinPerKb * vbytes / 1000;
      return toSats(feeCoins);
    }

    // ── 0. Build optional OP_RETURN output for the custom message ──────────
    Uint8List? opReturnScript;
    final trimmedMessage = message?.trim();
    if (trimmedMessage != null && trimmedMessage.isNotEmpty) {
      final msgBytes = Uint8List.fromList(utf8.encode(trimmedMessage));
      if (msgBytes.length > 80) {
        return {
          'success': false,
          'message':
              'Message too long (${msgBytes.length} bytes). Maximum is 80 bytes.',
        };
      }
      try {
        opReturnScript = S256Signer.buildOpReturnScript(msgBytes);
      } catch (e) {
        return {'success': false, 'message': 'Invalid message: $e'};
      }
    }
    final int opReturnOutputSize =
        opReturnScript == null ? 0 : 8 + 1 + opReturnScript.length;

    // An earlier payment with an unknown status may still go through: a new
    // one could pay twice.
    final open = (await payments.forAddress(fromAddress)).where((p) => p.isOpen).toList();
    if (open.isNotEmpty) {
      return {'success': false, 'blocked': true, 'message': blockedMessage(open)};
    }

    // ── 1. Get UTXOs ────────────────────────────────────────────────────────
    final allUtxos = await getUtxos(rpcUrl, rpcUser, rpcPassword, fromAddress, own: own);
    var utxos = (preSelectedUtxos != null && preSelectedUtxos.isNotEmpty)
        ? preSelectedUtxos
        : allUtxos.where(isSpendable).toList();

    if (utxos.isEmpty) {
      final hasPending = allUtxos.any((u) =>
          u['txid'] != 'pending_marker' && (u['confirmations'] as int) == 0);
      final immature = calculateImmatureBalance(allUtxos);
      if (!hasPending && immature > 0) {
        return {
          'success': false,
          'message': 'Your mining rewards (${immature.toStringAsFixed(8)} S256) can be spent '
              'from $coinbaseSpendableAt confirmations.',
        };
      }
      return {
        'success': false,
        'message': hasPending
            ? 'Your funds are pending confirmation. Please wait approximately 20 minutes before sending again.'
            : 'No confirmed funds available. Please wait approximately 20 minutes for your deposit to confirm.',
      };
    }

    // ── 2. Ensure every UTXO has a scriptPubKey UP FRONT ────────────────────
    for (final utxo in utxos) {
      if (utxo['scriptPubKey'] == null || (utxo['scriptPubKey'] as String).isEmpty) {
        try {
          final txOut = await rpcRequest(
            rpcUrl, rpcUser, rpcPassword,
            'gettxout',
            [utxo['txid'], utxo['vout']],
          );
          if (txOut?['result']?['scriptPubKey']?['hex'] != null) {
            utxo['scriptPubKey'] = txOut!['result']['scriptPubKey']['hex'] as String;
          }
        } catch (_) {}
      }
      
      // Fallback directly to script generation from address if RPC fails
      if (utxo['scriptPubKey'] == null || (utxo['scriptPubKey'] as String).isEmpty) {
        try {
          final generatedScript = S256Signer.scriptFromAddress(utxo['address'] as String? ?? fromAddress);
          utxo['scriptPubKey'] = HEX.encode(generatedScript);
        } catch (_) {
          return {
            'success': false,
            'message': 'Could not resolve scriptPubKey for UTXO ${utxo['txid']}.',
          };
        }
      }
    }

    final totalAvailableSats = utxos.fold<int>(
      0,
      (sum, u) => sum + toSats((u['amount'] as num).toDouble()),
    );
    final requestedAmountSats = toSats(amount);
    final bool isSweep = requestedAmountSats >= totalAvailableSats - 1000;

    // Sort largest-first for efficient UTXO selection
    utxos.sort((a, b) => ((b['amount'] as num).toDouble())
        .compareTo((a['amount'] as num).toDouble()));

    // ── 3. Resolve fee rate (estimated or manual) ───────────────────────────
    final feeResolution = await resolveFeeRate(
      rpcUrl,
      rpcUser,
      rpcPassword,
      manualFeeRateCoinPerKb: manualFeeRateCoinPerKb,
    );

    if (feeResolution['success'] != true) {
      return {
        'success': false,
        'requiresManualFee': manualFeeRateCoinPerKb == null,
        'feeEstimationFailed': true,
        'message': feeResolution['message'] as String? ??
            'Unable to establish transaction fee.',
      };
    }

    final double feeRate = (feeResolution['feeRate'] as num).toDouble();

    // A seed wallet empties the addresses it pays from. In coin control the
    // user's own choice stands.
    final byAddress = own == null || isSweep || (preSelectedUtxos?.isNotEmpty ?? false)
        ? null
        : chooseCoins(
            utxos,
            amountSats: requestedAmountSats,
            feeFor: (n) => estimateFeeSats(feeRate, _paymentSize(n, toAddress) + opReturnOutputSize),
            feeOk: (n) =>
                FeeGuard.check(
                  feeSats: estimateFeeSats(feeRate, _paymentSize(n, toAddress) + opReturnOutputSize),
                  vbytes: _paymentSize(n, toAddress) + opReturnOutputSize,
                  amountSats: requestedAmountSats,
                ) ==
                null,
          );
    if (byAddress != null) utxos = byAddress;
    final useAll = isSweep || byAddress != null;

    // ── 4. UTXO selection + sizing loop ─────────────────────────────────────
    final selectedUtxos = <Map<String, dynamic>>[];
    int inputSumSats = 0;
    for (int i = 0; i < utxos.length; i++) {
      selectedUtxos.add(utxos[i]);
      inputSumSats += toSats((utxos[i]['amount'] as num).toDouble());

      if (useAll && i < utxos.length - 1) continue;

      // Precise sizing depending on destination type
      final inputCount = selectedUtxos.length;
      final bool isDestLegacy = !toAddress.toLowerCase().startsWith('s2');
      
      // Legacy outputs are 34 bytes, Native SegWit outputs are 31 bytes.
      // Change address is always SegWit (31).
      final int destOutputSize = isDestLegacy ? 34 : 31;
      final int changeOutputSize = 31; 
      
      int txSize = 11 + (inputCount * 68) + opReturnOutputSize;

      if (isSweep) {
        txSize += destOutputSize;
      } else {
        txSize += destOutputSize + changeOutputSize;
      }

      final actualFeeSats = estimateFeeSats(feeRate, txSize);
      final neededSats = isSweep
          ? actualFeeSats
          : requestedAmountSats + actualFeeSats;
      if (inputSumSats < neededSats) continue;

      // ── One key per input, and where the change goes ───────────────────
      final keys = <String, String>{};
      var changeTo = fromAddress;
      if (own != null) {
        try {
          for (final u in selectedUtxos) {
            final script = (u['scriptPubKey'] as String).toLowerCase();
            final owner = own.ofScript(script);
            if (owner == null) throw StateError('A coin is not on an address of this wallet.');
            keys[script] = own.wifOf(owner);
          }
          changeTo = own.changeTarget().address;
        } on StateError catch (e) {
          return {'success': false, 'message': e.message};
        }
      }

      // ── Build S256TxInput list ─────────────────────────────────────────
      final inputs = <S256TxInput>[];
      for (final u in selectedUtxos) {
        String? scriptHex = u['scriptPubKey'] as String?;
        // Safety checkpoint: if missing, compute from source address.
        if (scriptHex == null || scriptHex.isEmpty) {
          final computedScript = S256Signer.scriptFromAddress(u['address'] as String? ?? fromAddress);
          scriptHex = HEX.encode(computedScript);
        }

        Uint8List scriptBytes;
        try {
          scriptBytes = Uint8List.fromList(HEX.decode(scriptHex));
        } catch (_) {
          return {
            'success': false,
            'message':
                'Invalid scriptPubKey for input ${u['txid']}:${u['vout']}.',
          };
        }

        if (scriptBytes.isEmpty) {
          return {
            'success': false,
            'message':
                'Empty scriptPubKey for input ${u['txid']}:${u['vout']}.',
          };
        }

        inputs.add(
          S256TxInput(
            txid: u['txid'] as String,
            vout: u['vout'] as int,
            scriptPubKey: scriptBytes,
            satoshis: toSats((u['amount'] as num).toDouble()),
            wif: own == null ? null : keys[scriptHex.toLowerCase()],
          ),
        );
      }

      // ── Build S256TxOutput list ────────────────────────────────────────
      final outputs = <S256TxOutput>[];
      try {
        if (opReturnScript != null) {
          outputs.add(S256TxOutput(scriptPubKey: opReturnScript, satoshis: 0));
        }
        if (isSweep) {
          final sweepSats = inputSumSats - actualFeeSats;
          if (sweepSats <= 546) {
            return {'success': false, 'message': 'Balance too low to cover fees.'};
          }
          outputs.add(S256TxOutput(
            scriptPubKey: S256Signer.scriptFromAddress(toAddress),
            satoshis: sweepSats,
          ));
        } else {
          outputs.add(S256TxOutput(
            scriptPubKey: S256Signer.scriptFromAddress(toAddress),
            satoshis: requestedAmountSats,
          ));
          final changeSats = inputSumSats - requestedAmountSats - actualFeeSats;
          if (changeSats > 546) {
            outputs.add(S256TxOutput(
              scriptPubKey: S256Signer.scriptFromAddress(changeTo),
              satoshis: changeSats,
            ));
          }
        }
      } catch (e) {
        return {'success': false, 'message': 'Invalid destination address provided.'};
      }

      // ── Fee sanity check (independent of the endpoint) ─────────────────
      // Change below dust is added to the fee, so the fee actually paid can
      // exceed actualFeeSats by at most 546 sats.
      final feeError = FeeGuard.check(
        feeSats: actualFeeSats,
        vbytes: txSize,
        amountSats: isSweep ? inputSumSats - actualFeeSats : requestedAmountSats,
      );
      if (feeError != null) {
        return {'success': false, 'message': feeError};
      }

      // ── Sign locally ───────────────────────────────────────────────────
      String signedHex;
      try {
        signedHex = S256Signer.signTransaction(
          inputs: inputs,
          outputs: outputs,
          wif: own == null ? privateKeyWif : null,
        );
      } catch (e) {
        return {'success': false, 'message': 'Signing failed: $e'};
      }

      // ── Store, then broadcast ──────────────────────────────────────────
      final payment = PendingPayment(
        txid: S256Signer.transactionId(inputs: inputs, outputs: outputs),
        rawTx: signedHex,
        owners: [fromAddress, ...alsoShowFor],
        toAddress: toAddress,
        amountSats: isSweep ? inputSumSats - actualFeeSats : requestedAmountSats,
        feeSats: actualFeeSats,
        changeSats: isSweep ? 0 : inputSumSats - requestedAmountSats - actualFeeSats,
        inputs: [for (final i in inputs) '${i.txid}:${i.vout}'],
        inputSats: [for (final i in inputs) i.satoshis],
        inputAddresses: [for (final u in selectedUtxos) u['address'] as String? ?? fromAddress],
        changeAddress: changeTo,
        createdAt: DateTime.now(),
      );
      return _storeAndBroadcast(
          paymentChecker(rpcUrl, rpcUser, rpcPassword, payments), payments, payment, own);
    }

    return {
      'success': false,
      'message': 'Insufficient funds. Available: ${toCoins(inputSumSats).toStringAsFixed(8)} S256.',
    };
  }
  
  // ---------------------------------------------------------------------------
  // Get transaction history for an address via the Explorer API.
  // Uses server-side pagination with offset and limit.
  // ---------------------------------------------------------------------------
  Future<Map<String, dynamic>> getTransactions(String address, {int offset = 0, int limit = 10}) async {
    const String explorerBase = '${Config.explorerUrl}/api/address';
    final url = '$explorerBase/$address/txs?offset=$offset&limit=$limit';

    // Throws when it fails: "could not look" is not "no transactions".
    final response = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 15));
    if (response.statusCode != 200) throw const HistoryUnavailable();

    final decoded = jsonDecode(response.body) as Map<String, dynamic>;
    final txList = decoded['transactions'] as List<dynamic>? ?? [];
    final txCount = decoded['txCount'] as int? ?? 0;

    final parsedTransactions = txList.map<Map<String, dynamic>>((t) {
      final tx = t as Map<String, dynamic>;
      final amt = tx['addressAmount'] as Map<String, dynamic>? ?? {};
      final direction = (amt['direction'] as String?) ?? 'in';
      final net = (amt['net'] as num?)?.toDouble() ?? 0.0;
      final confirmations = (tx['confirmations'] as int?) ?? 0;
      final blocktime = tx['blocktime'] as int? ?? tx['time'] as int?;

      return {
        'txid': tx['txid'] as String,
        'amount': net.abs(),
        'direction': direction == 'out' ? 'sent' : 'received',
        'confirmations': confirmations,
        'timestamp': blocktime,
      };
    }).toList();

    return {
      'transactions': parsedTransactions,
      'txCount': txCount,
    };
  }

  // Get network info
  Future<Map<String, dynamic>?> getNetworkInfo(
    String rpcUrl,
    String rpcUser,
    String rpcPassword,
  ) async {
    final blockchainInfo = await rpcRequest(rpcUrl, rpcUser, rpcPassword, 'getblockchaininfo');
    final networkInfo = await rpcRequest(rpcUrl, rpcUser, rpcPassword, 'getnetworkinfo');
    final mempoolInfo = await rpcRequest(rpcUrl, rpcUser, rpcPassword, 'getmempoolinfo');
    final miningInfo = await rpcRequest(rpcUrl, rpcUser, rpcPassword, 'getmininginfo');

    if (blockchainInfo == null) return null;

    return {
      'blocks': blockchainInfo['result']?['blocks'],
      'difficulty': blockchainInfo['result']?['difficulty'],
      'bestblockhash': blockchainInfo['result']?['bestblockhash'],
      'mediantime': blockchainInfo['result']?['mediantime'],
      'version': networkInfo?['result']?['version'],
      'subversion': networkInfo?['result']?['subversion'],
      'connections': networkInfo?['result']?['connections'],
      'mempool_size': mempoolInfo?['result']?['size'],
      'mempool_bytes': mempoolInfo?['result']?['bytes'],
      'networkhashps': miningInfo?['result']?['networkhashps'],
    };
  }

  /// A confirmed coin the network accepts as an input right now.
  static bool isSpendable(Map<String, dynamic> utxo) =>
      _isConfirmed(utxo) && !_isImmature(utxo);

  static bool _isConfirmed(Map<String, dynamic> utxo) =>
      utxo['txid'] != 'pending_marker' && ((utxo['confirmations'] as int?) ?? 0) > 0;

  static bool _isImmature(Map<String, dynamic> utxo) =>
      utxo['coinbase'] == true &&
      ((utxo['confirmations'] as int?) ?? 0) < coinbaseSpendableAt;

  static double _sum(Iterable<Map<String, dynamic>> utxos) =>
      utxos.fold(0.0, (sum, u) => sum + (u['amount'] as num).toDouble());

  /// Spendable balance.
  double calculateBalance(List<Map<String, dynamic>> utxos) => _sum(utxos.where(isSpendable));

  /// Mining rewards that are not spendable yet.
  double calculateImmatureBalance(List<Map<String, dynamic>> utxos) =>
      _sum(utxos.where((u) => _isConfirmed(u) && _isImmature(u)));

  double calculateUnconfirmedBalance(List<Map<String, dynamic>> utxos) => _sum(utxos.where(
      (u) => u['txid'] != 'pending_marker' && (u['confirmations'] as int) == 0));

  /// Broadcasts payments and finds out what became of them.
  PaymentChecker paymentChecker(
          String rpcUrl, String rpcUser, String rpcPassword, PendingPayments payments) =>
      PaymentChecker(
          (method, params) => rpcRequest(rpcUrl, rpcUser, rpcPassword, method, params), payments);

  /// Keeps the signed payment on this device, broadcasts it, and reports the
  /// outcome in the shape the screens use.
  Future<Map<String, dynamic>> _storeAndBroadcast(
    PaymentChecker checker,
    PendingPayments payments,
    PendingPayment payment,
    WalletAddresses? own,
  ) async {
    bool stored;
    try {
      stored = await payments.add(payment);
    } catch (_) {
      stored = false;
    }
    if (!stored) {
      return {
        'success': false,
        'message': 'Nothing was sent: the payment could not be saved on this device first. '
            'Free some storage and try again.',
      };
    }
    final result = await checker.send(payment);
    if (result.status == PaymentStatus.accepted || result.status == PaymentStatus.unknown) {
      await own?.notePayments([payment]);
    }
    switch (result.status) {
      case PaymentStatus.accepted:
        return {
          'success': true,
          'txid': payment.txid,
          'fee': payment.fee,
          'change': payment.change,
        };
      case PaymentStatus.unknown:
        return {
          'success': false,
          'statusUnknown': true,
          'txid': payment.txid,
          'message': statusUnknownMessage,
        };
      case PaymentStatus.rejected:
      case PaymentStatus.cancelled:
      case PaymentStatus.cannotConfirm:
        final reason = result.reason ?? 'Unknown error';
        if (reason.contains('insufficient fee') || reason.contains('rejecting replacement')) {
          return {
            'success': false,
            'message':
                'You have a pending transaction. Please wait approximately 20 minutes before sending another transaction.',
          };
        }
        return {'success': false, 'message': reason};
    }
  }

  /// The fee for cancelling [payment], and what comes back.
  Future<CancelQuote> cancelQuote(
      String rpcUrl, String rpcUser, String rpcPassword, PendingPayment payment) async {
    final mempool = rpcResult(await rpcRequest(rpcUrl, rpcUser, rpcPassword, 'getmempoolinfo', []));
    final incremental = mempool is Map ? mempool['incrementalrelayfee'] : null;
    final rate = await resolveFeeRate(rpcUrl, rpcUser, rpcPassword);
    return CancelQuote.of(
      payment,
      feeRate: rate['success'] == true ? (rate['feeRate'] as num).toDouble() : 0,
      incrementalRate: incremental is num ? incremental.toDouble() : 0,
    );
  }

  static String blockedMessage(List<PendingPayment> open) =>
      open.any((p) => p.cancel != null) ? cancellingMessage : statusUnknownMessage;

  static const String cancellingMessage =
      'Cancelling. The original payment may still go through. '
      'Wait until one of the two is confirmed before you send again.';

  static const String statusUnknownMessage =
      'Status unknown: the server did not confirm your payment. It may have gone through. '
      "Don't create a new payment, the app keeps checking this one.";
}
