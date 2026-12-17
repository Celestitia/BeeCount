package com.tntlikely.beecount

import android.accessibilityservice.AccessibilityService
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.view.Display
import android.view.accessibility.AccessibilityEvent
import android.widget.Toast
import java.io.File
import java.io.FileOutputStream

/**
 * 蜜蜂记账快捷截图无障碍服务（Android 11+）
 *
 * 仅在用户主动点击控制中心「蜜蜂截图记账」快捷开关时触发：
 * 1. 收起通知栏/控制中心；
 * 2. 延迟等待面板动画结束；
 * 3. 调用系统 takeScreenshot() 截取当前应用界面；
 * 4. 将临时截图路径传给 MainActivity 进入裁剪与 AI 记账流程。
 */
class QuickScreenshotAccessibilityService : AccessibilityService() {

    private val mainHandler = Handler(Looper.getMainLooper())

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
        LoggerPlugin.info(TAG, "快捷截图无障碍服务已连接")
        QuickScreenshotTileService.requestTileUpdate(this)
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        // 不监听界面事件，仅按需响应快捷开关截屏请求
    }

    override fun onInterrupt() {
        // 无需处理
    }

    override fun onUnbind(intent: Intent?): Boolean {
        if (instance === this) {
            instance = null
        }
        LoggerPlugin.info(TAG, "快捷截图无障碍服务已断开")
        QuickScreenshotTileService.requestTileUpdate(this)
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        if (instance === this) {
            instance = null
        }
        super.onDestroy()
    }

    private fun performCaptureAfterCollapse() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
            showToast("快捷截图需要 Android 11 及以上系统")
            return
        }

        // 收起控制中心/通知栏面板
        val collapsed = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            performGlobalAction(GLOBAL_ACTION_DISMISS_NOTIFICATION_SHADE)
        } else {
            performGlobalAction(GLOBAL_ACTION_BACK)
        }
        LoggerPlugin.info(TAG, "触发快捷截图，收起控制中心结果: $collapsed")

        // 等待系统控制中心收起动画完成后再截取底层应用画面
        mainHandler.postDelayed({
            takeScreenshotNow()
        }, SHADE_COLLAPSE_DELAY_MS)
    }

    private fun takeScreenshotNow() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return
        try {
            takeScreenshot(
                Display.DEFAULT_DISPLAY,
                mainExecutor,
                object : TakeScreenshotCallback {
                    override fun onSuccess(screenshot: ScreenshotResult) {
                        var hardwareBitmap: Bitmap? = null
                        var softwareBitmap: Bitmap? = null
                        val buffer = screenshot.hardwareBuffer
                        try {
                            hardwareBitmap = Bitmap.wrapHardwareBuffer(buffer, screenshot.colorSpace)
                            if (hardwareBitmap == null) {
                                LoggerPlugin.error(TAG, "wrapHardwareBuffer 返回 null")
                                showToast("截图失败，请重试")
                                return
                            }
                            softwareBitmap = hardwareBitmap.copy(Bitmap.Config.ARGB_8888, false)
                            if (softwareBitmap == null) {
                                LoggerPlugin.error(TAG, "转换软件 Bitmap 失败")
                                showToast("截图失败，请重试")
                                return
                            }

                            val outDir = File(cacheDir, "quick_screenshots")
                            if (!outDir.exists()) outDir.mkdirs()
                            val outFile = File(outDir, "qs_${System.currentTimeMillis()}.png")
                            FileOutputStream(outFile).use { fos ->
                                softwareBitmap.compress(Bitmap.CompressFormat.PNG, 100, fos)
                            }
                            LoggerPlugin.info(TAG, "快捷截图已保存: ${outFile.absolutePath}")
                            launchCropFlow(outFile.absolutePath)
                        } catch (e: Exception) {
                            LoggerPlugin.error(TAG, "保存快捷截图异常: ${e.message}")
                            showToast("保存截图失败: ${e.message}")
                        } finally {
                            softwareBitmap?.recycle()
                            hardwareBitmap?.recycle()
                            try {
                                buffer.close()
                            } catch (_: Exception) {
                            }
                        }
                    }

                    override fun onFailure(errorCode: Int) {
                        LoggerPlugin.error(TAG, "系统 takeScreenshot 失败, errorCode=$errorCode")
                        val msg = when (errorCode) {
                            ERROR_TAKE_SCREENSHOT_INTERVAL_TIME_SHORT -> "截图过于频繁，请稍后再试"
                            ERROR_TAKE_SCREENSHOT_NO_ACCESSIBILITY_ACCESS -> "无障碍截图权限异常，请重新开关无障碍服务"
                            else -> "截图失败（错误码 $errorCode）"
                        }
                        showToast(msg)
                    }
                }
            )
        } catch (e: Exception) {
            LoggerPlugin.error(TAG, "调用 takeScreenshot 异常: ${e.message}")
            showToast("截图失败: ${e.message}")
        }
    }

    private fun launchCropFlow(screenshotPath: String) {
        val intent = Intent(this, MainActivity::class.java).apply {
            action = ACTION_QUICK_SCREENSHOT_CROP
            putExtra(EXTRA_SCREENSHOT_PATH, screenshotPath)
            addFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP
            )
        }
        startActivity(intent)
    }

    private fun showToast(message: String) {
        mainHandler.post {
            Toast.makeText(applicationContext, message, Toast.LENGTH_SHORT).show()
        }
    }

    companion object {
        private const val TAG = "QuickScreenshotA11y"
        private const val SHADE_COLLAPSE_DELAY_MS = 450L

        const val ACTION_QUICK_SCREENSHOT_CROP =
            "com.tntlikely.beecount.ACTION_QUICK_SCREENSHOT_CROP"
        const val ACTION_OPEN_QUICK_SCREENSHOT_SETTINGS =
            "com.tntlikely.beecount.ACTION_OPEN_QUICK_SCREENSHOT_SETTINGS"
        const val EXTRA_SCREENSHOT_PATH = "quick_screenshot_path"

        @Volatile
        private var instance: QuickScreenshotAccessibilityService? = null

        fun isServiceRunning(): Boolean = instance != null

        fun isServiceEnabledInSettings(context: Context): Boolean {
            return try {
                val enabled = Settings.Secure.getString(
                    context.contentResolver,
                    Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES
                ) ?: return false
                val target = ComponentName(
                    context,
                    QuickScreenshotAccessibilityService::class.java
                )
                val fullName = target.flattenToString()
                val shortName = target.flattenToShortString()
                enabled.split(':').any { item ->
                    item.equals(fullName, ignoreCase = true) ||
                        item.equals(shortName, ignoreCase = true)
                }
            } catch (_: Exception) {
                false
            }
        }

        fun requestCapture(): Boolean {
            val service = instance ?: return false
            service.performCaptureAfterCollapse()
            return true
        }
    }
}
