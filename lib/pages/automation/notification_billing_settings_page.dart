import 'package:beecount_business_ui/auto_billing.dart';
import 'package:beecount_ui/beecount_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import 'android/bindings/notification_billing_actions.dart';

/// 独立的 Android 通知栏自动记账设置页
class NotificationBillingSettingsPage extends ConsumerStatefulWidget {
  const NotificationBillingSettingsPage({super.key});

  @override
  ConsumerState<NotificationBillingSettingsPage> createState() =>
      _NotificationBillingSettingsPageState();
}

class _NotificationBillingSettingsPageState
    extends ConsumerState<NotificationBillingSettingsPage>
    with WidgetsBindingObserver {
  late NotificationBillingAndroidActions _actions;
  bool _isEnabled = false;
  bool _isPermissionGranted = false;
  bool _isListenerConnected = false;
  bool _isBatteryOptimizationIgnored = false;
  bool _isLoading = true;
  bool _initialized = false;
  bool _changing = false;
  bool _simulating = false;
  bool _rebinding = false;
  bool _checkingBattery = false;
  Object? _loadError;
  Object? _batteryError;
  int _statusRequest = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialized) {
      _actions = ref.read(notificationBillingAndroidActionsFactoryProvider)(
          ProviderScope.containerOf(context));
      _initialized = true;
      _loadStatus();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !_changing && _initialized) {
      _loadStatus();
    }
  }

  Future<void> _loadStatus() async {
    final request = ++_statusRequest;
    setState(() {
      _isLoading = true;
      _loadError = null;
    });
    try {
      final enabled = await _actions.isEnabled();
      final granted = await _actions.isPermissionGranted();
      bool connected = false;
      try {
        final diag = await _actions.getDiagnostics();
        connected = diag['listenerConnected'] == true;
      } catch (_) {}
      Map<String, dynamic>? battery;
      Object? batteryError;
      try {
        battery = await _actions.batteryInfo();
      } catch (error) {
        batteryError = error;
      }
      if (!mounted || request != _statusRequest) return;
      setState(() {
        _isEnabled = enabled;
        _isPermissionGranted = granted;
        _isListenerConnected = connected;
        _isBatteryOptimizationIgnored = battery?['isIgnoring'] == true;
        _batteryError = batteryError;
        _isLoading = false;
      });
    } catch (error) {
      if (!mounted || request != _statusRequest) return;
      setState(() {
        _loadError = error;
        _isLoading = false;
      });
    }
  }

  Future<void> _toggle(bool value) async {
    if (_changing || _isLoading || _loadError != null) return;
    final l = AppLocalizations.of(context);
    setState(() => _changing = true);
    try {
      if (value) {
        final granted = await _actions.isPermissionGranted();
        if (!mounted) return;
        if (!granted) {
          showBeeToast(
            context,
            '请先在系统设置中开启「通知使用权」（侧载安装需先在应用权限管理中允许受限设置）',
            duration: const Duration(seconds: 4),
            tone: BeeTone.warning,
          );
          await _actions.openListenerSettings();
          return;
        }
        await _actions.enable();
      } else {
        await _actions.disable();
      }
      if (!mounted) return;
      ++_statusRequest;
      setState(() => _isEnabled = value);
      showBeeToast(
        context,
        value ? l.enableSuccess : l.disableSuccess,
        tone: BeeTone.success,
      );
    } catch (error) {
      if (mounted) {
        showBeeToast(
          context,
          '${value ? l.enableFailed : l.disableFailed}: $error',
          duration: const Duration(seconds: 3),
          tone: BeeTone.error,
        );
      }
    } finally {
      if (mounted) setState(() => _changing = false);
    }
  }

  Future<void> _openPermissionSettings() async {
    await _actions.openListenerSettings();
  }

  Future<void> _rebindListener({bool forceToggle = true}) async {
    if (_rebinding) return;
    setState(() => _rebinding = true);
    try {
      final triggered = await _actions.requestRebind(forceToggle: forceToggle);
      if (!mounted) return;
      if (!triggered) {
        showBeeToast(
          context,
          '请先在系统设置中开启「通知使用权」',
          tone: BeeTone.warning,
        );
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 600));
      if (!mounted) return;
      await _loadStatus();
      if (!mounted) return;
      showBeeToast(
        context,
        _isListenerConnected
            ? '系统监听服务已重新连接'
            : '已请求系统重连；若仍未连接，请将应用加入「从不自动休眠」并重启手机',
        duration: Duration(seconds: _isListenerConnected ? 2 : 4),
        tone: _isListenerConnected ? BeeTone.success : BeeTone.warning,
      );
    } catch (error) {
      if (mounted) {
        showBeeToast(context, '重连失败: $error', tone: BeeTone.error);
      }
    } finally {
      if (mounted) setState(() => _rebinding = false);
    }
  }

  Future<void> _simulateNotification() async {
    if (_simulating) return;
    setState(() => _simulating = true);
    try {
      final accepted = await _actions.simulateNotification();
      if (!mounted) return;
      showBeeToast(
        context,
        accepted ? '已发送模拟微信支付通知，请留意记账结果通知' : '模拟通知被过滤或未触发',
        tone: accepted ? BeeTone.success : BeeTone.warning,
      );
    } catch (error) {
      if (mounted) {
        showBeeToast(context, '测试失败: $error', tone: BeeTone.error);
      }
    } finally {
      if (mounted) setState(() => _simulating = false);
    }
  }

  Future<void> _showDiagnostics() async {
    try {
      final diag = await _actions.getDiagnostics();
      if (!mounted) return;
      final logs = (diag['recentLogs'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .toList() ??
          const <String>[];
      final isGranted = diag['permissionGranted'] == true;
      final isConnected = diag['listenerConnected'] == true;
      final summary = [
        '通知使用权：${isGranted ? "已授权" : "未授权"}',
        '系统监听连接：${isConnected ? "已连接" : "未连接（可点击「强制重连」，或检查系统「从不自动休眠」并重启手机）"}',
        '功能总开关：${diag['enabled'] == true ? "已开启" : "未开启"}',
        '待处理队列：${diag['pendingCount'] ?? 0} 条',
      ].join('\n');
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('通知监听诊断日志'),
          content: SizedBox(
            width: double.maxFinite,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(summary, style: Theme.of(context).textTheme.bodySmall),
                  const SizedBox(height: 12),
                  const Text(
                    '最近事件（最多15条）：',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 6),
                  if (logs.isEmpty)
                    Text(
                      '暂无捕获记录。请确认系统「通知使用权」已勾选，且支付App未开启隐藏通知内容或免打扰。',
                      style: Theme.of(context).textTheme.bodySmall,
                    )
                  else
                    SelectableText(
                      logs.reversed.join('\n'),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                ],
              ),
            ),
          ),
          actions: [
            if (isGranted && !isConnected)
              TextButton(
                key: const ValueKey('notification-billing-dialog-rebind'),
                onPressed: () {
                  Navigator.pop(dialogContext);
                  _rebindListener(forceToggle: true);
                },
                child: const Text('强制重连'),
              ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('关闭'),
            ),
          ],
        ),
      );
    } catch (error) {
      if (mounted) {
        showBeeToast(context, '获取日志失败: $error', tone: BeeTone.error);
      }
    }
  }

  Future<void> _checkBattery() async {
    if (_checkingBattery || _changing) return;
    final l = AppLocalizations.of(context);
    setState(() => _checkingBattery = true);
    try {
      final info = await _actions.batteryInfo();
      if (!mounted) return;
      final ignored = info['isIgnoring'] == true;
      final request = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => BeeAutoBillingBatteryDialog(
          title: l.reminderBatteryStatus,
          deviceLines: [
            l.reminderManufacturer(
                (info['manufacturer'] ?? 'Unknown').toString()),
            l.reminderModel((info['model'] ?? 'Unknown').toString()),
            l.reminderAndroidVersion(
                (info['androidVersion'] ?? 'Unknown').toString()),
          ],
          status: ignored
              ? l.reminderBatteryIgnored
              : l.reminderBatteryNotIgnored,
          warning: ignored ? '' : l.autoBillingBatteryWarning,
          settingsLabel: l.commonSettings,
          confirmLabel: l.commonConfirm,
          onSettings: !ignored && info['canRequest'] == true
              ? () => Navigator.pop(dialogContext, true)
              : null,
          onConfirm: () => Navigator.pop(dialogContext, false),
        ),
      );
      if (!mounted) return;
      if (request == true) await _actions.requestIgnoreBatteryOptimizations();
      if (mounted) await _loadStatus();
    } catch (error) {
      if (mounted) {
        showBeeToast(context, '${l.commonError}: $error', tone: BeeTone.error);
      }
    } finally {
      if (mounted) setState(() => _checkingBattery = false);
    }
  }

  @override
  void dispose() {
    ++_statusRequest;
    WidgetsBinding.instance.removeObserver(this);
    if (_initialized) _actions.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Scaffold(
      backgroundColor: BeeCardTheme.of(context).canvas,
      body: Column(
        children: [
          BeePageHeader(
            title: '通知栏自动记账',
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
                      '自动监听微信、支付宝、云闪付、银行短信及系统 NFC 交通卡（小米/华为/荣耀/OPPO/vivo 等）支付通知，自动跳过地铁 0 元进站与充值提醒，支持两段式出站扣费和单次刷卡扣费，本地初筛去重后静默调用文本 AI 记账。',
                ),
                if (_loadError != null)
                  BeeSurface(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        BeeStatus(label: l.commonError, tone: BeeTone.error),
                        const SizedBox(height: 10),
                        TextButton(
                          key: const ValueKey('notification-billing-retry'),
                          onPressed: _loadStatus,
                          child: Text(l.helpCenterRetry),
                        ),
                      ],
                    ),
                  ),
                BeeSurface(
                  key: const ValueKey('notification-billing-card'),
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
                                  '通知栏自动记账',
                                  style:
                                      Theme.of(context).textTheme.titleMedium,
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  _isLoading
                                      ? ''
                                      : '状态：${_isEnabled ? l.enabled : l.disabled} · 权限：${_isPermissionGranted ? "已授权" : "未授权"} · 服务：${_isListenerConnected ? "已连接" : "未连接"}',
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ],
                            ),
                          ),
                          Switch(
                            key: const ValueKey('notification-billing-switch'),
                            value: _isEnabled,
                            onChanged:
                                (_loadError == null && !_isLoading && !_changing)
                                    ? _toggle
                                    : null,
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        '需先开启系统「通知使用权」（侧载安装需先在应用权限管理中允许受限设置），并在「智能记账 → AI 设置」中配置文本模型。',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton(
                              key: const ValueKey(
                                  'notification-billing-permission'),
                              onPressed: _openPermissionSettings,
                              child: const Text('打开通知使用权'),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: FilledButton(
                              key: const ValueKey(
                                  'notification-billing-simulate'),
                              onPressed:
                                  _simulating ? null : _simulateNotification,
                              child: Text(_simulating ? '测试中...' : '模拟通知测试'),
                            ),
                          ),
                        ],
                      ),
                      if (!_isLoading &&
                          _isPermissionGranted &&
                          !_isListenerConnected) ...[
                        const SizedBox(height: 8),
                        OutlinedButton(
                          key: const ValueKey('notification-billing-rebind'),
                          onPressed: _rebinding
                              ? null
                              : () => _rebindListener(forceToggle: true),
                          child: Text(
                              _rebinding ? '正在请求系统重连...' : '强制重连监听服务'),
                        ),
                      ],
                      const SizedBox(height: 4),
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton(
                          key: const ValueKey(
                              'notification-billing-diagnostics'),
                          onPressed: _showDiagnostics,
                          child: const Text('查看监听诊断日志'),
                        ),
                      ),
                    ],
                  ),
                ),
                BeeAutoBillingBatteryCard(
                  title: l.autoBillingBatteryTitle,
                  status: _batteryError != null
                      ? l.commonError
                      : _isLoading
                          ? ''
                          : _isBatteryOptimizationIgnored
                              ? l.reminderBatteryIgnored
                              : l.reminderBatteryNotIgnored,
                  healthy:
                      _batteryError == null && _isBatteryOptimizationIgnored,
                  loading: _isLoading,
                ),
                BeeAutoBillingActionCard(
                  title: l.autoBillingBatteryGuideTitle,
                  description: l.autoBillingBatteryDesc,
                  actionLabel: l.autoBillingCheckBattery,
                  icon: 'BatteryCharging',
                  actionKey:
                      const ValueKey('notification-billing-check-battery'),
                  busy: _checkingBattery,
                  onAction: _changing ? null : _checkBattery,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
