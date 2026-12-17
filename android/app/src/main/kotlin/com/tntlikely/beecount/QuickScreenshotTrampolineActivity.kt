package com.tntlikely.beecount

import android.app.Activity
import android.os.Build
import android.os.Bundle

/**
 * 透明无动画中转 Activity，仅用于配合 TileService.startActivityAndCollapse()
 * 强制收起 HyperOS / MIUI / One UI / ColorOS 等定制系统的控制中心面板。
 *
 * 启动后立即 finish() 且不入最近任务列表、不拉起 MainActivity 任务栈，
 * 随后由无障碍服务在面板完全收起动画结束后截取底层应用画面。
 */
class QuickScreenshotTrampolineActivity : Activity() {

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        LoggerPlugin.info("QuickScreenshotTrampoline", "已通过 startActivityAndCollapse 收起控制中心，准备截屏")
        QuickScreenshotAccessibilityService.requestCaptureAfterCollapse(delayMs = 600L)
        finish()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            overrideActivityTransition(OVERRIDE_TRANSITION_CLOSE, 0, 0)
        } else {
            @Suppress("DEPRECATION")
            overridePendingTransition(0, 0)
        }
    }
}
