import 'package:beecount_business_ui/auto_billing.dart';
import 'package:beecount_ui/beecount_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import '../../services/platform/quick_screenshot_tile_service.dart';

/// 控制中心快捷开关「蜜蜂截图记账」配置页（Android 11+）
class QuickScreenshotTilePage extends ConsumerStatefulWidget {
  const QuickScreenshotTilePage({super.key});

  @override
  ConsumerState<QuickScreenshotTilePage> createState() =>
      _QuickScreenshotTilePageState();
}

class _QuickScreenshotTilePageState
    extends ConsumerState<QuickScreenshotTilePage>
    with WidgetsBindingObserver {
  late QuickScreenshotTileService _service;
  bool _initialized = false;
  bool _loading = true;
  QuickScreenshotAccessibilityStatus _status =
      const QuickScreenshotAccessibilityStatus(
    enabledInSettings: false,
    running: false,
    apiLevel: 0,
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialized) {
      _service =
          QuickScreenshotTileService(ProviderScope.containerOf(context));
      _initialized = true;
      _refreshStatus();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _initialized) {
      _refreshStatus();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _refreshStatus() async {
    setState(() => _loading = true);
    final status = await _service.getAccessibilityStatus();
    if (!mounted) return;
    setState(() {
      _status = status;
      _loading = false;
    });
  }

  Future<void> _requestAddTile() async {
    final result = await _service.requestAddQuickSettingsTile();
    if (!mounted) return;
    switch (result) {
      case 'added':
        showBeeToast(context, '已添加「蜜蜂截图记账」到控制中心', tone: BeeTone.success);
        break;
      case 'already_added':
        showBeeToast(context, '「蜜蜂截图记账」已在控制中心中', tone: BeeTone.neutral);
        break;
      case 'denied':
        showBeeToast(context, '未添加快捷开关，可在控制中心编辑页手动拖入', tone: BeeTone.warning);
        break;
      case 'unsupported':
        showBeeToast(
          context,
          '当前系统需手动下拉控制中心 → 点击编辑 → 添加「蜜蜂截图记账」',
          duration: const Duration(seconds: 4),
          tone: BeeTone.neutral,
        );
        break;
      default:
        showBeeToast(context, '请在控制中心编辑页手动添加「蜜蜂截图记账」', tone: BeeTone.neutral);
    }
  }

  Future<void> _openAccessibilitySettings() async {
    await _service.openAccessibilitySettings();
  }

  Future<void> _openAppDetailsSettings() async {
    await _service.openAppDetailsSettings();
  }

  String _statusText() {
    if (_loading) return '检测中...';
    if (!_status.supported && _status.apiLevel > 0) {
      return '当前 Android 版本低于 Android 11（API ${_status.apiLevel}），不支持无障碍一键截屏';
    }
    if (_status.running) {
      return '已就绪 · 点击控制中心「蜜蜂截图记账」即可一键无弹窗截屏裁剪';
    }
    if (_status.enabledInSettings) {
      return '已授权但服务未连接 · 请在无障碍设置中关闭再重新开启「蜜蜂记账快捷截图」';
    }
    return '未开启无障碍截屏服务 · 请按下方步骤开启后使用';
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Scaffold(
      backgroundColor: BeeCardTheme.of(context).canvas,
      body: Column(
        children: [
          BeePageHeader(
            title: '控制中心快捷截图记账',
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
                      '在手机控制中心 / 下拉通知栏添加「蜜蜂截图记账」快捷开关后，在任意消费账单界面下拉点击即可自动收起面板、零弹窗抓取当前屏幕并进入裁剪界面，裁剪确认后直接交由 AI 视觉模型自动识别记账。',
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
                                  '无障碍快捷截屏状态',
                                  style:
                                      Theme.of(context).textTheme.titleMedium,
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  _statusText(),
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ],
                            ),
                          ),
                          Icon(
                            _status.running
                                ? Icons.check_circle
                                : Icons.info_outline,
                            color: _status.running
                                ? Colors.green
                                : Theme.of(context).colorScheme.outline,
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      FilledButton(
                        onPressed: _requestAddTile,
                        child: const Text('一键添加到控制中心'),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: FilledButton.tonal(
                              onPressed: _openAccessibilitySettings,
                              child: const Text('前往开启无障碍'),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: OutlinedButton(
                              onPressed: _openAppDetailsSettings,
                              child: const Text('应用详情(受限设置)'),
                            ),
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
                      Text(
                        '配置与使用步骤',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '1. 点击上方「一键添加到控制中心」（或手动下拉控制中心 → 编辑 → 拖入「蜜蜂截图记账」）。\n'
                        '2. 点击「前往开启无障碍」→ 在「已下载的应用 / 已安装的服务」中开启「蜜蜂记账快捷截图」。\n'
                        '   * 若小米/三星/OPPO/vivo 提示「受限设置」导致开关灰显，请先点上方「应用详情(受限设置)」→ 点击右上角菜单「允许受限设置」，再返回开启无障碍。\n'
                        '3. 在微信/支付宝/银行账单页面下拉控制中心点击「蜜蜂截图记账」→ 框选账单区域点击右上角确认 → 自动调用 AI 记账并弹出结果通知。',
                        style: Theme.of(context).textTheme.bodySmall,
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
