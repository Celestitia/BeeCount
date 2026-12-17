import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../providers/cloud_mode_providers.dart';
import '../../utils/notification_factory.dart';
import '../automation/auto_billing_service.dart';
import '../automation/outlook_mail_billing_service.dart';
import '../system/logger_service.dart';

/// 通知栏自动记账服务（Android 专属）
///
/// 负责桥接 Android 原生 `PaymentNotificationListenerService` 与 BeeCount
/// 现有的 [AutoBillingService.processText] 文本记账流水线。
class NotificationBillingService {
  static const _channel =
      MethodChannel('com.tntlikely.beecount/notification_billing');
  static const _enabledKey = 'notification_billing_enabled';

  final ProviderContainer _container;
  late final AutoBillingService _autoBillingService;
  bool _draining = false;

  static NotificationBillingService? _instance;

  factory NotificationBillingService(ProviderContainer container) {
    _instance ??= NotificationBillingService._internal(container);
    return _instance!;
  }

  NotificationBillingService._internal(this._container) {
    _autoBillingService = AutoBillingService(_container);
    _setupMethodCallHandler();
  }

  void _setupMethodCallHandler() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onPendingNotificationsReady') {
        await drainPendingEvents();
      }
    });
  }

  /// 检查系统是否已授予「通知使用权」
  Future<bool> isPermissionGranted() async {
    if (!Platform.isAndroid) return false;
    try {
      final granted =
          await _channel.invokeMethod<bool>('isNotificationListenerEnabled');
      return granted ?? false;
    } catch (e) {
      logger.warning('NotificationBilling', '检查通知使用权失败: $e');
      return false;
    }
  }

  /// 打开系统「通知使用权」设置页
  Future<bool> openPermissionSettings() async {
    if (!Platform.isAndroid) return false;
    try {
      final opened =
          await _channel.invokeMethod<bool>('openNotificationListenerSettings');
      return opened ?? false;
    } catch (e) {
      logger.warning('NotificationBilling', '打开通知使用权设置页失败: $e');
      return false;
    }
  }

  /// 是否已开启通知栏自动记账
  Future<bool> isEnabled() async {
    if (!Platform.isAndroid) return false;
    try {
      final nativeEnabled = await _channel.invokeMethod<bool>('isEnabled');
      if (nativeEnabled != null) return nativeEnabled;
    } catch (_) {}
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_enabledKey) ?? false;
  }

  /// 启用通知栏自动记账
  Future<void> enable() async {
    if (!Platform.isAndroid) {
      throw UnsupportedError('仅支持 Android 平台');
    }
    await _channel.invokeMethod('setEnabled', {'enabled': true});
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_enabledKey, true);
    logger.info('NotificationBilling', '通知栏自动记账已启用');
    await drainPendingEvents();
  }

  /// 禁用通知栏自动记账
  Future<void> disable() async {
    if (Platform.isAndroid) {
      await _channel.invokeMethod('setEnabled', {'enabled': false});
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_enabledKey, false);
    logger.info('NotificationBilling', '通知栏自动记账已禁用');
  }

  /// 获取允许监听的应用包名白名单
  Future<List<String>> getAllowedPackages() async {
    if (!Platform.isAndroid) return const [];
    final raw =
        await _channel.invokeMethod<List<dynamic>>('getAllowedPackages');
    return raw?.map((e) => e.toString()).toList() ?? const [];
  }

  /// 更新允许监听的应用包名白名单
  Future<void> setAllowedPackages(List<String> packages) async {
    if (!Platform.isAndroid) return;
    await _channel.invokeMethod('setAllowedPackages', {'packages': packages});
  }

  /// 主动请求系统重新绑定通知监听服务（兼容三星 One UI 等未自动连接场景）
  Future<bool> requestRebind({bool forceToggle = false}) async {
    if (!Platform.isAndroid) return false;
    try {
      final ok = await _channel.invokeMethod<bool>(
        'requestRebind',
        {'forceToggle': forceToggle},
      );
      return ok ?? false;
    } catch (e) {
      logger.warning('NotificationBilling', '请求重连通知监听服务失败: $e');
      return false;
    }
  }

  /// 获取原生监听诊断信息（连接状态、权限、最近拦截/入队日志）
  Future<Map<String, dynamic>> getDiagnostics() async {
    if (!Platform.isAndroid) return const {};
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>('getDiagnostics');
      return raw ?? const {};
    } catch (e) {
      logger.warning('NotificationBilling', '获取通知监听诊断信息失败: $e');
      return const {};
    }
  }

  /// 触发一条模拟支付通知（走完整原生过滤 + 队列 + AI 识别 + 落库链路，方便真机自测）
  Future<bool> simulateNotification({
    String packageName = 'com.tencent.mm',
    String title = '微信支付',
    String content = '微信支付凭证：向星巴克咖啡付款¥36.50元',
  }) async {
    if (!Platform.isAndroid) return false;
    final accepted = await _channel.invokeMethod<bool>('simulateNotification', {
      'packageName': packageName,
      'title': title,
      'content': content,
    });
    return accepted ?? false;
  }

  /// 串行拉取并处理原生待处理队列中的所有支付通知
  Future<int> drainPendingEvents() async {
    if (!Platform.isAndroid || _draining) return 0;
    _draining = true;
    var processedCount = 0;
    try {
      while (true) {
        final raw =
            await _channel.invokeMethod<List<dynamic>>('drainPendingEvents');
        if (raw == null || raw.isEmpty) break;

        for (final item in raw) {
          if (item is! Map) continue;
          final packageName = (item['packageName'] ?? '').toString().trim();
          final appName = (item['appName'] ?? '').toString().trim();
          final title = (item['title'] ?? '').toString().trim();
          final content = (item['content'] ?? '').toString().trim();
          final sceneHint = (item['sceneHint'] ?? '').toString().trim();

          final formatted = formatNotificationText(
            appName: appName,
            title: title,
            content: content,
            sceneHint: sceneHint,
          );
          if (formatted.isEmpty) continue;

          logger.info('NotificationBilling', '开始处理支付通知: $formatted');
          final txId = await _autoBillingService.processText(formatted);
          if (txId != null) {
            processedCount++;
            if (packageName == 'com.tencent.mm' ||
                packageName == 'com.eg.android.AlipayGphone') {
              OutlookMailBillingService(_container)
                  .schedulePostNotificationSync();
            }
          }
        }
      }
    } catch (e, st) {
      logger.error('NotificationBilling', '消费支付通知队列失败: $e', e, st);
    } finally {
      _draining = false;
    }
    return processedCount;
  }

  static String formatNotificationText({
    required String appName,
    required String title,
    required String content,
    String sceneHint = '',
  }) {
    final parts = <String>[];
    if (appName.isNotEmpty) {
      parts.add('来源应用：$appName');
    }
    if (sceneHint == 'nfc_transit') {
      parts.add('交易场景：NFC交通卡刷卡消费（交通出行支出）');
    }
    if (title.isNotEmpty) {
      parts.add('通知标题：$title');
    }
    if (content.isNotEmpty) {
      parts.add('通知内容：$content');
    }
    return parts.join('\n');
  }

  void dispose() {
    _autoBillingService.dispose();
  }
}

/// Headless 后台入口：当 App 界面不在前台/已划掉时，由原生
/// `NotificationBillingBridge` 启动临时 FlutterEngine 执行本入口，
/// 消费完支付通知队列并落库后通知原生销毁引擎。
@pragma('vm:entry-point')
Future<void> notificationBillingBackgroundMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  const channel =
      MethodChannel('com.tntlikely.beecount/notification_billing');
  ProviderContainer? container;
  try {
    try {
      NotificationFactory.initializeTimeZone();
    } catch (_) {}

    container = ProviderContainer();
    final prefs = await SharedPreferences.getInstance();
    final modeStr = prefs.getString('app_mode');
    final mode = modeStr != null ? AppMode.fromString(modeStr) : AppMode.local;
    await container.read(appModeProvider.notifier).switchMode(mode);

    final autoBilling = AutoBillingService(container);
    while (true) {
      final raw = await channel.invokeMethod<List<dynamic>>('drainPendingEvents');
      if (raw == null || raw.isEmpty) break;
      for (final item in raw) {
        if (item is! Map) continue;
        final formatted = NotificationBillingService.formatNotificationText(
          appName: (item['appName'] ?? '').toString().trim(),
          title: (item['title'] ?? '').toString().trim(),
          content: (item['content'] ?? '').toString().trim(),
          sceneHint: (item['sceneHint'] ?? '').toString().trim(),
        );
        if (formatted.isEmpty) continue;
        await autoBilling.processText(formatted);
      }
    }
  } catch (e, st) {
    logger.error('NotificationBillingBg', '后台静默记账失败: $e', e, st);
  } finally {
    container?.dispose();
    try {
      await channel.invokeMethod('backgroundDrainComplete');
    } catch (_) {}
  }
}
