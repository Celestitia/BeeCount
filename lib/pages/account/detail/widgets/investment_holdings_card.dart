import 'dart:async';

import 'package:beecount_ui/beecount_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

import '../../../../data/db.dart' as db;
import '../../../../providers.dart';
import '../../../../services/investment/investment_portfolio_service.dart';
import '../../../../services/investment/market_quote_service.dart';
import '../../../../utils/currencies.dart';
import '../../../../utils/format_money.dart';

/// 投资理财账户详情页中的「持仓与自动估值」卡片。
class InvestmentHoldingsCard extends ConsumerStatefulWidget {
  const InvestmentHoldingsCard({
    super.key,
    required this.account,
    required this.hidden,
    required this.onValuationUpdated,
    this.portfolioService,
  });

  final db.Account account;
  final bool hidden;
  final VoidCallback onValuationUpdated;
  final InvestmentPortfolioService? portfolioService;

  @override
  ConsumerState<InvestmentHoldingsCard> createState() =>
      _InvestmentHoldingsCardState();
}

class _InvestmentHoldingsCardState
    extends ConsumerState<InvestmentHoldingsCard> {
  static const _uuid = Uuid();

  late final InvestmentPortfolioService _service;
  InvestmentAccountPortfolio? _portfolio;
  List<MarketQuote> _indices = const [];
  bool _loading = true;
  bool _loadingIndices = false;
  bool _syncing = false;

  @override
  void initState() {
    super.initState();
    _service = widget.portfolioService ?? InvestmentPortfolioService();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant InvestmentHoldingsCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.account.id != widget.account.id) {
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final portfolio = await _service.loadPortfolio(widget.account.id);
    if (!mounted) return;
    setState(() {
      _portfolio = portfolio;
      _loading = false;
    });
    final market = portfolio.resolveBoundMarket(widget.account.currency);
    unawaited(_loadIndices(market));
  }

  Future<void> _loadIndices(InvestmentMarket market) async {
    if (!mounted) return;
    setState(() => _loadingIndices = true);
    try {
      final quotes = await _service.quoteService.fetchMarketIndices(market);
      if (!mounted) return;
      final currentMarket =
          (_portfolio ?? InvestmentAccountPortfolio(accountId: widget.account.id))
              .resolveBoundMarket(widget.account.currency);
      if (currentMarket != market) return;
      setState(() {
        _indices = quotes;
        _loadingIndices = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingIndices = false);
    }
  }

  String _formatAccountMoney(double value) {
    if (widget.hidden) return '••••';
    return '${getDistinctCurrencySymbol(widget.account.currency)}${formatMoneyCompact(value, trimZeros: false)}';
  }

  String _formatCurrencyMoney(double value, String currency) {
    if (widget.hidden) return '••••';
    return '${getDistinctCurrencySymbol(currency)}${formatMoneyCompact(value, trimZeros: false)}';
  }

  String _formatSignedMoney(double value, String currency) {
    if (widget.hidden) return '••••';
    final sign = value > 0 ? '+' : (value < 0 ? '-' : '');
    return '$sign${getDistinctCurrencySymbol(currency)}${formatMoneyCompact(value.abs(), trimZeros: false)}';
  }

  String _formatShares(double shares) {
    if (shares == shares.roundToDouble()) {
      return NumberFormat('#,##0').format(shares.round());
    }
    final text = shares.toStringAsFixed(4);
    return text.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
  }

  Color _pnlColor(double value, ColorScheme scheme) {
    if (value > 0) return const Color(0xFFD93025);
    if (value < 0) return const Color(0xFF188038);
    return scheme.onSurfaceVariant;
  }

  Future<void> _syncNow({bool silentToast = false}) async {
    if (_syncing) return;
    setState(() => _syncing = true);
    try {
      final baseCurrency = ref.read(baseCurrencyProvider);
      final effectiveRates = ref.read(effectiveRatesProvider).valueOrNull;
      final repo = ref.read(repositoryProvider);
      final currentPortfolio = _portfolio ??
          InvestmentAccountPortfolio(accountId: widget.account.id);
      final boundMarket =
          currentPortfolio.resolveBoundMarket(widget.account.currency);

      // 同步拉取绑定市场指数 + 账户持仓行情
      unawaited(_loadIndices(boundMarket));

      final result = await _service.syncAccount(
        account: widget.account,
        updateValuation: (id, value) => repo.updateAccountValuation(id, value),
        baseCurrency: baseCurrency,
        effectiveRates: effectiveRates,
        force: true,
      );
      if (!mounted) return;
      setState(() => _portfolio = result.portfolio);
      if (result.portfolio.hasConfiguredData) {
        widget.onValuationUpdated();
      }
      if (!silentToast) {
        if (result.portfolio.holdings.isEmpty) {
          showBeeToast(
            context,
            '已刷新 ${boundMarket.label} 大盘指数',
            tone: BeeTone.success,
          );
        } else if (result.summary.missingFxCurrencies.isNotEmpty) {
          showBeeToast(
            context,
            '估值已更新（缺少 ${result.summary.missingFxCurrencies.join('/')} 汇率，请在汇率设置中刷新）',
            tone: BeeTone.warning,
          );
        } else {
          showBeeToast(
            context,
            '已刷新 ${result.fetchedCount} 只行情并同步账户估值',
            tone: BeeTone.success,
          );
        }
      }
    } catch (e) {
      if (mounted && !silentToast) {
        showBeeToast(context, '行情刷新失败：$e', tone: BeeTone.error);
      }
    } finally {
      if (mounted) {
        setState(() => _syncing = false);
      }
    }
  }

  Future<void> _recalcAndWriteValuation(
    InvestmentAccountPortfolio portfolio,
  ) async {
    if (!portfolio.hasConfiguredData) return;
    final baseCurrency = ref.read(baseCurrencyProvider);
    final effectiveRates = ref.read(effectiveRatesProvider).valueOrNull;
    final summary = InvestmentPortfolioService.computeSummary(
      portfolio: portfolio,
      accountCurrency: widget.account.currency,
      baseCurrency: baseCurrency,
      effectiveRates: effectiveRates,
    );
    await ref
        .read(repositoryProvider)
        .updateAccountValuation(widget.account.id, summary.totalValuation);
    widget.onValuationUpdated();
  }

  Future<void> _selectBoundMarket() async {
    final current = (_portfolio ??
            InvestmentAccountPortfolio(accountId: widget.account.id))
        .resolveBoundMarket(widget.account.currency);

    String indicesDesc(InvestmentMarket m) => MarketQuoteService.indicesForMarket(m)
        .map((e) => e.label)
        .join(' · ');

    final chosen = await showBeeSheet<InvestmentMarket>(
      context,
      title: '绑定账户对应市场',
      child: Builder(
        builder: (sheetCtx) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '卡片顶部将按所选市场展示对应大盘指数，添加持仓时也会优先匹配该市场。',
              style: Theme.of(sheetCtx).textTheme.bodySmall?.copyWith(
                    color: Theme.of(sheetCtx).colorScheme.onSurfaceVariant,
                  ),
            ),
            const SizedBox(height: 12),
            for (final market in InvestmentMarket.values)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Material(
                  color: market == current
                      ? Theme.of(sheetCtx)
                          .colorScheme
                          .primaryContainer
                          .withValues(alpha: 0.55)
                      : Theme.of(sheetCtx)
                          .colorScheme
                          .surfaceContainerHighest
                          .withValues(alpha: 0.4),
                  borderRadius: BorderRadius.circular(14),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => Navigator.pop(sheetCtx, market),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                      child: Row(
                        children: [
                          _MarketTag(market: market),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '${market.label}市场（${market.currency}）',
                                  style: Theme.of(sheetCtx)
                                      .textTheme
                                      .bodyMedium
                                      ?.copyWith(fontWeight: FontWeight.w600),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  indicesDesc(market),
                                  style: Theme.of(sheetCtx)
                                      .textTheme
                                      .bodySmall
                                      ?.copyWith(
                                        color: Theme.of(sheetCtx)
                                            .colorScheme
                                            .onSurfaceVariant,
                                      ),
                                ),
                              ],
                            ),
                          ),
                          if (market == current)
                            Icon(
                              Icons.check_circle_rounded,
                              size: 20,
                              color: Theme.of(sheetCtx).colorScheme.primary,
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );

    if (chosen == null || chosen == current || !mounted) return;
    final updated = await _service.setBoundMarket(widget.account.id, chosen);
    if (!mounted) return;
    setState(() {
      _portfolio = updated;
      _indices = const [];
    });
    unawaited(_loadIndices(chosen));
    showBeeToast(context, '已绑定到${chosen.label}市场', tone: BeeTone.success);
  }

  Future<void> _editCashDialog() async {
    final current = _portfolio ??
        InvestmentAccountPortfolio(accountId: widget.account.id);
    final controller = TextEditingController(
      text: current.cashBalance == 0
          ? ''
          : current.cashBalance.toStringAsFixed(2),
    );
    final confirmed = await showBeeSheet<double>(
      context,
      title: '可用现金（${widget.account.currency}）',
      child: Builder(
        builder: (sheetCtx) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '账户总估值 = 持仓市值 + 可用现金。填入券商账户内未买入的闲置资金即可。',
              style: Theme.of(sheetCtx).textTheme.bodySmall?.copyWith(
                    color: Theme.of(sheetCtx).colorScheme.onSurfaceVariant,
                  ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              autofocus: true,
              decoration: InputDecoration(
                labelText: '可用现金',
                prefixText:
                    '${getDistinctCurrencySymbol(widget.account.currency)} ',
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 16),
            BeeButton(
              label: '保存并更新估值',
              onPressed: () {
                final raw = controller.text.trim();
                final parsed = raw.isEmpty ? 0.0 : double.tryParse(raw);
                if (parsed == null || parsed < 0) {
                  showBeeToast(sheetCtx, '请输入有效的非负金额',
                      tone: BeeTone.warning);
                  return;
                }
                Navigator.pop(sheetCtx, parsed);
              },
            ),
          ],
        ),
      ),
    );
    controller.dispose();
    if (confirmed == null || !mounted) return;
    final updated =
        await _service.updateCashBalance(widget.account.id, confirmed);
    if (!mounted) return;
    setState(() => _portfolio = updated);
    await _recalcAndWriteValuation(updated);
    if (mounted) {
      showBeeToast(context, '可用现金已更新', tone: BeeTone.success);
    }
  }

  Future<void> _openHoldingEditor({InvestmentHolding? existing}) async {
    final isEdit = existing != null;
    final currentPortfolio = _portfolio ??
        InvestmentAccountPortfolio(accountId: widget.account.id);
    final boundMarket =
        currentPortfolio.resolveBoundMarket(widget.account.currency);

    final symbolCtrl = TextEditingController(text: existing?.symbol ?? '');
    final sharesCtrl = TextEditingController(
      text: existing != null
          ? _formatShares(existing.shares).replaceAll(',', '')
          : '',
    );
    final costCtrl = TextEditingController(
      text: existing?.avgCost != null ? existing!.avgCost!.toString() : '',
    );
    final nameCtrl = TextEditingController(text: existing?.name ?? '');

    InvestmentMarket? selectedMarket = existing?.market;
    bool adjustCash = false;

    final result = await showBeeSheet<Map<String, dynamic>>(
      context,
      title: isEdit ? '编辑持仓 · ${existing.symbol}' : '添加持仓',
      child: StatefulBuilder(
        builder: (sheetCtx, setSheetState) {
          final preview = MarketQuoteService.normalizeSymbol(
            symbolCtrl.text,
            preferredMarket: selectedMarket ?? boundMarket,
          );
          return SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!isEdit) ...[
                  Wrap(
                    spacing: 8,
                    children: [
                      ChoiceChip(
                        label: Text('自动识别（优先${boundMarket.label}）'),
                        selected: selectedMarket == null,
                        onSelected: (_) =>
                            setSheetState(() => selectedMarket = null),
                      ),
                      for (final m in InvestmentMarket.values)
                        ChoiceChip(
                          label: Text(m.label),
                          selected: selectedMarket == m,
                          onSelected: (_) =>
                              setSheetState(() => selectedMarket = m),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: symbolCtrl,
                    textCapitalization: TextCapitalization.characters,
                    autofocus: true,
                    onChanged: (_) => setSheetState(() {}),
                    decoration: const InputDecoration(
                      labelText: '证券代码',
                      hintText: 'A股 510300 · 港股 00700 · 美股 QQQ',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  if (symbolCtrl.text.trim().isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      preview != null
                          ? '识别为：${preview.market.label} · ${preview.displaySymbol}（${preview.market.currency}）'
                          : '代码格式无法识别，请检查后重试',
                      style: Theme.of(sheetCtx).textTheme.bodySmall?.copyWith(
                            color: preview != null
                                ? Theme.of(sheetCtx).colorScheme.primary
                                : Theme.of(sheetCtx).colorScheme.error,
                          ),
                    ),
                  ],
                  const SizedBox(height: 12),
                ],
                TextField(
                  controller: sharesCtrl,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                    labelText: '持有份额（股 / 份）',
                    hintText: '例如 1000 或 2.5',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: costCtrl,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                    labelText: '成本均价（可选，用于计算累计盈亏）',
                    prefixText:
                        '${getDistinctCurrencySymbol((preview?.market ?? existing?.market)?.currency ?? widget.account.currency)} ',
                    border: const OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(
                    labelText: '名称（可选，留空刷新行情自动补全）',
                    border: OutlineInputBorder(),
                  ),
                ),
                if (widget.account.currency.toUpperCase() ==
                    ((preview?.market ?? existing?.market)?.currency ??
                        widget.account.currency)) ...[
                  const SizedBox(height: 8),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      isEdit ? '按份额变动同步调整可用现金' : '从可用现金扣除本次买入金额',
                      style: Theme.of(sheetCtx).textTheme.bodyMedium,
                    ),
                    subtitle: Text(
                      '首次补录已有持仓建议保持关闭',
                      style: Theme.of(sheetCtx).textTheme.bodySmall?.copyWith(
                            color: Theme.of(sheetCtx)
                                .colorScheme
                                .onSurfaceVariant,
                          ),
                    ),
                    value: adjustCash,
                    onChanged: (v) => setSheetState(() => adjustCash = v),
                  ),
                ],
                const SizedBox(height: 14),
                Row(
                  children: [
                    if (isEdit) ...[
                      Expanded(
                        child: BeeButton(
                          label: '删除持仓',
                          kind: BeeButtonKind.secondary,
                          onPressed: () =>
                              Navigator.pop(sheetCtx, {'action': 'delete'}),
                        ),
                      ),
                      const SizedBox(width: 10),
                    ],
                    Expanded(
                      child: BeeButton(
                        label: isEdit ? '保存修改' : '保存并刷新行情',
                        onPressed: () {
                          final norm = isEdit
                              ? MarketQuoteService.normalizeSymbol(
                                  existing.symbol,
                                  preferredMarket: existing.market,
                                )
                              : MarketQuoteService.normalizeSymbol(
                                  symbolCtrl.text,
                                  preferredMarket:
                                      selectedMarket ?? boundMarket,
                                );
                          if (norm == null) {
                            showBeeToast(sheetCtx, '请输入有效的 A股 / 港股 / 美股代码',
                                tone: BeeTone.warning);
                            return;
                          }
                          final shares =
                              double.tryParse(sharesCtrl.text.trim());
                          if (shares == null || shares <= 0) {
                            showBeeToast(sheetCtx, '请输入大于 0 的持有份额',
                                tone: BeeTone.warning);
                            return;
                          }
                          final rawCost = costCtrl.text.trim();
                          final cost =
                              rawCost.isEmpty ? null : double.tryParse(rawCost);
                          if (rawCost.isNotEmpty &&
                              (cost == null || cost <= 0)) {
                            showBeeToast(sheetCtx, '成本均价需为正数或留空',
                                tone: BeeTone.warning);
                            return;
                          }
                          Navigator.pop(sheetCtx, {
                            'action': 'save',
                            'norm': norm,
                            'shares': shares,
                            'cost': cost,
                            'name': nameCtrl.text.trim(),
                            'adjustCash': adjustCash,
                          });
                        },
                      ),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );

    symbolCtrl.dispose();
    sharesCtrl.dispose();
    costCtrl.dispose();
    nameCtrl.dispose();

    if (result == null || !mounted) return;

    if (result['action'] == 'delete' && existing != null) {
      final updated =
          await _service.deleteHolding(widget.account.id, existing.id);
      if (!mounted) return;
      setState(() => _portfolio = updated);
      await _recalcAndWriteValuation(updated);
      if (mounted) {
        showBeeToast(context, '已删除 ${existing.symbol}', tone: BeeTone.success);
      }
      return;
    }

    final norm = result['norm'] as NormalizedSymbol;
    final shares = result['shares'] as double;
    final cost = result['cost'] as double?;
    final customName = result['name'] as String;
    final shouldAdjustCash = result['adjustCash'] as bool;

    var cashDelta = 0.0;
    if (shouldAdjustCash &&
        norm.market.currency == widget.account.currency.toUpperCase()) {
      final refPrice = cost ?? existing?.lastPrice ?? 0.0;
      if (refPrice > 0) {
        final deltaShares =
            existing != null ? (shares - existing.shares) : shares;
        cashDelta = -(deltaShares * refPrice);
      }
    }

    final holding = existing != null
        ? existing.copyWith(
            shares: shares,
            avgCost: cost,
            clearAvgCost: cost == null,
            name: customName.isNotEmpty ? customName : existing.name,
          )
        : InvestmentHolding(
            id: _uuid.v4(),
            symbol: norm.displaySymbol,
            market: norm.market,
            name: customName,
            shares: shares,
            avgCost: cost,
          );

    final updated = await _service.upsertHolding(
      widget.account.id,
      holding,
      cashDelta: cashDelta,
    );
    if (!mounted) return;
    setState(() => _portfolio = updated);
    await _syncNow(silentToast: false);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final cardSurface = BeeCardTheme.of(context).surface;

    if (_loading) {
      return Material(
        color: cardSurface,
        borderRadius: BorderRadius.circular(22),
        child: const Padding(
          padding: EdgeInsets.all(16),
          child: Center(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
        ),
      );
    }

    final portfolio = _portfolio ??
        InvestmentAccountPortfolio(accountId: widget.account.id);
    final boundMarket = portfolio.resolveBoundMarket(widget.account.currency);
    final isEmptyPosition = portfolio.holdings.isEmpty;

    final baseCurrency = ref.watch(baseCurrencyProvider);
    final effectiveRates = ref.watch(effectiveRatesProvider).valueOrNull;
    final summary = InvestmentPortfolioService.computeSummary(
      portfolio: portfolio,
      accountCurrency: widget.account.currency,
      baseCurrency: baseCurrency,
      effectiveRates: effectiveRates,
    );

    final syncText = portfolio.lastSyncedAt != null
        ? '${DateFormat('MM-dd HH:mm').format(portfolio.lastSyncedAt!)} 更新'
        : '点击右侧刷新行情';

    return Material(
      color: cardSurface,
      borderRadius: BorderRadius.circular(22),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 卡片顶部：标题 + 绑定市场切换徽章 + 刷新按钮
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(
                            '持仓与自动估值',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(width: 8),
                          InkWell(
                            key: const ValueKey('investment-market-selector'),
                            borderRadius: BorderRadius.circular(999),
                            onTap: _selectBoundMarket,
                            child: _BoundMarketBadge(market: boundMarket),
                          ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '${boundMarket.label}基准指数 · $syncText',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (_syncing || _loadingIndices)
                  const SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                else
                  BeeIconButton(
                    label: '刷新估值',
                    icon: const BeeLineIcon('RefreshCw'),
                    onPressed: () => _syncNow(),
                  ),
              ],
            ),
            const SizedBox(height: 12),

            // 绑定市场的大盘指数条（有持仓/空仓均展示）
            _MarketIndexStrip(
              market: boundMarket,
              indices: _indices,
              loading: _loadingIndices,
              pnlColorResolver: (v) => _pnlColor(v, scheme),
              onSwitchMarket: _selectBoundMarket,
            ),
            const SizedBox(height: 12),

            if (isEmptyPosition) ...[
              // 空仓专属展示面板
              _EmptyPositionPanel(
                boundMarket: boundMarket,
                cashText: _formatAccountMoney(portfolio.cashBalance),
                hasCash: portfolio.cashBalance > 0,
                onEditCash: _editCashDialog,
              ),
            ] else ...[
              // 有持仓时的估值与盈亏概览
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: _MetricColumn(
                        label: '持仓市值',
                        value: _formatAccountMoney(summary.holdingsMarketValue),
                      ),
                    ),
                    Expanded(
                      child: _MetricColumn(
                        label: '今日盈亏',
                        value: _formatSignedMoney(
                          summary.dailyPnl,
                          widget.account.currency,
                        ),
                        valueColor: _pnlColor(summary.dailyPnl, scheme),
                        subValue:
                            summary.dailyPnlPercent != null && !widget.hidden
                                ? '${summary.dailyPnlPercent! >= 0 ? '+' : ''}${summary.dailyPnlPercent!.toStringAsFixed(2)}%'
                                : null,
                      ),
                    ),
                    if (summary.totalPnl != null)
                      Expanded(
                        child: _MetricColumn(
                          label: '累计盈亏',
                          value: _formatSignedMoney(
                            summary.totalPnl!,
                            widget.account.currency,
                          ),
                          valueColor: _pnlColor(summary.totalPnl!, scheme),
                          subValue:
                              summary.totalPnlPercent != null && !widget.hidden
                                  ? '${summary.totalPnlPercent! >= 0 ? '+' : ''}${summary.totalPnlPercent!.toStringAsFixed(2)}%'
                                  : null,
                        ),
                      ),
                  ],
                ),
              ),
              if (summary.missingFxCurrencies.isNotEmpty) ...[
                const SizedBox(height: 10),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  decoration: BoxDecoration(
                    color: scheme.errorContainer.withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    '缺少 ${summary.missingFxCurrencies.join(' / ')} 到 ${widget.account.currency} 的汇率，对应持仓暂未计入总估值，请先在汇率设置中刷新。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onErrorContainer,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 10),
              // 可用现金行
              InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: _editCashDialog,
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
                  child: Row(
                    children: [
                      Icon(
                        Icons.account_balance_wallet_outlined,
                        size: 18,
                        color: scheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 8),
                      Text('可用现金', style: theme.textTheme.bodyMedium),
                      const Spacer(),
                      Text(
                        _formatAccountMoney(portfolio.cashBalance),
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(
                        Icons.chevron_right,
                        size: 18,
                        color: scheme.onSurfaceVariant,
                      ),
                    ],
                  ),
                ),
              ),
              const Divider(height: 12),
              // 持仓列表
              ...portfolio.holdings.map((h) {
                final priceText = h.lastPrice != null
                    ? MarketQuoteService.formatPrice(
                        h.lastPrice!,
                        h.market,
                        h.symbol,
                      )
                    : (h.avgCost != null
                        ? '${MarketQuoteService.formatPrice(h.avgCost!, h.market, h.symbol)}（成本）'
                        : '待刷新');
                final dailyPnl = h.nativeDailyPnl;
                final totalPnl = h.nativeTotalPnl;
                return InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => _openHoldingEditor(existing: h),
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(vertical: 9, horizontal: 4),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  _MarketTag(market: h.market),
                                  const SizedBox(width: 6),
                                  Flexible(
                                    child: Text(
                                      h.name.isNotEmpty
                                          ? '${h.name} (${h.symbol})'
                                          : h.symbol,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style:
                                          theme.textTheme.bodyMedium?.copyWith(
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 3),
                              Text(
                                '${_formatShares(h.shares)} 股 × $priceText',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text(
                              _formatCurrencyMoney(
                                h.nativeMarketValue,
                                h.market.currency,
                              ),
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              totalPnl != null
                                  ? '今 ${_formatSignedMoney(dailyPnl, h.market.currency)} · 累 ${_formatSignedMoney(totalPnl, h.market.currency)}'
                                  : '今日 ${_formatSignedMoney(dailyPnl, h.market.currency)}',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: _pnlColor(dailyPnl, scheme),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                );
              }),
            ],

            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: BeeButton(
                    label: isEmptyPosition ? '建仓 / 添加持仓' : '添加持仓',
                    kind: BeeButtonKind.secondary,
                    icon: const BeeLineIcon('Plus'),
                    onPressed: () => _openHoldingEditor(),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: BeeButton(
                    label: _syncing
                        ? '刷新中...'
                        : (isEmptyPosition ? '刷新指数' : '刷新估值'),
                    icon: const BeeLineIcon('RefreshCw'),
                    onPressed: _syncing ? null : () => _syncNow(),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: Text(
                '进入资产页自动刷新估值',
                style: theme.textTheme.bodySmall,
              ),
              subtitle: Text(
                '10 分钟内自动节流，不消耗后台电量',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              value: portfolio.autoSyncEnabled,
              onChanged: (enabled) async {
                final updated = await _service.setAutoSyncEnabled(
                  widget.account.id,
                  enabled,
                );
                if (mounted) {
                  setState(() => _portfolio = updated);
                }
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// 卡片顶部可点击切换的市场绑定徽章。
class _BoundMarketBadge extends StatelessWidget {
  const _BoundMarketBadge({required this.market});

  final InvestmentMarket market;

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = switch (market) {
      InvestmentMarket.cn => (const Color(0x1AD93025), const Color(0xFFC5221F)),
      InvestmentMarket.us => (const Color(0x1A1A73E8), const Color(0xFF1967D2)),
      InvestmentMarket.hk => (const Color(0x1A9334E6), const Color(0xFF7627BB)),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            market.label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: fg,
            ),
          ),
          const SizedBox(width: 2),
          Icon(Icons.keyboard_arrow_down_rounded, size: 14, color: fg),
        ],
      ),
    );
  }
}

/// 绑定市场的 3 格基准指数条。
class _MarketIndexStrip extends StatelessWidget {
  const _MarketIndexStrip({
    required this.market,
    required this.indices,
    required this.loading,
    required this.pnlColorResolver,
    required this.onSwitchMarket,
  });

  final InvestmentMarket market;
  final List<MarketQuote> indices;
  final bool loading;
  final Color Function(double value) pnlColorResolver;
  final VoidCallback onSwitchMarket;

  String _formatIndexPoint(double value) =>
      NumberFormat('#,##0.00').format(value);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final specs = MarketQuoteService.indicesForMarket(market);
    final bySymbol = {for (final q in indices) q.symbol: q};

    return Container(
      key: const ValueKey('investment-market-index-strip'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.35),
        ),
      ),
      child: Row(
        children: [
          for (var i = 0; i < specs.length; i++) ...[
            if (i > 0)
              Container(
                width: 1,
                height: 30,
                margin: const EdgeInsets.symmetric(horizontal: 6),
                color: scheme.outlineVariant.withValues(alpha: 0.45),
              ),
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: onSwitchMarket,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Text(
                      specs[i].label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Builder(
                      builder: (_) {
                        final quote = bySymbol[specs[i].symbol.displaySymbol];
                        if (quote == null) {
                          return Text(
                            loading ? '...' : '--',
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontWeight: FontWeight.w600,
                              color: scheme.onSurfaceVariant,
                            ),
                          );
                        }
                        final pct = quote.changePercent;
                        final color = pnlColorResolver(quote.changeAmount);
                        return Column(
                          children: [
                            Text(
                              _formatIndexPoint(quote.price),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                fontWeight: FontWeight.w700,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                            const SizedBox(height: 1),
                            Text(
                              '${pct >= 0 ? '+' : ''}${pct.toStringAsFixed(2)}%',
                              style: theme.textTheme.labelSmall?.copyWith(
                                fontWeight: FontWeight.w600,
                                color: color,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 空仓时的专属「空仓观望」展示面板。
class _EmptyPositionPanel extends StatelessWidget {
  const _EmptyPositionPanel({
    required this.boundMarket,
    required this.cashText,
    required this.hasCash,
    required this.onEditCash,
  });

  final InvestmentMarket boundMarket;
  final String cashText;
  final bool hasCash;
  final VoidCallback onEditCash;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Container(
      key: const ValueKey('investment-empty-position-panel'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            scheme.primaryContainer.withValues(alpha: 0.42),
            scheme.secondaryContainer.withValues(alpha: 0.25),
          ],
        ),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: scheme.primary.withValues(alpha: 0.18),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.14),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.spa_outlined,
                  size: 18,
                  color: scheme.primary,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '空仓观望中',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      '当前无${boundMarket.label}持仓，资金保持高流动性',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: scheme.surface.withValues(alpha: 0.85),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '现金 100%',
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: scheme.primary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          // 可点击编辑的闲置现金区
          Material(
            color: scheme.surface.withValues(alpha: 0.72),
            borderRadius: BorderRadius.circular(12),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onEditCash,
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                child: Row(
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '闲置可用现金',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          cashText,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                    const Spacer(),
                    Text(
                      hasCash ? '修改现金' : '填入现金',
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: scheme.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(width: 2),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 18,
                      color: scheme.primary,
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          // 仓位比例条
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              value: 1.0,
              minHeight: 5,
              backgroundColor: scheme.surfaceContainerHighest,
              valueColor: AlwaysStoppedAnimation<Color>(
                scheme.primary.withValues(alpha: 0.55),
              ),
            ),
          ),
          const SizedBox(height: 5),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                '现金仓位 100%',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              Text(
                '证券仓位 0%',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _MetricColumn extends StatelessWidget {
  const _MetricColumn({
    required this.label,
    required this.value,
    this.valueColor,
    this.subValue,
  });

  final String label;
  final String value;
  final Color? valueColor;
  final String? subValue;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodyMedium?.copyWith(
            fontWeight: FontWeight.w600,
            color: valueColor,
          ),
        ),
        if (subValue != null)
          Text(
            subValue!,
            style: theme.textTheme.labelSmall?.copyWith(
              color: valueColor ?? theme.colorScheme.onSurfaceVariant,
            ),
          ),
      ],
    );
  }
}

class _MarketTag extends StatelessWidget {
  const _MarketTag({required this.market});

  final InvestmentMarket market;

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = switch (market) {
      InvestmentMarket.cn => (const Color(0x1AD93025), const Color(0xFFC5221F)),
      InvestmentMarket.us => (const Color(0x1A1A73E8), const Color(0xFF1967D2)),
      InvestmentMarket.hk => (const Color(0x1A9334E6), const Color(0xFF7627BB)),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        market.label,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          color: fg,
        ),
      ),
    );
  }
}
