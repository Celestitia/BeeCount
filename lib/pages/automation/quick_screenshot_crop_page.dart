import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/db.dart';
import '../../providers.dart';

/// 裁剪并预选账户后的返回结果
class QuickScreenshotCropResult {
  final String croppedPath;
  final int? accountId;
  final String? accountName;

  const QuickScreenshotCropResult({
    required this.croppedPath,
    this.accountId,
    this.accountName,
  });
}

enum _DragHandle {
  none,
  move,
  topLeft,
  topRight,
  bottomLeft,
  bottomRight,
  top,
  bottom,
  left,
  right,
}

/// 控制中心快捷截图专用裁剪 + 关联账户选择页面
///
/// 同屏完成：
/// 1. 自由比例拖拽/缩放裁剪账单区域；
/// 2. 提前指定该笔记账关联的资产账户（默认「自动识别」）。
class QuickScreenshotCropPage extends ConsumerStatefulWidget {
  final String imagePath;

  const QuickScreenshotCropPage({
    super.key,
    required this.imagePath,
  });

  @override
  ConsumerState<QuickScreenshotCropPage> createState() =>
      _QuickScreenshotCropPageState();
}

class _QuickScreenshotCropPageState
    extends ConsumerState<QuickScreenshotCropPage> {
  static const Color _accentColor = Color(0xFFF5A623);
  static const double _minNormSize = 0.08;

  ui.Image? _decodedImage;
  String? _loadError;
  bool _saving = false;

  /// 归一化裁剪框（相对图片自身 0.0 ~ 1.0）
  Rect _cropNorm = const Rect.fromLTWH(0.0, 0.0, 1.0, 1.0);
  _DragHandle _activeHandle = _DragHandle.none;
  Offset _lastFocalPoint = Offset.zero;
  Rect _currentImageDisplayRect = Rect.zero;

  List<Account> _accounts = const [];
  int? _selectedAccountId;

  @override
  void initState() {
    super.initState();
    _loadImage();
    _loadAccounts();
  }

  @override
  void dispose() {
    _decodedImage?.dispose();
    super.dispose();
  }

  Future<void> _loadImage() async {
    try {
      final bytes = await File(widget.imagePath).readAsBytes();
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      if (!mounted) {
        frame.image.dispose();
        return;
      }
      setState(() {
        _decodedImage = frame.image;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadError = '加载截图失败: $e';
      });
    }
  }

  Future<void> _loadAccounts() async {
    try {
      final accounts = await ref.read(repositoryProvider).getAllAccounts();
      if (!mounted) return;
      setState(() {
        _accounts = accounts;
      });
    } catch (_) {
      // 读取失败时仍允许按「自动识别」记账
    }
  }

  Rect _computeDisplayRect(Size areaSize, ui.Image img) {
    if (areaSize.width <= 0 || areaSize.height <= 0) return Rect.zero;
    const pad = 16.0;
    final availW = math.max(1.0, areaSize.width - pad * 2);
    final availH = math.max(1.0, areaSize.height - pad * 2);
    final imgAspect = img.width / img.height;
    final availAspect = availW / availH;

    double drawW;
    double drawH;
    if (imgAspect > availAspect) {
      drawW = availW;
      drawH = drawW / imgAspect;
    } else {
      drawH = availH;
      drawW = drawH * imgAspect;
    }
    final left = (areaSize.width - drawW) / 2;
    final top = (areaSize.height - drawH) / 2;
    return Rect.fromLTWH(left, top, drawW, drawH);
  }

  Rect _normToDisplay(Rect norm, Rect displayRect) {
    return Rect.fromLTRB(
      displayRect.left + norm.left * displayRect.width,
      displayRect.top + norm.top * displayRect.height,
      displayRect.left + norm.right * displayRect.width,
      displayRect.top + norm.bottom * displayRect.height,
    );
  }

  _DragHandle _hitTestHandle(Offset pos, Rect cropDisplay) {
    const cornerRadius = 32.0;
    const edgeMargin = 22.0;

    if ((pos - cropDisplay.topLeft).distance <= cornerRadius) {
      return _DragHandle.topLeft;
    }
    if ((pos - cropDisplay.topRight).distance <= cornerRadius) {
      return _DragHandle.topRight;
    }
    if ((pos - cropDisplay.bottomLeft).distance <= cornerRadius) {
      return _DragHandle.bottomLeft;
    }
    if ((pos - cropDisplay.bottomRight).distance <= cornerRadius) {
      return _DragHandle.bottomRight;
    }

    final withinX = pos.dx >= cropDisplay.left - edgeMargin &&
        pos.dx <= cropDisplay.right + edgeMargin;
    final withinY = pos.dy >= cropDisplay.top - edgeMargin &&
        pos.dy <= cropDisplay.bottom + edgeMargin;

    if (withinX && (pos.dy - cropDisplay.top).abs() <= edgeMargin) {
      return _DragHandle.top;
    }
    if (withinX && (pos.dy - cropDisplay.bottom).abs() <= edgeMargin) {
      return _DragHandle.bottom;
    }
    if (withinY && (pos.dx - cropDisplay.left).abs() <= edgeMargin) {
      return _DragHandle.left;
    }
    if (withinY && (pos.dx - cropDisplay.right).abs() <= edgeMargin) {
      return _DragHandle.right;
    }
    if (cropDisplay.contains(pos)) {
      return _DragHandle.move;
    }
    return _DragHandle.none;
  }

  void _onPanStart(DragStartDetails details) {
    if (_currentImageDisplayRect.isEmpty) return;
    final cropDisplay = _normToDisplay(_cropNorm, _currentImageDisplayRect);
    _activeHandle = _hitTestHandle(details.localPosition, cropDisplay);
    _lastFocalPoint = details.localPosition;
  }

  void _onPanUpdate(DragUpdateDetails details) {
    if (_activeHandle == _DragHandle.none || _currentImageDisplayRect.isEmpty) {
      return;
    }
    final delta = details.localPosition - _lastFocalPoint;
    _lastFocalPoint = details.localPosition;

    final dx = delta.dx / _currentImageDisplayRect.width;
    final dy = delta.dy / _currentImageDisplayRect.height;

    var left = _cropNorm.left;
    var top = _cropNorm.top;
    var right = _cropNorm.right;
    var bottom = _cropNorm.bottom;

    switch (_activeHandle) {
      case _DragHandle.move:
        final w = right - left;
        final h = bottom - top;
        left = (left + dx).clamp(0.0, 1.0 - w);
        top = (top + dy).clamp(0.0, 1.0 - h);
        right = left + w;
        bottom = top + h;
        break;
      case _DragHandle.topLeft:
        left = (left + dx).clamp(0.0, right - _minNormSize);
        top = (top + dy).clamp(0.0, bottom - _minNormSize);
        break;
      case _DragHandle.topRight:
        right = (right + dx).clamp(left + _minNormSize, 1.0);
        top = (top + dy).clamp(0.0, bottom - _minNormSize);
        break;
      case _DragHandle.bottomLeft:
        left = (left + dx).clamp(0.0, right - _minNormSize);
        bottom = (bottom + dy).clamp(top + _minNormSize, 1.0);
        break;
      case _DragHandle.bottomRight:
        right = (right + dx).clamp(left + _minNormSize, 1.0);
        bottom = (bottom + dy).clamp(top + _minNormSize, 1.0);
        break;
      case _DragHandle.top:
        top = (top + dy).clamp(0.0, bottom - _minNormSize);
        break;
      case _DragHandle.bottom:
        bottom = (bottom + dy).clamp(top + _minNormSize, 1.0);
        break;
      case _DragHandle.left:
        left = (left + dx).clamp(0.0, right - _minNormSize);
        break;
      case _DragHandle.right:
        right = (right + dx).clamp(left + _minNormSize, 1.0);
        break;
      case _DragHandle.none:
        break;
    }

    setState(() {
      _cropNorm = Rect.fromLTRB(left, top, right, bottom);
    });
  }

  void _onPanEnd(DragEndDetails details) {
    _activeHandle = _DragHandle.none;
  }

  Future<void> _confirmCrop() async {
    final img = _decodedImage;
    if (img == null || _saving) return;
    setState(() => _saving = true);

    try {
      final srcLeft = (_cropNorm.left * img.width).round().clamp(0, img.width - 1);
      final srcTop = (_cropNorm.top * img.height).round().clamp(0, img.height - 1);
      final srcRight =
          (_cropNorm.right * img.width).round().clamp(srcLeft + 1, img.width);
      final srcBottom =
          (_cropNorm.bottom * img.height).round().clamp(srcTop + 1, img.height);

      final outW = srcRight - srcLeft;
      final outH = srcBottom - srcTop;

      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      final srcRect = Rect.fromLTRB(
        srcLeft.toDouble(),
        srcTop.toDouble(),
        srcRight.toDouble(),
        srcBottom.toDouble(),
      );
      final dstRect = Rect.fromLTWH(0, 0, outW.toDouble(), outH.toDouble());
      canvas.drawImageRect(img, srcRect, dstRect, Paint());

      final picture = recorder.endRecording();
      final croppedImg = await picture.toImage(outW, outH);
      final byteData =
          await croppedImg.toByteData(format: ui.ImageByteFormat.png);
      croppedImg.dispose();
      picture.dispose();

      if (byteData == null) {
        throw StateError('无法导出裁剪后的图片数据');
      }

      final parentDir = File(widget.imagePath).parent;
      final outPath =
          '${parentDir.path}${Platform.pathSeparator}qs_crop_${DateTime.now().millisecondsSinceEpoch}.png';
      await File(outPath).writeAsBytes(
        byteData.buffer.asUint8List(),
        flush: true,
      );

      Account? selectedAccount;
      if (_selectedAccountId != null) {
        for (final a in _accounts) {
          if (a.id == _selectedAccountId) {
            selectedAccount = a;
            break;
          }
        }
      }

      if (!mounted) return;
      Navigator.of(context).pop(
        QuickScreenshotCropResult(
          croppedPath: outPath,
          accountId: selectedAccount?.id,
          accountName: selectedAccount?.name,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('裁剪保存失败: $e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: _accentColor,
        foregroundColor: Colors.white,
        leading: IconButton(
          icon: const Icon(Icons.close),
          tooltip: '取消',
          onPressed: _saving ? null : () => Navigator.of(context).pop(null),
        ),
        title: const Text('裁剪账单截图'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: '重置选区',
            onPressed: _saving
                ? null
                : () => setState(() {
                      _cropNorm = const Rect.fromLTWH(0.0, 0.0, 1.0, 1.0);
                    }),
          ),
          TextButton.icon(
            onPressed: (_decodedImage == null || _saving) ? null : _confirmCrop,
            style: TextButton.styleFrom(foregroundColor: Colors.white),
            icon: _saving
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.check),
            label: const Text(
              '识别记账',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: _loadError != null
                ? Center(
                    child: Text(
                      _loadError!,
                      style: const TextStyle(color: Colors.white70),
                    ),
                  )
                : _decodedImage == null
                    ? const Center(
                        child: CircularProgressIndicator(color: _accentColor),
                      )
                    : LayoutBuilder(
                        builder: (context, constraints) {
                          final areaSize = Size(
                            constraints.maxWidth,
                            constraints.maxHeight,
                          );
                          final displayRect =
                              _computeDisplayRect(areaSize, _decodedImage!);
                          _currentImageDisplayRect = displayRect;
                          final cropDisplay =
                              _normToDisplay(_cropNorm, displayRect);

                          return GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onPanStart: _onPanStart,
                            onPanUpdate: _onPanUpdate,
                            onPanEnd: _onPanEnd,
                            child: CustomPaint(
                              size: areaSize,
                              painter: _CropOverlayPainter(
                                image: _decodedImage!,
                                imageRect: displayRect,
                                cropRect: cropDisplay,
                                accentColor: _accentColor,
                              ),
                            ),
                          );
                        },
                      ),
          ),
          _buildAccountBar(),
        ],
      ),
    );
  }

  Widget _buildAccountBar() {
    return Container(
      width: double.infinity,
      color: const Color(0xFF181A1F),
      padding: EdgeInsets.fromLTRB(
        14,
        10,
        14,
        12 + MediaQuery.of(context).padding.bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.account_balance_wallet_outlined,
                size: 16,
                color: _accentColor,
              ),
              const SizedBox(width: 6),
              const Text(
                '关联账户',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                _selectedAccountId == null ? '默认由 AI 自动识别' : '已指定入账账户',
                style: const TextStyle(
                  color: Colors.white54,
                  fontSize: 12,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _buildAccountChip(
                  label: '自动识别',
                  selected: _selectedAccountId == null,
                  onTap: () => setState(() => _selectedAccountId = null),
                ),
                for (final account in _accounts)
                  Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: _buildAccountChip(
                      label: account.currency.toUpperCase() == 'CNY'
                          ? account.name
                          : '${account.name} (${account.currency})',
                      selected: _selectedAccountId == account.id,
                      onTap: () =>
                          setState(() => _selectedAccountId = account.id),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAccountChip({
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(18),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? _accentColor : const Color(0xFF282B33),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: selected ? _accentColor : Colors.white24,
            width: 1,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? Colors.black : Colors.white,
            fontSize: 13,
            fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
          ),
        ),
      ),
    );
  }
}

class _CropOverlayPainter extends CustomPainter {
  final ui.Image image;
  final Rect imageRect;
  final Rect cropRect;
  final Color accentColor;

  _CropOverlayPainter({
    required this.image,
    required this.imageRect,
    required this.cropRect,
    required this.accentColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    // 绘制原图
    final src = Rect.fromLTWH(
      0,
      0,
      image.width.toDouble(),
      image.height.toDouble(),
    );
    canvas.drawImageRect(image, src, imageRect, Paint());

    // 绘制裁剪框外半透明遮罩
    final overlayPath = Path()
      ..addRect(imageRect)
      ..addRect(cropRect)
      ..fillType = PathFillType.evenOdd;
    canvas.drawPath(
      overlayPath,
      Paint()..color = Colors.black.withValues(alpha: 0.58),
    );

    // 裁剪框白色细边框
    final borderPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.9)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    canvas.drawRect(cropRect, borderPaint);

    // 九宫格辅助线
    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.35)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.8;
    final thirdW = cropRect.width / 3;
    final thirdH = cropRect.height / 3;
    for (var i = 1; i <= 2; i++) {
      canvas.drawLine(
        Offset(cropRect.left + thirdW * i, cropRect.top),
        Offset(cropRect.left + thirdW * i, cropRect.bottom),
        gridPaint,
      );
      canvas.drawLine(
        Offset(cropRect.left, cropRect.top + thirdH * i),
        Offset(cropRect.right, cropRect.top + thirdH * i),
        gridPaint,
      );
    }

    // 四角加粗高亮拖拽角标
    final cornerPaint = Paint()
      ..color = accentColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.5
      ..strokeCap = StrokeCap.square;
    const len = 20.0;
    // 左上
    canvas.drawLine(
      cropRect.topLeft,
      cropRect.topLeft + const Offset(len, 0),
      cornerPaint,
    );
    canvas.drawLine(
      cropRect.topLeft,
      cropRect.topLeft + const Offset(0, len),
      cornerPaint,
    );
    // 右上
    canvas.drawLine(
      cropRect.topRight,
      cropRect.topRight + const Offset(-len, 0),
      cornerPaint,
    );
    canvas.drawLine(
      cropRect.topRight,
      cropRect.topRight + const Offset(0, len),
      cornerPaint,
    );
    // 左下
    canvas.drawLine(
      cropRect.bottomLeft,
      cropRect.bottomLeft + const Offset(len, 0),
      cornerPaint,
    );
    canvas.drawLine(
      cropRect.bottomLeft,
      cropRect.bottomLeft + const Offset(0, -len),
      cornerPaint,
    );
    // 右下
    canvas.drawLine(
      cropRect.bottomRight,
      cropRect.bottomRight + const Offset(-len, 0),
      cornerPaint,
    );
    canvas.drawLine(
      cropRect.bottomRight,
      cropRect.bottomRight + const Offset(0, -len),
      cornerPaint,
    );
  }

  @override
  bool shouldRepaint(covariant _CropOverlayPainter oldDelegate) {
    return oldDelegate.image != image ||
        oldDelegate.imageRect != imageRect ||
        oldDelegate.cropRect != cropRect;
  }
}
