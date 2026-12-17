package com.tntlikely.beecount

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.service.notification.NotificationListenerService
import android.util.Log
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap

/**
 * 通知栏自动记账原生桥接层：
 * 1. 负责配置读写（开关、白名单包名）与系统权限检查/跳转
 * 2. 负责轻量关键词 + 金额正则过滤与 60s 去重（省 Token、防误触发）
 * 3. 负责可靠投递：
 *    - 待处理事件先持久化到本地队列
 *    - 主 FlutterEngine 存活时直接通过 MethodChannel 通知消费
 *    - 主界面不在前台/已划掉时，按需拉起单个 Headless FlutterEngine 静默消费队列后释放
 */
object NotificationBillingBridge {
    private const val TAG = "NotificationBilling"
    const val CHANNEL_NAME = "com.tntlikely.beecount/notification_billing"

    private const val PREFS_NAME = "notification_billing_prefs"
    private const val KEY_ENABLED = "enabled"
    private const val KEY_ALLOWED_PACKAGES = "allowed_packages"
    private const val KEY_PENDING_EVENTS = "pending_events"

    private const val MAX_PENDING_EVENTS = 50
    private const val DEDUP_WINDOW_MS = 60_000L
    private const val BACKGROUND_ENGINE_TIMEOUT_MS = 60_000L
    private const val AUTO_REBIND_COOLDOWN_MS = 10_000L

    val DEFAULT_ALLOWED_PACKAGES: List<String> = listOf(
        // 第三方支付
        "com.tencent.mm",                  // 微信
        "com.eg.android.AlipayGphone",     // 支付宝
        "com.unionpay",                    // 云闪付
        // 系统 NFC 交通卡 / 厂商钱包
        "com.miui.tsmclient",              // 小米智能卡 / NFC交通卡
        "com.mipay.wallet",                // 小米钱包
        "com.miui.nfc",                    // 小米NFC服务
        "com.android.nfc",                 // 系统NFC服务
        "com.huawei.wallet",               // 华为钱包
        "com.huawei.nfc",                  // 华为NFC服务
        "com.hihonor.wallet",              // 荣耀钱包
        "com.finshell.wallet",             // OPPO/一加/真我钱包
        "com.coloros.wallet",              // ColorOS钱包
        "com.oplus.wallet",                // OPlus钱包
        "com.vivo.wallet",                 // vivo钱包
        "com.samsung.android.spay",        // 三星Pay
        "com.meizu.flyme.wallet",          // 魅族钱包
        "com.google.android.apps.walletnfcrel", // Google钱包
        // 常见短信 App（通过短信通知覆盖银行卡/信用卡扣费）
        "com.google.android.apps.messaging",
        "com.android.mms",
        "com.samsung.android.messaging",
        "com.miui.mms",
        "com.huawei.message",
        "com.hihonor.mms",
        "com.coloros.mms",
        "com.oplus.mms",
        "com.vivo.message",
        // 常见主流银行 App
        "com.icbc",                        // 工商银行
        "com.chinamworld.main",            // 建设银行
        "com.android.bankabc",             // 农业银行
        "com.chinamworld.bocmbci",         // 中国银行
        "cmb.pb",                          // 招商银行
        "com.cmbchina.ccd.pluto.cmbActivity", // 掌上生活
        "com.bankcomm.Bankcomm",           // 交通银行
        "com.yitong.mbank.psbc",           // 邮储银行
        "com.pingan.paces.ccms",           // 平安口袋银行
        "cn.com.spdb.mobilebank.per",      // 浦发银行
        "com.cgbchina.xpt",                // 广发银行
        "com.ecitic.bank.mobile",          // 中信银行
        "cn.com.cmbc.newmbank",            // 民生银行
        "com.cib.cibmb",                   // 兴业银行
        "com.cebbank.mobile.cemb"          // 光大银行
    )

    private val APP_LABELS: Map<String, String> = mapOf(
        "com.tencent.mm" to "微信",
        "com.eg.android.AlipayGphone" to "支付宝",
        "com.unionpay" to "云闪付",
        "com.miui.tsmclient" to "小米NFC交通卡",
        "com.mipay.wallet" to "小米钱包",
        "com.miui.nfc" to "小米NFC服务",
        "com.android.nfc" to "系统NFC服务",
        "com.huawei.wallet" to "华为钱包",
        "com.huawei.nfc" to "华为NFC服务",
        "com.hihonor.wallet" to "荣耀钱包",
        "com.finshell.wallet" to "欢太钱包",
        "com.coloros.wallet" to "ColorOS钱包",
        "com.oplus.wallet" to "OPlus钱包",
        "com.vivo.wallet" to "vivo钱包",
        "com.samsung.android.spay" to "三星Pay",
        "com.meizu.flyme.wallet" to "魅族钱包",
        "com.google.android.apps.walletnfcrel" to "Google钱包",
        "com.google.android.apps.messaging" to "短信",
        "com.android.mms" to "短信",
        "com.samsung.android.messaging" to "短信",
        "com.miui.mms" to "短信",
        "com.huawei.message" to "短信",
        "com.hihonor.mms" to "短信",
        "com.coloros.mms" to "短信",
        "com.oplus.mms" to "短信",
        "com.vivo.message" to "短信",
        "com.icbc" to "工商银行",
        "com.chinamworld.main" to "建设银行",
        "com.android.bankabc" to "农业银行",
        "com.chinamworld.bocmbci" to "中国银行",
        "cmb.pb" to "招商银行",
        "com.cmbchina.ccd.pluto.cmbActivity" to "掌上生活",
        "com.bankcomm.Bankcomm" to "交通银行",
        "com.yitong.mbank.psbc" to "邮储银行",
        "com.pingan.paces.ccms" to "平安银行",
        "cn.com.spdb.mobilebank.per" to "浦发银行",
        "com.cgbchina.xpt" to "广发银行",
        "com.ecitic.bank.mobile" to "中信银行",
        "cn.com.cmbc.newmbank" to "民生银行",
        "com.cib.cibmb" to "兴业银行",
        "com.cebbank.mobile.cemb" to "光大银行"
    )

    private val mainHandler = Handler(Looper.getMainLooper())
    private val queueLock = Any()
    private val logLock = Any()
    private val recentFingerprints = ConcurrentHashMap<String, Long>()
    private val recentLogs = ArrayDeque<String>(20)

    @Volatile
    private var listenerConnected: Boolean = false

    @Volatile
    private var lastAutoRebindAt: Long = 0L

    @Volatile
    private var mainChannel: MethodChannel? = null

    @Volatile
    private var backgroundEngine: FlutterEngine? = null

    @Volatile
    private var backgroundTimeoutRunnable: Runnable? = null

    private fun prefs(context: Context) =
        context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    fun isListenerConnected(): Boolean = listenerConnected

    fun setListenerConnected(connected: Boolean) {
        listenerConnected = connected
        appendLog(if (connected) "系统监听服务已连接" else "系统监听服务已断开")
    }

    fun logLifecycleEvent(message: String) {
        appendLog(message)
    }

    fun getDiagnostics(context: Context): Map<String, Any> {
        val logs = synchronized(logLock) { recentLogs.toList() }
        return mapOf(
            "permissionGranted" to isNotificationListenerEnabled(context),
            "listenerConnected" to listenerConnected,
            "enabled" to isEnabled(context),
            "pendingCount" to getPendingCount(context),
            "recentLogs" to logs
        )
    }

    private fun appendLog(message: String) {
        val time = java.text.SimpleDateFormat("HH:mm:ss", java.util.Locale.getDefault())
            .format(java.util.Date())
        synchronized(logLock) {
            if (recentLogs.size >= 15) {
                recentLogs.removeFirst()
            }
            recentLogs.addLast("[$time] $message")
        }
    }

    fun attachMainChannel(channel: MethodChannel) {
        mainChannel = channel
        Log.d(TAG, "主 FlutterEngine MethodChannel 已挂载")
    }

    fun detachMainChannel(channel: MethodChannel) {
        if (mainChannel === channel) {
            mainChannel = null
            Log.d(TAG, "主 FlutterEngine MethodChannel 已卸载")
        }
    }

    fun isEnabled(context: Context): Boolean {
        return prefs(context).getBoolean(KEY_ENABLED, false)
    }

    fun setEnabled(context: Context, enabled: Boolean) {
        prefs(context).edit().putBoolean(KEY_ENABLED, enabled).apply()
        Log.i(TAG, "通知栏自动记账开关已更新: $enabled")
        LoggerPlugin.info(TAG, "通知栏自动记账开关已更新: $enabled")
        if (enabled && isNotificationListenerEnabled(context) && !listenerConnected) {
            requestRebind(context, forceToggleComponent = false)
        }
    }

    fun getAllowedPackages(context: Context): List<String> {
        val stored = prefs(context).getStringSet(KEY_ALLOWED_PACKAGES, null)
        return if (stored == null) DEFAULT_ALLOWED_PACKAGES else stored.sorted()
    }

    fun setAllowedPackages(context: Context, packages: List<String>) {
        val cleaned = packages.map { it.trim() }.filter { it.isNotEmpty() }.toSet()
        prefs(context).edit().putStringSet(KEY_ALLOWED_PACKAGES, cleaned).apply()
        Log.i(TAG, "已更新通知监听白名单，共 ${cleaned.size} 个包名")
    }

    fun isNotificationListenerEnabled(context: Context): Boolean {
        val flat = Settings.Secure.getString(
            context.contentResolver,
            "enabled_notification_listeners"
        ) ?: return false
        val expected = ComponentName(context, PaymentNotificationListenerService::class.java)
        return flat.split(':').any { item ->
            val cn = ComponentName.unflattenFromString(item)
            cn != null && cn.packageName == expected.packageName && cn.className == expected.className
        }
    }

    fun openNotificationListenerSettings(context: Context): Boolean {
        return try {
            val intent = Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            context.startActivity(intent)
            true
        } catch (e: Exception) {
            Log.e(TAG, "无法打开通知使用权设置页", e)
            false
        }
    }

    /**
     * 当已授权但系统未回调 onListenerConnected 时，按冷却窗口自动尝试请求系统重绑。
     */
    fun ensureListenerBoundIfNeeded(context: Context) {
        if (listenerConnected || !isNotificationListenerEnabled(context)) return
        val now = System.currentTimeMillis()
        if (now - lastAutoRebindAt < AUTO_REBIND_COOLDOWN_MS) return
        lastAutoRebindAt = now
        requestRebind(context, forceToggleComponent = false)
    }

    /**
     * 主动请求系统重新绑定 NotificationListenerService。
     * 在三星 One UI 等设备上，开启 forceToggleComponent 会通过 PackageManager 禁用再启用
     * 服务组件，强制 NotificationManagerService 刷新绑定缓存。
     */
    fun requestRebind(context: Context, forceToggleComponent: Boolean = false): Boolean {
        val appContext = context.applicationContext
        if (!isNotificationListenerEnabled(appContext)) {
            appendLog("请求重连跳过：尚未授予通知使用权")
            return false
        }
        val componentName = ComponentName(appContext, PaymentNotificationListenerService::class.java)
        return try {
            if (forceToggleComponent) {
                val pm = appContext.packageManager
                pm.setComponentEnabledSetting(
                    componentName,
                    PackageManager.COMPONENT_ENABLED_STATE_DISABLED,
                    PackageManager.DONT_KILL_APP
                )
                pm.setComponentEnabledSetting(
                    componentName,
                    PackageManager.COMPONENT_ENABLED_STATE_ENABLED,
                    PackageManager.DONT_KILL_APP
                )
                appendLog("已强制切换监听服务组件状态以刷新系统绑定")
                Log.i(TAG, "已通过 PackageManager 切换监听服务组件状态")
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                NotificationListenerService.requestRebind(componentName)
                appendLog("已向系统发送 requestRebind 重连请求")
                Log.i(TAG, "已向系统发送 NotificationListenerService.requestRebind")
            }
            true
        } catch (e: Exception) {
            appendLog("请求系统重连失败: ${e.message}")
            Log.e(TAG, "请求系统重连失败: ${e.message}", e)
            false
        }
    }

    /**
     * 处理来自 NotificationListenerService 或模拟测试的通知事件。
     * 返回 true 表示通过过滤并成功入队派发。
     */
    fun onNotificationReceived(
        context: Context,
        packageName: String,
        title: String,
        content: String,
        postTime: Long,
        bypassWhitelist: Boolean = false,
        bypassDedup: Boolean = false
    ): Boolean {
        val appContext = context.applicationContext
        if (packageName == appContext.packageName) {
            return false
        }
        val combined = buildString {
            if (title.isNotBlank()) append(title.trim())
            if (title.isNotBlank() && content.isNotBlank()) append('\n')
            if (content.isNotBlank()) append(content.trim())
        }
        if (combined.isBlank()) {
            return false
        }

        if (!bypassWhitelist) {
            val allowed = getAllowedPackages(appContext)
            val isKnownNfc = NotificationBillingFilter.isNfcWalletPackage(packageName)
            if (!allowed.contains(packageName) && !isKnownNfc) {
                return false
            }
            if (!isEnabled(appContext)) {
                appendLog("已忽略[$packageName]：通知自动记账开关未打开")
                return false
            }
        }

        val decision = NotificationBillingFilter.evaluate(packageName, title, content)
        if (!decision.accepted) {
            val reason = decision.rejectReason ?: "未通过本地初筛"
            appendLog("过滤[$packageName]($reason): ${combined.replace('\n', ' ').take(60)}")
            Log.d(TAG, "过滤无关通知 [$packageName]($reason): ${combined.take(40)}")
            return false
        }
        val amount = decision.amount

        if (!bypassDedup && isDuplicate(packageName, amount, combined, postTime)) {
            appendLog("跳过60s内重复[$packageName] ¥$amount")
            Log.d(TAG, "跳过 60s 内重复通知 [$packageName] amount=$amount")
            return false
        }

        val appLabel = APP_LABELS[packageName] ?: resolveAppLabel(appContext, packageName)
        val event = JSONObject().apply {
            put("id", UUID.randomUUID().toString())
            put("packageName", packageName)
            put("appName", appLabel)
            put("title", title.trim())
            put("content", content.trim())
            put("amountHint", amount ?: "")
            put("sceneHint", if (decision.isNfcTransit) "nfc_transit" else "")
            put("postTime", postTime)
        }

        enqueueEvent(appContext, event)
        appendLog("已入队[$appLabel] ¥$amount: ${combined.replace('\n', ' ').take(40)}")
        Log.i(TAG, "命中支付通知并已入队: [$appLabel] amount=$amount")
        LoggerPlugin.info(TAG, "命中支付通知并已入队: [$appLabel] amount=$amount")
        dispatchToFlutter(appContext)
        return true
    }

    private fun isDuplicate(
        packageName: String,
        amount: String?,
        combined: String,
        now: Long
    ): Boolean {
        // 清理过期指纹
        val iterator = recentFingerprints.entries.iterator()
        while (iterator.hasNext()) {
            val entry = iterator.next()
            if (now - entry.value > DEDUP_WINDOW_MS) {
                iterator.remove()
            }
        }
        val key = if (amount != null) {
            "$packageName|$amount"
        } else {
            "$packageName|${sha256(combined)}"
        }
        val prev = recentFingerprints[key]
        if (prev != null && now - prev <= DEDUP_WINDOW_MS) {
            return true
        }
        recentFingerprints[key] = now
        return false
    }

    private fun sha256(input: String): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(input.toByteArray())
        return digest.joinToString("") { "%02x".format(it) }
    }

    private fun resolveAppLabel(context: Context, packageName: String): String {
        return try {
            val pm = context.packageManager
            val info = pm.getApplicationInfo(packageName, 0)
            pm.getApplicationLabel(info).toString()
        } catch (_: Exception) {
            packageName
        }
    }

    private fun enqueueEvent(context: Context, event: JSONObject) {
        synchronized(queueLock) {
            val raw = prefs(context).getString(KEY_PENDING_EVENTS, "[]") ?: "[]"
            val arr = try {
                JSONArray(raw)
            } catch (_: Exception) {
                JSONArray()
            }
            arr.put(event)
            val trimmed = JSONArray()
            val start = maxOf(0, arr.length() - MAX_PENDING_EVENTS)
            for (i in start until arr.length()) {
                trimmed.put(arr.get(i))
            }
            prefs(context).edit().putString(KEY_PENDING_EVENTS, trimmed.toString()).apply()
        }
    }

    fun drainPendingEvents(context: Context): List<Map<String, Any>> {
        synchronized(queueLock) {
            val raw = prefs(context).getString(KEY_PENDING_EVENTS, "[]") ?: "[]"
            val arr = try {
                JSONArray(raw)
            } catch (_: Exception) {
                JSONArray()
            }
            if (arr.length() == 0) return emptyList()

            val list = ArrayList<Map<String, Any>>(arr.length())
            for (i in 0 until arr.length()) {
                val obj = arr.optJSONObject(i) ?: continue
                list.add(
                    mapOf(
                        "id" to obj.optString("id"),
                        "packageName" to obj.optString("packageName"),
                        "appName" to obj.optString("appName"),
                        "title" to obj.optString("title"),
                        "content" to obj.optString("content"),
                        "amountHint" to obj.optString("amountHint"),
                        "sceneHint" to obj.optString("sceneHint"),
                        "postTime" to obj.optLong("postTime")
                    )
                )
            }
            prefs(context).edit().putString(KEY_PENDING_EVENTS, "[]").apply()
            return list
        }
    }

    fun getPendingCount(context: Context): Int {
        synchronized(queueLock) {
            val raw = prefs(context).getString(KEY_PENDING_EVENTS, "[]") ?: "[]"
            return try {
                JSONArray(raw).length()
            } catch (_: Exception) {
                0
            }
        }
    }

    private fun dispatchToFlutter(context: Context) {
        mainHandler.post {
            val activeChannel = mainChannel
            if (activeChannel != null) {
                try {
                    activeChannel.invokeMethod("onPendingNotificationsReady", null)
                    Log.d(TAG, "已通过主 FlutterEngine 触发队列消费")
                    return@post
                } catch (e: Exception) {
                    Log.w(TAG, "主 FlutterEngine 通知失败，降级使用后台引擎: ${e.message}")
                }
            }
            startBackgroundEngineIfNeeded(context.applicationContext)
        }
    }

    private fun startBackgroundEngineIfNeeded(appContext: Context) {
        if (backgroundEngine != null) {
            Log.d(TAG, "后台 FlutterEngine 已在运行，等待其消费队列")
            return
        }
        try {
            val loader = FlutterInjector.instance().flutterLoader()
            loader.startInitialization(appContext)
            loader.ensureInitializationComplete(appContext, null)

            val engine = FlutterEngine(appContext)
            val bgChannel = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL_NAME)
            bgChannel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "drainPendingEvents" -> result.success(drainPendingEvents(appContext))
                    "backgroundDrainComplete" -> {
                        result.success(true)
                        destroyBackgroundEngine()
                    }
                    else -> result.notImplemented()
                }
            }

            backgroundEngine = engine
            val entrypoint = DartExecutor.DartEntrypoint(
                loader.findAppBundlePath(),
                "package:beecount/services/platform/notification_billing_service.dart",
                "notificationBillingBackgroundMain"
            )
            engine.dartExecutor.executeDartEntrypoint(entrypoint)
            Log.i(TAG, "已启动 Headless FlutterEngine 静默处理支付通知")

            val timeoutTask = Runnable {
                Log.w(TAG, "后台 FlutterEngine 超时，主动释放资源")
                destroyBackgroundEngine()
            }
            backgroundTimeoutRunnable = timeoutTask
            mainHandler.postDelayed(timeoutTask, BACKGROUND_ENGINE_TIMEOUT_MS)
        } catch (e: Exception) {
            Log.e(TAG, "启动后台 FlutterEngine 失败，事件已保存在本地队列等待下次打开 App 处理", e)
            destroyBackgroundEngine()
        }
    }

    private fun destroyBackgroundEngine() {
        mainHandler.post {
            backgroundTimeoutRunnable?.let { mainHandler.removeCallbacks(it) }
            backgroundTimeoutRunnable = null
            backgroundEngine?.let { engine ->
                try {
                    engine.destroy()
                    Log.i(TAG, "后台 Headless FlutterEngine 已释放")
                } catch (e: Exception) {
                    Log.w(TAG, "释放后台 FlutterEngine 异常: ${e.message}")
                }
            }
            backgroundEngine = null
        }
    }
}
