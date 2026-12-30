enum WalletType { wif, seed }

class WalletModel {
  final String address;
  final String privateKey; // WIF format for both types internally for signing
  final String? mnemonic;
  final WalletType type;
  /// False until the first successful refresh: the amounts below are then not
  /// a real zero and must not be shown as one.
  final bool balanceKnown;
  /// Spendable now.
  final double balance;
  /// Mining rewards that cannot be spent yet.
  final double immatureBalance;
  final double unconfirmedBalance;
  final bool isPending;

  WalletModel({
    required this.address,
    required this.privateKey,
    this.mnemonic,
    required this.type,
    this.balanceKnown = false,
    this.balance = 0.0,
    this.immatureBalance = 0.0,
    this.unconfirmedBalance = 0.0,
    this.isPending = false,
  });

  bool get hasPending => isPending || unconfirmedBalance != 0;
  double get totalBalance => balance + immatureBalance + unconfirmedBalance;

  WalletModel copyWith({
    String? address,
    String? privateKey,
    String? mnemonic,
    WalletType? type,
    bool? balanceKnown,
    double? balance,
    double? immatureBalance,
    double? unconfirmedBalance,
    bool? isPending,
  }) {
    return WalletModel(
      address: address ?? this.address,
      privateKey: privateKey ?? this.privateKey,
      mnemonic: mnemonic ?? this.mnemonic,
      type: type ?? this.type,
      balanceKnown: balanceKnown ?? this.balanceKnown,
      balance: balance ?? this.balance,
      immatureBalance: immatureBalance ?? this.immatureBalance,
      unconfirmedBalance: unconfirmedBalance ?? this.unconfirmedBalance,
      isPending: isPending ?? this.isPending,
    );
  }
}
