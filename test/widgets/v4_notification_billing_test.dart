import 'package:beecount/l10n/app_localizations.dart';
import 'package:beecount/pages/automation/android/bindings/notification_billing_actions.dart';
import 'package:beecount/pages/automation/notification_billing_settings_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeNotificationBillingActions
    implements NotificationBillingAndroidActions {
  bool enabled = false;
  bool permissionGranted = true;
  bool listenerConnected = true;
  bool simulateResult = true;
  int openSettingsCalls = 0;
  int enableCalls = 0;
  int disableCalls = 0;
  int simulateCalls = 0;
  int rebindCalls = 0;
  bool? lastForceToggle;
  int disposals = 0;
  List<String> logs = const ['[12:00:00] 已入队[微信] ¥36.50: 微信支付'];

  @override
  Future<bool> isEnabled() async => enabled;

  @override
  Future<bool> isPermissionGranted() async => permissionGranted;

  @override
  Future<bool> openListenerSettings() async {
    openSettingsCalls++;
    return true;
  }

  @override
  Future<void> enable() async {
    enableCalls++;
    enabled = true;
  }

  @override
  Future<void> disable() async {
    disableCalls++;
    enabled = false;
  }

  @override
  Future<bool> simulateNotification() async {
    simulateCalls++;
    return simulateResult;
  }

  @override
  Future<bool> requestRebind({bool forceToggle = false}) async {
    rebindCalls++;
    lastForceToggle = forceToggle;
    if (!permissionGranted) return false;
    listenerConnected = true;
    return true;
  }

  @override
  Future<Map<String, dynamic>> getDiagnostics() async => {
        'permissionGranted': permissionGranted,
        'listenerConnected': listenerConnected,
        'enabled': enabled,
        'pendingCount': 0,
        'recentLogs': logs,
      };

  @override
  Future<Map<String, dynamic>> batteryInfo() async => {
        'isIgnoring': true,
        'canRequest': true,
        'manufacturer': 'Xiaomi',
        'model': 'Test',
        'androidVersion': '16',
      };

  @override
  Future<bool> requestIgnoreBatteryOptimizations() async => true;

  @override
  void dispose() {
    disposals++;
  }
}

Widget _host(FakeNotificationBillingActions actions) => ProviderScope(
      overrides: [
        notificationBillingAndroidActionsFactoryProvider
            .overrideWithValue((_) => actions),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('zh'),
        home: const NotificationBillingSettingsPage(),
      ),
    );

Future<void> _finish(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 4));
}

void main() {
  testWidgets('loads standalone notification billing page and toggles switch',
      (tester) async {
    final actions = FakeNotificationBillingActions();
    await tester.pumpWidget(_host(actions));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('notification-billing-card')),
        findsOneWidget);
    expect(find.textContaining('服务：已连接'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('notification-billing-switch')));
    await tester.pumpAndSettle();
    expect(actions.enableCalls, 1);
    expect(actions.enabled, isTrue);

    await tester.tap(find.byKey(const ValueKey('notification-billing-switch')));
    await tester.pumpAndSettle();
    expect(actions.disableCalls, 1);
    expect(actions.enabled, isFalse);

    await _finish(tester);
  });

  testWidgets('redirects to system settings when permission is not granted',
      (tester) async {
    final actions = FakeNotificationBillingActions()..permissionGranted = false;
    await tester.pumpWidget(_host(actions));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('notification-billing-switch')));
    await tester.pumpAndSettle();

    expect(actions.openSettingsCalls, 1);
    expect(actions.enableCalls, 0);

    await _finish(tester);
  });

  testWidgets('runs simulation and opens diagnostics dialog', (tester) async {
    final actions = FakeNotificationBillingActions();
    await tester.pumpWidget(_host(actions));
    await tester.pumpAndSettle();

    await tester
        .tap(find.byKey(const ValueKey('notification-billing-simulate')));
    await tester.pumpAndSettle();
    expect(actions.simulateCalls, 1);

    await tester
        .tap(find.byKey(const ValueKey('notification-billing-diagnostics')));
    await tester.pumpAndSettle();
    expect(find.text('通知监听诊断日志'), findsOneWidget);
    expect(find.textContaining('已入队[微信] ¥36.50'), findsOneWidget);

    await _finish(tester);
  });

  testWidgets('shows rebind button when granted but disconnected and reconnects',
      (tester) async {
    final actions = FakeNotificationBillingActions()
      ..permissionGranted = true
      ..listenerConnected = false;
    await tester.pumpWidget(_host(actions));
    await tester.pumpAndSettle();

    expect(find.textContaining('服务：未连接'), findsOneWidget);
    final rebindButton =
        find.byKey(const ValueKey('notification-billing-rebind'));
    expect(rebindButton, findsOneWidget);

    await tester.tap(rebindButton);
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pumpAndSettle();

    expect(actions.rebindCalls, 1);
    expect(actions.lastForceToggle, isTrue);
    expect(find.textContaining('服务：已连接'), findsOneWidget);
    expect(rebindButton, findsNothing);

    await _finish(tester);
  });
}
