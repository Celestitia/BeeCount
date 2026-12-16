import 'package:beecount/data/db.dart' as db;
import 'package:beecount/services/currency/rate_math.dart';
import 'package:beecount/services/investment/investment_portfolio_service.dart';
import 'package:beecount/services/investment/market_quote_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gbk_codec/gbk_codec.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

db.Account _makeInvestmentAccount({
  required int id,
  required String name,
  required String currency,
}) {
  final now = DateTime(2026, 12, 16);
  return db.Account(
    id: id,
    ledgerId: 1,
    name: name,
    type: 'investment',
    currency: currency,
    initialBalance: 0.0,
    sortOrder: 0,
    hidden: false,
    createdAt: now,
    updatedAt: now,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('MarketQuoteService.normalizeSymbol', () {
    test('recognizes CN A-share and ETF symbols', () {
      final shEtf = MarketQuoteService.normalizeSymbol('510300');
      expect(shEtf?.market, InvestmentMarket.cn);
      expect(shEtf?.displaySymbol, '510300');
      expect(shEtf?.tencentCode, 'sh510300');

      final szEtf = MarketQuoteService.normalizeSymbol('159915');
      expect(szEtf?.market, InvestmentMarket.cn);
      expect(szEtf?.tencentCode, 'sz159915');

      final bjStock = MarketQuoteService.normalizeSymbol('830799');
      expect(bjStock?.market, InvestmentMarket.cn);
      expect(bjStock?.tencentCode, 'bj830799');

      final explicitSuffix = MarketQuoteService.normalizeSymbol('510300.SS');
      expect(explicitSuffix?.tencentCode, 'sh510300');

      final explicitPrefix = MarketQuoteService.normalizeSymbol('sz159915');
      expect(explicitPrefix?.tencentCode, 'sz159915');
    });

    test('recognizes HK stock and ETF symbols with 5-digit zero padding', () {
      final tencentShort = MarketQuoteService.normalizeSymbol('700');
      expect(tencentShort?.market, InvestmentMarket.hk);
      expect(tencentShort?.displaySymbol, '00700');
      expect(tencentShort?.tencentCode, 'hk00700');

      final tencentFour = MarketQuoteService.normalizeSymbol('0700');
      expect(tencentFour?.displaySymbol, '00700');
      expect(tencentFour?.tencentCode, 'hk00700');

      final trackerFund = MarketQuoteService.normalizeSymbol('02800');
      expect(trackerFund?.market, InvestmentMarket.hk);
      expect(trackerFund?.displaySymbol, '02800');
      expect(trackerFund?.tencentCode, 'hk02800');

      final hkSuffix = MarketQuoteService.normalizeSymbol('9988.HK');
      expect(hkSuffix?.market, InvestmentMarket.hk);
      expect(hkSuffix?.displaySymbol, '09988');
      expect(hkSuffix?.tencentCode, 'hk09988');

      final hkPrefix = MarketQuoteService.normalizeSymbol('hk3033');
      expect(hkPrefix?.market, InvestmentMarket.hk);
      expect(hkPrefix?.displaySymbol, '03033');
      expect(hkPrefix?.tencentCode, 'hk03033');
    });

    test('recognizes US stock and ETF symbols without stripping USB/USO', () {
      final qqq = MarketQuoteService.normalizeSymbol('qqq');
      expect(qqq?.market, InvestmentMarket.us);
      expect(qqq?.displaySymbol, 'QQQ');
      expect(qqq?.tencentCode, 'usQQQ');

      final brk = MarketQuoteService.normalizeSymbol('BRK.B');
      expect(brk?.market, InvestmentMarket.us);
      expect(brk?.displaySymbol, 'BRK.B');
      expect(brk?.tencentCode, 'usBRK.B');

      final usb = MarketQuoteService.normalizeSymbol('USB');
      expect(usb?.market, InvestmentMarket.us);
      expect(usb?.displaySymbol, 'USB');
      expect(usb?.tencentCode, 'usUSB');

      final usSuffix = MarketQuoteService.normalizeSymbol('NVDA.US');
      expect(usSuffix?.displaySymbol, 'NVDA');
      expect(usSuffix?.tencentCode, 'usNVDA');
    });

    test('returns null for invalid symbols', () {
      expect(MarketQuoteService.normalizeSymbol(''), isNull);
      expect(MarketQuoteService.normalizeSymbol('   '), isNull);
      expect(MarketQuoteService.normalizeSymbol('1234567'), isNull);
      expect(MarketQuoteService.normalizeSymbol('腾讯控股'), isNull);
    });
  });

  group('MarketQuoteService.fetchQuotes', () {
    test('batch decodes GBK response for CN, HK and US symbols', () async {
      final rawText = [
        'v_sh510300="1~沪深300ETF~510300~4.012~3.990~4.000~0";',
        'v_hk00700="100~腾讯控股~00700~412.600~410.000~411.000~0";',
        'v_usQQQ="200~纳指100ETF~QQQ.OQ~520.50~518.00~519.00~0";',
      ].join('\n');

      final mockClient = MockClient((request) async {
        expect(request.url.host, 'qt.gtimg.cn');
        expect(request.url.path, contains('sh510300'));
        expect(request.url.path, contains('hk00700'));
        expect(request.url.path, contains('usQQQ'));
        return http.Response.bytes(gbk_bytes.encode(rawText), 200);
      });

      final service = MarketQuoteService(client: mockClient);
      final quotes = await service.fetchQuotes([
        MarketQuoteService.normalizeSymbol('510300')!,
        MarketQuoteService.normalizeSymbol('700')!,
        MarketQuoteService.normalizeSymbol('QQQ')!,
      ]);

      expect(quotes.length, 3);
      expect(quotes['CN:510300']?.name, '沪深300ETF');
      expect(quotes['CN:510300']?.price, closeTo(4.012, 1e-6));
      expect(quotes['HK:00700']?.name, '腾讯控股');
      expect(quotes['HK:00700']?.price, closeTo(412.6, 1e-6));
      expect(quotes['US:QQQ']?.name, '纳指100ETF');
      expect(quotes['US:QQQ']?.price, closeTo(520.5, 1e-6));
    });
  });

  group('InvestmentPortfolioService', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('computes valuation, daily P&L, total P&L and cross-currency HKD->USD',
        () {
      const portfolio = InvestmentAccountPortfolio(
        accountId: 2,
        cashBalance: 100.0,
        holdings: [
          InvestmentHolding(
            id: 'h1',
            symbol: 'QQQ',
            market: InvestmentMarket.us,
            name: '纳指100ETF',
            shares: 2.0,
            avgCost: 500.0,
            lastPrice: 520.0,
            prevClose: 515.0,
          ),
          InvestmentHolding(
            id: 'h2',
            symbol: '00700',
            market: InvestmentMarket.hk,
            name: '腾讯控股',
            shares: 10.0,
            avgCost: 400.0,
            lastPrice: 416.0,
            prevClose: 408.0,
          ),
        ],
      );

      // Base = CNY: 1 USD = 7.2 CNY, 1 HKD = 0.9 CNY => 1 HKD = 0.125 USD
      const rates = <String, EffectiveRate>{
        'USD': EffectiveRate(rate: '7.2', manual: false),
        'HKD': EffectiveRate(rate: '0.9', manual: false),
      };

      final summary = InvestmentPortfolioService.computeSummary(
        portfolio: portfolio,
        accountCurrency: 'USD',
        baseCurrency: 'CNY',
        effectiveRates: rates,
      );

      // QQQ: 2 * 520 = 1040 USD
      // 00700: 10 * 416 * 0.125 = 520 USD
      // Cash: 100 USD => Total: 1660 USD
      expect(summary.holdingsMarketValue, closeTo(1560.0, 1e-6));
      expect(summary.totalValuation, closeTo(1660.0, 1e-6));
      // Daily P&L: QQQ +10 USD, 00700 +80*0.125 = +10 USD => +20 USD
      expect(summary.dailyPnl, closeTo(20.0, 1e-6));
      // Total P&L: QQQ +40 USD, 00700 +160*0.125 = +20 USD => +60 USD
      expect(summary.totalPnl, closeTo(60.0, 1e-6));
      expect(summary.missingFxCurrencies, isEmpty);
    });

    test('reports missing FX currencies instead of silently using 1.0', () {
      const portfolio = InvestmentAccountPortfolio(
        accountId: 2,
        cashBalance: 50.0,
        holdings: [
          InvestmentHolding(
            id: 'h1',
            symbol: '00700',
            market: InvestmentMarket.hk,
            name: '腾讯控股',
            shares: 10.0,
            lastPrice: 400.0,
          ),
        ],
      );

      final summary = InvestmentPortfolioService.computeSummary(
        portfolio: portfolio,
        accountCurrency: 'USD',
        baseCurrency: 'CNY',
        effectiveRates: const {},
      );

      expect(summary.holdingsMarketValue, 0.0);
      expect(summary.totalValuation, 50.0);
      expect(summary.missingFxCurrencies, ['HKD']);
    });

    test('batch syncs multiple investment accounts in a single HTTP request and respects cooldown',
        () async {
      var httpCallCount = 0;
      final mockClient = MockClient((request) async {
        httpCallCount++;
        const payload =
            'v_sh510300="1~沪深300ETF~510300~4.000~3.950~3.980~0";\n'
            'v_usQQQ="200~纳指100ETF~QQQ.OQ~500.00~490.00~495.00~0";';
        return http.Response.bytes(gbk_bytes.encode(payload), 200);
      });

      final service = InvestmentPortfolioService(
        quoteService: MarketQuoteService(client: mockClient),
      );

      final cnAccount = _makeInvestmentAccount(
        id: 10,
        name: '中国银河证券',
        currency: 'CNY',
      );
      final usAccount = _makeInvestmentAccount(
        id: 20,
        name: '致富证券',
        currency: 'USD',
      );

      await service.savePortfolio(
        const InvestmentAccountPortfolio(
          accountId: 10,
          cashBalance: 2000.0,
          holdings: [
            InvestmentHolding(
              id: 'cn1',
              symbol: '510300',
              market: InvestmentMarket.cn,
              name: '',
              shares: 2000,
            ),
          ],
        ),
      );
      await service.savePortfolio(
        const InvestmentAccountPortfolio(
          accountId: 20,
          cashBalance: 50.0,
          holdings: [
            InvestmentHolding(
              id: 'us1',
              symbol: 'QQQ',
              market: InvestmentMarket.us,
              name: '',
              shares: 1.5,
            ),
          ],
        ),
      );

      final writtenValuations = <int, double>{};
      final t0 = DateTime(2026, 12, 16, 10, 0);

      final updatedCount = await service.syncAllEligibleAccounts(
        accounts: [cnAccount, usAccount],
        updateValuation: (id, value) async => writtenValuations[id] = value,
        now: t0,
      );

      expect(updatedCount, 2);
      expect(httpCallCount, 1);
      expect(writtenValuations[10], closeTo(10000.0, 1e-6)); // 2000*4 + 2000
      expect(writtenValuations[20], closeTo(800.0, 1e-6)); // 1.5*500 + 50

      // 3 分钟后再次调用非强制刷新，应被 10 分钟冷却节流跳过
      final skippedCount = await service.syncAllEligibleAccounts(
        accounts: [cnAccount, usAccount],
        updateValuation: (id, value) async => writtenValuations[id] = value,
        now: t0.add(const Duration(minutes: 3)),
      );
      expect(skippedCount, 0);
      expect(httpCallCount, 1);

      // 强制刷新应穿透冷却
      final forcedCount = await service.syncAllEligibleAccounts(
        accounts: [cnAccount, usAccount],
        updateValuation: (id, value) async => writtenValuations[id] = value,
        force: true,
        now: t0.add(const Duration(minutes: 3)),
      );
      expect(forcedCount, 2);
      expect(httpCallCount, 2);
    });

    test('fetches benchmark market indices and persists boundMarket per account',
        () async {
      final mockClient = MockClient((request) async {
        const payload =
            'v_sh000001="1~上证指数~000001~3622.14~3600.00~3608.00~0";\n'
            'v_sz399006="51~创业板指~399006~2359.21~2329.16~2309.03~0";\n'
            'v_sh000300="1~沪深300~000300~3995.20~3991.33~3967.76~0";\n'
            'v_hkHSI="100~恒生指数~HSI~21956.810~22126.360~21807.980~0";\n'
            'v_hkHSTECH="100~恒生科技指数~HSTECH~3556.930~3596.520~3544.450~0";\n'
            'v_hkHSCEI="100~国企指数~HSCEI~7487.920~7535.620~7439.140~0";';
        return http.Response.bytes(gbk_bytes.encode(payload), 200);
      });

      final quoteService = MarketQuoteService(client: mockClient);
      final service = InvestmentPortfolioService(quoteService: quoteService);

      // 默认按币种推断：USD -> 美股，HKD -> 港股，CNY -> A股
      final initial = await service.loadPortfolio(77);
      expect(initial.resolveBoundMarket('USD'), InvestmentMarket.us);
      expect(initial.resolveBoundMarket('HKD'), InvestmentMarket.hk);
      expect(initial.resolveBoundMarket('CNY'), InvestmentMarket.cn);

      // 手动绑定港股并持久化
      await service.setBoundMarket(77, InvestmentMarket.hk);
      final reloaded = await service.loadPortfolio(77);
      expect(reloaded.boundMarket, InvestmentMarket.hk);
      expect(reloaded.resolveBoundMarket('USD'), InvestmentMarket.hk);

      // 拉取 A股 与 港股 基准指数
      final cnIndices =
          await quoteService.fetchMarketIndices(InvestmentMarket.cn);
      expect(cnIndices.map((e) => e.name).toList(), ['上证指数', '创业板指', '沪深300']);
      expect(cnIndices.first.price, closeTo(3622.14, 1e-6));

      final hkIndices =
          await quoteService.fetchMarketIndices(InvestmentMarket.hk);
      expect(hkIndices.map((e) => e.name).toList(), ['恒生指数', '恒生科技', '国企指数']);
      expect(hkIndices[1].price, closeTo(3556.93, 1e-6));
    });
  });
}
