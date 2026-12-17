package com.tntlikely.beecount

import android.app.Notification
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import android.util.Log

/**
 * Android 通知栏支付监听服务
 * 监听系统通知栏中的支付/收款/银行账单推送，交给 NotificationBillingBridge 过滤并派发到 Flutter 自动记账。
 */
class PaymentNotificationListenerService : NotificationListenerService() {
    companion object {
        private const val TAG = "PaymentNotificationSvc"
    }

    override fun onCreate() {
        super.onCreate()
        NotificationBillingBridge.logLifecycleEvent("监听服务已创建(onCreate)")
        Log.i(TAG, "通知栏监听服务已创建")
    }

    override fun onDestroy() {
        NotificationBillingBridge.setListenerConnected(false)
        NotificationBillingBridge.logLifecycleEvent("监听服务已销毁(onDestroy)")
        Log.w(TAG, "通知栏监听服务已销毁")
        super.onDestroy()
    }

    override fun onListenerConnected() {
        super.onListenerConnected()
        NotificationBillingBridge.setListenerConnected(true)
        Log.i(TAG, "通知栏监听服务已连接")
    }

    override fun onListenerDisconnected() {
        super.onListenerDisconnected()
        NotificationBillingBridge.setListenerConnected(false)
        Log.w(TAG, "通知栏监听服务已断开")
    }

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        if (sbn == null) return
        if (!NotificationBillingBridge.isListenerConnected()) {
            NotificationBillingBridge.setListenerConnected(true)
        }
        try {
            val notification = sbn.notification ?: return
            // 跳过常驻通知和通知组摘要，避免重复与无效触发
            val flags = notification.flags
            if ((flags and Notification.FLAG_ONGOING_EVENT) != 0) return
            if ((flags and Notification.FLAG_GROUP_SUMMARY) != 0) return

            val extras = notification.extras ?: return
            val title = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString().orEmpty()
            val bigText = extras.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString().orEmpty()
            val text = extras.getCharSequence(Notification.EXTRA_TEXT)?.toString().orEmpty()
            val subText = extras.getCharSequence(Notification.EXTRA_SUB_TEXT)?.toString().orEmpty()
            val textLines = extras.getCharSequenceArray(Notification.EXTRA_TEXT_LINES)
                ?.mapNotNull { it?.toString()?.trim() }
                ?.filter { it.isNotEmpty() }
                ?.joinToString("\n")
                .orEmpty()

            val body = when {
                bigText.isNotBlank() -> bigText
                textLines.isNotBlank() -> textLines
                text.isNotBlank() -> text
                else -> subText
            }
            if (title.isBlank() && body.isBlank()) return

            NotificationBillingBridge.onNotificationReceived(
                context = applicationContext,
                packageName = sbn.packageName ?: return,
                title = title,
                content = body,
                postTime = if (sbn.postTime > 0) sbn.postTime else System.currentTimeMillis()
            )
        } catch (e: Exception) {
            Log.e(TAG, "处理通知异常: ${e.message}", e)
        }
    }
}
