import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../ai/providers/ai_provider_config.dart';
import '../../ai/providers/ai_provider_manager.dart';
import '../../data/db.dart';
import '../../providers.dart';
import '../system/logger_service.dart';
import 'auto_billing_service.dart';
import 'bank_email_parser.dart';

/// 本地追踪的未结清预授权冻结记录
class PreAuthHoldRecord {
  final int transactionId;
  final String bankName;
  final String? cardLast4;
  final double amount;
  final String currency;
  final String merchant;
  final DateTime happenedAt;

  const PreAuthHoldRecord({
    required this.transactionId,
    required this.bankName,
    required this.amount,
    required this.currency,
    required this.merchant,
    required this.happenedAt,
    this.cardLast4,
  });

  Map<String, dynamic> toJson() => {
        'transactionId': transactionId,
        'bankName': bankName,
        'cardLast4': cardLast4,
        'amount': amount,
        'currency': currency,
        'merchant': merchant,
        'happenedAt': happenedAt.toIso8601String(),
      };

  factory PreAuthHoldRecord.fromJson(Map<String, dynamic> json) {
    return PreAuthHoldRecord(
      transactionId: (json['transactionId'] as num).toInt(),
      bankName: (json['bankName'] ?? '').toString(),
      cardLast4: json['cardLast4']?.toString(),
      amount: (json['amount'] as num).toDouble(),
      currency: (json['currency'] ?? 'CNY').toString(),
      merchant: (json['merchant'] ?? '').toString(),
      happenedAt: DateTime.tryParse((json['happenedAt'] ?? '').toString()) ??
          DateTime.now(),
    );
  }
}

/// Outlook 邮件同步结果汇总
class OutlookSyncSummary {
  final int fetchedCount;
  final int createdCount;
  final int linkedCardCount;
  final int mergedPreAuthCount;
  final int cancelledPreAuthCount;
  final int skippedCount;
  final String? error;

  const OutlookSyncSummary({
    this.fetchedCount = 0,
    this.createdCount = 0,
    this.linkedCardCount = 0,
    this.mergedPreAuthCount = 0,
    this.cancelledPreAuthCount = 0,
    this.skippedCount = 0,
    this.error,
  });

  bool get ok => error == null;

  int get totalActionCount =>
      createdCount +
      linkedCardCount +
      mergedPreAuthCount +
      cancelledPreAuthCount;
}

/// Outlook 邮箱直连自动记账与银行卡关联服务（Microsoft Graph OAuth 2.0 + PKCE）
///
/// 不依赖手机端任何邮箱客户端，通过 Graph REST API 直接读取指定银行发件人的动账邮件：
/// 1. 众安银行交易失败邮件自动识别跳过；
/// 2. 招商银行预授权冻结自动打标入账，撤销邮件自动删除冻结记录，真实扣款自动合并；
/// 3. 微信/支付宝快捷支付关联：查本地 5 分钟内同金额支出，自动改绑为对应银行卡账户。
class OutlookMailBillingService {
  /// 公开发布包默认留空，由用户在设置页填入自己的 Azure 应用程序(客户端) ID；
  /// 个人自编译时也支持通过 `--dart-define=OUTLOOK_CLIENT_ID=<your-id>` 注入。
  static const String defaultClientId =
      String.fromEnvironment('OUTLOOK_CLIENT_ID', defaultValue: '');
  static const String redirectUri = 'beecount://auth/outlook';
  static const String _scopes =
      'openid profile offline_access User.Read Mail.Read';
  static const String _authorizeEndpoint =
      'https://login.microsoftonline.com/common/oauth2/v2.0/authorize';
  static const String _tokenEndpoint =
      'https://login.microsoftonline.com/common/oauth2/v2.0/token';
  static const String _graphMessagesEndpoint =
      'https://graph.microsoft.com/v1.0/me/messages';
  static const String _graphMeEndpoint =
      'https://graph.microsoft.com/v1.0/me?\$select=mail,userPrincipalName';

  static const String preAuthNotePrefix = '[预授权冻结] ';

  // SharedPreferences keys
  static const _kEnabled = 'outlook_mail_billing_enabled';
  static const _kClientId = 'outlook_mail_client_id';
  static const _kUserEmail = 'outlook_mail_user_email';
  static const _kAccessToken = 'outlook_mail_access_token';
  static const _kRefreshToken = 'outlook_mail_refresh_token';
  static const _kExpiresAtMs = 'outlook_mail_expires_at_ms';
  static const _kPkceVerifier = 'outlook_mail_pkce_verifier';
  static const _kOAuthState = 'outlook_mail_oauth_state';
  static const _kAllowedSenders = 'outlook_mail_allowed_senders';
  static const _kCardBindings = 'outlook_mail_card_bindings';
  static const _kProcessedIds = 'outlook_mail_processed_ids';
  static const _kPreAuthRecords = 'outlook_mail_preauth_records';
  static const _kRecentLogs = 'outlook_mail_recent_logs';
  static const _kLastSyncMs = 'outlook_mail_last_sync_ms';

  static const int _maxProcessedIds = 200;
  static const int _maxLogs = 25;

  final ProviderContainer _container;
  final http.Client _httpClient;
  late final AutoBillingService _autoBillingService;

  bool _syncing = false;
  final List<Timer> _scheduledTimers = [];

  static OutlookMailBillingService? _instance;

  factory OutlookMailBillingService(
    ProviderContainer container, {
    http.Client? httpClient,
  }) {
    if (httpClient != null) {
      return OutlookMailBillingService._internal(container, httpClient);
    }
    _instance ??= OutlookMailBillingService._internal(container, http.Client());
    return _instance!;
  }

  OutlookMailBillingService._internal(this._container, this._httpClient) {
    _autoBillingService = AutoBillingService(_container);
  }

  Future<bool> isEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_kEnabled) ?? false;
  }

  Future<void> setEnabled(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kEnabled, enabled);
    await _appendLog(enabled ? '已开启 Outlook 银行邮件自动记账' : '已关闭 Outlook 银行邮件自动记账');
  }

  Future<String> getClientId() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(_kClientId)?.trim();
    return (saved != null && saved.isNotEmpty) ? saved : defaultClientId;
  }

  Future<bool> setClientId(String clientId) async {
    final prefs = await SharedPreferences.getInstance();
    final trimmed = clientId.trim();
    final previous = (prefs.getString(_kClientId) ?? '').trim();
    await prefs.setString(_kClientId, trimmed);
    final hadAuth = (prefs.getString(_kRefreshToken)?.isNotEmpty == true) ||
        (prefs.getString(_kAccessToken)?.isNotEmpty == true);
    if (hadAuth && previous.isNotEmpty && previous != trimmed) {
      await prefs.remove(_kAccessToken);
      await prefs.remove(_kRefreshToken);
      await prefs.remove(_kExpiresAtMs);
      await prefs.remove(_kUserEmail);
      await prefs.setBool(_kEnabled, false);
      await _appendLog('已更换 Azure 客户端 ID，旧授权已清除，请重新登录授权 Outlook');
      return true;
    }
    return false;
  }

  Future<String?> getUserEmail() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_kUserEmail);
  }

  Future<bool> isAuthorized() async {
    final prefs = await SharedPreferences.getInstance();
    final refresh = prefs.getString(_kRefreshToken);
    final access = prefs.getString(_kAccessToken);
    return (refresh != null && refresh.isNotEmpty) ||
        (access != null && access.isNotEmpty);
  }

  Future<List<String>> getAllowedSenders() async {
    final prefs = await SharedPreferences.getInstance();
    final stored = prefs.getStringList(_kAllowedSenders);
    if (stored == null || stored.isEmpty) {
      return List<String>.from(BankEmailParser.defaultSenders);
    }
    return stored;
  }

  Future<void> setAllowedSenders(List<String> senders) async {
    final cleaned = senders
        .map((s) => s.trim().toLowerCase())
        .where((s) => s.isNotEmpty)
        .toSet()
        .toList();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_kAllowedSenders, cleaned);
  }

  /// 获取「卡号尾号 -> BeeCount 账户 ID」映射
  Future<Map<String, int>> getCardAccountBindings() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kCardBindings);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      return decoded.map(
        (key, value) => MapEntry(key.trim(), (value as num).toInt()),
      );
    } catch (_) {
      return {};
    }
  }

  Future<void> setCardAccountBinding(String cardLast4, int? accountId) async {
    final key = cardLast4.trim();
    if (key.isEmpty) return;
    final map = await getCardAccountBindings();
    if (accountId == null) {
      map.remove(key);
    } else {
      map[key] = accountId;
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kCardBindings, jsonEncode(map));
  }

  Future<List<String>> getRecentLogs() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getStringList(_kRecentLogs) ?? const [];
  }

  Future<DateTime?> getLastSyncTime() async {
    final prefs = await SharedPreferences.getInstance();
    final ms = prefs.getInt(_kLastSyncMs);
    return ms != null ? DateTime.fromMillisecondsSinceEpoch(ms) : null;
  }

  /// 发起 Microsoft OAuth 2.0 + PKCE 登录授权（拉起系统浏览器）
  Future<bool> startAuthorization({String? clientIdOverride}) async {
    final clientId = (clientIdOverride?.trim().isNotEmpty == true)
        ? clientIdOverride!.trim()
        : await getClientId();
    if (clientId.isEmpty) {
      await _appendLog('授权中止：尚未配置 Azure 应用程序(客户端) ID');
      return false;
    }
    await setClientId(clientId);

    final verifier = _randomUrlSafeString(64);
    final challenge = base64UrlEncode(sha256.convert(utf8.encode(verifier)).bytes)
        .replaceAll('=', '');
    final state = _randomUrlSafeString(24);

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kPkceVerifier, verifier);
    await prefs.setString(_kOAuthState, state);

    final authUri = Uri.parse(_authorizeEndpoint).replace(queryParameters: {
      'client_id': clientId,
      'response_type': 'code',
      'redirect_uri': redirectUri,
      'response_mode': 'query',
      'scope': _scopes,
      'state': state,
      'code_challenge': challenge,
      'code_challenge_method': 'S256',
      'prompt': 'select_account',
    });

    await _appendLog('正在打开微软登录页进行 Outlook 授权...');
    return launchUrl(authUri, mode: LaunchMode.externalApplication);
  }

  /// 处理系统回调 `beecount://auth/outlook?code=...&state=...`
  Future<({bool ok, String message})> handleAuthCallback(Uri uri) async {
    final error = uri.queryParameters['error'];
    if (error != null && error.isNotEmpty) {
      final desc = uri.queryParameters['error_description'] ?? error;
      await _appendLog('Outlook 授权失败: $desc');
      return (ok: false, message: 'Outlook 授权失败: $desc');
    }

    final code = uri.queryParameters['code'];
    final returnedState = uri.queryParameters['state'];
    if (code == null || code.isEmpty) {
      return (ok: false, message: '未收到授权码');
    }

    final prefs = await SharedPreferences.getInstance();
    final expectedState = prefs.getString(_kOAuthState);
    final verifier = prefs.getString(_kPkceVerifier);
    if (expectedState != null &&
        expectedState.isNotEmpty &&
        returnedState != expectedState) {
      await _appendLog('Outlook 授权 state 校验失败');
      return (ok: false, message: '授权状态校验失败，请重试');
    }
    if (verifier == null || verifier.isEmpty) {
      return (ok: false, message: 'PKCE 校验信息已过期，请重新点击授权');
    }

    final clientId = await getClientId();
    try {
      final resp = await _httpClient.post(
        Uri.parse(_tokenEndpoint),
        headers: {'Content-Type': 'application/x-www-form-urlencoded'},
        body: {
          'client_id': clientId,
          'grant_type': 'authorization_code',
          'code': code,
          'redirect_uri': redirectUri,
          'code_verifier': verifier,
          'scope': _scopes,
        },
      );
      if (resp.statusCode != 200) {
        logger.warning('OutlookMail', '换取 token 失败(${resp.statusCode}): ${resp.body}');
        await _appendLog('换取访问令牌失败(${resp.statusCode})');
        return (ok: false, message: '换取令牌失败(${resp.statusCode})');
      }

      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      await _saveTokenResponse(prefs, data);
      await prefs.remove(_kPkceVerifier);
      await prefs.remove(_kOAuthState);

      final email = await _fetchUserEmail(data['access_token'] as String);
      if (email != null && email.isNotEmpty) {
        await prefs.setString(_kUserEmail, email);
      }
      await prefs.setBool(_kEnabled, true);
      await _appendLog('Outlook 授权成功${email != null ? " ($email)" : ""}');
      return (
        ok: true,
        message: email != null ? 'Outlook 已授权：$email' : 'Outlook 授权成功',
      );
    } catch (e, st) {
      logger.error('OutlookMail', 'Outlook 授权回调处理异常', e, st);
      await _appendLog('Outlook 授权异常: $e');
      return (ok: false, message: 'Outlook 授权异常: $e');
    }
  }

  /// 退出 Outlook 授权并清除本地令牌
  Future<void> disconnect() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kAccessToken);
    await prefs.remove(_kRefreshToken);
    await prefs.remove(_kExpiresAtMs);
    await prefs.remove(_kUserEmail);
    await prefs.setBool(_kEnabled, false);
    await _appendLog('已断开 Outlook 邮箱授权');
  }

  /// 微信/支付宝通知刚入账后延迟触发查邮，将银行卡自动回填到该笔交易
  void schedulePostNotificationSync() {
    for (final delay in const [Duration(seconds: 10), Duration(seconds: 35)]) {
      late final Timer timer;
      timer = Timer(delay, () async {
        _scheduledTimers.remove(timer);
        if (await isEnabled() && await isAuthorized()) {
          await syncRecentEmails(lookback: const Duration(minutes: 10));
        }
      });
      _scheduledTimers.add(timer);
    }
  }

  /// 拉取最近银行动账邮件并完成记账 / 银行卡关联 / 预授权合并与撤销
  Future<OutlookSyncSummary> syncRecentEmails({
    Duration lookback = const Duration(days: 3),
    int maxMessages = 30,
  }) async {
    if (_syncing) {
      return const OutlookSyncSummary();
    }
    _syncing = true;
    try {
      final token = await _getValidAccessToken();
      if (token == null) {
        return const OutlookSyncSummary(error: 'Outlook 未授权或登录已失效，请重新授权');
      }

      final sinceUtc = DateTime.now().toUtc().subtract(lookback);
      final isoSince = sinceUtc.toIso8601String();
      final uri = Uri.parse(_graphMessagesEndpoint).replace(queryParameters: {
        '\$top': '$maxMessages',
        '\$orderby': 'receivedDateTime desc',
        '\$filter': 'receivedDateTime ge $isoSince',
        '\$select': 'id,subject,from,receivedDateTime,bodyPreview,body',
      });

      final resp = await _httpClient.get(
        uri,
        headers: {
          'Authorization': 'Bearer $token',
          'Accept': 'application/json',
        },
      );
      if (resp.statusCode == 401) {
        await _appendLog('Outlook 访问令牌已失效(401)，请重新登录授权');
        return const OutlookSyncSummary(error: 'Outlook 授权已过期，请重新登录');
      }
      if (resp.statusCode != 200) {
        logger.warning('OutlookMail', '拉取邮件失败(${resp.statusCode}): ${resp.body}');
        await _appendLog('拉取 Outlook 邮件失败(${resp.statusCode})');
        return OutlookSyncSummary(error: '拉取邮件失败(${resp.statusCode})');
      }

      final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
      final rawList = (decoded['value'] as List<dynamic>? ?? const []);
      final allowedSenders = await getAllowedSenders();
      final prefs = await SharedPreferences.getInstance();
      final processedIds =
          (prefs.getStringList(_kProcessedIds) ?? const <String>[]).toSet();

      // 按时间从旧到新处理，确保同一批里的「预授权冻结」先于「撤销/真实扣款」处理
      final items = rawList
          .whereType<Map<String, dynamic>>()
          .toList()
          .reversed
          .toList();

      var fetched = 0;
      var created = 0;
      var linked = 0;
      var mergedPreAuth = 0;
      var cancelledPreAuth = 0;
      var skipped = 0;

      for (final msg in items) {
        final id = (msg['id'] ?? '').toString();
        if (id.isEmpty || processedIds.contains(id)) continue;

        final fromObj = msg['from'] as Map<String, dynamic>?;
        final emailObj = fromObj?['emailAddress'] as Map<String, dynamic>?;
        final sender = (emailObj?['address'] ?? '').toString().trim();
        if (!BankEmailParser.matchesAllowedSender(sender, allowedSenders)) {
          continue;
        }
        fetched++;

        final subject = (msg['subject'] ?? '').toString();
        final bodyObj = msg['body'] as Map<String, dynamic>?;
        final bodyContent = (bodyObj?['content'] ?? '').toString();
        final bodyPreview = (msg['bodyPreview'] ?? '').toString();
        final receivedAt =
            DateTime.tryParse((msg['receivedDateTime'] ?? '').toString())
                    ?.toLocal() ??
                DateTime.now();

        final event = BankEmailParser.parse(
          messageId: id,
          sender: sender,
          subject: subject,
          body: bodyContent.isNotEmpty ? bodyContent : bodyPreview,
          receivedAt: receivedAt,
        );

        final outcome = await _reconcileEvent(event);
        switch (outcome) {
          case _ReconcileOutcome.created:
            created++;
          case _ReconcileOutcome.linkedCard:
            linked++;
          case _ReconcileOutcome.mergedPreAuth:
            mergedPreAuth++;
          case _ReconcileOutcome.cancelledPreAuth:
            cancelledPreAuth++;
          case _ReconcileOutcome.skipped:
            skipped++;
        }

        processedIds.add(id);
      }

      // 持久化已处理邮件 ID（保留最近 200 条）
      final idList = processedIds.toList();
      final trimmedIds = idList.length > _maxProcessedIds
          ? idList.sublist(idList.length - _maxProcessedIds)
          : idList;
      await prefs.setStringList(_kProcessedIds, trimmedIds);
      await prefs.setInt(_kLastSyncMs, DateTime.now().millisecondsSinceEpoch);

      if (fetched > 0) {
        await _appendLog(
          '同步完成：匹配$fetched封（新建$created / 关联银行卡$linked / 合并预授权$mergedPreAuth / 撤销预授权$cancelledPreAuth / 跳过$skipped）',
        );
      }
      return OutlookSyncSummary(
        fetchedCount: fetched,
        createdCount: created,
        linkedCardCount: linked,
        mergedPreAuthCount: mergedPreAuth,
        cancelledPreAuthCount: cancelledPreAuth,
        skippedCount: skipped,
      );
    } catch (e, st) {
      logger.error('OutlookMail', '同步 Outlook 银行邮件异常', e, st);
      await _appendLog('同步异常: $e');
      return OutlookSyncSummary(error: '同步异常: $e');
    } finally {
      _syncing = false;
    }
  }

  Future<_ReconcileOutcome> _reconcileEvent(ParsedBankEmailEvent event) async {
    if (event.kind == BankEmailEventKind.failed ||
        event.kind == BankEmailEventKind.ignored ||
        event.amount == null ||
        event.amount! <= 0) {
      await _appendLog(
        '跳过[${event.bankName}${event.cardLast4 != null ? "(${event.cardLast4})" : ""}]：${event.skipReason ?? "非有效消费"}',
      );
      return _ReconcileOutcome.skipped;
    }

    final ledgerId = await _resolveLedgerId();
    if (ledgerId == null) {
      await _appendLog('跳过[${event.bankName}]：未找到可用账本');
      return _ReconcileOutcome.skipped;
    }

    final repo = _container.read(repositoryProvider);
    final accounts = await repo.getAllAccounts();
    final bankAccount = await _resolveBankAccount(event, accounts);

    if (event.kind == BankEmailEventKind.preAuthCancel) {
      return _handlePreAuthCancel(
        ledgerId: ledgerId,
        event: event,
        bankAccount: bankAccount,
      );
    }

    if (event.kind == BankEmailEventKind.preAuthHold) {
      return _handlePreAuthHold(
        ledgerId: ledgerId,
        event: event,
        bankAccount: bankAccount,
      );
    }

    // BankEmailEventKind.charge（真实扣款）
    // 1. 优先查询本地记账历史中是否存在对应的预授权冻结记录，若有则直接合并
    final merged = await _tryMergeWithPreAuthHold(
      ledgerId: ledgerId,
      event: event,
      bankAccount: bankAccount,
    );
    if (merged) {
      return _ReconcileOutcome.mergedPreAuth;
    }

    // 2. 再查询近 5 分钟内由微信/支付宝通知写入的同金额支出，若有则直接关联银行卡
    if (bankAccount != null) {
      final linked = await _tryLinkRecentWalletTransaction(
        ledgerId: ledgerId,
        event: event,
        bankAccount: bankAccount,
        accounts: accounts,
      );
      if (linked) {
        return _ReconcileOutcome.linkedCard;
      }
    }

    // 3. 独立银行消费（如 ZA Card 消费 Google One），直接创建交易并绑定银行卡
    final txId = await _createBankTransaction(
      ledgerId: ledgerId,
      event: event,
      bankAccount: bankAccount,
      notePrefix: '',
    );
    if (txId == null) return _ReconcileOutcome.skipped;
    await _appendLog(
      '新增[${event.bankName}${event.cardLast4 != null ? "(${event.cardLast4})" : ""}] ${event.currency} ${event.amount!.toStringAsFixed(2)} ${event.displayMerchant}${bankAccount != null ? " → ${bankAccount.name}" : ""}',
    );
    return _ReconcileOutcome.created;
  }

  Future<_ReconcileOutcome> _handlePreAuthHold({
    required int ledgerId,
    required ParsedBankEmailEvent event,
    required Account? bankAccount,
  }) async {
    final records = await _loadPreAuthRecords();
    final dup = records.any((r) =>
        r.cardLast4 == event.cardLast4 &&
        (r.amount - event.amount!).abs() <= 0.01 &&
        r.happenedAt.difference(event.happenedAt).abs() <=
            const Duration(minutes: 2));
    if (dup) {
      await _appendLog('跳过重复预授权冻结：${event.displayMerchant} ${event.amount}');
      return _ReconcileOutcome.skipped;
    }

    final txId = await _createBankTransaction(
      ledgerId: ledgerId,
      event: event,
      bankAccount: bankAccount,
      notePrefix: preAuthNotePrefix,
    );
    if (txId == null) return _ReconcileOutcome.skipped;

    records.add(PreAuthHoldRecord(
      transactionId: txId,
      bankName: event.bankName,
      cardLast4: event.cardLast4,
      amount: event.amount!,
      currency: event.currency,
      merchant: event.displayMerchant,
      happenedAt: event.happenedAt,
    ));
    await _savePreAuthRecords(records);
    await _appendLog(
      '记录预授权冻结 #$txId [${event.bankName}(${event.cardLast4 ?? ""})] ${event.currency} ${event.amount!.toStringAsFixed(2)} ${event.displayMerchant}',
    );
    return _ReconcileOutcome.created;
  }

  Future<_ReconcileOutcome> _handlePreAuthCancel({
    required int ledgerId,
    required ParsedBankEmailEvent event,
    required Account? bankAccount,
  }) async {
    final repo = _container.read(repositoryProvider);
    final match = await _findMatchingPreAuthTransaction(
      ledgerId: ledgerId,
      event: event,
      bankAccount: bankAccount,
    );
    if (match == null) {
      await _appendLog(
        '预授权撤销未匹配到本地冻结记录：${event.bankName}(${event.cardLast4 ?? ""}) ${event.currency} ${event.amount!.toStringAsFixed(2)}',
      );
      return _ReconcileOutcome.skipped;
    }

    await repo.deleteTransaction(match.id);
    await _removePreAuthRecordByTxId(match.id);
    _container.read(statsRefreshProvider.notifier).state++;
    await _appendLog(
      '已撤销并删除预授权冻结记录 #${match.id}（${event.currency} ${event.amount!.toStringAsFixed(2)}）',
    );
    return _ReconcileOutcome.cancelledPreAuth;
  }

  Future<bool> _tryMergeWithPreAuthHold({
    required int ledgerId,
    required ParsedBankEmailEvent event,
    required Account? bankAccount,
  }) async {
    final repo = _container.read(repositoryProvider);
    final match = await _findMatchingPreAuthTransaction(
      ledgerId: ledgerId,
      event: event,
      bankAccount: bankAccount,
    );
    if (match == null) return false;

    final existingNote = (match.note ?? '').replaceFirst(preAuthNotePrefix, '').trim();
    final mergedNote = event.merchant != null && event.merchant!.isNotEmpty
        ? event.merchant!
        : (existingNote.isNotEmpty ? existingNote : event.displayMerchant);

    await repo.updateTransaction(
      id: match.id,
      type: 'expense',
      amount: event.amount!,
      categoryId: match.categoryId,
      note: mergedNote,
      happenedAt: event.happenedAt,
      accountId: bankAccount?.id ?? match.accountId,
      currencyCode: event.currency,
    );
    await _removePreAuthRecordByTxId(match.id);
    _container.read(statsRefreshProvider.notifier).state++;
    await _appendLog(
      '真实扣款已合并至原预授权交易 #${match.id}（$mergedNote ${event.currency} ${event.amount!.toStringAsFixed(2)}）',
    );
    return true;
  }

  Future<Transaction?> _findMatchingPreAuthTransaction({
    required int ledgerId,
    required ParsedBankEmailEvent event,
    required Account? bankAccount,
  }) async {
    final repo = _container.read(repositoryProvider);
    final targetAmt = event.amount!;

    // 1. 优先查本地预授权索引
    final records = await _loadPreAuthRecords();
    for (final rec in records.reversed) {
      final sameCard = event.cardLast4 == null ||
          rec.cardLast4 == null ||
          rec.cardLast4 == event.cardLast4;
      final sameAmt = (rec.amount - targetAmt).abs() <= 0.01;
      final withinWindow = event.happenedAt
              .difference(rec.happenedAt)
              .abs() <=
          const Duration(days: 30);
      if (sameCard && sameAmt && withinWindow) {
        final tx = await repo.getTransactionById(rec.transactionId);
        if (tx != null) return tx;
      }
    }

    // 2. 兜底直接扫描本地数据库近 30 天内带 [预授权冻结] 备注的支出记录
    final candidates = await repo.getTransactionsByLedgerInRange(
      ledgerId: ledgerId,
      start: event.happenedAt.subtract(const Duration(days: 30)),
      end: event.happenedAt.add(const Duration(minutes: 5)),
    );
    for (final tx in candidates.reversed) {
      if (tx.type != 'expense') continue;
      final note = tx.note ?? '';
      if (!note.contains('预授权冻结')) continue;
      if ((tx.amount.abs() - targetAmt).abs() > 0.01) continue;
      if (bankAccount != null &&
          tx.accountId != null &&
          tx.accountId != bankAccount.id) {
        continue;
      }
      return tx;
    }
    return null;
  }

  Future<bool> _tryLinkRecentWalletTransaction({
    required int ledgerId,
    required ParsedBankEmailEvent event,
    required Account bankAccount,
    required List<Account> accounts,
  }) async {
    final repo = _container.read(repositoryProvider);
    final candidates = await repo.getTransactionsByLedgerInRange(
      ledgerId: ledgerId,
      start: event.happenedAt.subtract(const Duration(minutes: 5)),
      end: event.happenedAt.add(const Duration(minutes: 5)),
    );
    final accountById = {for (final a in accounts) a.id: a};
    final targetAmt = event.amount!;

    Transaction? bestMatch;
    int bestScore = -1;
    for (final tx in candidates) {
      if (tx.type != 'expense') continue;
      if ((tx.amount.abs() - targetAmt).abs() > 0.01) continue;
      if (tx.accountId == bankAccount.id) {
        // 已经关联到同一张银行卡，视为已处理，避免重复新建
        await _appendLog(
          '跳过重复邮件：交易 #${tx.id} 已关联「${bankAccount.name}」(${targetAmt.toStringAsFixed(2)})',
        );
        return true;
      }

      var score = 1;
      if (tx.accountId == null) {
        score += 3;
      } else {
        final curName = (accountById[tx.accountId]?.name ?? '').toLowerCase();
        final isWallet = curName.contains('微信') ||
            curName.contains('零钱') ||
            curName.contains('支付宝') ||
            curName.contains('余额') ||
            curName.contains('wechat') ||
            curName.contains('alipay');
        if (isWallet) {
          score += 5;
        }
      }
      if (score > bestScore) {
        bestScore = score;
        bestMatch = tx;
      }
    }

    if (bestMatch == null) return false;

    await repo.updateTransactionFields(
      id: bestMatch.id,
      accountId: bankAccount.id,
      writeAccountSyncIdOverride: false,
      writeToAccountSyncIdOverride: false,
      writeCategory: false,
      writeNote: false,
    );
    _container.read(statsRefreshProvider.notifier).state++;
    await _appendLog(
      '已将交易 #${bestMatch.id}（${bestMatch.note ?? ""} ${targetAmt.toStringAsFixed(2)}）自动关联至「${bankAccount.name}」',
    );
    return true;
  }

  Future<int?> _createBankTransaction({
    required int ledgerId,
    required ParsedBankEmailEvent event,
    required Account? bankAccount,
    required String notePrefix,
  }) async {
    final repo = _container.read(repositoryProvider);
    final targetNote = '$notePrefix${event.displayMerchant}'.trim();

    // 优先走 AI 文本记账以自动分类并拉取外币汇率，随后强制校对银行卡账户与备注前缀
    if (await AIProviderManager.isCapabilityConfigured(AICapabilityType.text)) {
      final promptText = [
        '来源应用：${event.bankName}动账邮件',
        if (bankAccount != null) '支付账户：${bankAccount.name}',
        '消费时间：${event.happenedAt.toIso8601String()}',
        '消费金额：${event.currency} ${event.amount!.toStringAsFixed(2)}',
        '消费商户：${event.displayMerchant}',
      ].join('\n');
      final txId = await _autoBillingService.processText(
        promptText,
        showNotification: true,
      );
      if (txId != null) {
        if (bankAccount != null || notePrefix.isNotEmpty) {
          final createdTx = await repo.getTransactionById(txId);
          final finalNote = notePrefix.isNotEmpty
              ? '$notePrefix${(createdTx?.note?.isNotEmpty == true ? createdTx!.note! : event.displayMerchant)}'
              : null;
          await repo.updateTransactionFields(
            id: txId,
            accountId: bankAccount?.id,
            writeAccountSyncIdOverride: false,
            writeToAccountSyncIdOverride: false,
            writeCategory: false,
            note: finalNote,
            writeNote: finalNote != null,
          );
          _container.read(statsRefreshProvider.notifier).state++;
        }
        return txId;
      }
    }

    // 兜底：AI 未配置或识别失败时直接确定性落库
    final txId = await repo.addTransaction(
      ledgerId: ledgerId,
      type: 'expense',
      amount: event.amount!,
      accountId: bankAccount?.id,
      happenedAt: event.happenedAt,
      note: targetNote,
      currencyCode: event.currency,
    );
    _container.read(statsRefreshProvider.notifier).state++;
    return txId;
  }

  Future<Account?> _resolveBankAccount(
    ParsedBankEmailEvent event,
    List<Account> accounts,
  ) async {
    if (accounts.isEmpty) return null;
    final bindings = await getCardAccountBindings();

    // 1. 用户显式绑定的卡号尾号优先
    if (event.cardLast4 != null) {
      final boundId = bindings[event.cardLast4!];
      if (boundId != null) {
        for (final a in accounts) {
          if (a.id == boundId) return a;
        }
      }
      // 2. 账户名包含卡号尾号
      for (final a in accounts) {
        if (a.name.contains(event.cardLast4!)) return a;
      }
    }

    // 3. 按银行关键词模糊匹配
    final keywords = switch (event.bankName) {
      '招商银行' => const ['招商', '招行', 'cmb'],
      '众安银行' => const ['众安', 'za bank', 'za card', 'za'],
      _ => [event.bankName.toLowerCase()],
    };
    for (final a in accounts) {
      final lower = a.name.toLowerCase();
      for (final kw in keywords) {
        if (lower.contains(kw)) return a;
      }
    }
    return null;
  }

  Future<int?> _resolveLedgerId() async {
    int? currentId;
    try {
      currentId = _container.read(currentLedgerIdProvider);
    } catch (_) {}
    if (currentId != null) return currentId;
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getInt('current_ledger_id');
    if (saved != null) return saved;
    final ledgers = await _container.read(repositoryProvider).getAllLedgers();
    return ledgers.isNotEmpty ? ledgers.first.id : null;
  }

  Future<String?> _getValidAccessToken() async {
    final prefs = await SharedPreferences.getInstance();
    final access = prefs.getString(_kAccessToken);
    final expiresAt = prefs.getInt(_kExpiresAtMs) ?? 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (access != null && access.isNotEmpty && now < expiresAt - 60_000) {
      return access;
    }

    final refresh = prefs.getString(_kRefreshToken);
    if (refresh == null || refresh.isEmpty) return null;

    final clientId = await getClientId();
    try {
      final resp = await _httpClient.post(
        Uri.parse(_tokenEndpoint),
        headers: {'Content-Type': 'application/x-www-form-urlencoded'},
        body: {
          'client_id': clientId,
          'grant_type': 'refresh_token',
          'refresh_token': refresh,
          'scope': _scopes,
        },
      );
      if (resp.statusCode != 200) {
        logger.warning('OutlookMail', '刷新 token 失败(${resp.statusCode})');
        return null;
      }
      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      await _saveTokenResponse(prefs, data);
      return data['access_token'] as String?;
    } catch (e) {
      logger.warning('OutlookMail', '刷新 token 异常: $e');
      return null;
    }
  }

  Future<void> _saveTokenResponse(
    SharedPreferences prefs,
    Map<String, dynamic> data,
  ) async {
    final access = (data['access_token'] ?? '').toString();
    final refresh = (data['refresh_token'] ?? '').toString();
    final expiresIn = (data['expires_in'] as num?)?.toInt() ?? 3600;
    final expiresAt =
        DateTime.now().millisecondsSinceEpoch + expiresIn * 1000;
    if (access.isNotEmpty) {
      await prefs.setString(_kAccessToken, access);
      await prefs.setInt(_kExpiresAtMs, expiresAt);
    }
    if (refresh.isNotEmpty) {
      await prefs.setString(_kRefreshToken, refresh);
    }
  }

  Future<String?> _fetchUserEmail(String accessToken) async {
    try {
      final resp = await _httpClient.get(
        Uri.parse(_graphMeEndpoint),
        headers: {'Authorization': 'Bearer $accessToken'},
      );
      if (resp.statusCode != 200) return null;
      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      final mail = (data['mail'] ?? '').toString().trim();
      if (mail.isNotEmpty) return mail;
      final upn = (data['userPrincipalName'] ?? '').toString().trim();
      return upn.isNotEmpty ? upn : null;
    } catch (_) {
      return null;
    }
  }

  Future<List<PreAuthHoldRecord>> _loadPreAuthRecords() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kPreAuthRecords);
    if (raw == null || raw.isEmpty) return [];
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      return list
          .whereType<Map<String, dynamic>>()
          .map(PreAuthHoldRecord.fromJson)
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> _savePreAuthRecords(List<PreAuthHoldRecord> records) async {
    final cutoff = DateTime.now().subtract(const Duration(days: 45));
    final fresh =
        records.where((r) => r.happenedAt.isAfter(cutoff)).toList();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _kPreAuthRecords,
      jsonEncode(fresh.map((r) => r.toJson()).toList()),
    );
  }

  Future<void> _removePreAuthRecordByTxId(int txId) async {
    final records = await _loadPreAuthRecords();
    records.removeWhere((r) => r.transactionId == txId);
    await _savePreAuthRecords(records);
  }

  Future<void> _appendLog(String message) async {
    final now = DateTime.now();
    final hh = now.hour.toString().padLeft(2, '0');
    final mm = now.minute.toString().padLeft(2, '0');
    final ss = now.second.toString().padLeft(2, '0');
    final line = '[$hh:$mm:$ss] $message';
    final prefs = await SharedPreferences.getInstance();
    final logs = List<String>.from(prefs.getStringList(_kRecentLogs) ?? const []);
    logs.add(line);
    if (logs.length > _maxLogs) {
      logs.removeRange(0, logs.length - _maxLogs);
    }
    await prefs.setStringList(_kRecentLogs, logs);
  }

  static String _randomUrlSafeString(int length) {
    const chars =
        'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~';
    final rand = Random.secure();
    return List.generate(length, (_) => chars[rand.nextInt(chars.length)])
        .join();
  }
}

enum _ReconcileOutcome {
  created,
  linkedCard,
  mergedPreAuth,
  cancelledPreAuth,
  skipped,
}
