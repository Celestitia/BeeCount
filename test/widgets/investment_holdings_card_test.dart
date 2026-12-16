import 'package:beecount/data/db.dart' as db;
import 'package:beecount/pages/account/detail/widgets/investment_holdings_card.dart';
import 'package:beecount/providers.dart';
import 'package:beecount/services/currency/rate_math.dart';
import 'package:beecount/services/investment/investment_portfolio_service.dart';
import 'package:beecount/services/investment/market_quote_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gbk_codec/gbk_codec.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

MockClient _createIndexMockClient() {
  return MockClient((request) async {
    const payload =
        'v_sh000001="1~上证指数~000001~3622.14~3600.00~3608.00~0";\n'
        'v_sz399006="51~创业板指~399006~2359.21~2329.16~2309.03~0";\n'
        'v_sh000300="1~沪深300~000300~3995.20~3991.33~3967.76~0";\n'
        'v_us.IXIC="200~纳斯达克~.IXIC~23106.43~23308.75~23525.23~0";\n'
        'v_us.INX="200~标普500~.INX~6893.46~6984.58~7019.08~0";\n'
        'v_us.DJI="200~道琼斯~.DJI~47713.51~48499.55~48584.20~0";\n'
        'v_hkHSI="100~恒生指数~HSI~21956.810~22126.360~21807.980~0";\n'
        'v_hkHSTECH="100~恒生科技指数~HSTECH~3556.930~3596.520~3544.450~0";\n'
        'v_hkHSCEI="100~国企指数~HSCEI~7487.920~7535.620~7439.140~0";';
    return http.Response.bytes(gbk_bytes.encode(payload), 200);
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('InvestmentHoldingsCard renders bound US indices and holdings',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final service = InvestmentPortfolioService(
      quoteService: MarketQuoteService(client: _createIndexMockClient()),
    );
    final now = DateTime(2026, 12, 16, 15, 0);

    final account = db.Account(
      id: 99,
      ledgerId: 1,
      name: '致富证券',
      type: 'investment',
      currency: 'USD',
      initialBalance: 0.0,
      sortOrder: 0,
      hidden: false,
      createdAt: now,
      updatedAt: now,
    );

    await service.savePortfolio(
      InvestmentAccountPortfolio(
        accountId: 99,
        cashBalance: 100.0,
        lastSyncedAt: now,
        holdings: const [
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
      ),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          baseCurrencyProvider.overrideWith((ref) => 'CNY'),
          effectiveRatesProvider.overrideWith(
            (ref) => Future.value(const {
              'USD': EffectiveRate(rate: '7.2', manual: false),
              'HKD': EffectiveRate(rate: '0.9', manual: false),
            }),
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: InvestmentHoldingsCard(
                account: account,
                hidden: false,
                portfolioService: service,
                onValuationUpdated: () {},
              ),
            ),
          ),
        ),
      ),
    );

    await tester.pumpAndSettle();

    expect(find.text('持仓与自动估值'), findsOneWidget);
    expect(find.byKey(const ValueKey('investment-market-index-strip')),
        findsOneWidget);
    // USD 账户默认绑定美股，展示三大美股指数
    expect(find.text('纳斯达克'), findsOneWidget);
    expect(find.text('标普500'), findsOneWidget);
    expect(find.text('道琼斯'), findsOneWidget);
    expect(find.text('纳指100ETF (QQQ)'), findsOneWidget);
    expect(find.text('腾讯控股 (00700)'), findsOneWidget);
    expect(find.byKey(const ValueKey('investment-empty-position-panel')),
        findsNothing);
  });

  testWidgets(
      'InvestmentHoldingsCard shows dedicated empty-position panel with bound CN indices',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final service = InvestmentPortfolioService(
      quoteService: MarketQuoteService(client: _createIndexMockClient()),
    );
    final now = DateTime(2026, 12, 16, 15, 0);

    final account = db.Account(
      id: 100,
      ledgerId: 1,
      name: '中国银河证券',
      type: 'investment',
      currency: 'CNY',
      initialBalance: 10232.09,
      sortOrder: 0,
      hidden: false,
      createdAt: now,
      updatedAt: now,
    );

    await service.savePortfolio(
      const InvestmentAccountPortfolio(
        accountId: 100,
        cashBalance: 10232.09,
        holdings: [],
      ),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          baseCurrencyProvider.overrideWith((ref) => 'CNY'),
          effectiveRatesProvider.overrideWith(
            (ref) => Future.value(const <String, EffectiveRate>{}),
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: InvestmentHoldingsCard(
                account: account,
                hidden: false,
                portfolioService: service,
                onValuationUpdated: () {},
              ),
            ),
          ),
        ),
      ),
    );

    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('investment-empty-position-panel')),
        findsOneWidget);
    expect(find.text('空仓观望中'), findsOneWidget);
    expect(find.text('现金 100%'), findsOneWidget);
    expect(find.text('闲置可用现金'), findsOneWidget);
    expect(find.text('建仓 / 添加持仓'), findsOneWidget);
    expect(find.text('刷新指数'), findsOneWidget);
    // CNY 账户默认绑定 A股，展示三大 A股指数
    expect(find.text('上证指数'), findsOneWidget);
    expect(find.text('创业板指'), findsOneWidget);
    expect(find.text('沪深300'), findsOneWidget);
  });
}
