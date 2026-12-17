import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_cropper/image_cropper.dart';

import '../../pages/automation/quick_screenshot_crop_page.dart';
import '../automation/auto_billing_service.dart';
import '../system/logger_service.dart';

/// 快捷截图无障碍服务状态
class QuickScreenshotAccessibilityStatus {
  final bool enabledInSettings;
  final bool running;
  final int apiLevel;

  const QuickScreenshotAccessibilityStatus({
    required this.enabledInSettings,
    required this.running,
    required this.apiLevel,
  });

  bool get supported => apiLevel >= 30;
  bool get ready => supported && running;
}

/// 控制中心快捷开关「蜜蜂截图记账」服务（Android 11+ 专用）
///
/// 接收原生无障碍服务截屏保存的临时图片路径，立即唤起自由比例裁剪（uCrop），
/// 裁剪确认后直接传入现有 [AutoBillingService.processScreenshot] 走视觉/OCR API 识别记账。
class QuickScreenshotTileService {
  static const _channel =
      MethodChannel('com.tntlikely.beecount/quick_screenshot');

  final ProviderContainer _container;
  late final AutoBillingService _autoBillingService;
  VoidCallback? _onOpenSettings;
  Future<QuickScreenshotCropResult?> Function(String imagePath)? _onOpenCropPage;
  bool _processing = false;

  static QuickScreenshotTileService? _instance;

  factory QuickScreenshotTileService(
    ProviderContainer container, {
    VoidCallback? onOpenSettings,
    Future<QuickScreenshotCropResult?> Function(String imagePath)?
        onOpenCropPage,
  }) {
    _instance ??= QuickScreenshotTileService._internal(container);
    if (onOpenSettings != null) {
      _instance!._onOpenSettings = onOpenSettings;
    }
    if (onOpenCropPage != null) {
      _instance!._onOpenCropPage = onOpenCropPage;
    }
    return _instance!;
  }

  QuickScreenshotTileService._internal(this._container) {
    _autoBillingService = AutoBillingService(_container);
    _setupMethodCallHandler();
  }

  void _setupMethodCallHandler() {
    if (!Platform.isAndroid) return;
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'onQuickScreenshotCaptured':
          final path = call.arguments as String?;
          if (path != null && path.isNotEmpty) {
            await handleCapturedScreenshot(path);
          }
          break;
        case 'onOpenQuickScreenshotSettings':
          _onOpenSettings?.call();
          break;
      }
    });
  }

  /// 检查并消费冷启动期间原生暂存的截屏或跳转配置请求
  Future<void> consumePendingActions() async {
    if (!Platform.isAndroid) return;
    try {
      final pendingPath =
          await _channel.invokeMethod<String>('consumePendingQuickScreenshot');
      if (pendingPath != null && pendingPath.isNotEmpty) {
        await handleCapturedScreenshot(pendingPath);
        return;
      }
      final openSettings =
          await _channel.invokeMethod<bool>('consumePendingOpenSettings') ??
              false;
      if (openSettings) {
        _onOpenSettings?.call();
      }
    } catch (e) {
      logger.warning('QuickScreenshotTile', '检查待处理快捷截图事件失败: $e');
    }
  }

  /// 查询无障碍截图服务状态
  Future<QuickScreenshotAccessibilityStatus> getAccessibilityStatus() async {
    if (!Platform.isAndroid) {
      return const QuickScreenshotAccessibilityStatus(
        enabledInSettings: false,
        running: false,
        apiLevel: 0,
      );
    }
    try {
      final raw = await _channel
          .invokeMapMethod<String, dynamic>('getAccessibilityStatus');
      return QuickScreenshotAccessibilityStatus(
        enabledInSettings: raw?['enabledInSettings'] == true,
        running: raw?['running'] == true,
        apiLevel: (raw?['apiLevel'] as num?)?.toInt() ?? 0,
      );
    } catch (e) {
      logger.warning('QuickScreenshotTile', '获取无障碍状态失败: $e');
      return const QuickScreenshotAccessibilityStatus(
        enabledInSettings: false,
        running: false,
        apiLevel: 0,
      );
    }
  }

  /// 跳转系统无障碍设置页
  Future<bool> openAccessibilitySettings() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('openAccessibilitySettings') ??
          false;
    } catch (e) {
      logger.warning('QuickScreenshotTile', '打开无障碍设置失败: $e');
      return false;
    }
  }

  /// 跳转应用详情页（用于 Android 13+ 侧载 APK 允许受限设置）
  Future<bool> openAppDetailsSettings() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('openAppDetailsSettings') ??
          false;
    } catch (e) {
      logger.warning('QuickScreenshotTile', '打开应用详情失败: $e');
      return false;
    }
  }

  /// 请求系统添加控制中心快捷开关（Android 13+ 支持一键弹窗）
  /// 返回值：'added' | 'already_added' | 'denied' | 'unsupported' | 'error_...'
  Future<String> requestAddQuickSettingsTile() async {
    if (!Platform.isAndroid) return 'unsupported';
    try {
      return await _channel
              .invokeMethod<String>('requestAddQuickSettingsTile') ??
          'unsupported';
    } catch (e) {
      logger.warning('QuickScreenshotTile', '请求添加快捷开关失败: $e');
      return 'error_$e';
    }
  }

  /// 裁剪快捷截图并直接复用现有 AutoBillingService.processScreenshot 识别入账
  Future<void> handleCapturedScreenshot(String rawPath) async {
    if (!Platform.isAndroid) return;
    if (_processing) {
      logger.info('QuickScreenshotTile', '已有快捷截图处理中，忽略重复请求');
      return;
    }
    _processing = true;
    String? croppedPath;
    try {
      final rawFile = File(rawPath);
      if (!await rawFile.exists()) {
        logger.warning('QuickScreenshotTile', '快捷截图文件不存在: $rawPath');
        return;
      }

      logger.info('QuickScreenshotTile', '打开截图裁剪与账户选择界面: $rawPath');
      int? selectedAccountId;
      String? selectedAccountName;

      if (_onOpenCropPage != null) {
        final cropResult = await _onOpenCropPage!(rawPath);
        if (cropResult == null) {
          logger.info('QuickScreenshotTile', '用户取消了截图裁剪');
          return;
        }
        croppedPath = cropResult.croppedPath;
        selectedAccountId = cropResult.accountId;
        selectedAccountName = cropResult.accountName;
      } else {
        final cropped = await ImageCropper().cropImage(
          sourcePath: rawPath,
          compressFormat: ImageCompressFormat.png,
          compressQuality: 95,
          uiSettings: [
            AndroidUiSettings(
              toolbarTitle: '裁剪账单截图',
              toolbarColor: const Color(0xFFF5A623),
              toolbarWidgetColor: Colors.white,
              activeControlsWidgetColor: const Color(0xFFF5A623),
              initAspectRatio: CropAspectRatioPreset.original,
              lockAspectRatio: false,
              hideBottomControls: false,
            ),
          ],
        );
        if (cropped == null) {
          logger.info('QuickScreenshotTile', '用户取消了截图裁剪');
          return;
        }
        croppedPath = cropped.path;
      }

      logger.info(
        'QuickScreenshotTile',
        '裁剪完成，传入自动记账流程: $croppedPath (accountId=$selectedAccountId, accountName=$selectedAccountName)',
      );
      await _autoBillingService.processScreenshot(
        croppedPath,
        showNotification: true,
        overrideAccountId: selectedAccountId,
        overrideAccountName: selectedAccountName,
      );
      logger.info('QuickScreenshotTile', '快捷截图识别与记账流程完成');
    } catch (e, stackTrace) {
      logger.error('QuickScreenshotTile', '快捷截图裁剪或识别失败', e, stackTrace);
    } finally {
      _processing = false;
      await _safeDelete(rawPath);
      if (croppedPath != null && croppedPath != rawPath) {
        await _safeDelete(croppedPath);
      }
    }
  }

  Future<void> _safeDelete(String path) async {
    try {
      final file = File(path);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
  }

  void dispose() {
    _autoBillingService.dispose();
  }
}
