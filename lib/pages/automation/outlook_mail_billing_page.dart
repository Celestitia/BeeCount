import 'package:beecount_business_ui/auto_billing.dart';
import 'package:beecount_ui/beecount_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/db.dart';
import '../../l10n/app_localizations.dart';
import '../../providers.dart';
import '../../services/automation/outlook_mail_billing_service.dart';

/// Outlook 银行动账邮件自动记账与银行卡关联设置页
class OutlookMailBillingPage extends ConsumerStatefulWidget {
  const OutlookMailBillingPage({super.key});

  @override
  ConsumerState<OutlookMailBillingPage> createState() =>
      _OutlookMailBillingPageState();
}

class _OutlookMailBillingPageState extends ConsumerState<OutlookMailBillingPage>
    with WidgetsBindingObserver {
  late OutlookMailBillingService _service;
  final TextEditingController _clientIdController = TextEditingController();

  bool _initialized = false;
  bool _loading = true;
  bool _syncing = false;
  bool _enabled = false;
  bool _authorized = false;
  String? _userEmail;
  DateTime? _lastSync;
  List<String> _senders = const [];
  Map<String, int> _cardBindings = const {};
  List<Account> _accounts = const [];
  List<String> _logs = const [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialized) {
      _service = OutlookMailBillingService(ProviderScope.containerOf(context));
      _initialized = true;
      _loadState();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _initialized) {
      _loadState();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _clientIdController.dispose();
    super.dispose();
  }

  Future<void> _loadState() async {
    setState(() => _loading = true);
    try {
      final enabled = await _service.isEnabled();
      final authorized = await _service.isAuthorized();
      final clientId = await _service.getClientId();
      final email = await _service.getUserEmail();
      final lastSync = await _service.getLastSyncTime();
      final senders = await _service.getAllowedSenders();
      final bindings = await _service.getCardAccountBindings();
      final logs = await _service.getRecentLogs();
      final accounts = await ref.read(repositoryProvider).getAllAccounts();
      if (!mounted) return;
      _clientIdController.text = clientId;
      setState(() {
        _enabled = enabled;
        _authorized = authorized;
        _userEmail = email;
        _lastSync = lastSync;
        _senders = senders;
        _cardBindings = bindings;
        _accounts = accounts;
        _logs = logs;
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() => _loading = false);
        showBeeToast(context, '加载配置失败: $e', tone: BeeTone.error);
      }
    }
  }

  Future<void> _toggleEnabled(bool value) async {
    if (value && !_authorized) {
      showBeeToast(
        context,
        '请先点击「登录授权 Outlook」完成邮箱授权',
        tone: BeeTone.warning,
      );
      return;
    }
    await _service.setEnabled(value);
    if (!mounted) return;
    setState(() => _enabled = value);
    showBeeToast(
      context,
      value ? '已开启 Outlook 银行邮件自动记账' : '已关闭 Outlook 银行邮件自动记账',
      tone: BeeTone.success,
    );
  }

  Future<void> _saveClientId() async {
    final cid = _clientIdController.text.trim();
    final clearedAuth = await _service.setClientId(cid);
    if (!mounted) return;
    await _loadState();
    if (!mounted) return;
    if (clearedAuth) {
      showBeeToast(
        context,
        '已更新客户端 ID，旧授权已清除，请重新登录授权',
        tone: BeeTone.warning,
      );
    } else {
      showBeeToast(
        context,
        cid.isEmpty ? '已清空 Azure 客户端 ID' : '已保存 Azure 客户端 ID',
        tone: BeeTone.success,
      );
    }
  }

  Future<void> _copyRedirectUri() async {
    await Clipboard.setData(
      const ClipboardData(text: OutlookMailBillingService.redirectUri),
    );
    if (!mounted) return;
    showBeeToast(
      context,
      '已复制重定向 URI：${OutlookMailBillingService.redirectUri}',
      tone: BeeTone.success,
    );
  }

  Future<void> _startAuth() async {
    final cid = _clientIdController.text.trim();
    if (cid.isEmpty) {
      showBeeToast(context, '请先填写 Azure 应用程序(客户端) ID', tone: BeeTone.warning);
      return;
    }
    final opened = await _service.startAuthorization(clientIdOverride: cid);
    if (!mounted) return;
    if (!opened) {
      showBeeToast(context, '无法拉起系统浏览器，请检查系统设置', tone: BeeTone.error);
    }
  }

  Future<void> _disconnect() async {
    await _service.disconnect();
    if (!mounted) return;
    await _loadState();
    if (mounted) {
      showBeeToast(context, '已退出 Outlook 授权', tone: BeeTone.neutral);
    }
  }

  Future<void> _syncNow() async {
    if (_syncing) return;
    setState(() => _syncing = true);
    try {
      final summary = await _service.syncRecentEmails();
      if (!mounted) return;
      await _loadState();
      if (!mounted) return;
      if (!summary.ok) {
        showBeeToast(context, summary.error!, tone: BeeTone.error);
      } else if (summary.fetchedCount == 0) {
        showBeeToast(context, '同步完成，暂无新的银行动账邮件', tone: BeeTone.neutral);
      } else {
        showBeeToast(
          context,
          '匹配 ${summary.fetchedCount} 封：新建 ${summary.createdCount} · 关联银行卡 ${summary.linkedCardCount} · 合并预授权 ${summary.mergedPreAuthCount} · 撤销 ${summary.cancelledPreAuthCount}',
          duration: const Duration(seconds: 4),
          tone: BeeTone.success,
        );
      }
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Future<void> _addCardBinding() async {
    if (_accounts.isEmpty) {
      showBeeToast(context, '请先在资产页创建银行卡账户', tone: BeeTone.warning);
      return;
    }
    final cardCtrl = TextEditingController();
    int selectedAccountId = _accounts.first.id;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('绑定银行卡尾号'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: cardCtrl,
                keyboardType: TextInputType.number,
                maxLength: 4,
                decoration: const InputDecoration(
                  labelText: '卡号后 4 位（如 0906、0311）',
                  hintText: '输入 4 位尾号',
                ),
              ),
              const SizedBox(height: 8),
              DropdownButtonFormField<int>(
                initialValue: selectedAccountId,
                decoration: const InputDecoration(labelText: '关联到蜜蜂记账账户'),
                items: _accounts
                    .map(
                      (a) => DropdownMenuItem<int>(
                        value: a.id,
                        child: Text('${a.name} (${a.currency})'),
                      ),
                    )
                    .toList(),
                onChanged: (v) {
                  if (v != null) {
                    setDialogState(() => selectedAccountId = v);
                  }
                },
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
    final digits = cardCtrl.text.trim();
    cardCtrl.dispose();
    if (confirmed != true) return;
    if (!RegExp(r'^\d{4}$').hasMatch(digits)) {
      if (mounted) {
        showBeeToast(context, '请输入 4 位数字卡号尾号', tone: BeeTone.warning);
      }
      return;
    }
    await _service.setCardAccountBinding(digits, selectedAccountId);
    await _loadState();
  }

  Future<void> _addSender() async {
    final ctrl = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('添加银行发件人'),
        content: TextField(
          controller: ctrl,
          keyboardType: TextInputType.emailAddress,
          decoration: const InputDecoration(
            labelText: '发件人邮箱或域名',
            hintText: '例如 95555@message.cmbchina.com',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('添加'),
          ),
        ],
      ),
    );
    final addr = ctrl.text.trim().toLowerCase();
    ctrl.dispose();
    if (confirmed != true || addr.isEmpty) return;
    await _service.setAllowedSenders([..._senders, addr]);
    await _loadState();
  }

  Future<void> _showLogsDialog() async {
    final logs = await _service.getRecentLogs();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Outlook 邮件同步日志'),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: logs.isEmpty
                ? Text(
                    '暂无同步记录。完成授权后可点击「立即同步邮箱」测试。',
                    style: Theme.of(context).textTheme.bodySmall,
                  )
                : SelectableText(
                    logs.reversed.join('\n'),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  String _accountName(int id) {
    for (final a in _accounts) {
      if (a.id == id) return '${a.name} (${a.currency})';
    }
    return '账户 #$id';
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final lastSyncText = _lastSync == null
        ? '尚未同步'
        : '${_lastSync!.month}/${_lastSync!.day} ${_lastSync!.hour.toString().padLeft(2, '0')}:${_lastSync!.minute.toString().padLeft(2, '0')}';

    return Scaffold(
      backgroundColor: BeeCardTheme.of(context).canvas,
      body: Column(
        children: [
          BeePageHeader(
            title: 'Outlook 银行邮件记账',
            leading: BeeIconButton(
              label: l.commonBack,
              icon: const BeeLineIcon('ChevronLeft', size: 22),
              onPressed: () => Navigator.maybePop(context),
            ),
          ),
          Expanded(
            child: BeePageBody(
              children: [
                BeeAutoBillingInfoCard(
                  title: l.featureDescription,
                  description:
                      '通过 Microsoft Graph API 直连 Outlook 邮箱（不依赖手机邮箱客户端），自动识别招商银行、众安银行等动账邮件：自动跳过交易失败邮件、追踪招商银行预授权冻结并在撤销时删除 / 真实扣款时合并，并在微信/支付宝刷银行卡后自动把付款关联到对应银行卡账户。',
                ),
                BeeSurface(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Outlook 银行邮件自动记账',
                                  style:
                                      Theme.of(context).textTheme.titleMedium,
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  _loading
                                      ? ''
                                      : '授权：${_authorized ? (_userEmail ?? "已登录") : "未授权"} · 最近同步：$lastSyncText',
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ],
                            ),
                          ),
                          Switch(
                            value: _enabled,
                            onChanged: _loading ? null : _toggleEnabled,
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _clientIdController,
                        decoration: InputDecoration(
                          labelText: 'Azure 应用程序(客户端) ID',
                          hintText: '填入你在 Azure 门户创建的客户端 ID',
                          isDense: true,
                          border: const OutlineInputBorder(),
                          suffixIcon: TextButton(
                            onPressed: _saveClientId,
                            child: const Text('保存'),
                          ),
                        ),
                        onChanged: (_) => setState(() {}),
                        onSubmitted: (_) => _saveClientId(),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: _authorized
                                ? OutlinedButton(
                                    onPressed: _disconnect,
                                    child: const Text('退出 Outlook 授权'),
                                  )
                                : FilledButton(
                                    onPressed: _clientIdController.text
                                            .trim()
                                            .isEmpty
                                        ? null
                                        : _startAuth,
                                    child: const Text('登录授权 Outlook'),
                                  ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: FilledButton.tonal(
                              onPressed:
                                  (_authorized && !_syncing) ? _syncNow : null,
                              child: Text(_syncing ? '同步中...' : '立即同步邮箱'),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton(
                          onPressed: _showLogsDialog,
                          child: Text('查看同步日志（${_logs.length}）'),
                        ),
                      ),
                    ],
                  ),
                ),
                BeeSurface(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        '首次配置 Azure 应用指引',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '1. 登录 Azure 门户 → 应用注册 → 新建注册，账户类型选「所有 Microsoft 帐户用户」。\n'
                        '2. 进入「身份验证」→ 添加平台「移动和桌面应用程序」，勾选并填入下方重定向 URI。\n'
                        '3. 进入「API 权限」添加 Microsoft Graph 委托权限：Mail.Read、offline_access、User.Read。\n'
                        '4. 在「概述」复制「应用程序(客户端) ID」粘贴到上方输入框即可授权。',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: SelectableText(
                              OutlookMailBillingService.redirectUri,
                              style: Theme.of(context)
                                  .textTheme
                                  .bodySmall
                                  ?.copyWith(fontFamily: 'monospace'),
                            ),
                          ),
                          TextButton(
                            onPressed: _copyRedirectUri,
                            child: const Text('复制回调地址'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                BeeSurface(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            '银行卡尾号绑定',
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          TextButton(
                            onPressed: _addCardBinding,
                            child: const Text('+ 添加绑定'),
                          ),
                        ],
                      ),
                      Text(
                        '指定卡号后 4 位对应的资产账户（如 0906 → 招商银行、0311 → 众安银行）。未手动绑定时会自动按账户名里的尾号或银行名称匹配。',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      const SizedBox(height: 8),
                      if (_cardBindings.isEmpty)
                        Text(
                          '暂无手动绑定，当前使用自动匹配。',
                          style: Theme.of(context).textTheme.bodySmall,
                        )
                      else
                        for (final entry in _cardBindings.entries)
                          ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: Text('尾号 ${entry.key}'),
                            subtitle: Text(_accountName(entry.value)),
                            trailing: IconButton(
                              icon: const Icon(Icons.delete_outline, size: 18),
                              onPressed: () async {
                                await _service.setCardAccountBinding(
                                    entry.key, null);
                                await _loadState();
                              },
                            ),
                          ),
                    ],
                  ),
                ),
                BeeSurface(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            '银行发件人白名单',
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          TextButton(
                            onPressed: _addSender,
                            child: const Text('+ 添加发件人'),
                          ),
                        ],
                      ),
                      for (final sender in _senders)
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            sender,
                            style: Theme.of(context).textTheme.bodyMedium,
                          ),
                          trailing: IconButton(
                            icon: const Icon(Icons.close, size: 18),
                            onPressed: () async {
                              final next =
                                  _senders.where((s) => s != sender).toList();
                              await _service.setAllowedSenders(next);
                              await _loadState();
                            },
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
