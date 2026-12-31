import 'dart:async';
import 'dart:convert';
import 'package:material_ui/material_ui.dart';
import '../config.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../services/help_texts.dart';
import '../widgets/address_help.dart';
import '../widgets/old_key_dialog.dart';
import '../widgets/qr_code_view.dart';
import 'package:url_launcher/url_launcher.dart';
import '../providers/app_refresher.dart';
import '../providers/wallet_provider.dart';
import '../services/wallet_service.dart';
import '../widgets/payment_status_card.dart';
import '../theme/s256_theme.dart';
import '../models/wallet_model.dart';
import '../models/transaction_model.dart';
import '../services/address_book.dart';
import '../services/payment_link_inbox.dart';
import '../services/payment_request.dart';
import '../services/price_service.dart';
import '../providers/address_book_provider.dart';
import '../widgets/address_book_panel.dart';
import '../widgets/balance_chart.dart';
import '../widgets/custom_endpoint_badge.dart';
import '../widgets/hud.dart';
import '../widgets/status_strip.dart';
import '../widgets/sync_line.dart';
import '../widgets/rpc_endpoint_dialog.dart';
import '../widgets/remember_password_dialog.dart';
import 'network_info_screen.dart';
import '../services/seed_phrase.dart';

  class DashboardScreen extends StatefulWidget {
    const DashboardScreen({super.key});

    @override
    State<DashboardScreen> createState() => _DashboardScreenState();
  }

class _DashboardScreenState extends State<DashboardScreen> with SingleTickerProviderStateMixin {
  // Tab order, shared by the sidebar, the bottom bar and the TabBarView
  // (see _tabs for the icons and names).
  static const int _tabSend = 2;
  static const int _tabReceive = 3;

  late TabController _tabController;
  int _shownTab = 0;
  final TextEditingController _toController = TextEditingController();
  final TextEditingController _amountController = TextEditingController();
  final TextEditingController _messageController = TextEditingController();
  late final AppRefresher _refresher;
  PriceData? get _priceData => _refresher.price;
  bool _advancedSend = false;
  bool _subtractFeeFromAmount = false;
  bool? _addressValid;       // null = unchecked, true = valid, false = invalid
  bool _isValidatingAddress = false;
  Timer? _addressDebounce;

  // Payment request being paid on the Send tab (from a link or a pasted URI).
  PaymentRequest? _activeRequest;
  late final PaymentLinkInbox _paymentLinks;

  // Receive tab: optional amount and note for a payment request.
  final TextEditingController _requestAmountController = TextEditingController();
  final TextEditingController _requestNoteController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _refresher = context.read<AppRefresher>();
    _tabController = TabController(length: 5, vsync: this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _refresher.watchPrice();
    });
    _amountController.addListener(() => setState(() {})); // triggers rebuild on type
    _tabController.addListener(() {
      // The sidebar and the title follow the selected tab.
      if (_tabController.index != _shownTab) setState(() => _shownTab = _tabController.index);
      if (_tabController.index == _tabSend) {
        final provider = context.read<WalletProvider>();
        provider.fetchFeeRate();
      }
    });
    // A payment link may have been opened before the wallet was unlocked,
    // or may arrive while it is open.
    _paymentLinks = context.read<PaymentLinkInbox>();
    _paymentLinks.addListener(_takePaymentLink);
    WidgetsBinding.instance.addPostFrameCallback((_) => _takePaymentLink());
    // A wallet remembered by 3.1.x: ask for a password or "Remember" off.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && context.read<WalletProvider>().legacyMigrationPending) {
        showRememberPasswordDialog(context, moving: true);
      }
    });
  }

  void _takePaymentLink() {
    if (!mounted) return;
    final error = _paymentLinks.takeError();
    if (error != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Payment link not used: $error'),
        backgroundColor: S256Colors.dangerBg,
      ));
    }
    final request = _paymentLinks.takeRequest();
    if (request == null) return;
    _applyPaymentRequest(request);
    _tabController.index = _tabSend;
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
      content: Text('Payment request loaded. Check it before sending.'),
    ));
  }

  @override
  void dispose() {
    _refresher.stopWatching();
    _tabController.dispose();
    _toController.dispose();
    _amountController.dispose();
    _messageController.dispose();
    _requestAmountController.dispose();
    _requestNoteController.dispose();
    _paymentLinks.removeListener(_takePaymentLink);
    _addressDebounce?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<WalletProvider>();
    final wallet = provider.wallet!;
    context.watch<AppRefresher>();

    final wide = MediaQuery.of(context).size.width >= S256Theme.wideLayout;

    return Scaffold(
      body: GridBackground(
        child: Row(
          children: [
            if (wide) _buildSidebar(provider),
            Expanded(
              child: SafeArea(
                child: Material(
                  color: Colors.transparent,
                  child: Column(
                    children: [
                      StatusStrip(price: _priceData),
                      _buildTopBar(wallet, provider),
                      // Connection banner across the panel, or a normal message
                      if (provider.message.isNotEmpty)
                        Padding(
                          padding: provider.message.contains('⚠️')
                              ? EdgeInsets.zero
                              : const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
                          child: provider.message.contains('⚠️')
                              ? Container(
                                  width: double.infinity,
                                  color: S256Colors.primary,
                                  padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 16),
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      const Icon(Icons.cloud_off_rounded, color: S256Colors.onPrimary, size: 20),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Text(
                                          provider.message,
                                          style: const TextStyle(
                                            color: S256Colors.onPrimary,
                                            fontWeight: FontWeight.w600,
                                            fontSize: 14,
                                          ),
                                          textAlign: TextAlign.center,
                                        ),
                                      ),
                                    ],
                                  ),
                                )
                              : _buildMessage(provider.message),
                        ),
                      const PaymentStatusCard(),
                      Expanded(
                        child: TabBarView(
                          controller: _tabController,
                          children: [
                            _buildAssetsTab(wallet, provider),
                            AddressBookPanel(onSend: _sendToContact),
                            _buildSendTab(provider),
                            _buildReceiveTab(provider.receiveAddress ?? wallet.address),
                            _buildSettingsTab(provider),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: wide
          ? null
          : Container(
              decoration: const BoxDecoration(
                color: S256Colors.darkBg,
                border: Border(top: BorderSide(color: S256Colors.line)),
              ),
              child: SafeArea(
                top: false,
                child: TabBar(
                  controller: _tabController,
                  // Five tabs must fit a 360px phone without truncating labels.
                  labelPadding: EdgeInsets.zero,
                  labelStyle: const TextStyle(fontFamily: S256Theme.display, fontSize: 11, fontWeight: FontWeight.w600),
                  unselectedLabelStyle: const TextStyle(fontFamily: S256Theme.display, fontSize: 11),
                  indicatorSize: TabBarIndicatorSize.tab,
                  // A line along the top edge, like the sidebar's marker.
                  indicator: const BoxDecoration(
                    color: S256Colors.glow,
                    border: Border(top: BorderSide(color: S256Colors.primary, width: 2)),
                  ),
                  dividerColor: Colors.transparent,
                  tabs: [
                    for (final t in _tabs) Tab(icon: Icon(t.icon), text: t.label),
                  ],
                ),
              ),
            ),
    );
  }

  static const _tabs = [
    (icon: Icons.account_balance_wallet_rounded, label: 'Assets'),
    (icon: Icons.contacts_rounded, label: 'Contacts'),
    (icon: Icons.send_rounded, label: 'Send'),
    (icon: Icons.qr_code_scanner_rounded, label: 'Receive'),
    (icon: Icons.settings_rounded, label: 'Settings'),
  ];

  Widget _buildSidebar(WalletProvider provider) {
    return Container(
      width: 248,
      decoration: const BoxDecoration(
        color: S256Colors.darkBg,
        border: Border(right: BorderSide(color: S256Colors.line)),
      ),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 24, 16, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(
                  children: [
                    Image.asset('assets/logo.png', width: 40, height: 40),
                    const SizedBox(width: 12),
                    const Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        PlatinumText(
                          'S256',
                          style: TextStyle(fontFamily: S256Theme.display, fontSize: 24, fontWeight: FontWeight.w700, letterSpacing: 1),
                        ),
                        HudLabel('Web wallet ${Config.appVersion}', slashes: false, color: S256Colors.textLight),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 36),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 8),
                child: HudLabel('Navigation'),
              ),
              const SizedBox(height: 10),
              for (var i = 0; i < _tabs.length; i++) _buildSidebarItem(i, _tabs[i].icon, _tabs[i].label),
              const Spacer(),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 8),
                child: HudLabel('Support', color: S256Colors.textLight),
              ),
              const SizedBox(height: 6),
              _buildSidebarLink(Icons.email_outlined, 'info@sha256coin.eu', () => _mailTo('info@sha256coin.eu')),
              _buildSidebarLink(Icons.support_agent_rounded, 'contact@sha256coin.eu', () => _mailTo('contact@sha256coin.eu')),
              const SizedBox(height: 12),
              const Divider(),
              const SizedBox(height: 4),
              _buildSidebarLink(Icons.logout_rounded, 'Logout', provider.logout, color: S256Colors.danger),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _mailTo(String address) async {
    final uri = Uri(scheme: 'mailto', path: address);
    if (await canLaunchUrl(uri)) await launchUrl(uri);
  }

  Widget _buildSidebarLink(IconData icon, String label, VoidCallback onTap, {Color color = S256Colors.textLight}) {
    return InkWell(
      onTap: onTap,
      borderRadius: S256Theme.borderRadius,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
        child: Row(
          children: [
            Icon(icon, size: 16, color: color),
            const SizedBox(width: 12),
            Expanded(
              child: Text(label, style: TextStyle(fontSize: 13, color: color), overflow: TextOverflow.ellipsis),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSidebarItem(int index, IconData icon, String label) {
    final selected = _shownTab == index;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Material(
        color: selected ? S256Colors.glow : Colors.transparent,
        child: InkWell(
          onTap: () => _tabController.index = index,
          hoverColor: S256Colors.surface2,
          child: Container(
            height: 44,
            // An amber marker on the left of the selected item. No radius:
            // Flutter cannot round a border with one coloured side.
            decoration: BoxDecoration(
              border: Border(
                left: BorderSide(color: selected ? S256Colors.primary : Colors.transparent, width: 2),
              ),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(
              children: [
                Text(
                  (index + 1).toString().padLeft(2, '0'),
                  style: TextStyle(
                    fontFamily: S256Theme.mono,
                    fontSize: 11,
                    color: selected ? S256Colors.primary : S256Colors.textLight.withValues(alpha: 0.6),
                  ),
                ),
                const SizedBox(width: 14),
                Icon(icon, size: 18, color: selected ? S256Colors.primary : S256Colors.textLight),
                const SizedBox(width: 12),
                Text(
                  label.toUpperCase(),
                  style: TextStyle(
                    fontFamily: S256Theme.display,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 1.4,
                    color: selected ? S256Colors.text : S256Colors.textLight,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTopBar(WalletModel wallet, WalletProvider provider) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 20, 16, 4),
      child: Row(
        children: [
          Expanded(
            child: HudTitle(
              _tabs[_shownTab].label,
              label: wallet.type == WalletType.seed ? 'Seed phrase wallet' : 'WIF wallet',
            ),
          ),
          const CustomEndpointBadge(),
          const SizedBox(width: 8),
          IconButton(
            onPressed: () {
              _refresher.refresh();
            },
            icon: const Icon(Icons.refresh_rounded),
            color: S256Colors.textLight,
            tooltip: 'Refresh',
          ),
        ],
      ),
    );
  }

  Widget _buildMessage(String message) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: message.contains('❌')
            ? S256Colors.danger.withValues(alpha: 0.1)
            : S256Colors.success.withValues(alpha: 0.1),
        borderRadius: S256Theme.borderRadius,
        border: Border.all(
          color: message.contains('❌')
              ? S256Colors.danger.withValues(alpha: 0.3)
              : S256Colors.success.withValues(alpha: 0.3),
        ),
      ),
      child: Text(
        message,
        style: TextStyle(
          color: message.contains('❌') ? S256Colors.danger : S256Colors.success,
          fontWeight: FontWeight.w500,
        ),
        textAlign: TextAlign.center,
      ),
    );
  }

  Widget _buildAssetsTab(WalletModel wallet, WalletProvider provider) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── Balance Card ────────────────────────────────────────────
          _buildBalanceCard(wallet, provider),
          const SizedBox(height: 40),
          const HudLabel('Your assets'),
          const SizedBox(height: 12),
          if (wallet.balanceKnown) _buildAssetItem('S256', 'SHA256 Coin', wallet.balance, 'assets/logo.png'),
          // ── Transaction History ─────────────────────────────────────
          const SizedBox(height: 40),
          _buildTransactionHistory(provider),
          // ── Migration Card ──────────────────────────────────────────
          if (wallet.type == WalletType.wif) ...[
            const SizedBox(height: 40),
            _buildMigrationCard(provider),
          ],
        ],
      ),
    );
  }

  Widget _buildBalanceCard(WalletModel wallet, WalletProvider provider) {
    final isMobile = MediaQuery.of(context).size.width <= 700;
    final balanceFontSize = isMobile ? 36.0 : 52.0;

    final balance = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const HudLabel('Wallet balance'),
            if (wallet.hasPending) ...[
              const SizedBox(width: 10),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: S256Colors.glow,
                  borderRadius: S256Theme.borderRadius,
                  border: Border.all(color: S256Colors.primary.withValues(alpha: 0.5)),
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.history_toggle_off_rounded, color: S256Colors.primary, size: 12),
                    SizedBox(width: 6),
                    Text(
                      'PENDING',
                      style: TextStyle(fontFamily: S256Theme.mono, color: S256Colors.primary, fontSize: 10, letterSpacing: 1.2),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 14),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              PlatinumText(
                wallet.balanceKnown ? wallet.totalBalance.toStringAsFixed(2) : 'Unavailable',
                style: TextStyle(
                  fontFamily: S256Theme.display,
                  fontSize: balanceFontSize,
                  fontWeight: FontWeight.w700,
                  height: 1,
                ),
              ),
              const SizedBox(width: 10),
              Text(
                'S256',
                style: TextStyle(
                  fontFamily: S256Theme.display,
                  fontSize: balanceFontSize * 0.42,
                  fontWeight: FontWeight.w600,
                  color: S256Colors.primary,
                  letterSpacing: 1,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        SyncLine(
          lastSync: provider.lastSync,
          updating: _refresher.updating,
          problem: _refresher.problem,
        ),
        if (provider.balanceIncomplete && wallet.balanceKnown) ...[
          const SizedBox(height: 8),
          const Text(
            incompleteBalanceNote,
            style: TextStyle(color: S256Colors.accent, fontSize: 12),
          ),
        ],
        if (wallet.immatureBalance > 0) ...[
          const SizedBox(height: 8),
          Text(
            'Includes ${wallet.immatureBalance.toStringAsFixed(2)} S256 in new mining rewards, '
            'spendable from ${WalletService.coinbaseSpendableAt} confirmations.',
            style: const TextStyle(color: S256Colors.textLight, fontSize: 12),
          ),
        ],
        if (_priceData != null && wallet.balanceKnown) ...[
          const SizedBox(height: 8),
          Text(
            '≈ \$${(wallet.totalBalance * _priceData!.price).toStringAsFixed(2)} USD',
            style: const TextStyle(fontFamily: S256Theme.mono, color: S256Colors.accent, fontSize: 14),
          ),
        ],
        if (wallet.hasPending && wallet.balanceKnown) ...[
          const SizedBox(height: 10),
          Text(
            'Spendable now: ${wallet.balance.toStringAsFixed(2)} S256',
            style: const TextStyle(fontFamily: S256Theme.mono, color: S256Colors.textLight, fontSize: 13),
          ),
          const SizedBox(height: 2),
          const Text(
            'You have unconfirmed transactions. Please wait ~20 min for a block confirmation.',
            style: TextStyle(color: S256Colors.textLight, fontSize: 12),
          ),
        ],
      ],
    );

    final price = Tooltip(
      message: _priceData == null
          ? 'Price data unavailable'
          : _priceData!.isLastTrade
              ? 'Last traded price, not a live price:\n'
                  'LiveCoinWatch currently sees no market trading S256'
              : _priceData!.change24h == null
                  ? 'Live price from LiveCoinWatch'
                  : 'Live price from LiveCoinWatch\n'
                      '• 24h change: ${_priceData!.change24h!.toStringAsFixed(2)}%',
      child: _buildPricePanel(),
    );

    return HudCard(
      brackets: true,
      padding: EdgeInsets.all(isMobile ? 20 : 28),
      borderColor: S256Colors.lineStrong,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (isMobile) ...[
            balance,
            const SizedBox(height: 16),
            price,
          ] else
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: balance),
                const SizedBox(width: 20),
                price,
              ],
            ),
          Builder(builder: (_) {
            final history = BalanceHistory.fromTransactions(
              provider.transactions,
              confirmedBalance: wallet.balance +
                  wallet.immatureBalance +
                  provider.walletService.coinsBeingSpent(wallet.address),
              totalBalance: wallet.totalBalance,
            );
            if (history.isEmpty || !wallet.balanceKnown) return const SizedBox(height: 20);
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: BalanceChart(history: history, height: isMobile ? 130 : 170),
            );
          }),
          Row(
            children: [
              _buildActionButton(Icons.arrow_upward_rounded, 'Send', () => _tabController.index = _tabSend,
                  tooltip: 'Send assets to another address', primary: true),
              const SizedBox(width: 12),
              _buildActionButton(Icons.arrow_downward_rounded, 'Receive', () => _tabController.index = _tabReceive,
                  tooltip: 'Receive assets from another address'),
            ],
          ),
        ],
      ),
    );
  }

  /// S256 price with its 24h change, or the date of the last trade.
  Widget _buildPricePanel() {
    return Container(
      constraints: const BoxConstraints(minWidth: 180),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: S256Colors.darkBg,
        borderRadius: S256Theme.borderRadius,
        border: Border.all(color: S256Colors.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          const HudLabel('S256 / USD', slashes: false, color: S256Colors.textLight),
          const SizedBox(height: 8),
          if (!_refresher.priceAsked && _priceData == null)
            const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          else if (_priceData != null) ...[
            Text(
              '\$${_priceData!.price.toStringAsFixed(6)}',
              style: const TextStyle(
                fontFamily: S256Theme.mono,
                color: S256Colors.text,
                fontSize: 18,
                fontWeight: FontWeight.w500,
              ),
            ),
            if (_priceData!.change24h case final change?) ...[
              const SizedBox(height: 4),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    change >= 0 ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded,
                    color: change >= 0 ? S256Colors.success : S256Colors.danger,
                    size: 13,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    '${change.abs().toStringAsFixed(2)}% 24H',
                    style: TextStyle(
                      fontFamily: S256Theme.mono,
                      color: change >= 0 ? S256Colors.success : S256Colors.danger,
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ],
            // Not a live price: say when it last traded
            if (_priceData!.isLastTrade) ...[
              const SizedBox(height: 4),
              Text(
                'LAST TRADED ${PriceData.formatDate(_priceData!.lastTraded!).toUpperCase()}',
                style: const TextStyle(fontFamily: S256Theme.mono, color: S256Colors.textLight, fontSize: 10.5, letterSpacing: 0.8),
              ),
            ],
          ] else
            const Text(
              'data unavailable',
              style: TextStyle(color: S256Colors.textLight, fontSize: 14),
            ),
        ],
      ),
    );
  }

  Widget _buildActionButton(IconData icon, String label, VoidCallback onTap, {String? tooltip, bool primary = false}) {
    final button = primary
        ? ElevatedButton.icon(
            onPressed: onTap,
            icon: Icon(icon, size: 18),
            label: Text(label.toUpperCase()),
            style: ElevatedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
              textStyle: const TextStyle(fontFamily: S256Theme.display, fontWeight: FontWeight.w600, letterSpacing: 1.2),
            ),
          )
        : OutlinedButton.icon(
            onPressed: onTap,
            icon: Icon(icon, size: 18),
            label: Text(label.toUpperCase()),
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
              textStyle: const TextStyle(fontFamily: S256Theme.display, fontWeight: FontWeight.w600, letterSpacing: 1.2),
            ),
          );
    return Tooltip(message: tooltip ?? label, child: button);
  }

  Widget _buildAssetItem(String symbol, String name, double balance, String iconPath) {
    return HudCard(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      child: Row(
        children: [
          Image.asset(iconPath, width: 36, height: 36),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(symbol, style: const TextStyle(fontFamily: S256Theme.display, fontWeight: FontWeight.w600, fontSize: 16)),
                Text(name, style: const TextStyle(color: S256Colors.textLight, fontSize: 13)),
              ],
            ),
          ),
          Text(
            balance.toStringAsFixed(8),
            style: const TextStyle(fontFamily: S256Theme.mono, fontWeight: FontWeight.w500, fontSize: 15),
          ),
        ],
      ),
    );
  }

  Widget _buildMigrationCard(WalletProvider provider) {
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: S256Colors.primary.withValues(alpha: 0.1),
        borderRadius: S256Theme.borderRadius,
        border: Border.all(color: S256Colors.primary.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.auto_awesome_rounded, color: S256Colors.primary),
              SizedBox(width: 12),
              Text(
                'Migrate to Seed Phrase',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: S256Colors.primary),
              ),
            ],
          ),
          const SizedBox(height: 12),
          const Text(
            'You are using a legacy WIF wallet. Upgrade to a Seed Phrase wallet for better security and easier backup.',
            style: TextStyle(color: S256Colors.textLight),
          ),
          const SizedBox(height: 20),
          ElevatedButton(
            onPressed: provider.isLoading ? null : () => _showMigrationDialog(context, provider),
            style: ElevatedButton.styleFrom(backgroundColor: S256Colors.primary, foregroundColor: S256Colors.onPrimary),
            child: const Text('Start Migration (Sweep)'),
          ),
        ],
      ),
    );
  }

  // ──────────────────────────────────────────────────────────────────────────
  // Transaction History
  // ──────────────────────────────────────────────────────────────────────────

  Widget _buildTransactionHistory(WalletProvider provider) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const HudLabel('Transaction history'),
            if (provider.isLoadingTxs)
              const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            else
              IconButton(
                icon: const Icon(Icons.refresh_rounded, size: 20),
                tooltip: 'Refresh history',
                onPressed: provider.fetchTransactions,
              ),
          ],
        ),
        const SizedBox(height: 12),
        if (provider.isLoadingTxs && provider.transactions.isEmpty)
          ..._buildTxShimmer()
        else if (provider.transactions.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(vertical: 40),
            decoration: BoxDecoration(
              color: S256Colors.text.withValues(alpha: 0.04),
              borderRadius: S256Theme.borderRadius,
              border: Border.all(color: S256Colors.line),
            ),
            child: Column(
              children: [
                Icon(Icons.receipt_long_rounded,
                    size: 48, color: S256Colors.lineStrong),
                const SizedBox(height: 12),
                Text(
                  provider.historyUnavailable ? 'History unavailable' : 'No transactions yet',
                  style: const TextStyle(color: S256Colors.textLight, fontSize: 15),
                ),
                const SizedBox(height: 4),
                Text(
                  provider.historyUnavailable
                      ? historyUnavailableNote(balanceIncomplete: provider.balanceIncomplete)
                      : 'Your transaction history will appear here.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: S256Colors.lineStrong, fontSize: 13),
                ),
              ],
            ),
          )
        else ...[
          if (provider.historyUnavailable)
            const Padding(
              padding: EdgeInsets.only(bottom: 10),
              child: Text(
                'History unavailable right now, showing the last known one.',
                style: TextStyle(color: S256Colors.accent, fontSize: 12),
              ),
            ),
          ...provider.visibleTransactions
              .map((tx) => _buildTransactionCard(tx)),
          if (provider.hasMoreTransactions)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: SizedBox(
                width: double.infinity,
                child: TextButton(
                  onPressed: provider.loadMoreTransactions,
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    backgroundColor: S256Colors.text.withValues(alpha: 0.05),
                    shape: RoundedRectangleBorder(borderRadius: S256Theme.borderRadius),
                  ),
                  child: const Text('Load More Transactions'),
                ),
              ),
            ),
          if (provider.olderNotShown)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Center(
                child: Text(
                  olderPaymentsNote,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: S256Colors.textLight, fontSize: 13),
                ),
              ),
            ),
        ]
      ],
    );
  }

  List<Widget> _buildTxShimmer() {
    return List.generate(
      4,
      (i) => Container(
        margin: const EdgeInsets.only(bottom: 10),
        height: 72,
        decoration: BoxDecoration(
          color: S256Colors.text.withValues(alpha: 0.05),
          borderRadius: S256Theme.borderRadius,
        ),
      ),
    );
  }

  Widget _buildTransactionCard(TransactionModel tx) {
    final isSent = tx.direction == TxDirection.sent;
    final isSelf = tx.direction == TxDirection.selfTransfer;
    final Color dirColor = isSelf
        ? S256Colors.accent
        : isSent
            ? S256Colors.danger
            : S256Colors.success;
    final IconData dirIcon = isSelf
        ? Icons.swap_horiz_rounded
        : isSent
            ? Icons.arrow_upward_rounded
            : Icons.arrow_downward_rounded;
    final String dirLabel = isSelf ? 'Moved within your wallet' : isSent ? 'Sent' : 'Received';
    final String amountStr =
        isSelf
            ? 'Fee ${tx.amount.toStringAsFixed(8)} S256'
            : '${isSent ? '-' : '+'}${tx.amount.toStringAsFixed(3)} S256';

    // Relative timestamp
    String timeLabel = 'Pending';
    if (tx.timestamp != null) {
      final now = DateTime.now();
      final diff = now.difference(tx.timestamp!);
      if (diff.inMinutes < 60) {
        timeLabel = '${diff.inMinutes}m ago';
      } else if (diff.inHours < 24) {
        timeLabel = '${diff.inHours}h ago';
      } else {
        timeLabel = '${diff.inDays}d ago';
      }
    }

    final explorerUrl =
        'https://explorer.sha256coin.eu/tx/${tx.txid}';

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: S256Colors.text.withValues(alpha: 0.04),
        borderRadius: S256Theme.borderRadius,
        border: Border.all(color: S256Colors.text.withValues(alpha: 0.07)),
      ),
      child: InkWell(
        borderRadius: S256Theme.borderRadius,
        onTap: () => launchUrl(Uri.parse(explorerUrl),
            mode: LaunchMode.externalApplication),
        child: Padding(
          padding:
              const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Row(
            children: [
              // Direction icon circle
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: dirColor.withValues(alpha: 0.12),
                  shape: BoxShape.circle,
                ),
                child: Icon(dirIcon, color: dirColor, size: 20),
              ),
              const SizedBox(width: 14),

              // TXID + timestamp
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 2,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          dirLabel,
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            color: dirColor,
                            fontSize: 14,
                          ),
                        ),
                        _buildTxBadge(tx),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        Text(
                          tx.shortTxid,
                          style: const TextStyle(
                            fontFamily: S256Theme.mono,
                            fontSize: 11,
                            color: S256Colors.textLight,
                          ),
                        ),
                        const SizedBox(width: 6),
                        GestureDetector(
                          onTap: () {
                            Clipboard.setData(
                                ClipboardData(text: tx.txid));
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                  content: Text('TXID copied'),
                                  duration: Duration(seconds: 2)),
                            );
                          },
                          child: const Icon(Icons.copy_rounded,
                              size: 12, color: S256Colors.lineStrong),
                        ),
                      ],
                    ),
                    if (tx.backToWallet > 0) ...[
                      const SizedBox(height: 2),
                      Text(
                        '${tx.backToWallet.toStringAsFixed(3)} S256 back to your wallet',
                        style: const TextStyle(fontSize: 11, color: S256Colors.textLight),
                      ),
                    ],
                  ],
                ),
              ),

              // Amount + time
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    amountStr,
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 13,
                      color: isSelf ? S256Colors.textLight : dirColor,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    timeLabel,
                    style: const TextStyle(
                        fontSize: 11, color: S256Colors.textLight),
                  ),
                ],
              ),

              const SizedBox(width: 8),
              const Icon(Icons.open_in_new_rounded,
                  size: 14, color: S256Colors.lineStrong),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTxBadge(TransactionModel tx) {
    if (tx.isPending) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(
          color: S256Colors.primary.withValues(alpha: 0.2),
          borderRadius: S256Theme.borderRadius,
          border: Border.all(color: S256Colors.primary.withValues(alpha: 0.4)),
        ),
        child: const Text(
          'PENDING',
          style: TextStyle(
              fontSize: 9,
              color: S256Colors.primary,
              fontWeight: FontWeight.bold),
        ),
      );
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: S256Colors.success.withValues(alpha: 0.15),
        borderRadius: S256Theme.borderRadius,
        border: Border.all(color: S256Colors.success.withValues(alpha: 0.3)),
      ),
      child: Text(
        _formatConfirmationsLabel(tx.confirmations),
        style: const TextStyle(
            fontSize: 9, color: S256Colors.success, fontWeight: FontWeight.bold),
      ),
    );
  }

  String _formatConfirmationsLabel(int confirmations) {
    if (confirmations <= 1) {
      return '$confirmations conf';
    }
    return '${_formatCompactConfirmationCount(confirmations)} conf';
  }

  String _formatCompactConfirmationCount(int confirmations) {
    if (confirmations < 1000) {
      return '$confirmations';
    }

    const suffixes = ['K', 'M', 'B', 'T'];
    double value = confirmations.toDouble();
    var suffixIndex = -1;

    while (value >= 1000 && suffixIndex < suffixes.length - 1) {
      value /= 1000;
      suffixIndex++;
    }

    var compact = value.toStringAsPrecision(3);
    if (compact.contains('.')) {
      compact = compact.replaceFirst(RegExp(r'0+$'), '');
      compact = compact.replaceFirst(RegExp(r'\.$'), '');
    }

    return '$compact${suffixes[suffixIndex]}';
  }

  int _migrationSeedWords = 12;

  void _showMigrationDialog(BuildContext context, WalletProvider provider) {
    // An unknown balance is not an empty wallet.
    final isEmpty = provider.wallet!.balanceKnown && provider.wallet!.totalBalance <= 0.00001;
    final dashboardContext = context;

    showDialog(
      context: dashboardContext,
      builder: (dialogContext) => StatefulBuilder(
        builder: (statefulContext, setDialogState) => AlertDialog(
          title: isEmpty
              ? const Text('Switch to Seed Phrase')
              : Row(
                  children: const [
                    Icon(Icons.warning_amber_rounded, color: S256Colors.danger),
                    SizedBox(width: 12),
                    Expanded(child: Text('Confirm Migration')),
                  ],
                ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: S256Colors.danger.withValues(alpha: 0.12),
                  borderRadius: S256Theme.borderRadius,
                  border: Border.all(color: S256Colors.danger.withValues(alpha: 0.3)),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(Icons.error_outline_rounded, color: S256Colors.danger),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        isEmpty
                            ? 'NOTICE: This will generate a NEW seed phrase. No funds will be moved. BACKUP the generated seed phrase IMMEDIATELY ! after migration.'
                            : 'WARNING: This will MOVE ALL FUNDS to a NEW address. BACKUP the generated seed phrase IMMEDIATELY ! \n This action is irreversible. If you FAIL TO BACKUP the new seed phrase, you will LOSE ACCESS to your funds FOREVER.',
                        style: const TextStyle(color: S256Colors.danger, fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Text(
                isEmpty
                    ? 'Your current wallet is empty. We will simply generate a NEW seed phrase wallet for you to use going forward.'
                    : 'This will generate a NEW seed phrase and send ALL your funds to the new address. '
                        'You MUST backup the new seed phrase immediately after migration.\n\n'
                        'A small network fee will apply.',
              ),
              const SizedBox(height: 20),
              const Text('Choose New Seed Length:', style: TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  ChoiceChip(
                    label: const Text('12 Words'),
                    selected: _migrationSeedWords == 12,
                    onSelected: (selected) {
                      if (selected) setDialogState(() => _migrationSeedWords = 12);
                    },
                  ),
                  const SizedBox(width: 12),
                  ChoiceChip(
                    label: const Text('24 Words'),
                    selected: _migrationSeedWords == 24,
                    onSelected: (selected) {
                      if (selected) setDialogState(() => _migrationSeedWords = 24);
                    },
                  ),
                ],
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () async {
                Navigator.pop(dialogContext);

                // Safety gate 1: require smart-fee availability before sweep migration.
                if (!isEmpty) {
                  await provider.fetchFeeRate();
                  if (!provider.feeRateReady) {
                    if (!dashboardContext.mounted) return;
                    _showMigrationBlockedDialog(
                      dashboardContext,
                      reason:
                          'Smart fee is unavailable. Migration cannot continue safely right now.\n\n'
                          'Details: ${provider.feeRateStatusMessage}',
                    );
                    return;
                  }
                }

                // Safety gate 2: pending transactions must be fully confirmed before migration.
                await provider.refreshBalance();
                final latestWallet = provider.wallet;
                if (latestWallet == null) return;
                if (latestWallet.hasPending) {
                  if (!dashboardContext.mounted) return;
                  _showMigrationBlockedDialog(
                    dashboardContext,
                    reason:
                        'Pending transactions detected. Migration cannot continue safely until all transactions are confirmed.\n\n'
                        'Confirmed: ${latestWallet.balance.toStringAsFixed(8)} S256\n'
                        'Unconfirmed: ${latestWallet.unconfirmedBalance.toStringAsFixed(8)} S256',
                  );
                  return;
                }

                var preferBatchSweep = false;
                final migrationBatchPreview =
                    await provider.assessMigrationBatchCandidate();
                if (dashboardContext.mounted &&
                    migrationBatchPreview['isCandidate'] == true) {
                  final decision = await _showMigrationBatchDecisionDialog(
                    dashboardContext,
                    migrationBatchPreview,
                  );
                  if (decision != true) {
                    return;
                  }
                  preferBatchSweep = true;
                }

                // Last, before anything is created, sent or replaced.
                if (!dashboardContext.mounted) return;
                final old = provider.wallet;
                if (old == null) return;
                final oldKeySaved = await showOldKeyDialog(dashboardContext,
                    address: old.address, privateKey: old.privateKey);
                if (!oldKeySaved) return;

                final success = await provider.migrateToSeed(
                  oldKeySaved: oldKeySaved,
                  words: _migrationSeedWords,
                  preferBatchSweep: preferBatchSweep,
                );
                if (success && dashboardContext.mounted) {
                  _showBackupDialog(dashboardContext, provider);
                }
              },
              style: ElevatedButton.styleFrom(
                backgroundColor: isEmpty ? S256Colors.primary : S256Colors.primary,
                foregroundColor: isEmpty ? S256Colors.text : S256Colors.darkBg,
              ),
              child: Text(isEmpty ? 'Generate Seed Wallet' : 'Generate Seed & Sweep'),
            ),
          ],
        ),
      ),
    );
  }

  Future<bool?> _showMigrationBatchDecisionDialog(
    BuildContext context,
    Map<String, dynamic> preview,
  ) async {
    String reasonLabel(String reason) {
      switch (reason) {
        case 'input-count':
          return 'High input count detected';
        case 'tx-size':
          return 'Large transaction size detected';
        default:
          return 'Multiple transactions required';
      }
    }

    final reason = (preview['reason'] as String?) ?? 'none';
    final inputCount = (preview['inputCount'] as int?) ?? 0;
    final estimatedVbytes = (preview['estimatedVbytes'] as int?) ?? 0;
    final estimatedBatchCount = (preview['estimatedBatchCount'] as int?) ?? 1;
    final confirmedTotal = (preview['confirmedTotal'] as num?)?.toDouble() ?? 0.0;

    return showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.layers_rounded, color: S256Colors.primary),
              SizedBox(width: 8),
              Text('Batch Migration Required'),
            ],
          ),
          content: SizedBox(
            width: 520,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  reasonLabel(reason),
                  style: const TextStyle(
                      color: S256Colors.primary, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 8),
                const Text(
                  'This migration cannot be completed safely in a single transaction. '
                  'Batch migration will split the sweep into multiple broadcasts to your new seed wallet address.',
                  style: TextStyle(color: S256Colors.textLight),
                ),
                const SizedBox(height: 10),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('Confirmed balance',
                        style: TextStyle(color: S256Colors.textLight, fontSize: 12)),
                    Text('${confirmedTotal.toStringAsFixed(8)} S256'),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('Inputs to migrate',
                        style: TextStyle(color: S256Colors.textLight, fontSize: 12)),
                    Text('$inputCount'),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('Estimated single tx size',
                        style: TextStyle(color: S256Colors.textLight, fontSize: 12)),
                    Text('$estimatedVbytes vB'),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('Estimated batch tx count',
                        style: TextStyle(color: S256Colors.textLight, fontSize: 12)),
                    Text('$estimatedBatchCount'),
                  ],
                ),
                const SizedBox(height: 10),
                const Text(
                  'Important: batch migration means multiple TXIDs. If a later batch fails, earlier batches may already be confirmed. '
                  'You must back up the new seed phrase immediately after migration starts.',
                  style: TextStyle(color: S256Colors.primary, fontSize: 11),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Proceed with Batch Migration'),
            ),
          ],
        );
      },
    );
  }

  void _showMigrationBlockedDialog(BuildContext context, {required String reason}) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Migration Blocked'),
        content: Text(reason),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  // Live RPC validation of the recipient, debounced while typing. A pasted
  // payment request (sha256coin:...) is split into address and amount.
  void _onRecipientChanged(String value) {
    if (PaymentRequest.looksLikeUri(value)) {
      try {
        _applyPaymentRequest(PaymentRequest.fromText(value));
        return;
      } on FormatException catch (e) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(e.message),
          backgroundColor: S256Colors.dangerBg,
        ));
      }
    }
    _addressDebounce?.cancel();
    setState(() {
      _addressValid = null;
      _isValidatingAddress = value.isNotEmpty;
      // The request card must never describe a different recipient.
      if (_activeRequest != null &&
          AddressBook.normalizeAddress(value) != _activeRequest!.address) {
        _activeRequest = null;
      }
    });
    if (value.isEmpty) return;
    _addressDebounce = Timer(const Duration(milliseconds: 700), () async {
      final valid = await context.read<WalletProvider>().validateAddress(value.trim());
      if (!mounted || _toController.text != value) return;
      setState(() {
        _addressValid = valid;
        _isValidatingAddress = false;
      });
    });
  }

  void _setRecipient(String address) {
    _toController.text = address;
    _onRecipientChanged(address);
  }

  // Fills the Send form from a request. Nothing is sent: the user still
  // reviews and confirms. The request's note is only shown, never put in
  // the on-chain message field.
  void _applyPaymentRequest(PaymentRequest request) {
    _setRecipient(request.address);
    if (request.amountSats != null) {
      _amountController.text = PaymentRequest.formatAmount(request.amountSats!);
    }
    setState(() => _activeRequest = request.isPlainAddress ? null : request);
  }

  // The label and note are written by whoever made the request, so they are
  // shown as unverified. Only the address book can vouch for a name: it is
  // shown when the address matches a saved contact, and a request that
  // borrows a saved contact's name for another address gets a warning.
  Widget _buildActiveRequestCard(PaymentRequest request) {
    final requested = request.amountSats;
    final entered = PaymentRequest.parseAmount(_amountController.text);
    final amountChanged = requested != null && entered != requested;
    final book = context.watch<AddressBookProvider>();
    final savedContact = book.find(request.address);
    final nameTwin = request.label == null ? null : book.findByLabel(request.label!);
    final impersonates = nameTwin != null &&
        AddressBook.normalizeAddress(nameTwin.address) != request.address;
    // Skip the claimed name when it is simply the saved contact's own name.
    final showClaimedName = request.label != null && (savedContact == null || nameTwin != savedContact);
    final accent = impersonates ? S256Colors.danger : S256Colors.primary;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.08),
        borderRadius: S256Theme.borderRadius,
        border: Border.all(color: accent.withValues(alpha: impersonates ? 0.7 : 0.3)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 2),
            child: Icon(Icons.request_quote_rounded, color: S256Colors.primary),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  requested == null
                      ? 'Payment request'
                      : 'Payment request: ${PaymentRequest.formatAmount(requested)} S256',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                if (savedContact != null) ...[
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      const Icon(Icons.verified_user_rounded, size: 14, color: S256Colors.success),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text('Saved contact: ${savedContact.label}',
                            style: const TextStyle(color: S256Colors.success)),
                      ),
                    ],
                  ),
                ],
                if (showClaimedName) ...[
                  const SizedBox(height: 4),
                  Text('Name given in the request (not verified): ${request.label}',
                      style: const TextStyle(color: S256Colors.textLight)),
                ],
                if (impersonates) ...[
                  const SizedBox(height: 6),
                  Text(
                    '⚠ This request uses the name "${nameTwin.label}", but it is NOT the address you saved '
                    'for ${nameTwin.label}. Do not pay unless you are sure who sent it.',
                    style: const TextStyle(color: S256Colors.danger, fontWeight: FontWeight.w600),
                  ),
                ],
                if (request.message != null) ...[
                  const SizedBox(height: 4),
                  Text('Note from the requester: ${request.message}',
                      style: const TextStyle(color: S256Colors.textLight)),
                ],
                const SizedBox(height: 6),
                Text(
                  amountChanged
                      ? 'The amount below differs from the requested amount.'
                      : 'Only pay requests from people you trust. Check the address and amount '
                          'before sending. The note is not sent.',
                  style: TextStyle(
                    fontSize: 12,
                    color: amountChanged ? S256Colors.accent : S256Colors.textLight,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            icon: const Icon(Icons.close_rounded, size: 18),
            tooltip: 'Dismiss request',
            onPressed: () => setState(() => _activeRequest = null),
          ),
        ],
      ),
    );
  }

  String? _recipientContactLabel() {
    final contact = context.watch<AddressBookProvider>().find(_toController.text);
    return contact == null ? null : 'Contact: ${contact.label}';
  }

  Future<void> _pickRecipientFromAddressBook() async {
    final entry = await showAddressBookPicker(context);
    if (entry == null || !mounted) return;
    _setRecipient(entry.address);
  }

  void _sendToContact(AddressBookEntry entry) {
    _setRecipient(entry.address);
    _tabController.index = _tabSend;
  }

  Widget _buildSendTab(WalletProvider provider) {
    final amountErr = _amountError(provider);
    final messageErr = _messageError();
    final feeSnapshot = _currentDisplayedFee(provider);

    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Center(
        child: Container(
          constraints: const BoxConstraints(maxWidth: 600),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const HudLabel('Send assets'),
                  ToggleButtons(
                    isSelected: [!_advancedSend, _advancedSend],
                    onPressed: (index) {
                      final goAdvanced = index == 1;
                      setState(() => _advancedSend = goAdvanced);
                      if (goAdvanced) {
                        provider.fetchUtxosForCoinControl();
                      } else {
                        provider.resetCoinControl();
                      }
                    },
                    borderRadius: S256Theme.borderRadius,
                    children: const [
                      Padding(padding: EdgeInsets.symmetric(horizontal: 16), child: Text('Simple')),
                      Padding(padding: EdgeInsets.symmetric(horizontal: 16), child: Text('Advanced')),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 32),

              _buildFeeStateBanner(provider),
              const SizedBox(height: 16),

              if (_activeRequest != null) ...[
                _buildActiveRequestCard(_activeRequest!),
                const SizedBox(height: 16),
              ],

              // Address field with live RPC validation
              TextField(
                controller: _toController,
                onChanged: _onRecipientChanged,
                decoration: InputDecoration(
                  labelText: 'Recipient Address',
                  hintText: 's21... or paste a sha256coin: payment request',
                  suffixIcon: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_isValidatingAddress)
                        const Padding(
                          padding: EdgeInsets.all(12),
                          child: SizedBox(
                            width: 16, height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        )
                      else if (_addressValid != null)
                        Icon(
                          _addressValid! ? Icons.check_circle : Icons.cancel,
                          color: _addressValid! ? S256Colors.success : S256Colors.danger,
                        ),
                      IconButton(
                        icon: const Icon(Icons.contacts_rounded),
                        tooltip: 'Choose from address book',
                        onPressed: _pickRecipientFromAddressBook,
                      ),
                    ],
                  ),
                  helperText: _recipientContactLabel(),
                  errorText: _addressValid == false ? 'Invalid address' : null,
                ),
              ),
              const SizedBox(height: 20),

              _buildSubtractFeeTicker(provider, feeSnapshot),
              const SizedBox(height: 12),

              // Amount field
              TextField(
                controller: _amountController,
                keyboardType: TextInputType.number,
                inputFormatters: [
                  TextInputFormatter.withFunction((oldValue, newValue) {
                    final text = newValue.text;
                    if (text.isEmpty) return newValue;
                    final valid = RegExp(r'^\d*\.?\d{0,8}$').hasMatch(text);
                    return valid ? newValue : oldValue;
                  }),
                ],
                decoration: InputDecoration(
                  labelText: 'Amount (S256)',
                  hintText: '0.00000000',
                  errorText: _amountError(provider),
                  suffixIcon: TextButton(
                    onPressed: () {
                      _amountController.text = _advancedSend && provider.selectedUtxoCount > 0
                          ? provider.selectedUtxoTotal.toStringAsFixed(8)
                          : provider.wallet!.balance.toString();
                    },
                    child: const Text('MAX'),
                  ),
                ),
              ),

              const SizedBox(height: 12),
              _buildFeeEstimate(provider, feeSnapshot),
              const SizedBox(height: 8),
              _buildFeeSourceSelector(provider),

              const SizedBox(height: 20),
              _buildMessageBox(),

              if (_advancedSend) ...[
                const SizedBox(height: 32),
                _buildUtxoSelector(provider),
              ],
              const SizedBox(height: 12),
              _buildSendPreview(provider, feeSnapshot),
              const SizedBox(height: 40),

              ElevatedButton(
                onPressed: provider.isLoading
                    || amountErr != null
                    || messageErr != null
                    || _isValidatingAddress
                    || _toController.text.trim().isEmpty
                    || _addressValid == false
                    ? null
                    : () async {
                        provider.clearMessage();
                        final recipient = _toController.text.trim();
                        final requestLabel = _activeRequest?.label;
                        final enteredAmount = double.tryParse(_amountController.text.trim());
                        final customMessage = _messageController.text.trim().isEmpty
                            ? null
                            : _messageController.text.trim();
                        if (enteredAmount != null) {
                          final liveFeeSnapshot = _currentDisplayedFee(provider);
                          final amount = _effectiveSendAmount(
                            provider: provider,
                            feeSnapshot: liveFeeSnapshot,
                            enteredAmount: enteredAmount,
                          );
                          if (amount <= 0) {
                            return;
                          }

                          double? feeRateCoinPerKvB;
                          if (provider.feeRateReady) {
                            feeRateCoinPerKvB = provider.feeRate;
                          } else {
                            await provider.fetchFeeRate();
                            if (provider.feeRateReady) {
                              feeRateCoinPerKvB = provider.feeRate;
                            } else if (mounted) {
                              final manualFeeRate = await _showManualFeeDialog(context);
                              if (manualFeeRate == null) return;
                              provider.setManualFeeRate(manualFeeRate);
                              feeRateCoinPerKvB = manualFeeRate;
                            }
                          }

                          var preferBatchSend = true;
                          while (mounted) {
                            final batchPreview = await provider.assessBatchSendCandidate(
                              _toController.text.trim(),
                              amount,
                              manualFeeRateCoinPerKb: feeRateCoinPerKvB,
                            );
                            if (batchPreview['isCandidate'] != true) {
                              break;
                            }

                            final decision = await _showBatchDecisionDialog(
                              context: context,
                              provider: provider,
                              amount: amount,
                              preview: batchPreview,
                            );
                            if (decision == null || decision == 'cancel') return;

                            if (decision == 'manual-fee') {
                              final manualFeeRate = await _showManualFeeDialog(context);
                              if (manualFeeRate == null) return;
                              provider.setManualFeeRate(manualFeeRate);
                              feeRateCoinPerKvB = manualFeeRate;
                              continue;
                            }

                            preferBatchSend = decision == 'batch';
                            break;
                          }

                          final confirmFeeSnapshot = _currentDisplayedFee(provider);
                          final preConfirm = await _showPreSendConfirmDialog(
                            context: context,
                            provider: provider,
                            toAddress: _toController.text.trim(),
                            enteredAmount: enteredAmount,
                            amount: amount,
                            estimatedFee: confirmFeeSnapshot.fee,
                            hasSelectedInputs:
                                confirmFeeSnapshot.hasExactCoinControlFee,
                            subtractFeeFromAmount: _subtractFeeFromAmount,
                            message: customMessage,
                          );
                          if (!preConfirm) return;

                          final result = await provider.sendTransaction(
                            _toController.text.trim(),
                            amount,
                            manualFeeRateCoinPerKb: feeRateCoinPerKvB,
                            preferBatchSend: preferBatchSend,
                            message: customMessage,
                          );

                          if (result['success'] != true &&
                              result['requiresManualFee'] == true &&
                              mounted) {
                            final manualFeeRate = await _showManualFeeDialog(context);
                            if (manualFeeRate != null) {
                              provider.setManualFeeRate(manualFeeRate);
                              final retryResult = await provider.sendTransaction(
                                _toController.text.trim(),
                                amount,
                                manualFeeRateCoinPerKb: manualFeeRate,
                                preferBatchSend: preferBatchSend,
                                message: customMessage,
                              );
                              if (retryResult['success'] == true) {
                                _resetSendForm(provider);
                                if (mounted) {
                                  await _showSendAckFromResult(
                                    context,
                                    retryResult,
                                    requestedAmount: amount,
                                    recipient: recipient,
                                    suggestedLabel: requestLabel,
                                  );
                                }
                              }
                            }
                            return;
                          }

                          if (result['success'] != true &&
                              !preferBatchSend &&
                              mounted) {
                            final message = (result['message'] as String?) ??
                                'Transaction failed.';
                            if (_isLikelyBatchFailureMessage(message)) {
                              final retryAsBatch = await _showRetryBatchDialog(
                                context: context,
                                message: message,
                              );
                              if (retryAsBatch == true) {
                                final retryResult = await provider.sendTransaction(
                                  _toController.text.trim(),
                                  amount,
                                  manualFeeRateCoinPerKb: feeRateCoinPerKvB,
                                  preferBatchSend: true,
                                  message: customMessage,
                                );
                                if (retryResult['success'] == true) {
                                  _resetSendForm(provider);
                                  if (mounted) {
                                    await _showSendAckFromResult(
                                      context,
                                      retryResult,
                                      requestedAmount: amount,
                                      recipient: recipient,
                                      suggestedLabel: requestLabel,
                                    );
                                  }
                                }
                              }
                            }
                          }

                          if (result['success'] == true) {
                            _resetSendForm(provider);
                            if (mounted) {
                              await _showSendAckFromResult(
                                context,
                                result,
                                requestedAmount: amount,
                                recipient: recipient,
                                suggestedLabel: requestLabel,
                              );
                            }
                          }
                        }
                      },
                style: ElevatedButton.styleFrom(
                    minimumSize: const Size(double.infinity, 64)),
                child: provider.isLoading
                    ? const CircularProgressIndicator(color: S256Colors.onPrimary)
                    : const Text('SEND TRANSACTION',
                        style: TextStyle(
                            fontFamily: S256Theme.display, fontSize: 17, fontWeight: FontWeight.w600, letterSpacing: 1.4)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMessageBox() {
    final byteLen = utf8.encode(_messageController.text).length;
    final over = byteLen > 80;
    final counterColor = over
        ? S256Colors.danger
        : byteLen > 60
            ? S256Colors.accent
            : S256Colors.primary;

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            S256Colors.primary.withValues(alpha: 0.08),
            S256Colors.primary.withValues(alpha: 0.02),
          ],
        ),
        borderRadius: S256Theme.borderRadius,
        border: Border.all(color: S256Colors.primary.withValues(alpha: 0.25)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.chat_bubble_outline_rounded, color: S256Colors.primary, size: 16),
              const SizedBox(width: 6),
              const Text(
                'On-Chain Message',
                style: TextStyle(color: S256Colors.primary, fontSize: 12, fontWeight: FontWeight.w700, letterSpacing: 0.3),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: S256Colors.text.withValues(alpha: 0.08),
                  borderRadius: S256Theme.borderRadius,
                ),
                child: const Text('OPTIONAL', style: TextStyle(color: S256Colors.textLight, fontSize: 9, fontWeight: FontWeight.w600, letterSpacing: 0.5)),
              ),
              const Spacer(),
              Text(
                '$byteLen/80',
                style: TextStyle(color: counterColor, fontSize: 11, fontWeight: FontWeight.w600),
              ),
            ],
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _messageController,
            maxLines: 2,
            onChanged: (_) => setState(() {}),
            style: const TextStyle(fontSize: 14),
            decoration: InputDecoration(
              isDense: true,
              hintText: 'Say something on the blockchain forever…',
              filled: true,
              fillColor: S256Colors.darkBg.withValues(alpha: 0.22),
              contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              border: OutlineInputBorder(
                borderRadius: S256Theme.borderRadius,
                borderSide: BorderSide.none,
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: S256Theme.borderRadius,
                borderSide: BorderSide.none,
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: S256Theme.borderRadius,
                borderSide: const BorderSide(color: S256Colors.primary, width: 1.5),
              ),
              errorBorder: OutlineInputBorder(
                borderRadius: S256Theme.borderRadius,
                borderSide: const BorderSide(color: S256Colors.danger, width: 1.2),
              ),
              errorText: _messageError(),
              errorStyle: const TextStyle(fontSize: 11),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.info_outline_rounded, size: 12, color: S256Colors.text.withValues(alpha: 0.35)),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  'Embedded via OP_RETURN — permanent and visible to anyone. Please keep it civil.',
                  style: TextStyle(fontSize: 10.5, color: S256Colors.text.withValues(alpha: 0.4), fontStyle: FontStyle.italic),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  String? _messageError() {
    final byteLength = utf8.encode(_messageController.text).length;
    if (byteLength > 80) return 'Message too long ($byteLength/80 bytes)';
    return null;
  }

  String? _amountError(WalletProvider provider) {
    final text = _amountController.text.trim();
    if (text.isEmpty) return null;
    final enteredAmount = double.tryParse(text);
    if (enteredAmount == null) return 'Invalid number';
    if (enteredAmount <= 0) return 'Amount must be greater than zero';

    final feeSnapshot = _currentDisplayedFee(provider);
    if (_subtractFeeFromAmount && feeSnapshot.fee <= 0) {
      return 'Fee estimate required for subtract-fee mode';
    }

    final effectiveSendAmount = _effectiveSendAmount(
      provider: provider,
      feeSnapshot: feeSnapshot,
      enteredAmount: enteredAmount,
    );

    if (_subtractFeeFromAmount && effectiveSendAmount <= 0) {
      return 'Amount must be greater than estimated fee';
    }
    if (effectiveSendAmount < 0.00000546) {
      return _subtractFeeFromAmount
          ? 'Recipient amount after fee is below dust threshold (0.00000546 S256)'
          : 'Amount below dust threshold (0.00000546 S256)';
    }

    if (_advancedSend &&
        provider.selectedUtxoCount > 0 &&
        enteredAmount > provider.selectedUtxoTotal) {
      return 'Exceeds selected inputs (${provider.selectedUtxoTotal.toStringAsFixed(8)} S256)';
    }
    if (!_advancedSend && enteredAmount > (provider.wallet?.balance ?? 0)) {
      if (provider.wallet?.balanceKnown != true) {
        return 'Balance unavailable. Refresh the wallet first.';
      }
      return 'Exceeds available balance';
    }
    return null;
  }

  double _effectiveSendAmount({
    required WalletProvider provider,
    required ({double fee, bool hasExactCoinControlFee, ({double fee, int? inputCount, bool amountAware}) simpleEstimate})
        feeSnapshot,
    required double enteredAmount,
  }) {
    final value = _subtractFeeFromAmount ? (enteredAmount - feeSnapshot.fee) : enteredAmount;
    if (value <= 0) return 0.0;
    return double.parse(value.toStringAsFixed(8));
  }

  double _estimatedTotalSpendAmount({
    required WalletProvider provider,
    required ({double fee, bool hasExactCoinControlFee, ({double fee, int? inputCount, bool amountAware}) simpleEstimate})
        feeSnapshot,
    required double enteredAmount,
  }) {
    if (_subtractFeeFromAmount) {
      return double.parse(enteredAmount.toStringAsFixed(8));
    }
    final total = enteredAmount + feeSnapshot.fee;
    return double.parse(total.toStringAsFixed(8));
  }

  void _syncAmountToSelection(WalletProvider provider) {
    if (!_advancedSend) return;
    final total = provider.selectedUtxoTotal;
    _amountController.text = total > 0 ? total.toStringAsFixed(8) : '';
  }

  ({double fee, int? inputCount, bool amountAware}) _estimateSimpleModeFee(
    WalletProvider provider,
  ) {
    final feeRate = provider.feeRate;
    if (feeRate <= 0) {
      return (fee: 0.0, inputCount: null, amountAware: false);
    }

    final confirmedUtxos = provider.availableUtxos
        .map((u) => (u['amount'] as num?)?.toDouble() ?? 0.0)
        .where((a) => a > 0)
        .toList()
      ..sort((a, b) => b.compareTo(a));

    final enteredAmount = double.tryParse(_amountController.text.trim());
    final hasAmount = enteredAmount != null && enteredAmount > 0;

    final messageByteLength = utf8.encode(_messageController.text.trim()).length;
    final opReturnOutputSize =
        messageByteLength == 0 ? 0 : 9 + messageByteLength + (messageByteLength > 75 ? 1 : 0);
    int txSizeForInputs(int inputs) => 10 + (inputs * 148) + (2 * 34) + opReturnOutputSize;
    double feeForInputs(int inputs) =>
        double.parse((feeRate * txSizeForInputs(inputs) / 1000).toStringAsFixed(8));

    if (!hasAmount || confirmedUtxos.isEmpty) {
      final fallbackInputs =
          confirmedUtxos.isEmpty ? 2 : (confirmedUtxos.length >= 2 ? 2 : 1);
      return (
        fee: feeForInputs(fallbackInputs),
        inputCount: fallbackInputs,
        amountAware: false,
      );
    }

    int inputsNeededFor(double requiredTotal) {
      double total = 0.0;
      int used = 0;
      for (final amount in confirmedUtxos) {
        total += amount;
        used += 1;
        if (total >= requiredTotal) {
          return used;
        }
      }
      return -1;
    }

    // A seed phrase wallet empties the addresses it pays from.
    final byAddress = provider.inputsForPayment(enteredAmount);
    if (byAddress != null) {
      return (fee: feeForInputs(byAddress), inputCount: byAddress, amountAware: true);
    }

    var guessInputs = 1;
    for (var i = 0; i < 8; i++) {
      final fee = feeForInputs(guessInputs);
      final needed = inputsNeededFor(enteredAmount + fee);

      if (needed <= 0) {
        final fallbackInputs = confirmedUtxos.length >= 2 ? 2 : 1;
        return (
          fee: feeForInputs(fallbackInputs),
          inputCount: fallbackInputs,
          amountAware: false,
        );
      }

      if (needed == guessInputs) {
        return (fee: fee, inputCount: guessInputs, amountAware: true);
      }

      guessInputs = needed;
    }

    return (
      fee: feeForInputs(guessInputs),
      inputCount: guessInputs,
      amountAware: true,
    );
  }

  ({double fee, bool hasExactCoinControlFee, ({double fee, int? inputCount, bool amountAware}) simpleEstimate})
      _currentDisplayedFee(WalletProvider provider) {
    final hasExactCoinControlFee = _advancedSend && provider.selectedUtxoCount > 0;
    final simpleEstimate = _estimateSimpleModeFee(provider);
    final fee = hasExactCoinControlFee ? provider.estimatedFee : simpleEstimate.fee;
    return (
      fee: fee,
      hasExactCoinControlFee: hasExactCoinControlFee,
      simpleEstimate: simpleEstimate,
    );
  }

  Widget _buildFeeStateBanner(WalletProvider provider) {
    final bool warning = !provider.feeRateReady;
    final Color color = warning ? S256Colors.primary : S256Colors.success;
    final IconData icon = warning
        ? Icons.warning_amber_rounded
        : Icons.check_circle_outline_rounded;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: S256Theme.borderRadius,
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Icon(icon, color: color, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              provider.feeRateStatusMessage,
              style: TextStyle(
                fontSize: 12,
                color: warning ? S256Colors.accent : S256Colors.success,
              ),
            ),
          ),
          if (warning)
            TextButton(
              onPressed: provider.isFetchingFeeRate
                  ? null
                  : () => provider.fetchFeeRate(),
              child: const Text('Retry'),
            ),
        ],
      ),
    );
  }

  Widget _buildFeeSourceSelector(WalletProvider provider) {
    final manualSelected = provider.feeRateSource == 'manual';
    final nodeSelected = _isNodeFeeSource(provider);
    final currentColor = _feeSourceColor(provider);

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: S256Colors.text.withValues(alpha: 0.05),
        borderRadius: S256Theme.borderRadius,
        border: Border.all(color: S256Colors.lineStrong),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text(
                'Fee Source',
                style: TextStyle(color: S256Colors.text, fontWeight: FontWeight.w600),
              ),
              Text(
                _feeSourceLabel(provider),
                style: TextStyle(color: currentColor, fontWeight: FontWeight.w700),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: provider.isLoading
                      ? null
                      : () async {
                          final manualFeeRate = await _showManualFeeDialog(context);
                          if (manualFeeRate != null) {
                            provider.setManualFeeRate(manualFeeRate);
                          }
                        },
                  style: OutlinedButton.styleFrom(
                    side: BorderSide(
                      color: manualSelected ? S256Colors.primary : S256Colors.textLight,
                      width: manualSelected ? 1.6 : 1.0,
                    ),
                    backgroundColor: manualSelected
                        ? S256Colors.primary.withValues(alpha: 0.16)
                        : Colors.transparent,
                    foregroundColor:
                        manualSelected ? S256Colors.primary : S256Colors.textLight,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                  child: const Text('Manual'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton(
                  onPressed: provider.isFetchingFeeRate
                      ? null
                      : () => provider.fetchFeeRate(),
                  style: OutlinedButton.styleFrom(
                    side: BorderSide(
                      color: nodeSelected ? S256Colors.success : S256Colors.textLight,
                      width: nodeSelected ? 1.6 : 1.0,
                    ),
                    backgroundColor: nodeSelected
                        ? S256Colors.success.withValues(alpha: 0.14)
                        : Colors.transparent,
                    foregroundColor:
                        nodeSelected ? S256Colors.success : S256Colors.textLight,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                  child: const Text('Auto (Node Fee)'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<double?> _showManualFeeDialog(BuildContext context) async {
    final controller = TextEditingController();
    String? error;
    bool satPerVb = true;

    const lowS256KvB = 0.00000226;
    const highS256KvB = 0.0004;
    const satVbToS256KvB = 0.00001;
    final lowSatVb = lowS256KvB / satVbToS256KvB;
    final highSatVb = highS256KvB / satVbToS256KvB;

    controller.text = lowSatVb.toStringAsFixed(4);

    final result = await showDialog<double>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: const Text('Manual Fee Required'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Automatic fee estimation is unavailable. Enter a manual fee rate to continue.',
                    style: TextStyle(fontSize: 13),
                  ),
                  const SizedBox(height: 12),
                  ToggleButtons(
                    isSelected: [satPerVb, !satPerVb],
                    onPressed: (index) {
                      setDialogState(() {
                        final nextSatVb = index == 0;
                        final parsed = double.tryParse(controller.text.trim());
                        if (parsed != null && parsed > 0 && nextSatVb != satPerVb) {
                          final converted = nextSatVb
                              ? parsed / satVbToS256KvB
                              : parsed * satVbToS256KvB;
                          controller.text = nextSatVb
                              ? converted.toStringAsFixed(4)
                              : converted.toStringAsFixed(8);
                        }
                        satPerVb = nextSatVb;
                        error = null;
                      });
                    },
                    borderRadius: S256Theme.borderRadius,
                    children: const [
                      Padding(
                        padding: EdgeInsets.symmetric(horizontal: 12),
                        child: Text('sat/vB'),
                      ),
                      Padding(
                        padding: EdgeInsets.symmetric(horizontal: 12),
                        child: Text('S256/kvB'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'Low traffic: ${lowSatVb.toStringAsFixed(3)} sat/vB (${lowS256KvB.toStringAsFixed(8)} S256/kvB)',
                    style: const TextStyle(fontSize: 12, color: S256Colors.textLight),
                  ),
                  Text(
                    'High traffic: ${highSatVb.toStringAsFixed(3)} sat/vB (${highS256KvB.toStringAsFixed(8)} S256/kvB)',
                    style: const TextStyle(fontSize: 12, color: S256Colors.textLight),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      OutlinedButton(
                        onPressed: () {
                          setDialogState(() {
                            controller.text = satPerVb
                                ? lowSatVb.toStringAsFixed(4)
                                : lowS256KvB.toStringAsFixed(8);
                            error = null;
                          });
                        },
                        child: const Text('Use Low'),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton(
                        onPressed: () {
                          setDialogState(() {
                            controller.text = satPerVb
                                ? highSatVb.toStringAsFixed(4)
                                : highS256KvB.toStringAsFixed(8);
                            error = null;
                          });
                        },
                        child: const Text('Use High'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: controller,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(
                      labelText:
                          satPerVb ? 'Fee rate (sat/vB)' : 'Fee rate (S256/kvB)',
                      hintText: satPerVb
                          ? 'e.g. ${lowSatVb.toStringAsFixed(4)}'
                          : 'e.g. ${lowS256KvB.toStringAsFixed(8)}',
                      errorText: error,
                    ),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('Cancel'),
                ),
                ElevatedButton(
                  onPressed: () {
                    final raw = double.tryParse(controller.text.trim());
                    if (raw == null || raw <= 0) {
                      setDialogState(() {
                        error = 'Enter a valid fee rate greater than zero.';
                      });
                      return;
                    }

                    final feeRateCoinPerKb = satPerVb ? (raw * satVbToS256KvB) : raw;
                    if (feeRateCoinPerKb <= 0) {
                      setDialogState(() {
                        error = 'Converted fee rate is invalid.';
                      });
                      return;
                    }

                    Navigator.pop(dialogContext, feeRateCoinPerKb);
                  },
                  child: const Text('Use Fee Rate'),
                ),
              ],
            );
          },
        );
      },
    );

    controller.dispose();
    return result;
  }

  void _resetSendForm(WalletProvider provider) {
    _toController.clear();
    _amountController.clear();
    _messageController.clear();
    setState(() {
      _addressValid = null;
      _activeRequest = null;
      _subtractFeeFromAmount = false;
      if (_advancedSend) _advancedSend = false;
    });
    provider.resetCoinControl();
  }

  Future<bool> _showPreSendConfirmDialog({
    required BuildContext context,
    required WalletProvider provider,
    required String toAddress,
    required double enteredAmount,
    required double amount,
    required double estimatedFee,
    required bool hasSelectedInputs,
    required bool subtractFeeFromAmount,
    String? message,
  }) async {
    final feeSource = _feeSourceLabel(provider);
    final amountModeLabel = subtractFeeFromAmount
        ? 'Fee included in entered amount'
        : 'Fee added on top of entered amount';
    final totalSpend = subtractFeeFromAmount
        ? enteredAmount
        : enteredAmount + estimatedFee;

    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        final sourceColor = _feeSourceColor(provider);
        return AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.shield_outlined, color: S256Colors.primary, size: 22),
              SizedBox(width: 8),
              Text('Confirm Transaction'),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: S256Colors.text.withValues(alpha: 0.05),
                  borderRadius: S256Theme.borderRadius,
                  border: Border.all(color: S256Colors.lineStrong),
                ),
                child: Text('To: $toAddress', style: const TextStyle(fontSize: 12)),
              ),
              const SizedBox(height: 10),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('Amount Mode',
                      style: TextStyle(color: S256Colors.textLight, fontSize: 12)),
                  Text(
                    amountModeLabel,
                    style: TextStyle(
                      color: subtractFeeFromAmount
                          ? S256Colors.accent
                          : S256Colors.success,
                      fontWeight: FontWeight.w600,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('Entered Amount',
                      style: TextStyle(color: S256Colors.textLight, fontSize: 12)),
                  Text(
                    '${enteredAmount.toStringAsFixed(8)} S256',
                    style: const TextStyle(
                        color: S256Colors.text, fontWeight: FontWeight.w600),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('Recipient Amount',
                      style: TextStyle(color: S256Colors.textLight, fontSize: 12)),
                  Text(
                    '${amount.toStringAsFixed(8)} S256',
                    style: const TextStyle(
                        color: S256Colors.text, fontWeight: FontWeight.w600),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('Estimated Fee',
                      style: TextStyle(color: S256Colors.textLight, fontSize: 12)),
                  Text(
                    '${estimatedFee.toStringAsFixed(8)} S256',
                    style: const TextStyle(
                        color: S256Colors.primary, fontWeight: FontWeight.w600),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('Total Spend (est.)',
                      style: TextStyle(color: S256Colors.textLight, fontSize: 12)),
                  Text(
                    '${totalSpend.toStringAsFixed(8)} S256',
                    style: const TextStyle(
                        color: S256Colors.text, fontWeight: FontWeight.w600),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('Fee Source',
                      style: TextStyle(color: S256Colors.textLight, fontSize: 12)),
                  Text(
                    feeSource,
                    style: TextStyle(color: sourceColor, fontWeight: FontWeight.w600),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                'Fee rate: ${provider.feeRate.toStringAsFixed(8)} S256/kvB '
                '(${_formatSatVb(provider.feeRate)} sat/vB)',
                style: const TextStyle(color: S256Colors.textLight),
              ),
              if (hasSelectedInputs) ...[
                const SizedBox(height: 6),
                Text(
                  'Selected inputs: ${provider.selectedUtxoCount}',
                  style: const TextStyle(color: S256Colors.textLight),
                ),
              ],
              if (message != null && message.isNotEmpty) ...[
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: S256Colors.accent.withValues(alpha: 0.08),
                    borderRadius: S256Theme.borderRadius,
                    border: Border.all(color: S256Colors.accent.withValues(alpha: 0.4)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Message (permanent & public on-chain)',
                        style: TextStyle(color: S256Colors.accent, fontSize: 11, fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 4),
                      Text(message, style: const TextStyle(color: S256Colors.text, fontSize: 13)),
                    ],
                  ),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Agree & Send'),
            ),
          ],
        );
      },
    );

    return confirmed ?? false;
  }

  Future<void> _showPostSendAckDialog({
    required BuildContext context,
    required String txid,
    required double amount,
    required double fee,
  }) async {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.check_circle, color: S256Colors.success, size: 24),
              SizedBox(width: 8),
              Text('Transaction Sent'),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: S256Colors.success.withValues(alpha: 0.12),
                  borderRadius: S256Theme.borderRadius,
                  border: Border.all(color: S256Colors.success.withValues(alpha: 0.35)),
                ),
                child: const Text(
                  'Broadcasted to network',
                  style: TextStyle(
                    color: S256Colors.success,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('Amount Sent',
                      style: TextStyle(color: S256Colors.textLight, fontSize: 12)),
                  Text(
                    '${amount.toStringAsFixed(8)} S256',
                    style: const TextStyle(
                        color: S256Colors.text, fontWeight: FontWeight.w600),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('Network Fee Paid',
                      style: TextStyle(color: S256Colors.textLight, fontSize: 12)),
                  Text(
                    '${fee.toStringAsFixed(8)} S256',
                    style: const TextStyle(
                        color: S256Colors.primary, fontWeight: FontWeight.w600),
                  ),
                ],
              ),
              if (txid.isNotEmpty) ...[
                const SizedBox(height: 12),
                const Text('TXID',
                    style:
                        TextStyle(color: S256Colors.textLight, fontWeight: FontWeight.w600)),
                const SizedBox(height: 4),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: S256Colors.darkBg,
                    borderRadius: S256Theme.borderRadius,
                    border: Border.all(color: S256Colors.lineStrong),
                  ),
                  child: SelectableText(
                    txid,
                    style: const TextStyle(
                        fontSize: 12,
                        fontFamily: S256Theme.mono,
                        color: S256Colors.primary),
                  ),
                ),
                const SizedBox(height: 4),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: txid));
                      if (!mounted) return;
                      ScaffoldMessenger.of(dialogContext).showSnackBar(
                        const SnackBar(content: Text('TXID copied')),
                      );
                    },
                    icon: const Icon(Icons.copy, size: 16),
                    label: const Text('Copy TXID'),
                  ),
                ),
              ],
            ],
          ),
          actions: [
            ElevatedButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Acknowledge'),
            ),
          ],
        );
      },
    );
  }

  Future<String?> _showBatchDecisionDialog({
    required BuildContext context,
    required WalletProvider provider,
    required double amount,
    required Map<String, dynamic> preview,
  }) async {
    String reasonLabel(String reason) {
      switch (reason) {
        case 'sweep-too-large':
          return 'Large sweep detected';
        case 'input-count':
          return 'High input count detected';
        case 'tx-size':
          return 'Large transaction size detected';
        default:
          return 'Batch candidate detected';
      }
    }

    final reason = (preview['reason'] as String?) ?? 'none';
    final predictedInputs = (preview['predictedInputCount'] as int?) ?? 0;
    final predictedVbytes = (preview['predictedVbytes'] as int?) ?? 0;
    final estimatedBatchCount = (preview['estimatedBatchCount'] as int?) ?? 1;
    final estimatedSingleFee =
        (preview['estimatedSingleFee'] as num?)?.toDouble() ?? 0.0;
    final estimatedTotalBatchFee =
        (preview['estimatedTotalBatchFee'] as num?)?.toDouble() ?? 0.0;
    final estimatedNetDelivered =
        (preview['estimatedNetDelivered'] as num?)?.toDouble() ??
            (amount - estimatedTotalBatchFee);
    final usingManualFee = provider.feeRateSource == 'manual';

    return showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.layers_rounded, color: S256Colors.primary),
              SizedBox(width: 8),
              Text('Batch Send Suggested'),
            ],
          ),
          content: SizedBox(
            width: 520,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  reasonLabel(reason),
                  style: const TextStyle(
                      color: S256Colors.primary, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 8),
                const Text(
                  'This transfer may exceed safe single-transaction limits. '
                  'You can batch it into multiple broadcasts or continue with normal send.',
                  style: TextStyle(color: S256Colors.textLight),
                ),
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('Requested amount',
                        style: TextStyle(color: S256Colors.textLight, fontSize: 12)),
                    Text('${amount.toStringAsFixed(8)} S256'),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('Predicted inputs',
                        style: TextStyle(color: S256Colors.textLight, fontSize: 12)),
                    Text('$predictedInputs'),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('Predicted tx size',
                        style: TextStyle(color: S256Colors.textLight, fontSize: 12)),
                    Text('$predictedVbytes vB'),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('Estimated batch count',
                        style: TextStyle(color: S256Colors.textLight, fontSize: 12)),
                    Text('$estimatedBatchCount'),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('Est. single fee',
                        style: TextStyle(color: S256Colors.textLight, fontSize: 12)),
                    Text('${estimatedSingleFee.toStringAsFixed(8)} S256'),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('Est. total batch fee',
                        style: TextStyle(color: S256Colors.textLight, fontSize: 12)),
                    Text('${estimatedTotalBatchFee.toStringAsFixed(8)} S256'),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('Est. net delivered',
                        style: TextStyle(color: S256Colors.textLight, fontSize: 12)),
                    Text('${estimatedNetDelivered.toStringAsFixed(8)} S256'),
                  ],
                ),
                const SizedBox(height: 8),
                const Text(
                  'Estimates may vary depending on final input selection and mempool conditions.',
                  style: TextStyle(color: S256Colors.textLight, fontSize: 11),
                ),
                if (!usingManualFee) ...[
                  const SizedBox(height: 8),
                  const Text(
                    'You are currently using node-estimated fee. For batch sends, consider setting a manual fee first for more predictable total cost.',
                    style: TextStyle(color: S256Colors.primary, fontSize: 11),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, 'cancel'),
              child: const Text('Cancel'),
            ),
            if (!usingManualFee)
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, 'manual-fee'),
                child: const Text('Set Manual Fee'),
              ),
            OutlinedButton(
              onPressed: () => Navigator.pop(dialogContext, 'normal'),
              child: const Text('Normal Send'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(dialogContext, 'batch'),
              child: const Text('Batch Send'),
            ),
          ],
        );
      },
    );
  }

  bool _isLikelyBatchFailureMessage(String message) {
    final normalized = message.toLowerCase();
    return normalized.contains('too many') ||
        normalized.contains('tx-size') ||
        normalized.contains('tx size') ||
        normalized.contains('oversize') ||
        normalized.contains('too large') ||
        normalized.contains('too-long-mempool-chain') ||
        normalized.contains('mempool chain') ||
        normalized.contains('non-bip68-final') ||
        normalized.contains('insufficient fee') ||
        normalized.contains('rejecting replacement');
  }

  Future<bool?> _showRetryBatchDialog({
    required BuildContext context,
    required String message,
  }) async {
    return showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.warning_amber_rounded, color: S256Colors.primary),
              SizedBox(width: 8),
              Text('Normal Send Failed'),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'This failure may be caused by single-transaction size or mempool constraints.',
                style: TextStyle(color: S256Colors.textLight),
              ),
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: S256Colors.text.withValues(alpha: 0.05),
                  borderRadius: S256Theme.borderRadius,
                  border: Border.all(color: S256Colors.lineStrong),
                ),
                child: Text(message, style: const TextStyle(fontSize: 12)),
              ),
              const SizedBox(height: 10),
              const Text(
                'Retry now using Batch Send?',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Retry as Batch'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _showSendAckFromResult(
    BuildContext context,
    Map<String, dynamic> result, {
    required double requestedAmount,
    required String recipient,
    String? suggestedLabel,
  }) async {
    final batchTxids = (result['batchTxids'] as List<dynamic>? ?? [])
        .map((e) => e.toString())
        .where((txid) => txid.isNotEmpty)
        .toList();
    final batched = (result['batched'] == true) || batchTxids.isNotEmpty;

    if (batched) {
      await _showBatchSendAckDialog(
        context: context,
        txids: batchTxids,
        requestedAmount: requestedAmount,
        grossAmount: (result['grossAmount'] as num?)?.toDouble(),
        totalFee: (result['fee'] as num?)?.toDouble() ?? 0.0,
        netAmount: (result['netAmount'] as num?)?.toDouble(),
      );
    } else {
      await _showPostSendAckDialog(
        context: context,
        txid: (result['txid'] as String?) ?? '',
        amount: requestedAmount,
        fee: (result['fee'] as num?)?.toDouble() ?? 0.0,
      );
    }

    if (mounted) await _offerSaveRecipient(recipient, suggestedLabel: suggestedLabel);
  }

  // After a send to an address that is not in the address book, offer to
  // save it. Skipped for addresses the book would reject anyway.
  Future<void> _offerSaveRecipient(String address, {String? suggestedLabel}) async {
    final book = context.read<AddressBookProvider>();
    if (book.find(address) != null || !AddressBook.isValidAddress(address)) return;

    // The suggestion comes from the request. Never suggest a name that already
    // belongs to another contact: that would save a look-alike entry.
    final suggestion =
        suggestedLabel == null || book.findByLabel(suggestedLabel) != null ? '' : suggestedLabel;
    final labelController = TextEditingController(
      text: suggestion.length <= AddressBook.maxLabelLength
          ? suggestion
          : suggestion.substring(0, AddressBook.maxLabelLength),
    );
    String? error;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          void save() {
            final result = book.addOrUpdate(label: labelController.text, address: address);
            if (result != null) {
              setDialogState(() => error = result);
              return;
            }
            Navigator.pop(dialogContext);
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Contact saved.'), duration: Duration(seconds: 2)),
            );
          }

          return AlertDialog(
            title: const Text('Save to address book?'),
            content: SizedBox(
              width: 440,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SelectableText(address,
                      style: const TextStyle(fontFamily: S256Theme.mono, fontSize: 13, color: S256Colors.textLight)),
                  const SizedBox(height: 16),
                  TextField(
                    controller: labelController,
                    autofocus: true,
                    maxLength: AddressBook.maxLabelLength,
                    onSubmitted: (_) => save(),
                    decoration: InputDecoration(labelText: 'Label', counterText: '', errorText: error),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Not now')),
              ElevatedButton(onPressed: save, child: const Text('Save')),
            ],
          );
        },
      ),
    );
    labelController.dispose();
  }

  Future<void> _showBatchSendAckDialog({
    required BuildContext context,
    required List<String> txids,
    required double requestedAmount,
    required double totalFee,
    double? grossAmount,
    double? netAmount,
  }) async {
    final displayedGross = grossAmount ?? requestedAmount;
    final displayedNet = netAmount ?? (displayedGross - totalFee);

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.fact_check_rounded, color: S256Colors.success, size: 24),
              SizedBox(width: 8),
              Text('Batch Send Complete'),
            ],
          ),
          content: SizedBox(
            width: 520,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Broadcasted ${txids.length} transaction${txids.length == 1 ? '' : 's'}.',
                  style: const TextStyle(color: S256Colors.success, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('Requested Amount', style: TextStyle(color: S256Colors.textLight, fontSize: 12)),
                    Text('${requestedAmount.toStringAsFixed(8)} S256', style: const TextStyle(fontWeight: FontWeight.w600)),
                  ],
                ),
                const SizedBox(height: 6),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('Gross Sent', style: TextStyle(color: S256Colors.textLight, fontSize: 12)),
                    Text('${displayedGross.toStringAsFixed(8)} S256', style: const TextStyle(fontWeight: FontWeight.w600)),
                  ],
                ),
                const SizedBox(height: 6),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('Total Fee Paid', style: TextStyle(color: S256Colors.textLight, fontSize: 12)),
                    Text('${totalFee.toStringAsFixed(8)} S256', style: const TextStyle(color: S256Colors.primary, fontWeight: FontWeight.w600)),
                  ],
                ),
                const SizedBox(height: 6),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('Estimated Net Delivered', style: TextStyle(color: S256Colors.textLight, fontSize: 12)),
                    Text('${displayedNet.toStringAsFixed(8)} S256', style: const TextStyle(fontWeight: FontWeight.w600)),
                  ],
                ),
                if (txids.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  const Text('Batch TXIDs', style: TextStyle(color: S256Colors.textLight, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 4),
                  Container(
                    width: double.infinity,
                    constraints: const BoxConstraints(maxHeight: 180),
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: S256Colors.darkBg,
                      borderRadius: S256Theme.borderRadius,
                      border: Border.all(color: S256Colors.lineStrong),
                    ),
                    child: SingleChildScrollView(
                      child: SelectableText(
                        txids.join('\n'),
                        style: const TextStyle(fontSize: 12, fontFamily: S256Theme.mono, color: S256Colors.primary),
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(text: txids.join('\n')));
                        if (!mounted) return;
                        ScaffoldMessenger.of(dialogContext).showSnackBar(
                          const SnackBar(content: Text('Batch TXIDs copied')),
                        );
                      },
                      icon: const Icon(Icons.copy, size: 16),
                      label: const Text('Copy TXIDs'),
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            ElevatedButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Acknowledge'),
            ),
          ],
        );
      },
    );
  }

  bool _isNodeFeeSource(WalletProvider provider) {
    const nodeSources = {'estimated', 'baseline', 'clamped'};
    return nodeSources.contains(provider.feeRateSource);
  }

  String _feeSourceLabel(WalletProvider provider) {
    switch (provider.feeRateSource) {
      case 'manual':
        return 'Manual';
      case 'estimated':
        return 'Node Estimator';
      case 'clamped':
        return 'Node Baseline (Clamped)';
      case 'baseline':
        return 'Node Baseline';
      case 'fetching':
        return 'Fetching...';
      default:
        return 'Unavailable';
    }
  }

  Color _feeSourceColor(WalletProvider provider) {
    switch (provider.feeRateSource) {
      case 'manual':
        return S256Colors.primary;
      case 'estimated':
        return S256Colors.success;
      case 'clamped':
      case 'baseline':
        return S256Colors.primary;
      case 'fetching':
        return S256Colors.accent;
      default:
        return S256Colors.danger;
    }
  }

  String _formatSatVb(double feeRateCoinPerKvB) {
    final satVb = feeRateCoinPerKvB * 100000;
    if (satVb >= 100) return satVb.toStringAsFixed(0);
    if (satVb >= 10) return satVb.toStringAsFixed(1);
    return satVb.toStringAsFixed(2);
  }

  int _s256ToSats(double coins) => (coins * 1e8).round();
  double _satsToS256(int sats) => sats / 1e8;

  Widget _buildUtxoSelector(WalletProvider provider) {
    if (provider.isLoadingUtxos) {
      return const Padding(
        padding: EdgeInsets.all(32),
        child: Column(
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 12),
            Text('Scanning UTXOs...', style: TextStyle(color: S256Colors.textLight)),
          ],
        ),
      );
    }

    if (provider.availableUtxos.isEmpty) {
      return const Padding(
        padding: EdgeInsets.all(32),
        child: Center(
          child: Text('No confirmed UTXOs found.',
              style: TextStyle(color: S256Colors.textLight)),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Header
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              'Select Inputs  (${provider.availableUtxos.length} total)',
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
            ),
            Row(
              children: [
                TextButton(onPressed: () {
                  provider.selectAllUtxos();
                  _syncAmountToSelection(provider);
                }, child: const Text('All')),
                TextButton(onPressed: () {
                  provider.clearUtxoSelection();
                  _syncAmountToSelection(provider);
                }, child: const Text('None')),
              ],
            ),
          ],
        ),
        const SizedBox(height: 8),

        if (provider.coinControlTruncatedCount > 0)
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: S256Colors.primary.withValues(alpha: 0.08),
              border: Border.all(color: S256Colors.primary.withValues(alpha: 0.4)),
              borderRadius: S256Theme.borderRadius,
            ),
            child: Text(
              'Showing top ${provider.availableUtxos.length} inputs by amount. '
              '${provider.coinControlTruncatedCount} smaller input(s) are hidden for performance.',
              style: const TextStyle(color: S256Colors.primary, fontSize: 12),
            ),
          ),

        // Summary bar
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 200),
          child: provider.selectedUtxoCount > 0
              ? Container(
                  key: const ValueKey('summary'),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  margin: const EdgeInsets.only(bottom: 8),
                  decoration: BoxDecoration(
                    color: S256Colors.primary.withValues(alpha: 0.1),
                    border: Border.all(color: S256Colors.primary.withValues(alpha: 0.4)),
                    borderRadius: S256Theme.borderRadius,
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.check_circle_outline, size: 16, color: S256Colors.primary),
                      const SizedBox(width: 8),
                      Text(
                        '${provider.selectedUtxoCount} input${provider.selectedUtxoCount > 1 ? 's' : ''}'
                        '  ·  ${provider.selectedUtxoTotal.toStringAsFixed(8)} S256',
                        style: const TextStyle(fontSize: 13),
                      ),
                    ],
                  ),
                )
              : const SizedBox(key: ValueKey('empty')),
        ),
        if (provider.addressesLeftBehindCount > 0)
          const Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: Text(
              'The address you are paying from keeps some coins. For more privacy, select all of its coins.',
              style: TextStyle(color: S256Colors.textLight, fontSize: 12),
            ),
          ),

        // Column headers
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          decoration: BoxDecoration(
            color: S256Colors.text.withValues(alpha: 0.05),
            borderRadius: const BorderRadius.only(
              topLeft: Radius.circular(8),
              topRight: Radius.circular(8),
            ),
          ),
          child: Row(
            children: const [
              SizedBox(width: 32, child: Text('#', style: TextStyle(fontSize: 12, color: S256Colors.textLight))),
              Expanded(flex: 3, child: Text('TXID : vout', style: TextStyle(fontSize: 12, color: S256Colors.textLight))),
              Expanded(flex: 2, child: Text('Amount', style: TextStyle(fontSize: 12, color: S256Colors.textLight), textAlign: TextAlign.right)),
              SizedBox(width: 52, child: Text('Conf', style: TextStyle(fontSize: 12, color: S256Colors.textLight), textAlign: TextAlign.center)),
              SizedBox(width: 36),
            ],
          ),
        ),

        // Fixed-height scrollable UTXO list
        SizedBox(
          height: 360,
          child: SingleChildScrollView(
            child: Column(
              children: provider.availableUtxos.asMap().entries.map((entry) {
                final i = entry.key;
                final utxo = entry.value;
                final key = '${utxo['txid']}:${utxo['vout']}';
                final isSelected = provider.selectedUtxoKeys.contains(key);
                final txid = utxo['txid'] as String;
                final txidShort = '${txid.substring(0, 8)}…${txid.substring(txid.length - 6)}:${utxo['vout']}';

                return InkWell(
                  onTap: () {
                    provider.toggleUtxo(key);
                    _syncAmountToSelection(provider);
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
                    decoration: BoxDecoration(
                      color: isSelected
                          ? S256Colors.primary.withValues(alpha: 0.07)
                          : (i.isOdd ? S256Colors.text.withValues(alpha: 0.02) : Colors.transparent),
                      border: Border(
                        bottom: BorderSide(color: S256Colors.text.withValues(alpha: 0.05)),
                      ),
                    ),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 32,
                          child: Text('${i + 1}',
                              style: const TextStyle(fontSize: 12, color: S256Colors.textLight)),
                        ),
                        Expanded(
                          flex: 3,
                          child: Text(
                            txidShort,
                            style: const TextStyle(fontSize: 12, fontFamily: S256Theme.mono),
                          ),
                        ),
                        Expanded(
                          flex: 2,
                          child: Text(
                            (utxo['amount'] as num).toStringAsFixed(8),
                            style: const TextStyle(fontSize: 12),
                            textAlign: TextAlign.right,
                          ),
                        ),
                        SizedBox(
                          width: 52,
                          child: Text(
                            _formatCompactConfirmationCount(
                              (utxo['confirmations'] as num?)?.toInt() ?? 0,
                            ),
                            style: const TextStyle(fontSize: 12, color: S256Colors.textLight),
                            textAlign: TextAlign.center,
                          ),
                        ),
                        SizedBox(
                          width: 36,
                          child: Checkbox(
                            value: isSelected,
                            onChanged: (_) {
                              provider.toggleUtxo(key);
                              _syncAmountToSelection(provider);
                            },
                            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildFeeEstimate(
    WalletProvider provider,
    ({double fee, bool hasExactCoinControlFee, ({double fee, int? inputCount, bool amountAware}) simpleEstimate})
        feeSnapshot,
  ) {
    final hasExactCoinControlFee = feeSnapshot.hasExactCoinControlFee;
    final simpleEstimate = feeSnapshot.simpleEstimate;
    final fee = feeSnapshot.fee;
    final detailsLabel = hasExactCoinControlFee
      ? 'Size-aware estimate for ${provider.selectedUtxoCount} selected input(s)'
      : _advancedSend
        ? 'Typical fee fallback until inputs are selected'
        : simpleEstimate.amountAware
          ? 'Amount-aware estimate using ~${simpleEstimate.inputCount ?? 1} input(s)'
          : 'Simple mode estimate using ~${simpleEstimate.inputCount ?? 2} input(s)';
    final detailsColor = hasExactCoinControlFee
      ? S256Colors.success
      : _advancedSend
        ? S256Colors.accent
        : simpleEstimate.amountAware
          ? S256Colors.textLight
          : S256Colors.textLight;

    if (fee <= 0) return const SizedBox.shrink();

    final sourceText = _feeSourceLabel(provider);
    final sourceColor = _feeSourceColor(provider);
    final rateColor = sourceColor.withValues(alpha: 0.85);
    final rateText =
      '${provider.feeRate.toStringAsFixed(8)} S256/kvB (${_formatSatVb(provider.feeRate)} sat/vB)';
    final enteredAmount = double.tryParse(_amountController.text.trim());
    final displayNetAfterFee = (hasExactCoinControlFee && enteredAmount != null && enteredAmount > 0)
      ? _effectiveSendAmount(
        provider: provider,
        feeSnapshot: feeSnapshot,
        enteredAmount: enteredAmount,
        )
      : provider.estimatedNetSend;
    final netRowLabel = _subtractFeeFromAmount ? 'Recipient After Fee' : 'Max Send After Fee';
    final netAfterFeeText = displayNetAfterFee > 0 ? '${displayNetAfterFee.toStringAsFixed(8)} S256' : '-';

    if (provider.isFetchingFeeRate) {
      return const Padding(
        padding: EdgeInsets.only(top: 6, left: 4),
        child: Text(
          'Fetching fee estimate...',
          style: TextStyle(fontSize: 12, color: S256Colors.textLight),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: S256Colors.text.withValues(alpha: 0.05),
        borderRadius: S256Theme.borderRadius,
        border: Border.all(color: S256Colors.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Estimated Network Fee',
            style: TextStyle(color: S256Colors.textLight, fontSize: 11),
          ),
          const SizedBox(height: 2),
          Text(
            '${fee.toStringAsFixed(8)} S256',
            style: const TextStyle(
              color: S256Colors.text,
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          const Divider(height: 1, color: S256Colors.line),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text(
                'Fee Source',
                style: TextStyle(color: S256Colors.textLight, fontSize: 12),
              ),
              Text(
                sourceText,
                style: TextStyle(
                  color: sourceColor,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text(
                'Fee Rate',
                style: TextStyle(color: S256Colors.textLight, fontSize: 12),
              ),
              Expanded(
                child: Text(
                  rateText,
                  textAlign: TextAlign.right,
                  style: TextStyle(color: rateColor, fontSize: 12),
                ),
              ),
            ],
          ),
          if (hasExactCoinControlFee) ...[
            const SizedBox(height: 4),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  netRowLabel,
                  style: TextStyle(color: S256Colors.textLight, fontSize: 12),
                ),
                Text(
                  netAfterFeeText,
                  style: const TextStyle(color: S256Colors.success, fontSize: 12),
                ),
              ],
            ),
          ],
          const SizedBox(height: 8),
          const Divider(height: 1, color: S256Colors.line),
          const SizedBox(height: 8),
          Text(
            detailsLabel,
            style: TextStyle(color: detailsColor, fontSize: 11),
          ),
        ],
      ),
    );
  }

  Widget _buildSendPreview(
    WalletProvider provider,
    ({double fee, bool hasExactCoinControlFee, ({double fee, int? inputCount, bool amountAware}) simpleEstimate})
        feeSnapshot,
  ) {
    final enteredAmount = double.tryParse(_amountController.text.trim()) ?? 0.0;
    if (enteredAmount <= 0) return const SizedBox.shrink();

    final hasSelectedInputs = feeSnapshot.hasExactCoinControlFee;
    final fee = feeSnapshot.fee;
    final sendAmount = _effectiveSendAmount(
      provider: provider,
      feeSnapshot: feeSnapshot,
      enteredAmount: enteredAmount,
    );
    final totalSpend = _estimatedTotalSpendAmount(
      provider: provider,
      feeSnapshot: feeSnapshot,
      enteredAmount: enteredAmount,
    );
    if (sendAmount <= 0) return const SizedBox.shrink();

    final selectedInputsSats =
        hasSelectedInputs ? _s256ToSats(provider.selectedUtxoTotal) : 0;
    final autoSpendableSats = _s256ToSats(provider.wallet?.balance ?? 0.0);
    final sendAmountSats = _s256ToSats(sendAmount);
    final totalSpendSats = _s256ToSats(totalSpend);
    final expectedChangeSats = hasSelectedInputs
        ? (selectedInputsSats - totalSpendSats)
        : (autoSpendableSats - totalSpendSats);

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: S256Colors.text.withValues(alpha: 0.05),
        borderRadius: S256Theme.borderRadius,
        border: Border.all(color: S256Colors.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Transaction Preview',
            style: TextStyle(color: S256Colors.text, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('Selected Inputs',
                  style: TextStyle(color: S256Colors.textLight, fontSize: 12)),
              Text(
                hasSelectedInputs
                    ? '${_satsToS256(selectedInputsSats).toStringAsFixed(8)} S256'
                    : 'Auto',
                style: const TextStyle(color: S256Colors.text, fontSize: 12),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('Recipient Amount',
                  style: TextStyle(color: S256Colors.textLight, fontSize: 12)),
              Text(
                '${_satsToS256(sendAmountSats).toStringAsFixed(8)} S256',
                style: const TextStyle(color: S256Colors.text, fontSize: 12),
              ),
            ],
          ),
          if (_subtractFeeFromAmount) ...[
            const SizedBox(height: 4),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text('Entered Total (includes fee)',
                    style: TextStyle(color: S256Colors.textLight, fontSize: 12)),
                Text(
                  '${enteredAmount.toStringAsFixed(8)} S256',
                  style: const TextStyle(color: S256Colors.text, fontSize: 12),
                ),
              ],
            ),
          ],
          const SizedBox(height: 4),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('Estimated Fee',
                  style: TextStyle(color: S256Colors.textLight, fontSize: 12)),
              Text(
                '${fee.toStringAsFixed(8)} S256',
                style: const TextStyle(color: S256Colors.text, fontSize: 12),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('Total Spend (est.)',
                  style: TextStyle(color: S256Colors.textLight, fontSize: 12)),
              Text(
                '${_satsToS256(totalSpendSats).toStringAsFixed(8)} S256',
                style: const TextStyle(color: S256Colors.text, fontSize: 12),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('Fee Source',
                  style: TextStyle(color: S256Colors.textLight, fontSize: 12)),
              Text(
                _feeSourceLabel(provider),
                style: TextStyle(color: _feeSourceColor(provider), fontSize: 12),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('Fee Rate',
                  style: TextStyle(color: S256Colors.textLight, fontSize: 12)),
              Text(
                '${provider.feeRate.toStringAsFixed(8)} S256/kvB (${_formatSatVb(provider.feeRate)} sat/vB)',
                style: const TextStyle(color: S256Colors.text, fontSize: 12),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('Expected Change',
                  style: TextStyle(color: S256Colors.textLight, fontSize: 12)),
              Text(
                '${_satsToS256(expectedChangeSats > 0 ? expectedChangeSats : 0).toStringAsFixed(8)} S256',
                style: const TextStyle(color: S256Colors.text, fontSize: 12),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSubtractFeeTicker(
    WalletProvider provider,
    ({double fee, bool hasExactCoinControlFee, ({double fee, int? inputCount, bool amountAware}) simpleEstimate})
        feeSnapshot,
  ) {
    final enteredAmount = double.tryParse(_amountController.text.trim()) ?? 0.0;
    final effectiveAmount = enteredAmount > 0
        ? _effectiveSendAmount(
            provider: provider,
            feeSnapshot: feeSnapshot,
            enteredAmount: enteredAmount,
          )
        : 0.0;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: S256Colors.text.withValues(alpha: 0.04),
        borderRadius: S256Theme.borderRadius,
        border: Border.all(color: S256Colors.line),
      ),
      child: Row(
        children: [
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Subtract Fee From Amount',
                  style: TextStyle(color: S256Colors.text, fontSize: 12, fontWeight: FontWeight.w600),
                ),
                SizedBox(height: 2),
                Text(
                  'ON: entered amount is total spend cap. OFF: recipient gets full entered amount.',
                  style: TextStyle(color: S256Colors.textLight, fontSize: 11),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Switch(
            value: _subtractFeeFromAmount,
            onChanged: (value) => setState(() => _subtractFeeFromAmount = value),
          ),
          if (_subtractFeeFromAmount && enteredAmount > 0) ...[
            const SizedBox(width: 8),
            Text(
              'Net ${effectiveAmount > 0 ? effectiveAmount.toStringAsFixed(8) : '-'}',
              style: TextStyle(
                color: effectiveAmount > 0 ? S256Colors.success : S256Colors.danger,
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ],
      ),
    );
  }

  void _copyToClipboard(String text, String confirmation) {
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(confirmation), duration: const Duration(seconds: 2)),
    );
  }

  Widget _buildReceiveTab(String address) {
    final amountText = _requestAmountController.text.trim();
    final amountSats = amountText.isEmpty ? null : PaymentRequest.parseAmount(amountText);
    final amountInvalid = amountText.isNotEmpty && amountSats == null;
    final note = _requestNoteController.text.trim();
    // Same QR content as the Android wallet: the plain address, or a
    // sha256coin: URI when an amount or note is requested.
    final request = PaymentRequest(
      address: address,
      amountSats: amountSats,
      message: note.isEmpty ? null : note,
    );
    final isRequest = !request.isPlainAddress && !amountInvalid;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 600),
          child: Column(
            children: [
              const HudLabel('Receive S256'),
              const SizedBox(height: 24),
              Container(
                padding: const EdgeInsets.all(24),
                decoration: BoxDecoration(
                  // Pure white behind the QR code so every scanner reads it.
                  color: Colors.white,
                  borderRadius: S256Theme.borderRadius,
                ),
                child: QrCodeView(
                  data: isRequest ? request.toUri() : address,
                  size: 260,
                ),
              ),
              const SizedBox(height: 12),
              Text(
                isRequest
                    ? 'Payment request for ${amountSats == null ? 'any amount' : '${PaymentRequest.formatAmount(amountSats)} S256'}'
                    : 'Scan to pay this address',
                style: const TextStyle(color: S256Colors.textLight),
              ),
              const SizedBox(height: 28),
              const Text('Your Address', style: TextStyle(color: S256Colors.textLight)),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                decoration: BoxDecoration(
                  color: S256Colors.darkBg.withValues(alpha: 0.2),
                  borderRadius: S256Theme.borderRadius,
                  border: Border.all(color: S256Colors.line),
                ),
                child: SelectableText(
                  address,
                  style: const TextStyle(fontFamily: S256Theme.mono, fontSize: 16),
                ),
              ),
              const SizedBox(height: 12),
              TextButton.icon(
                onPressed: () => _copyToClipboard(address, 'Address copied to clipboard'),
                icon: const Icon(Icons.copy_rounded),
                label: const Text('Copy Address'),
              ),
              const AddressNote(),
              const SizedBox(height: 24),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text('Request a payment',
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 4),
                      const Text(
                        'Add an amount and a note, then share the QR code, the link or the text.',
                        style: TextStyle(color: S256Colors.textLight, fontSize: 13),
                      ),
                      const SizedBox(height: 16),
                      TextField(
                        controller: _requestAmountController,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        inputFormatters: [
                          TextInputFormatter.withFunction((oldValue, newValue) {
                            final text = newValue.text;
                            if (text.isEmpty) return newValue;
                            return RegExp(r'^\d*\.?\d{0,8}$').hasMatch(text) ? newValue : oldValue;
                          }),
                        ],
                        onChanged: (_) => setState(() {}),
                        decoration: InputDecoration(
                          labelText: 'Amount (S256)',
                          hintText: 'Optional',
                          errorText: amountInvalid ? 'Enter an amount above 0' : null,
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _requestNoteController,
                        maxLength: PaymentRequest.maxMessageLength,
                        onChanged: (_) => setState(() {}),
                        decoration: const InputDecoration(
                          labelText: 'Note for the payer',
                          hintText: 'Optional, e.g. Invoice 42',
                          counterText: '',
                        ),
                      ),
                      const SizedBox(height: 16),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        alignment: WrapAlignment.end,
                        children: [
                          if (isRequest)
                            TextButton.icon(
                              onPressed: () => setState(() {
                                _requestAmountController.clear();
                                _requestNoteController.clear();
                              }),
                              icon: const Icon(Icons.close_rounded, size: 18),
                              label: const Text('Clear'),
                            ),
                          OutlinedButton.icon(
                            onPressed: isRequest
                                ? () => _copyToClipboard(request.toShareText(), 'Payment request text copied')
                                : null,
                            icon: const Icon(Icons.notes_rounded, size: 18),
                            label: const Text('Copy as Text'),
                          ),
                          ElevatedButton.icon(
                            onPressed: isRequest
                                ? () => _copyToClipboard(request.webLink(), 'Payment link copied')
                                : null,
                            icon: const Icon(Icons.link_rounded, size: 18),
                            label: const Text('Copy Payment Link'),
                          ),
                        ],
                      ),
                      if (isRequest) ...[
                        const SizedBox(height: 12),
                        const Text(
                          'The link opens the S256 web wallet with this request filled in. '
                          'The note is only shown to the payer; it is not stored on the blockchain.',
                          style: TextStyle(color: S256Colors.textLight, fontSize: 12),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSettingsTab(WalletProvider provider) {
    // Centred and no wider than 760px, like the other tabs.
    return LayoutBuilder(builder: (context, constraints) => ListView(
      padding: EdgeInsets.symmetric(
        vertical: 24,
        horizontal: constraints.maxWidth > 808 ? (constraints.maxWidth - 760) / 2 : 24,
      ),
      children: [
        const HudLabel('Preferences'),
        const SizedBox(height: 16),
        ListTile(
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const NetworkInfoScreen()),
          ),
          title: const Text('Network'),
          subtitle: const Text('Mainnet (https://sha256coin.eu/)'),
          trailing: const Icon(Icons.chevron_right_rounded),
        ),
        const Divider(),
        ListTile(
          onTap: () => showRpcEndpointDialog(context),
          title: const Text('Server connection'),
          subtitle: provider.usingCustomEndpoint
              ? Text(
                  'Custom server: ${provider.rpcHostLabel}',
                  style: const TextStyle(color: S256Colors.primary),
                )
              : const Text('Default server'),
          trailing: const Icon(Icons.chevron_right_rounded),
        ),
        const Divider(),
        ListTile(
          title: const Text('Wallet Type'),
          subtitle: Text(provider.wallet!.type == WalletType.seed ? 'Seed Phrase' : 'WIF Private Key'),
        ),
        const Divider(),
        SwitchListTile(
          value: provider.rememberSessionEnabled,
          onChanged: (value) async {
            if (value) {
              await showRememberPasswordDialog(context);
            } else {
              provider.disableRemember();
            }
          },
          title: const Text('Remember Wallet On This Device'),
          subtitle: Text(
            provider.rememberSessionEnabled
                ? 'On: kept in this browser, locked with your password. Logging out deletes it.'
                : provider.rememberFailed
                    ? 'Off: this browser could not store the new wallet. An older copy may still open your old wallet.'
                : provider.otherRememberedCopy != null
                    ? 'Off for this wallet. This browser still keeps a remembered wallet from before.'
                : 'Off: you enter your seed phrase or private key again after a reload or when you come back.',
          ),
          secondary: const Icon(Icons.lock_outline_rounded),
        ),
        ListTile(
          onTap: () => _showSessionSecurityInfo(context),
          title: const Text('Remembered Wallet: How It Is Protected'),
          subtitle: const Text('Read this before turning it on.'),
          trailing: const Icon(Icons.info_outline_rounded),
        ),
        const Divider(),
        ListTile(
          onTap: () => _showBackupDialog(context, provider),
          title: const Text('Backup Wallet'),
          subtitle: Text(provider.wallet!.type == WalletType.seed
              ? 'View your seed phrase and private key'
              : 'View your private key, the only backup of this wallet'),
          trailing: const Icon(Icons.security_rounded),
        ),
        const Divider(),
        if (provider.ownAddresses != null) ...[
          ListTile(
            onTap: () => openMyAddresses(context),
            leading: const Icon(Icons.list_alt_rounded, color: S256Colors.primary),
            title: const Text('My Addresses'),
            subtitle: const Text('Old and new addresses with their balances'),
            trailing: const Icon(Icons.chevron_right_rounded),
          ),
          const Divider(),
        ],
        ListTile(
          onTap: () => openHelp(context),
          leading: const Icon(Icons.help_outline_rounded, color: S256Colors.primary),
          title: const Text('Help'),
          subtitle: const Text('Addresses, backup and payments'),
          trailing: const Icon(Icons.chevron_right_rounded),
        ),
        const Divider(),
        ListTile(
          onTap: () => launchUrl(Uri.parse('https://sha256coin.eu/')),
          leading: const Icon(Icons.language_rounded, color: S256Colors.primary),
          title: const Text('Official Website'),
          subtitle: const Text('sha256coin.eu'),
          trailing: const Icon(Icons.open_in_new_rounded, size: 14, color: S256Colors.lineStrong),
        ),
        const Divider(),
        ListTile(
          onTap: () => launchUrl(Uri.parse('https://explorer.sha256coin.eu/')),
          leading: const Icon(Icons.search_rounded, color: S256Colors.primary),
          title: const Text('Block Explorer'),
          subtitle: const Text('Check transactions and blocks'),
          trailing: const Icon(Icons.open_in_new_rounded, size: 14, color: S256Colors.lineStrong),
        ),
        const Divider(),
        const SizedBox(height: 40),
        ElevatedButton(
          onPressed: provider.logout,
          style: ElevatedButton.styleFrom(backgroundColor: S256Colors.danger.withValues(alpha: 0.1), foregroundColor: S256Colors.danger),
          child: const Text('Logout & Clear Session'),
        ),
        const SizedBox(height: 10),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 16),
          child: Text(
            'S256 WEB WALLET ${Config.appVersion} · POWERED BY SHA256 COIN CORE',
            style: TextStyle(color: S256Colors.textLight, fontSize: 11, fontFamily: S256Theme.mono, letterSpacing: 1.2),
            textAlign: TextAlign.center,
          ),
        ),
      ],
    ));
  }

  void _showBackupDialog(BuildContext context, WalletProvider provider) {
    final wallet = provider.wallet!;
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Wallet Backup'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('CRITICAL: Never share these with anyone!', style: TextStyle(color: S256Colors.danger, fontWeight: FontWeight.bold)),
            const SizedBox(height: 20),
            if (wallet.type == WalletType.seed) ...[
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('Seed Phrase:', style: TextStyle(fontWeight: FontWeight.bold)),
                  IconButton(
                    icon: const Icon(Icons.copy_rounded, size: 18),
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: wallet.mnemonic!));
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Seed phrase copied')));
                    },
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: S256Colors.darkBg, borderRadius: S256Theme.borderRadius),
                child: SelectableText(wallet.mnemonic ?? 'N/A', style: const TextStyle(fontFamily: S256Theme.mono)),
              ),
              const SizedBox(height: 12),
              const Text(
                'The Seed Phrase above recovers your entire wallet, including all future addresses.',
                style: TextStyle(color: S256Colors.textLight, fontSize: 12, fontStyle: FontStyle.italic),
              ),
              const SizedBox(height: 20),
            ],
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text('Private Key (WIF):', style: TextStyle(fontWeight: FontWeight.bold)),
                IconButton(
                  icon: const Icon(Icons.copy_rounded, size: 18),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: wallet.privateKey));
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Private key copied')));
                  },
                ),
              ],
            ),
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: S256Colors.darkBg, borderRadius: S256Theme.borderRadius),
              child: SelectableText(wallet.privateKey, style: const TextStyle(fontFamily: S256Theme.mono)),
            ),
            if (wallet.type == WalletType.seed)
              const WifWarning()
            else ...[
              const SizedBox(height: 12),
              Text(
                privateKeyBackupNote(hasSeedPhrase: false),
                style: const TextStyle(color: S256Colors.textLight, fontSize: 12, fontStyle: FontStyle.italic),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
        ],
      ),
    );
  }

  void _showSessionSecurityInfo(BuildContext context) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remembered Wallet Security'),
        content: const SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('What it does:'),
              SizedBox(height: 6),
              Text('• Keeps your seed phrase or private key in this browser, locked with a password you choose.'),
              Text('• After a reload or when you come back, the password opens the wallet.'),
              Text('• The key that opens it is made from your password on this device. It is not in the web wallet and is never sent anywhere.'),
              Text('• It is deleted when you log out, after 5 wrong passwords, or 7 days after you last opened it. A copy that can\'t be read stays until you delete it.'),
              SizedBox(height: 12),
              Text('What it does not protect against:'),
              SizedBox(height: 6),
              Text('• Malware or a malicious browser extension on this device, especially while the wallet is open.'),
              Text('• A weak password: someone who copies the browser data can try passwords on their own computer. Use a long one you use nowhere else.'),
              Text('• Shared or public computers: do not turn it on there.'),
              SizedBox(height: 12),
              Text(
                'Keep your seed phrase or private key written down: the password cannot be recovered. '
                'For larger amounts, leave this off.',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }
}
