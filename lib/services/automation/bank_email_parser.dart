/// 银行动账邮件事件类型
enum BankEmailEventKind {
  /// 真实扣款 / 快捷支付 / 消费
  charge,

  /// 预授权冻结
  preAuthHold,

  /// 预授权撤销 / 解冻
  preAuthCancel,

  /// 交易失败 / 被拒绝（必须跳过，不入账）
  failed,

  /// 非消费动账或无法识别（跳过）
  ignored,
}

/// 解析后的结构化银行动账邮件事件
class ParsedBankEmailEvent {
  final String messageId;
  final String sender;
  final String bankName;
  final String? cardLast4;
  final BankEmailEventKind kind;
  final double? amount;
  final String currency;
  final String? merchant;
  final String? paymentChannel;
  final DateTime happenedAt;
  final String? skipReason;

  const ParsedBankEmailEvent({
    required this.messageId,
    required this.sender,
    required this.bankName,
    required this.kind,
    required this.happenedAt,
    this.cardLast4,
    this.amount,
    this.currency = 'CNY',
    this.merchant,
    this.paymentChannel,
    this.skipReason,
  });

  /// 供本地展示或合并备注使用的简洁商户名
  String get displayMerchant {
    final m = (merchant ?? '').trim();
    if (m.isNotEmpty) return m;
    final ch = (paymentChannel ?? '').trim();
    if (ch.isNotEmpty) return '$ch消费';
    return '$bankName消费';
  }
}

/// 银行动账邮件本地解析器（纯 Dart，零副作用）
///
/// 针对已支持的银行（招商银行一卡通、众安银行 ZA Bank 及通用银行消费邮件）
/// 进行精确分类与字段提取，区分：
/// - 真实消费 / 快捷支付
/// - 预授权冻结
/// - 预授权撤销
/// - 交易失败（直接跳过）
class BankEmailParser {
  static const List<String> defaultSenders = [
    '95555@message.cmbchina.com',
    'notification@service.bank.za.group',
  ];

  static final RegExp _styleScriptRegex = RegExp(
    r'<(style|script)\b[^>]*>[\s\S]*?</\1>',
    caseSensitive: false,
  );
  static final RegExp _blockBreakRegex = RegExp(
    r'<(?:br\s*/?|/p|/div|/tr|/li|/h[1-6])>',
    caseSensitive: false,
  );
  static final RegExp _htmlTagRegex = RegExp(r'<[^>]+>');
  static final RegExp _multiSpaceRegex = RegExp(r'[ \t]+');
  static final RegExp _multiNewlineRegex = RegExp(r'\n{2,}');

  static final RegExp _zaCardRegex =
      RegExp(r'ZA\s*Card\s*[（(](\d{4})[）)]', caseSensitive: false);
  static final RegExp _isoDateTimeRegex =
      RegExp(r'(\d{4})-(\d{2})-(\d{2})\s+(\d{2}):(\d{2})(?::(\d{2}))?');
  static final RegExp _zaAmountRegex = RegExp(
    r'(?:消费金额|交易金额|金额|消费)\s*[：:]?\s*([A-Z]{3})\s*([0-9][0-9,]*(?:\.[0-9]{1,2})?)',
    caseSensitive: false,
  );
  static final RegExp _genericIsoAmountRegex =
      RegExp(r'\b([A-Z]{3})\s*([0-9][0-9,]*(?:\.[0-9]{1,2})?)\b');
  static final RegExp _zaMerchantRegex =
      RegExp(r'(?:消费商户|商户)[：:]\s*([^\r\n]+)');

  static final RegExp _cmbCardRegex = RegExp(r'(?:您账户|尾号)\s*(\d{4})');
  static final RegExp _cnMonthDayTimeRegex =
      RegExp(r'(\d{1,2})月(\d{1,2})日\s*(\d{1,2}):(\d{2})');
  static final RegExp _cmbPreAuthMerchantRegex =
      RegExp(r'在\s*(.+?)\s*(?:预授权冻结|消费授权冻结|预授权)');
  static final RegExp _cmbPreAuthAmountRegex = RegExp(
    r'预授权冻结\s*([A-Z]{3})?\s*([0-9][0-9,]*(?:\.[0-9]{1,2})?)',
    caseSensitive: false,
  );
  static final RegExp _rmbAmountRegex = RegExp(
    r'人民币\s*([0-9][0-9,]*(?:\.[0-9]{1,2})?)',
  );
  static final RegExp _cmbChargeMerchantRegex = RegExp(
    r'在\s*(.+?)\s*(?:快捷支付|消费|支取|扣款|支付|刷卡)',
  );
  static final RegExp _cmbChargeAmountRegex = RegExp(
    r'(?:快捷支付|消费|支取|扣款|支付|刷卡)\s*(?:人民币)?\s*([A-Z]{3})?\s*([0-9][0-9,]*(?:\.[0-9]{1,2})?)\s*元?',
    caseSensitive: false,
  );
  static final RegExp _yuanAmountRegex =
      RegExp(r'([0-9][0-9,]*(?:\.[0-9]{1,2})?)\s*元');

  static const List<String> _failureKeywords = [
    '交易失败',
    '扣款失败',
    '支付失败',
    '消费失败',
    '已被拒绝',
    '而被拒绝',
    '被拒绝',
    '余额不足',
    'transaction failed',
    'payment failed',
    'declined',
  ];

  /// 将邮件 HTML 正文清洗为可读纯文本
  static String stripHtml(String raw) {
    if (raw.isEmpty) return '';
    var text = raw
        .replaceAll(_styleScriptRegex, ' ')
        .replaceAll(_blockBreakRegex, '\n')
        .replaceAll(_htmlTagRegex, ' ')
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n');
    text = text.replaceAll(_multiSpaceRegex, ' ');
    text = text
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .join('\n');
    return text.replaceAll(_multiNewlineRegex, '\n').trim();
  }

  /// 判断发件人是否命中用户配置的发件人白名单（支持完整邮箱或域名后缀）
  static bool matchesAllowedSender(String sender, List<String> allowedSenders) {
    final normalized = sender.trim().toLowerCase();
    if (normalized.isEmpty) return false;
    for (final rawRule in allowedSenders) {
      final rule = rawRule.trim().toLowerCase();
      if (rule.isEmpty) continue;
      if (normalized == rule) return true;
      if (rule.startsWith('@') && normalized.endsWith(rule)) return true;
      if (!rule.contains('@') && normalized.endsWith('@$rule')) return true;
      if (normalized.contains(rule)) return true;
    }
    return false;
  }

  /// 解析一封银行邮件
  static ParsedBankEmailEvent parse({
    required String messageId,
    required String sender,
    required String subject,
    required String body,
    required DateTime receivedAt,
  }) {
    final cleanSubject = subject.trim();
    final cleanBody = stripHtml(body);
    final combined = '$cleanSubject\n$cleanBody';
    final lowerSender = sender.trim().toLowerCase();
    final lowerCombined = combined.toLowerCase();

    final isZaBank = lowerSender.contains('bank.za.group') ||
        lowerCombined.contains('za card') ||
        combined.contains('众安银行');
    if (isZaBank) {
      return _parseZaBank(
        messageId: messageId,
        sender: sender,
        subject: cleanSubject,
        body: cleanBody,
        receivedAt: receivedAt,
      );
    }

    final isCmb = lowerSender.contains('cmbchina.com') ||
        cleanSubject.contains('一卡通') ||
        combined.contains('招商银行') ||
        cleanBody.contains('您账户');
    if (isCmb) {
      return _parseCmb(
        messageId: messageId,
        sender: sender,
        subject: cleanSubject,
        body: cleanBody,
        receivedAt: receivedAt,
      );
    }

    return _parseGenericBank(
      messageId: messageId,
      sender: sender,
      subject: cleanSubject,
      body: cleanBody,
      receivedAt: receivedAt,
    );
  }

  static ParsedBankEmailEvent _parseZaBank({
    required String messageId,
    required String sender,
    required String subject,
    required String body,
    required DateTime receivedAt,
  }) {
    final combined = '$subject\n$body';
    final cardLast4 = _zaCardRegex.firstMatch(combined)?.group(1);

    if (_containsFailureKeyword(combined)) {
      return ParsedBankEmailEvent(
        messageId: messageId,
        sender: sender,
        bankName: '众安银行',
        cardLast4: cardLast4,
        kind: BankEmailEventKind.failed,
        happenedAt: receivedAt,
        skipReason: '众安银行交易失败通知',
      );
    }

    final happenedAt = _parseIsoDateTime(body) ?? receivedAt;

    String currency = 'HKD';
    double? amount;
    final amountMatch = _zaAmountRegex.firstMatch(body) ??
        _genericIsoAmountRegex.firstMatch(body);
    if (amountMatch != null) {
      currency = amountMatch.group(1)!.toUpperCase();
      amount = _parseAmount(amountMatch.group(2));
    }

    final merchant = _zaMerchantRegex.firstMatch(body)?.group(1)?.trim();

    if (amount == null || amount <= 0) {
      return ParsedBankEmailEvent(
        messageId: messageId,
        sender: sender,
        bankName: '众安银行',
        cardLast4: cardLast4,
        kind: BankEmailEventKind.ignored,
        happenedAt: happenedAt,
        skipReason: '未提取到有效消费金额',
      );
    }

    return ParsedBankEmailEvent(
      messageId: messageId,
      sender: sender,
      bankName: '众安银行',
      cardLast4: cardLast4,
      kind: BankEmailEventKind.charge,
      amount: amount,
      currency: currency,
      merchant: merchant,
      happenedAt: happenedAt,
    );
  }

  static ParsedBankEmailEvent _parseCmb({
    required String messageId,
    required String sender,
    required String subject,
    required String body,
    required DateTime receivedAt,
  }) {
    final combined = '$subject\n$body';
    final cardLast4 = _cmbCardRegex.firstMatch(body)?.group(1);
    final happenedAt = _parseCnMonthDayTime(body, receivedAt) ?? receivedAt;

    if (_containsFailureKeyword(combined)) {
      return ParsedBankEmailEvent(
        messageId: messageId,
        sender: sender,
        bankName: '招商银行',
        cardLast4: cardLast4,
        kind: BankEmailEventKind.failed,
        happenedAt: happenedAt,
        skipReason: '招商银行交易失败通知',
      );
    }

    // 1. 预授权撤销 / 解冻
    final isPreAuthCancel = body.contains('撤销') &&
        (body.contains('授权') || body.contains('冻结'));
    if (isPreAuthCancel) {
      final (currency, amount) = _extractCmbCancelAmount(body);
      return ParsedBankEmailEvent(
        messageId: messageId,
        sender: sender,
        bankName: '招商银行',
        cardLast4: cardLast4,
        kind: amount != null && amount > 0
            ? BankEmailEventKind.preAuthCancel
            : BankEmailEventKind.ignored,
        amount: amount,
        currency: currency,
        happenedAt: happenedAt,
        skipReason: amount != null && amount > 0 ? null : '预授权撤销邮件未提取到金额',
      );
    }

    // 2. 预授权冻结
    final isPreAuthHold = body.contains('预授权冻结') ||
        body.contains('消费授权冻结') ||
        (body.contains('预授权') && body.contains('冻结'));
    if (isPreAuthHold) {
      final merchant =
          _cmbPreAuthMerchantRegex.firstMatch(body)?.group(1)?.trim();
      final (currency, amount) = _extractCmbPreAuthAmount(body);
      return ParsedBankEmailEvent(
        messageId: messageId,
        sender: sender,
        bankName: '招商银行',
        cardLast4: cardLast4,
        kind: amount != null && amount > 0
            ? BankEmailEventKind.preAuthHold
            : BankEmailEventKind.ignored,
        amount: amount,
        currency: currency,
        merchant: merchant,
        happenedAt: happenedAt,
        skipReason: amount != null && amount > 0 ? null : '预授权冻结邮件未提取到金额',
      );
    }

    // 3. 真实消费 / 快捷支付
    final hasChargeKeyword = body.contains('快捷支付') ||
        body.contains('消费') ||
        body.contains('支付') ||
        body.contains('扣款') ||
        body.contains('支取') ||
        body.contains('刷卡');
    if (!hasChargeKeyword) {
      return ParsedBankEmailEvent(
        messageId: messageId,
        sender: sender,
        bankName: '招商银行',
        cardLast4: cardLast4,
        kind: BankEmailEventKind.ignored,
        happenedAt: happenedAt,
        skipReason: '非消费支出类动账通知',
      );
    }

    final rawMerchant =
        _cmbChargeMerchantRegex.firstMatch(body)?.group(1)?.trim();
    final (channel, merchant) = _splitChannelAndMerchant(rawMerchant);

    String currency = 'CNY';
    double? amount;
    final chargeMatch = _cmbChargeAmountRegex.firstMatch(body);
    if (chargeMatch != null) {
      final iso = chargeMatch.group(1);
      if (iso != null && iso.isNotEmpty) {
        currency = iso.toUpperCase();
      }
      amount = _parseAmount(chargeMatch.group(2));
    } else {
      final rmbMatch = _rmbAmountRegex.firstMatch(body);
      if (rmbMatch != null) {
        amount = _parseAmount(rmbMatch.group(1));
      } else {
        final yuanMatch = _yuanAmountRegex.firstMatch(body);
        if (yuanMatch != null) {
          amount = _parseAmount(yuanMatch.group(1));
        }
      }
    }

    if (amount == null || amount <= 0) {
      return ParsedBankEmailEvent(
        messageId: messageId,
        sender: sender,
        bankName: '招商银行',
        cardLast4: cardLast4,
        kind: BankEmailEventKind.ignored,
        happenedAt: happenedAt,
        skipReason: '未提取到有效消费金额',
      );
    }

    return ParsedBankEmailEvent(
      messageId: messageId,
      sender: sender,
      bankName: '招商银行',
      cardLast4: cardLast4,
      kind: BankEmailEventKind.charge,
      amount: amount,
      currency: currency,
      merchant: merchant,
      paymentChannel: channel,
      happenedAt: happenedAt,
    );
  }

  static ParsedBankEmailEvent _parseGenericBank({
    required String messageId,
    required String sender,
    required String subject,
    required String body,
    required DateTime receivedAt,
  }) {
    final combined = '$subject\n$body';
    if (_containsFailureKeyword(combined)) {
      return ParsedBankEmailEvent(
        messageId: messageId,
        sender: sender,
        bankName: '银行卡',
        kind: BankEmailEventKind.failed,
        happenedAt: receivedAt,
        skipReason: '银行交易失败通知',
      );
    }
    final cardLast4 = _cmbCardRegex.firstMatch(combined)?.group(1);
    final isoMatch = _genericIsoAmountRegex.firstMatch(body);
    final yuanMatch = _yuanAmountRegex.firstMatch(body);
    final amount = isoMatch != null
        ? _parseAmount(isoMatch.group(2))
        : _parseAmount(yuanMatch?.group(1));
    final currency = isoMatch?.group(1)?.toUpperCase() ?? 'CNY';

    if (amount == null || amount <= 0) {
      return ParsedBankEmailEvent(
        messageId: messageId,
        sender: sender,
        bankName: '银行卡',
        cardLast4: cardLast4,
        kind: BankEmailEventKind.ignored,
        happenedAt: receivedAt,
        skipReason: '未识别到有效消费金额',
      );
    }
    return ParsedBankEmailEvent(
      messageId: messageId,
      sender: sender,
      bankName: '银行卡',
      cardLast4: cardLast4,
      kind: BankEmailEventKind.charge,
      amount: amount,
      currency: currency,
      merchant: subject.isNotEmpty ? subject : null,
      happenedAt: receivedAt,
    );
  }

  static bool _containsFailureKeyword(String text) {
    final lower = text.toLowerCase();
    for (final kw in _failureKeywords) {
      if (lower.contains(kw)) return true;
    }
    return false;
  }

  static (String, double?) _extractCmbPreAuthAmount(String body) {
    final preMatch = _cmbPreAuthAmountRegex.firstMatch(body);
    if (preMatch != null) {
      final iso = preMatch.group(1)?.toUpperCase();
      final amt = _parseAmount(preMatch.group(2));
      if (amt != null && amt > 0) {
        return (iso != null && iso.isNotEmpty ? iso : 'CNY', amt);
      }
    }
    final rmbMatch = _rmbAmountRegex.firstMatch(body);
    if (rmbMatch != null) {
      return ('CNY', _parseAmount(rmbMatch.group(1)));
    }
    return ('CNY', null);
  }

  static (String, double?) _extractCmbCancelAmount(String body) {
    final rmbMatch = _rmbAmountRegex.firstMatch(body);
    if (rmbMatch != null) {
      return ('CNY', _parseAmount(rmbMatch.group(1)));
    }
    final isoMatch = _genericIsoAmountRegex.firstMatch(body);
    if (isoMatch != null) {
      return (
        isoMatch.group(1)!.toUpperCase(),
        _parseAmount(isoMatch.group(2)),
      );
    }
    final yuanMatch = _yuanAmountRegex.firstMatch(body);
    if (yuanMatch != null) {
      return ('CNY', _parseAmount(yuanMatch.group(1)));
    }
    return ('CNY', null);
  }

  static (String?, String?) _splitChannelAndMerchant(String? raw) {
    if (raw == null || raw.trim().isEmpty) return (null, null);
    final trimmed = raw.trim();
    const channelPrefixes = [
      ('支付宝', '支付宝'),
      ('财付通', '微信'),
      ('微信支付', '微信'),
      ('微信', '微信'),
      ('云闪付', '云闪付'),
      ('美团支付', '美团'),
      ('京东支付', '京东'),
    ];
    for (final (prefix, canonical) in channelPrefixes) {
      if (trimmed.startsWith(prefix)) {
        var rest = trimmed.substring(prefix.length).trim();
        if (rest.startsWith('-') ||
            rest.startsWith('—') ||
            rest.startsWith(':') ||
            rest.startsWith('：')) {
          rest = rest.substring(1).trim();
        }
        return (canonical, rest.isNotEmpty ? rest : trimmed);
      }
    }
    return (null, trimmed);
  }

  static DateTime? _parseIsoDateTime(String text) {
    final m = _isoDateTimeRegex.firstMatch(text);
    if (m == null) return null;
    final year = int.tryParse(m.group(1)!);
    final month = int.tryParse(m.group(2)!);
    final day = int.tryParse(m.group(3)!);
    final hour = int.tryParse(m.group(4)!);
    final minute = int.tryParse(m.group(5)!);
    final second = m.group(6) != null ? int.tryParse(m.group(6)!) ?? 0 : 0;
    if (year == null ||
        month == null ||
        day == null ||
        hour == null ||
        minute == null) {
      return null;
    }
    return DateTime(year, month, day, hour, minute, second);
  }

  static DateTime? _parseCnMonthDayTime(String text, DateTime reference) {
    final m = _cnMonthDayTimeRegex.firstMatch(text);
    if (m == null) return null;
    final month = int.tryParse(m.group(1)!);
    final day = int.tryParse(m.group(2)!);
    final hour = int.tryParse(m.group(3)!);
    final minute = int.tryParse(m.group(4)!);
    if (month == null || day == null || hour == null || minute == null) {
      return null;
    }
    var year = reference.year;
    // 跨年邮件兜底：1 月收到 12 月底的交易通知
    if (reference.month == 1 && month == 12) {
      year -= 1;
    }
    return DateTime(year, month, day, hour, minute);
  }

  static double? _parseAmount(String? raw) {
    if (raw == null) return null;
    return double.tryParse(raw.replaceAll(',', '').trim());
  }
}
