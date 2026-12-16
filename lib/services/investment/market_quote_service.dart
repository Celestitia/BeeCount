import 'dart:convert';

import 'package:gbk_codec/gbk_codec.dart';
import 'package:http/http.dart' as http;

/// 支持的证券市场。
enum InvestmentMarket {
  cn('CN', 'A股', 'CNY'),
  us('US', '美股', 'USD'),
  hk('HK', '港股', 'HKD');

  const InvestmentMarket(this.code, this.label, this.currency);

  final String code;
  final String label;
  final String currency;

  static InvestmentMarket fromCode(String? code) {
    switch ((code ?? '').trim().toUpperCase()) {
      case 'US':
        return InvestmentMarket.us;
      case 'HK':
        return InvestmentMarket.hk;
      case 'CN':
      default:
        return InvestmentMarket.cn;
    }
  }

  /// 按账户默认币种推断初始绑定市场。
  static InvestmentMarket fromCurrency(String? currency) {
    switch ((currency ?? '').trim().toUpperCase()) {
      case 'USD':
        return InvestmentMarket.us;
      case 'HKD':
        return InvestmentMarket.hk;
      case 'CNY':
      default:
        return InvestmentMarket.cn;
    }
  }
}

/// 市场基准指数配置。
class MarketIndexSpec {
  const MarketIndexSpec({
    required this.label,
    required this.symbol,
  });

  final String label;
  final NormalizedSymbol symbol;
}

/// 标准化后的证券代码。
class NormalizedSymbol {
  const NormalizedSymbol({
    required this.market,
    required this.displaySymbol,
    required this.tencentCode,
  });

  final InvestmentMarket market;
  final String displaySymbol;
  final String tencentCode;

  String get cacheKey => '${market.code}:$displaySymbol';

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is NormalizedSymbol &&
          market == other.market &&
          displaySymbol == other.displaySymbol &&
          tencentCode == other.tencentCode;

  @override
  int get hashCode => Object.hash(market, displaySymbol, tencentCode);
}

/// 单只证券的行情快照。
class MarketQuote {
  const MarketQuote({
    required this.symbol,
    required this.market,
    required this.tencentCode,
    required this.name,
    required this.price,
    required this.prevClose,
    required this.updatedAt,
  });

  final String symbol;
  final InvestmentMarket market;
  final String tencentCode;
  final String name;
  final double price;
  final double prevClose;
  final DateTime updatedAt;

  double get changeAmount => prevClose > 0 ? price - prevClose : 0.0;

  double get changePercent =>
      prevClose > 0 ? ((price - prevClose) / prevClose) * 100.0 : 0.0;
}

/// 免费公共行情服务（腾讯行情批量接口，国内直连无需代理与 API Key）。
/// 支持 A股/ETF（沪/深/北）、美股/ETF、港股/ETF。
class MarketQuoteService {
  MarketQuoteService({http.Client? client}) : _client = client;

  final http.Client? _client;

  static const Duration _timeout = Duration(seconds: 10);
  static final RegExp _digitsOnly = RegExp(r'^\d+$');
  static final RegExp _linePattern = RegExp(r'v_([^=]+)="([^"]*)"');
  static final RegExp _validUsPattern = RegExp(r'^[A-Z][A-Z0-9.\-]{0,11}$');

  /// 将用户输入的代码标准化为 `(market, displaySymbol, tencentCode)`。
  /// 输入无效时返回 `null`。
  static NormalizedSymbol? normalizeSymbol(
    String rawInput, {
    InvestmentMarket? preferredMarket,
  }) {
    final cleaned = rawInput.trim().toUpperCase().replaceAll(' ', '');
    if (cleaned.isEmpty) return null;

    // 1. 显式后缀优先识别：510300.SH / 510300.SS / 159915.SZ / 830799.BJ / 00700.HK / QQQ.US
    if (cleaned.endsWith('.SH') || cleaned.endsWith('.SS')) {
      final code = cleaned.substring(0, cleaned.length - 3);
      if (_digitsOnly.hasMatch(code) && code.length == 6) {
        return NormalizedSymbol(
          market: InvestmentMarket.cn,
          displaySymbol: code,
          tencentCode: 'sh$code',
        );
      }
      return null;
    }
    if (cleaned.endsWith('.SZ')) {
      final code = cleaned.substring(0, cleaned.length - 3);
      if (_digitsOnly.hasMatch(code) && code.length == 6) {
        return NormalizedSymbol(
          market: InvestmentMarket.cn,
          displaySymbol: code,
          tencentCode: 'sz$code',
        );
      }
      return null;
    }
    if (cleaned.endsWith('.BJ')) {
      final code = cleaned.substring(0, cleaned.length - 3);
      if (_digitsOnly.hasMatch(code) && code.length == 6) {
        return NormalizedSymbol(
          market: InvestmentMarket.cn,
          displaySymbol: code,
          tencentCode: 'bj$code',
        );
      }
      return null;
    }
    if (cleaned.endsWith('.HK')) {
      final code = cleaned.substring(0, cleaned.length - 3);
      if (_digitsOnly.hasMatch(code) && code.isNotEmpty && code.length <= 5) {
        final padded = code.padLeft(5, '0');
        return NormalizedSymbol(
          market: InvestmentMarket.hk,
          displaySymbol: padded,
          tencentCode: 'hk$padded',
        );
      }
      return null;
    }
    if (cleaned.endsWith('.US')) {
      final code = cleaned.substring(0, cleaned.length - 3);
      if (_validUsPattern.hasMatch(code)) {
        return NormalizedSymbol(
          market: InvestmentMarket.us,
          displaySymbol: code,
          tencentCode: 'us$code',
        );
      }
      return null;
    }

    // 2. 显式前缀识别：SH510300 / SZ159915 / BJ830799 / HK00700 / US:QQQ / US.QQQ
    if ((cleaned.startsWith('SH') ||
            cleaned.startsWith('SZ') ||
            cleaned.startsWith('BJ')) &&
        cleaned.length == 8 &&
        _digitsOnly.hasMatch(cleaned.substring(2))) {
      final prefix = cleaned.substring(0, 2).toLowerCase();
      final code = cleaned.substring(2);
      return NormalizedSymbol(
        market: InvestmentMarket.cn,
        displaySymbol: code,
        tencentCode: '$prefix$code',
      );
    }
    if (cleaned.startsWith('HK') &&
        cleaned.length >= 3 &&
        cleaned.length <= 7 &&
        _digitsOnly.hasMatch(cleaned.substring(2))) {
      final padded = cleaned.substring(2).padLeft(5, '0');
      return NormalizedSymbol(
        market: InvestmentMarket.hk,
        displaySymbol: padded,
        tencentCode: 'hk$padded',
      );
    }
    if (cleaned.startsWith('US:') || cleaned.startsWith('US.')) {
      final code = cleaned.substring(3);
      if (_validUsPattern.hasMatch(code)) {
        return NormalizedSymbol(
          market: InvestmentMarket.us,
          displaySymbol: code,
          tencentCode: 'us$code',
        );
      }
      return null;
    }

    // 3. 纯数字自动识别：6位 -> A股/ETF，1-5位 -> 港股/ETF
    if (_digitsOnly.hasMatch(cleaned)) {
      if (cleaned.length == 6 && preferredMarket != InvestmentMarket.hk) {
        final prefix = _inferCnExchangePrefix(cleaned);
        return NormalizedSymbol(
          market: InvestmentMarket.cn,
          displaySymbol: cleaned,
          tencentCode: '$prefix$cleaned',
        );
      }
      if (cleaned.length <= 5) {
        final padded = cleaned.padLeft(5, '0');
        return NormalizedSymbol(
          market: InvestmentMarket.hk,
          displaySymbol: padded,
          tencentCode: 'hk$padded',
        );
      }
      return null;
    }

    // 4. 含字母代码 -> 美股/ETF（注意不截断 USB/USO/USMV 等真实代码）
    if (_validUsPattern.hasMatch(cleaned)) {
      return NormalizedSymbol(
        market: InvestmentMarket.us,
        displaySymbol: cleaned,
        tencentCode: 'us$cleaned',
      );
    }

    return null;
  }

  /// A股/ETF 交易所前缀推断。
  static String _inferCnExchangePrefix(String sixDigitCode) {
    final first = sixDigitCode[0];
    if (first == '5' || first == '6' || first == '9') {
      return 'sh';
    }
    if (first == '4' || first == '8') {
      return 'bj';
    }
    return 'sz';
  }

  /// 判断是否为 A股场内 ETF/LOF（通常按 3 位小数展示价格）。
  static bool isCnFundOrEtf(String symbol) {
    if (symbol.length != 6 || !_digitsOnly.hasMatch(symbol)) return false;
    return symbol.startsWith('5') ||
        symbol.startsWith('15') ||
        symbol.startsWith('16') ||
        symbol.startsWith('18');
  }

  /// 按市场和品种格式化最新价。
  static String formatPrice(
    double price,
    InvestmentMarket market,
    String symbol,
  ) {
    if (market == InvestmentMarket.cn && isCnFundOrEtf(symbol)) {
      return price.toStringAsFixed(3);
    }
    if (market == InvestmentMarket.hk && price < 10) {
      return price.toStringAsFixed(3);
    }
    return price.toStringAsFixed(2);
  }

  /// 返回指定市场对应的默认基准指数列表。
  static List<MarketIndexSpec> indicesForMarket(InvestmentMarket market) {
    switch (market) {
      case InvestmentMarket.cn:
        return const [
          MarketIndexSpec(
            label: '上证指数',
            symbol: NormalizedSymbol(
              market: InvestmentMarket.cn,
              displaySymbol: '000001',
              tencentCode: 'sh000001',
            ),
          ),
          MarketIndexSpec(
            label: '创业板指',
            symbol: NormalizedSymbol(
              market: InvestmentMarket.cn,
              displaySymbol: '399006',
              tencentCode: 'sz399006',
            ),
          ),
          MarketIndexSpec(
            label: '沪深300',
            symbol: NormalizedSymbol(
              market: InvestmentMarket.cn,
              displaySymbol: '000300',
              tencentCode: 'sh000300',
            ),
          ),
        ];
      case InvestmentMarket.us:
        return const [
          MarketIndexSpec(
            label: '纳斯达克',
            symbol: NormalizedSymbol(
              market: InvestmentMarket.us,
              displaySymbol: '.IXIC',
              tencentCode: 'us.IXIC',
            ),
          ),
          MarketIndexSpec(
            label: '标普500',
            symbol: NormalizedSymbol(
              market: InvestmentMarket.us,
              displaySymbol: '.INX',
              tencentCode: 'us.INX',
            ),
          ),
          MarketIndexSpec(
            label: '道琼斯',
            symbol: NormalizedSymbol(
              market: InvestmentMarket.us,
              displaySymbol: '.DJI',
              tencentCode: 'us.DJI',
            ),
          ),
        ];
      case InvestmentMarket.hk:
        return const [
          MarketIndexSpec(
            label: '恒生指数',
            symbol: NormalizedSymbol(
              market: InvestmentMarket.hk,
              displaySymbol: 'HSI',
              tencentCode: 'hkHSI',
            ),
          ),
          MarketIndexSpec(
            label: '恒生科技',
            symbol: NormalizedSymbol(
              market: InvestmentMarket.hk,
              displaySymbol: 'HSTECH',
              tencentCode: 'hkHSTECH',
            ),
          ),
          MarketIndexSpec(
            label: '国企指数',
            symbol: NormalizedSymbol(
              market: InvestmentMarket.hk,
              displaySymbol: 'HSCEI',
              tencentCode: 'hkHSCEI',
            ),
          ),
        ];
    }
  }

  /// 拉取指定市场对应的基准指数行情（保持固定展示顺序与简洁名称）。
  Future<List<MarketQuote>> fetchMarketIndices(InvestmentMarket market) async {
    final specs = indicesForMarket(market);
    final quotes = await fetchQuotes(specs.map((s) => s.symbol).toList());
    final ordered = <MarketQuote>[];
    for (final spec in specs) {
      final q = quotes[spec.symbol.cacheKey];
      if (q != null) {
        ordered.add(
          MarketQuote(
            symbol: q.symbol,
            market: q.market,
            tencentCode: q.tencentCode,
            name: spec.label,
            price: q.price,
            prevClose: q.prevClose,
            updatedAt: q.updatedAt,
          ),
        );
      }
    }
    return ordered;
  }

  /// 批量拉取行情，返回 key 为 `NormalizedSymbol.cacheKey`（如 `CN:510300`, `US:QQQ`, `HK:00700`）的映射。
  Future<Map<String, MarketQuote>> fetchQuotes(
    List<NormalizedSymbol> symbols,
  ) async {
    if (symbols.isEmpty) return const {};

    final byTencentCode = <String, NormalizedSymbol>{};
    final requestCodes = <String>[];
    for (final s in symbols) {
      final lower = s.tencentCode.toLowerCase();
      if (!byTencentCode.containsKey(lower)) {
        byTencentCode[lower] = s;
        requestCodes.add(s.tencentCode);
      }
    }

    final uri = Uri.parse(
      'https://qt.gtimg.cn/q=${requestCodes.join(',')}',
    );
    final client = _client ?? http.Client();
    final shouldClose = _client == null;
    try {
      final response = await client.get(
        uri,
        headers: const {
          'User-Agent': 'BeeCount/1.0',
          'Accept': '*/*',
        },
      ).timeout(_timeout);

      if (response.statusCode != 200) {
        throw Exception('行情接口返回 HTTP ${response.statusCode}');
      }

      final body = decodeTencentResponse(response.bodyBytes);
      return parseTencentPayload(body, byTencentCode);
    } finally {
      if (shouldClose) {
        client.close();
      }
    }
  }

  /// 腾讯行情接口默认返回 GBK 编码，解码失败时回退 UTF-8。
  static String decodeTencentResponse(List<int> bytes) {
    try {
      return gbk_bytes.decode(bytes);
    } catch (_) {
      return utf8.decode(bytes, allowMalformed: true);
    }
  }

  /// 纯函数解析腾讯行情响应文本，便于单元测试。
  static Map<String, MarketQuote> parseTencentPayload(
    String payload,
    Map<String, NormalizedSymbol> byTencentCode, {
    DateTime? now,
  }) {
    final timestamp = now ?? DateTime.now();
    final result = <String, MarketQuote>{};

    for (final match in _linePattern.allMatches(payload)) {
      final rawCode = (match.group(1) ?? '').trim().toLowerCase();
      final body = (match.group(2) ?? '').trim();
      if (rawCode.isEmpty || body.isEmpty) continue;

      final normalized = byTencentCode[rawCode];
      if (normalized == null) continue;

      final parts = body.split('~');
      if (parts.length < 5) continue;

      final name = parts[1].trim();
      final lastPrice = double.tryParse(parts[3].trim()) ?? 0.0;
      final prevClose = double.tryParse(parts[4].trim()) ?? 0.0;
      final effectivePrice = lastPrice > 0 ? lastPrice : prevClose;
      if (effectivePrice <= 0) continue;

      result[normalized.cacheKey] = MarketQuote(
        symbol: normalized.displaySymbol,
        market: normalized.market,
        tencentCode: normalized.tencentCode,
        name: name.isNotEmpty ? name : normalized.displaySymbol,
        price: effectivePrice,
        prevClose: prevClose > 0 ? prevClose : effectivePrice,
        updatedAt: timestamp,
      );
    }

    return result;
  }
}
