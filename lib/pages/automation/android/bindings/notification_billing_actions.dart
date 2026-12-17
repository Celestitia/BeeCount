import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../services/platform/notification_billing_service.dart';
import '../../../../utils/notification_android.dart';
import '../../../../utils/notification_factory.dart';

/// 通知栏自动记账页面设备动作接口（便于单测替换）
abstract class NotificationBillingAndroidActions {
  Future<bool> isEnabled();
  Future<bool> isPermissionGranted();
  Future<bool> openListenerSettings();
  Future<void> enable();
  Future<void> disable();
  Future<bool> simulateNotification();
  Future<bool> requestRebind({bool forceToggle = false});
  Future<Map<String, dynamic>> getDiagnostics();
  Future<Map<String, dynamic>> batteryInfo();
  Future<bool> requestIgnoreBatteryOptimizations();
  void dispose();
}

typedef NotificationBillingAndroidActionsFactory
    = NotificationBillingAndroidActions Function(ProviderContainer container);

final notificationBillingAndroidActionsFactoryProvider =
    Provider<NotificationBillingAndroidActionsFactory>(
        (ref) => _ProductionNotificationBillingActions.new);

class _ProductionNotificationBillingActions
    implements NotificationBillingAndroidActions {
  _ProductionNotificationBillingActions(ProviderContainer container)
      : _service = NotificationBillingService(container);

  final NotificationBillingService _service;

  AndroidNotificationUtil get _android =>
      NotificationFactory.getInstance() as AndroidNotificationUtil;

  @override
  Future<bool> isEnabled() => _service.isEnabled();

  @override
  Future<bool> isPermissionGranted() => _service.isPermissionGranted();

  @override
  Future<bool> openListenerSettings() => _service.openPermissionSettings();

  @override
  Future<void> enable() => _service.enable();

  @override
  Future<void> disable() => _service.disable();

  @override
  Future<bool> simulateNotification() => _service.simulateNotification();

  @override
  Future<bool> requestRebind({bool forceToggle = false}) =>
      _service.requestRebind(forceToggle: forceToggle);

  @override
  Future<Map<String, dynamic>> getDiagnostics() => _service.getDiagnostics();

  @override
  Future<Map<String, dynamic>> batteryInfo() =>
      _android.getBatteryOptimizationInfo();

  @override
  Future<bool> requestIgnoreBatteryOptimizations() =>
      _android.requestIgnoreBatteryOptimizations();

  @override
  void dispose() {
    _service.dispose();
  }
}
