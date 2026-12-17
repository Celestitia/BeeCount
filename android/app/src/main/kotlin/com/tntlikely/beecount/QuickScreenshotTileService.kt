package com.tntlikely.beecount

import android.app.PendingIntent
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import android.widget.Toast
import androidx.annotation.RequiresApi

/**
 * Android 控制中心 / 通知栏快捷开关：蜜蜂截图记账
 *
 * 点击后：
 * - 若已开启无障碍截图服务：收起控制中心 → 立即截取当前应用画面 → 进入裁剪与 AI 记账；
 * - 若尚未开启无障碍截图服务：收起控制中心并打开蜜蜂记账内的「控制中心快捷截图记账」配置页。
 */
@RequiresApi(Build.VERSION_CODES.N)
class QuickScreenshotTileService : TileService() {

    override fun onStartListening() {
        super.onStartListening()
        refreshTileState()
    }

    override fun onTileAdded() {
        super.onTileAdded()
        refreshTileState()
    }

    override fun onClick() {
        super.onClick()
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
            Toast.makeText(
                applicationContext,
                "快捷截图记账需要 Android 11 及以上系统",
                Toast.LENGTH_SHORT
            ).show()
            return
        }

        if (QuickScreenshotAccessibilityService.isServiceRunning()) {
            QuickScreenshotAccessibilityService.requestCapture()
            return
        }

        // 未开启无障碍服务时，收起面板并引导至应用内配置页
        val settingsIntent = Intent(this, MainActivity::class.java).apply {
            action = QuickScreenshotAccessibilityService.ACTION_OPEN_QUICK_SCREENSHOT_SETTINGS
            addFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP
            )
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            val pendingIntent = PendingIntent.getActivity(
                this,
                REQUEST_CODE_OPEN_SETTINGS,
                settingsIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            startActivityAndCollapse(pendingIntent)
        } else {
            @Suppress("DEPRECATION")
            startActivityAndCollapse(settingsIntent)
        }
    }

    private fun refreshTileState() {
        val tile = qsTile ?: return
        val running = QuickScreenshotAccessibilityService.isServiceRunning()
        val enabled = QuickScreenshotAccessibilityService.isServiceEnabledInSettings(this)
        tile.state = if (running) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            tile.subtitle = when {
                running -> "轻点截屏记账"
                enabled -> "待重新连接"
                else -> "需开启无障碍"
            }
        }
        tile.updateTile()
    }

    companion object {
        private const val REQUEST_CODE_OPEN_SETTINGS = 9201

        fun requestTileUpdate(context: Context) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                try {
                    requestListeningState(
                        context,
                        ComponentName(context, QuickScreenshotTileService::class.java)
                    )
                } catch (_: Exception) {
                }
            }
        }
    }
}
