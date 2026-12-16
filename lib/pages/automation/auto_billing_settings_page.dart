import 'package:beecount_business_ui/auto_billing.dart';
import 'package:beecount_ui/beecount_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import 'android/bindings/auto_billing_actions.dart';
import 'ios_auto_billing_page.dart';

/// The existing platform branch is supplied by the App binding.
class AutoBillingSettingsPage extends ConsumerWidget {
  const AutoBillingSettingsPage({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      ref.watch(autoBillingPlatformProvider) == AutoBillingPlatform.ios
          ? const IOSAutoBillingPage()
          : const AndroidAutoBillingPage();
}

class AndroidAutoBillingPage extends ConsumerStatefulWidget {
  const AndroidAutoBillingPage({super.key});
  @override
  ConsumerState<AndroidAutoBillingPage> createState() =>
      _AndroidAutoBillingPageState();
}

class _AndroidAutoBillingPageState extends ConsumerState<AndroidAutoBillingPage>
    with WidgetsBindingObserver {
  late AutoBillingAndroidActions _actions;
  bool _isMonitorEnabled = false,
      _isBatteryOptimizationIgnored = false,
      _isNotificationBillingEnabled = false,
      _isNotificationPermissionGranted = false,
      _isNotificationListenerConnected = false;
  bool _isLoading = true,
      _initialized = false,
      _changing = false,
      _changingNotification = false,
      _simulatingNotification = false,
      _checkingBattery = false;
  Object? _loadError, _batteryError;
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
      _actions = ref.read(autoBillingAndroidActionsFactoryProvider)(
          ProviderScope.containerOf(context));
      _initialized = true;
      _loadMonitorStatus();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !_changing && _initialized) {
      _loadMonitorStatus();
    }
  }

  Future<void> _loadMonitorStatus() async {
    final request = ++_statusRequest;
    setState(() {
      _isLoading = true;
      _loadError = null;
    });
    try {
      final enabled = await _actions.isEnabled();
      bool notifEnabled = false;
      bool notifGranted = false;
      bool notifConnected = false;
      try {
        notifEnabled = await _actions.isNotificationBillingEnabled();
        notifGranted = await _actions.isNotificationPermissionGranted();
        final diag = await _actions.getNotificationDiagnostics();
        notifConnected = diag['listenerConnected'] == true;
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
        _isMonitorEnabled = enabled;
        _isNotificationBillingEnabled = notifEnabled;
        _isNotificationPermissionGranted = notifGranted;
        _isNotificationListenerConnected = notifConnected;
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

  Future<void> _toggleMonitor(bool value) async {
    if (_changing || _isLoading || _loadError != null) return;
    final l = AppLocalizations.of(context);
    setState(() => _changing = true);
    try {
      if (value) {
        final granted = await _actions.requestScreenshotPermission();
        if (!mounted) return;
        if (!granted) {
          showBeeToast(context, l.photosPermissionRequired,
              tone: BeeTone.warning);
          return;
        }
        await _actions.enable();
      } else {
        await _actions.disable();
      }
      if (!mounted) return;
      ++_statusRequest;
      setState(() => _isMonitorEnabled = value);
      showBeeToast(context, value ? l.enableSuccess : l.disableSuccess,
          tone: BeeTone.success);
    } catch (error) {
      if (mounted) {
        showBeeToast(
            context, '${value ? l.enableFailed : l.disableFailed}: $error',
            duration: const Duration(seconds: 3), tone: BeeTone.error);
      }
    } finally {
      if (mounted) setState(() => _changing = false);
    }
  }

  Future<void> _toggleNotificationBilling(bool value) async {
    if (_changingNotification || _isLoading || _loadError != null) return;
    final l = AppLocalizations.of(context);
    setState(() => _changingNotification = true);
    try {
      if (value) {
        final granted = await _actions.isNotificationPermissionGranted();
        if (!mounted) return;
        if (!granted) {
          showBeeToast(context, '请先在系统设置中开启「通知使用权」（侧载安装需先在应用信息中允许受限设置）',
              duration: const Duration(seconds: 4), tone: BeeTone.warning);
          await _actions.openNotificationListenerSettings();
          return;
        }
        await _actions.enableNotificationBilling();
      } else {
        await _actions.disableNotificationBilling();
      }
      if (!mounted) return;
      ++_statusRequest;
      setState(() => _isNotificationBillingEnabled = value);
      showBeeToast(context, value ? l.enableSuccess : l.disableSuccess,
          tone: BeeTone.success);
    } catch (error) {
      if (mounted) {
        showBeeToast(
            context, '${value ? l.enableFailed : l.disableFailed}: $error',
            duration: const Duration(seconds: 3), tone: BeeTone.error);
      }
    } finally {
      if (mounted) setState(() => _changingNotification = false);
    }
  }

  Future<void> _openNotificationPermissionSettings() async {
    await _actions.openNotificationListenerSettings();
  }

  Future<void> _showNotificationDiagnostics() async {
    try {
      final diag = await _actions.getNotificationDiagnostics();
      if (!mounted) return;
      final logs = (diag['recentLogs'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .toList() ??
          const <String>[];
      final summary = [
        '通知使用权：${diag['permissionGranted'] == true ? "已授权" : "未授权"}',
        '系统监听连接：${diag['listenerConnected'] == true ? "已连接" : "未连接（可尝试关闭再重开权限或重启App）"}',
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
                  const Text('最近事件（最多15条）：',
                      style: TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 6),
                  if (logs.isEmpty)
                    Text('暂无捕获记录。请确认系统「通知使用权」已勾选，且支付App未开启隐藏通知内容或免打扰。',
                        style: Theme.of(context).textTheme.bodySmall)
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

  Future<void> _simulateNotificationBilling() async {
    if (_simulatingNotification) return;
    setState(() => _simulatingNotification = true);
    try {
      final accepted = await _actions.simulateNotificationBilling();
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
      if (mounted) setState(() => _simulatingNotification = false);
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
                      (info['androidVersion'] ?? 'Unknown').toString())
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
              ));
      if (!mounted) return;
      if (request == true) await _actions.requestIgnoreBatteryOptimizations();
      if (mounted) await _loadMonitorStatus();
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
        body: Column(children: [
          BeePageHeader(
              title: l.autoScreenshotBillingTitle,
              leading: BeeIconButton(
                  label: l.commonBack,
                  icon: const BeeLineIcon('ChevronLeft', size: 22),
                  onPressed: () => Navigator.maybePop(context))),
          Expanded(
              child: BeePageBody(children: [
            BeeAutoBillingInfoCard(
                title: l.featureDescription,
                description: l.featureDescriptionContent),
            if (_loadError != null)
              BeeSurface(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                    BeeStatus(label: l.commonError, tone: BeeTone.error),
                    const SizedBox(height: 10),
                    TextButton(
                        key: const ValueKey('auto-billing-retry'),
                        onPressed: _loadMonitorStatus,
                        child: Text(l.helpCenterRetry))
                  ])),
            BeeSurface(
                key: const ValueKey('notification-billing-card'),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                  Row(children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '通知栏自动记账',
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            _isLoading
                                ? ''
                                : '状态：${_isNotificationBillingEnabled ? l.enabled : l.disabled} · 权限：${_isNotificationPermissionGranted ? "已授权" : "未授权"} · 服务：${_isNotificationListenerConnected ? "已连接" : "未连接"}',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    Switch(
                      key: const ValueKey('notification-billing-switch'),
                      value: _isNotificationBillingEnabled,
                      onChanged: (_loadError == null &&
                              !_isLoading &&
                              !_changingNotification)
                          ? _toggleNotificationBilling
                          : null,
                    ),
                  ]),
                  const SizedBox(height: 8),
                  Text(
                    '自动监听微信、支付宝、云闪付、银行及短信支付通知，经本地关键词与金额初筛后静默调用 AI 记账并通知结果。（Android 16 侧载需先在应用信息中允许受限设置）',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 10),
                  Row(children: [
                    Expanded(
                      child: OutlinedButton(
                        key: const ValueKey('notification-billing-permission'),
                        onPressed: _openNotificationPermissionSettings,
                        child: const Text('打开通知使用权'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FilledButton(
                        key: const ValueKey('notification-billing-simulate'),
                        onPressed: _simulatingNotification
                            ? null
                            : _simulateNotificationBilling,
                        child: Text(
                            _simulatingNotification ? '测试中...' : '模拟通知测试'),
                      ),
                    ),
                  ]),
                  const SizedBox(height: 4),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      key: const ValueKey('notification-billing-diagnostics'),
                      onPressed: _showNotificationDiagnostics,
                      child: const Text('查看监听诊断日志'),
                    ),
                  ),
                ])),
            BeeAutoBillingMonitorCard(
                title: l.autoBilling,
                status: _isLoading
                    ? ''
                    : _isMonitorEnabled
                        ? l.enabled
                        : l.disabled,
                enabled: _isMonitorEnabled,
                busy: _isLoading || _changing,
                onChanged: _loadError == null ? _toggleMonitor : null),
            BeeAutoBillingBatteryCard(
                title: l.autoBillingBatteryTitle,
                status: _batteryError != null
                    ? l.commonError
                    : _isLoading
                        ? ''
                        : _isBatteryOptimizationIgnored
                            ? l.reminderBatteryIgnored
                            : l.reminderBatteryNotIgnored,
                healthy: _batteryError == null && _isBatteryOptimizationIgnored,
                loading: _isLoading),
            BeeAutoBillingActionCard(
                title: l.autoBillingBatteryGuideTitle,
                description: l.autoBillingBatteryDesc,
                actionLabel: l.autoBillingCheckBattery,
                icon: 'BatteryCharging',
                actionKey: const ValueKey('auto-billing-check-battery'),
                busy: _checkingBattery,
                onAction: _changing ? null : _checkBattery),
          ])),
        ]));
  }
}
