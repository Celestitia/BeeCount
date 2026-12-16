import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../../data/db.dart' as db;
import '../currency/rate_math.dart';
import 'market_quote_service.dart';

/// 单条持仓记录。
class InvestmentHolding {
  const InvestmentHolding({
    required this.id,
    required this.symbol,
    required this.market,
    required this.name,
    required this.shares,
    this.avgCost,
    this.lastPrice,
    this.prevClose,
    this.lastQuoteAt,
  });

  final String id;
  final String symbol;
  final InvestmentMarket market;
  final String name;
  final double shares;
  final double? avgCost;
  final double? lastPrice;
  final double? prevClose;
  final DateTime? lastQuoteAt;

  String get cacheKey => '${market.code}:$symbol';

  /// 当前价格（无行情时回退到成本均价，避免把已录入持仓算成 0）。
  double? get effectivePrice =>
      (lastPrice != null && lastPrice! > 0) ? lastPrice : avgCost;

  /// 原币种市值。
  double get nativeMarketValue => shares * (effectivePrice ?? 0.0);

  /// 原币种今日盈亏。
  double get nativeDailyPnl {
    if (lastPrice == null || prevClose == null || prevClose! <= 0) return 0.0;
    return shares * (lastPrice! - prevClose!);
  }

  /// 原币种累计盈亏（仅填了成本均价且有有效价格时计算）。
  double? get nativeTotalPnl {
    if (avgCost == null || avgCost! <= 0) return null;
    final p = effectivePrice;
    if (p == null || p <= 0) return null;
    return shares * (p - avgCost!);
  }

  double? get totalPnlPercent {
    if (avgCost == null || avgCost! <= 0) return null;
    final p = effectivePrice;
    if (p == null || p <= 0) return null;
    return ((p - avgCost!) / avgCost!) * 100.0;
  }

  InvestmentHolding copyWith({
    String? id,
    String? symbol,
    InvestmentMarket? market,
    String? name,
    double? shares,
    double? avgCost,
    bool clearAvgCost = false,
    double? lastPrice,
    double? prevClose,
    DateTime? lastQuoteAt,
  }) {
    return InvestmentHolding(
      id: id ?? this.id,
      symbol: symbol ?? this.symbol,
      market: market ?? this.market,
      name: name ?? this.name,
      shares: shares ?? this.shares,
      avgCost: clearAvgCost ? null : (avgCost ?? this.avgCost),
      lastPrice: lastPrice ?? this.lastPrice,
      prevClose: prevClose ?? this.prevClose,
      lastQuoteAt: lastQuoteAt ?? this.lastQuoteAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'symbol': symbol,
        'market': market.code,
        'name': name,
        'shares': shares,
        if (avgCost != null) 'avgCost': avgCost,
        if (lastPrice != null) 'lastPrice': lastPrice,
        if (prevClose != null) 'prevClose': prevClose,
        if (lastQuoteAt != null) 'lastQuoteAt': lastQuoteAt!.toIso8601String(),
      };

  factory InvestmentHolding.fromJson(Map<String, dynamic> json) {
    return InvestmentHolding(
      id: (json['id'] as String?) ?? const Uuid().v4(),
      symbol: (json['symbol'] as String? ?? '').trim().toUpperCase(),
      market: InvestmentMarket.fromCode(json['market'] as String?),
      name: (json['name'] as String? ?? '').trim(),
      shares: (json['shares'] as num?)?.toDouble() ?? 0.0,
      avgCost: (json['avgCost'] as num?)?.toDouble(),
      lastPrice: (json['lastPrice'] as num?)?.toDouble(),
      prevClose: (json['prevClose'] as num?)?.toDouble(),
      lastQuoteAt: json['lastQuoteAt'] is String
          ? DateTime.tryParse(json['lastQuoteAt'] as String)
          : null,
    );
  }
}

/// 单个投资理财账户关联的持仓配置。
class InvestmentAccountPortfolio {
  const InvestmentAccountPortfolio({
    required this.accountId,
    this.cashBalance = 0.0,
    this.holdings = const [],
    this.autoSyncEnabled = true,
    this.boundMarket,
    this.lastSyncedAt,
  });

  final int accountId;
  final double cashBalance;
  final List<InvestmentHolding> holdings;
  final bool autoSyncEnabled;
  final InvestmentMarket? boundMarket;
  final DateTime? lastSyncedAt;

  bool get hasConfiguredData => holdings.isNotEmpty || cashBalance != 0.0;

  /// 解析当前账户绑定的市场（未手动指定时按账户币种推断）。
  InvestmentMarket resolveBoundMarket(String accountCurrency) =>
      boundMarket ?? InvestmentMarket.fromCurrency(accountCurrency);

  InvestmentAccountPortfolio copyWith({
    int? accountId,
    double? cashBalance,
    List<InvestmentHolding>? holdings,
    bool? autoSyncEnabled,
    InvestmentMarket? boundMarket,
    DateTime? lastSyncedAt,
  }) {
    return InvestmentAccountPortfolio(
      accountId: accountId ?? this.accountId,
      cashBalance: cashBalance ?? this.cashBalance,
      holdings: holdings ?? this.holdings,
      autoSyncEnabled: autoSyncEnabled ?? this.autoSyncEnabled,
      boundMarket: boundMarket ?? this.boundMarket,
      lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'accountId': accountId,
        'cashBalance': cashBalance,
        'holdings': holdings.map((h) => h.toJson()).toList(),
        'autoSyncEnabled': autoSyncEnabled,
        if (boundMarket != null) 'boundMarket': boundMarket!.code,
        if (lastSyncedAt != null)
          'lastSyncedAt': lastSyncedAt!.toIso8601String(),
      };

  factory InvestmentAccountPortfolio.fromJson(
    int accountId,
    Map<String, dynamic> json,
  ) {
    final rawHoldings = (json['holdings'] as List<dynamic>?) ?? const [];
    final rawBoundMarket = json['boundMarket'] as String?;
    return InvestmentAccountPortfolio(
      accountId: accountId,
      cashBalance: (json['cashBalance'] as num?)?.toDouble() ?? 0.0,
      holdings: rawHoldings
          .whereType<Map<String, dynamic>>()
          .map(InvestmentHolding.fromJson)
          .toList(),
      autoSyncEnabled: (json['autoSyncEnabled'] as bool?) ?? true,
      boundMarket: rawBoundMarket != null && rawBoundMarket.trim().isNotEmpty
          ? InvestmentMarket.fromCode(rawBoundMarket)
          : null,
      lastSyncedAt: json['lastSyncedAt'] is String
          ? DateTime.tryParse(json['lastSyncedAt'] as String)
          : null,
    );
  }
}

/// 账户估值汇总结果（已折算到账户自身币种）。
class PortfolioValuationSummary {
  const PortfolioValuationSummary({
    required this.accountCurrency,
    required this.cashBalance,
    required this.holdingsMarketValue,
    required this.totalValuation,
    required this.dailyPnl,
    required this.dailyPnlPercent,
    required this.totalPnl,
    required this.totalPnlPercent,
    required this.missingQuoteCount,
    required this.missingFxCurrencies,
  });

  final String accountCurrency;
  final double cashBalance;
  final double holdingsMarketValue;
  final double totalValuation;
  final double dailyPnl;
  final double? dailyPnlPercent;
  final double? totalPnl;
  final double? totalPnlPercent;
  final int missingQuoteCount;
  final List<String> missingFxCurrencies;
}

/// 单账户同步结果。
class InvestmentSyncResult {
  const InvestmentSyncResult({
    required this.portfolio,
    required this.summary,
    required this.fetchedCount,
    required this.skippedByCooldown,
  });

  final InvestmentAccountPortfolio portfolio;
  final PortfolioValuationSummary summary;
  final int fetchedCount;
  final bool skippedByCooldown;
}

typedef ValuationWriter = Future<void> Function(int accountId, double newValue);

/// 投资理财账户持仓本地存储与自动估值同步服务。
class InvestmentPortfolioService {
  InvestmentPortfolioService({
    MarketQuoteService? quoteService,
  }) : _quoteService = quoteService ?? MarketQuoteService();

  static const String _storageKey = 'investment_portfolios_v1';
  static const Duration defaultCooldown = Duration(minutes: 10);
  static const _uuid = Uuid();

  final MarketQuoteService _quoteService;

  MarketQuoteService get quoteService => _quoteService;

  Future<Map<int, InvestmentAccountPortfolio>> loadAllPortfolios() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_storageKey);
    if (raw == null || raw.trim().isEmpty) return {};

    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return {};
      final result = <int, InvestmentAccountPortfolio>{};
      for (final entry in decoded.entries) {
        final id = int.tryParse(entry.key);
        if (id == null || entry.value is! Map<String, dynamic>) continue;
        result[id] = InvestmentAccountPortfolio.fromJson(
          id,
          entry.value as Map<String, dynamic>,
        );
      }
      return result;
    } catch (_) {
      return {};
    }
  }

  Future<InvestmentAccountPortfolio> loadPortfolio(int accountId) async {
    final all = await loadAllPortfolios();
    return all[accountId] ?? InvestmentAccountPortfolio(accountId: accountId);
  }

  Future<void> savePortfolio(InvestmentAccountPortfolio portfolio) async {
    final all = await loadAllPortfolios();
    all[portfolio.accountId] = portfolio;
    await _saveAllPortfolios(all);
  }

  Future<void> _saveAllPortfolios(
    Map<int, InvestmentAccountPortfolio> all,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final encoded = <String, dynamic>{
      for (final e in all.entries) e.key.toString(): e.value.toJson(),
    };
    await prefs.setString(_storageKey, jsonEncode(encoded));
  }

  /// 新增或更新单条持仓，可选同步调整可用现金（`cashDelta` 为负表示扣现金，为正表示回笼现金）。
  Future<InvestmentAccountPortfolio> upsertHolding(
    int accountId,
    InvestmentHolding holding, {
    double cashDelta = 0.0,
  }) async {
    final current = await loadPortfolio(accountId);
    final nextHoldings = List<InvestmentHolding>.from(current.holdings);
    final idx = nextHoldings.indexWhere((h) => h.id == holding.id);
    if (idx >= 0) {
      nextHoldings[idx] = holding;
    } else {
      nextHoldings.add(
        holding.id.isEmpty ? holding.copyWith(id: _uuid.v4()) : holding,
      );
    }
    final nextCash = (current.cashBalance + cashDelta).clamp(0.0, 1e14);
    final updated = current.copyWith(
      holdings: nextHoldings,
      cashBalance: nextCash.toDouble(),
    );
    await savePortfolio(updated);
    return updated;
  }

  /// 删除单条持仓，可选回笼现金。
  Future<InvestmentAccountPortfolio> deleteHolding(
    int accountId,
    String holdingId, {
    double cashDelta = 0.0,
  }) async {
    final current = await loadPortfolio(accountId);
    final nextHoldings =
        current.holdings.where((h) => h.id != holdingId).toList();
    final nextCash = (current.cashBalance + cashDelta).clamp(0.0, 1e14);
    final updated = current.copyWith(
      holdings: nextHoldings,
      cashBalance: nextCash.toDouble(),
    );
    await savePortfolio(updated);
    return updated;
  }

  Future<InvestmentAccountPortfolio> updateCashBalance(
    int accountId,
    double cashBalance,
  ) async {
    final current = await loadPortfolio(accountId);
    final updated = current.copyWith(cashBalance: cashBalance < 0 ? 0.0 : cashBalance);
    await savePortfolio(updated);
    return updated;
  }

  Future<InvestmentAccountPortfolio> setAutoSyncEnabled(
    int accountId,
    bool enabled,
  ) async {
    final current = await loadPortfolio(accountId);
    final updated = current.copyWith(autoSyncEnabled: enabled);
    await savePortfolio(updated);
    return updated;
  }

  Future<InvestmentAccountPortfolio> setBoundMarket(
    int accountId,
    InvestmentMarket market,
  ) async {
    final current = await loadPortfolio(accountId);
    final updated = current.copyWith(boundMarket: market);
    await savePortfolio(updated);
    return updated;
  }

  /// 计算将 `fromCurrency` 折算到 `toCurrency` 的汇率（1 from = rate to）。
  /// 复用蜜蜂记账的 `effectiveRates`（约定 1 quote = rate base）。
  static double? resolveCrossRate({
    required String fromCurrency,
    required String toCurrency,
    String? baseCurrency,
    Map<String, EffectiveRate>? effectiveRates,
  }) {
    final from = fromCurrency.trim().toUpperCase();
    final to = toCurrency.trim().toUpperCase();
    if (from == to) return 1.0;

    final base = (baseCurrency ?? '').trim().toUpperCase();
    final rates = effectiveRates;
    if (base.isEmpty || rates == null || rates.isEmpty) return null;

    double? toBase(String code) {
      if (code == base) return 1.0;
      final eff = rates[code];
      if (eff == null) return null;
      final parsed = double.tryParse(eff.rate);
      return (parsed != null && parsed > 0) ? parsed : null;
    }

    final fromToBase = toBase(from);
    final toToBase = toBase(to);
    if (fromToBase == null || toToBase == null || toToBase <= 0) {
      return null;
    }
    return fromToBase / toToBase;
  }

  /// 纯函数计算组合估值、今日盈亏和累计盈亏。
  static PortfolioValuationSummary computeSummary({
    required InvestmentAccountPortfolio portfolio,
    required String accountCurrency,
    String? baseCurrency,
    Map<String, EffectiveRate>? effectiveRates,
  }) {
    final targetCurrency = accountCurrency.trim().toUpperCase();
    var holdingsMarketValue = 0.0;
    var prevMarketValue = 0.0;
    var dailyPnl = 0.0;
    var totalCostBasis = 0.0;
    var totalPnlValue = 0.0;
    var hasAnyCostBasis = false;
    var missingQuoteCount = 0;
    final missingFx = <String>{};

    for (final h in portfolio.holdings) {
      final rate = resolveCrossRate(
        fromCurrency: h.market.currency,
        toCurrency: targetCurrency,
        baseCurrency: baseCurrency,
        effectiveRates: effectiveRates,
      );
      if (rate == null) {
        missingFx.add(h.market.currency);
        continue;
      }

      if (h.lastPrice == null || h.lastPrice! <= 0) {
        missingQuoteCount++;
      }

      final price = h.effectivePrice ?? 0.0;
      final mv = h.shares * price * rate;
      holdingsMarketValue += mv;

      if (h.lastPrice != null && h.prevClose != null && h.prevClose! > 0) {
        dailyPnl += h.shares * (h.lastPrice! - h.prevClose!) * rate;
        prevMarketValue += h.shares * h.prevClose! * rate;
      }

      if (h.avgCost != null && h.avgCost! > 0 && price > 0) {
        hasAnyCostBasis = true;
        final cost = h.shares * h.avgCost! * rate;
        totalCostBasis += cost;
        totalPnlValue += (mv - cost);
      }
    }

    final totalValuation = _round2(portfolio.cashBalance + holdingsMarketValue);
    final dailyPnlPct =
        prevMarketValue > 0 ? (dailyPnl / prevMarketValue) * 100.0 : null;
    final totalPnlPct = (hasAnyCostBasis && totalCostBasis > 0)
        ? (totalPnlValue / totalCostBasis) * 100.0
        : null;

    return PortfolioValuationSummary(
      accountCurrency: targetCurrency,
      cashBalance: portfolio.cashBalance,
      holdingsMarketValue: holdingsMarketValue,
      totalValuation: totalValuation,
      dailyPnl: dailyPnl,
      dailyPnlPercent: dailyPnlPct,
      totalPnl: hasAnyCostBasis ? totalPnlValue : null,
      totalPnlPercent: totalPnlPct,
      missingQuoteCount: missingQuoteCount,
      missingFxCurrencies: missingFx.toList()..sort(),
    );
  }

  /// 刷新单个投资理财账户行情，并将最新总估值回写到账户。
  Future<InvestmentSyncResult> syncAccount({
    required db.Account account,
    required ValuationWriter updateValuation,
    String? baseCurrency,
    Map<String, EffectiveRate>? effectiveRates,
    bool force = false,
    Duration cooldown = defaultCooldown,
    DateTime? now,
  }) async {
    final currentTime = now ?? DateTime.now();
    final portfolio = await loadPortfolio(account.id);

    if (!force &&
        portfolio.lastSyncedAt != null &&
        currentTime.difference(portfolio.lastSyncedAt!) < cooldown) {
      final summary = computeSummary(
        portfolio: portfolio,
        accountCurrency: account.currency,
        baseCurrency: baseCurrency,
        effectiveRates: effectiveRates,
      );
      return InvestmentSyncResult(
        portfolio: portfolio,
        summary: summary,
        fetchedCount: 0,
        skippedByCooldown: true,
      );
    }

    final normalizedList = <NormalizedSymbol>[];
    for (final h in portfolio.holdings) {
      final norm = MarketQuoteService.normalizeSymbol(
        h.symbol,
        preferredMarket: h.market,
      );
      if (norm != null) {
        normalizedList.add(norm);
      }
    }

    final quotes = normalizedList.isEmpty
        ? const <String, MarketQuote>{}
        : await _quoteService.fetchQuotes(normalizedList);

    final updatedHoldings = portfolio.holdings.map((h) {
      final quote = quotes[h.cacheKey];
      if (quote == null) return h;
      return h.copyWith(
        name: h.name.isEmpty || h.name == h.symbol ? quote.name : h.name,
        lastPrice: quote.price,
        prevClose: quote.prevClose,
        lastQuoteAt: quote.updatedAt,
      );
    }).toList();

    final updatedPortfolio = portfolio.copyWith(
      holdings: updatedHoldings,
      lastSyncedAt: currentTime,
    );
    await savePortfolio(updatedPortfolio);

    final summary = computeSummary(
      portfolio: updatedPortfolio,
      accountCurrency: account.currency,
      baseCurrency: baseCurrency,
      effectiveRates: effectiveRates,
    );

    if (updatedPortfolio.hasConfiguredData) {
      await updateValuation(account.id, summary.totalValuation);
    }

    return InvestmentSyncResult(
      portfolio: updatedPortfolio,
      summary: summary,
      fetchedCount: quotes.length,
      skippedByCooldown: false,
    );
  }

  /// 批量静默刷新所有已配置持仓且开启自动刷新的投资理财账户（单次合并行情请求）。
  Future<int> syncAllEligibleAccounts({
    required List<db.Account> accounts,
    required ValuationWriter updateValuation,
    String? baseCurrency,
    Map<String, EffectiveRate>? effectiveRates,
    bool force = false,
    Duration cooldown = defaultCooldown,
    DateTime? now,
  }) async {
    final currentTime = now ?? DateTime.now();
    final allPortfolios = await loadAllPortfolios();
    if (allPortfolios.isEmpty) return 0;

    final eligibleAccounts = <db.Account>[];
    final symbolsToFetch = <String, NormalizedSymbol>{};

    for (final account in accounts) {
      if (account.type != 'investment' || account.hidden || account.id <= 0) {
        continue;
      }
      final portfolio = allPortfolios[account.id];
      if (portfolio == null || !portfolio.hasConfiguredData) continue;
      if (!force && !portfolio.autoSyncEnabled) continue;
      if (!force &&
          portfolio.lastSyncedAt != null &&
          currentTime.difference(portfolio.lastSyncedAt!) < cooldown) {
        continue;
      }
      eligibleAccounts.add(account);
      for (final h in portfolio.holdings) {
        final norm = MarketQuoteService.normalizeSymbol(
          h.symbol,
          preferredMarket: h.market,
        );
        if (norm != null) {
          symbolsToFetch[norm.cacheKey] = norm;
        }
      }
    }

    if (eligibleAccounts.isEmpty) return 0;

    final quotes = symbolsToFetch.isEmpty
        ? const <String, MarketQuote>{}
        : await _quoteService.fetchQuotes(symbolsToFetch.values.toList());

    var updatedAccountsCount = 0;
    for (final account in eligibleAccounts) {
      final portfolio = allPortfolios[account.id]!;
      final updatedHoldings = portfolio.holdings.map((h) {
        final quote = quotes[h.cacheKey];
        if (quote == null) return h;
        return h.copyWith(
          name: h.name.isEmpty || h.name == h.symbol ? quote.name : h.name,
          lastPrice: quote.price,
          prevClose: quote.prevClose,
          lastQuoteAt: quote.updatedAt,
        );
      }).toList();

      final updatedPortfolio = portfolio.copyWith(
        holdings: updatedHoldings,
        lastSyncedAt: currentTime,
      );
      allPortfolios[account.id] = updatedPortfolio;

      final summary = computeSummary(
        portfolio: updatedPortfolio,
        accountCurrency: account.currency,
        baseCurrency: baseCurrency,
        effectiveRates: effectiveRates,
      );

      await updateValuation(account.id, summary.totalValuation);
      updatedAccountsCount++;
    }

    await _saveAllPortfolios(allPortfolios);
    return updatedAccountsCount;
  }

  static double _round2(double value) => (value * 100).roundToDouble() / 100;
}
