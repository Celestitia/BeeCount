package com.tntlikely.beecount

import java.util.Locale

/**
 * 通知栏支付 & NFC 交通卡本地初筛器（纯逻辑，便于独立验证多厂商场景）。
 *
 * 覆盖场景：
 * 1. 两段式地铁刷卡（如小米/华为/荣耀）：进站 0 元或仅提示余额 → 跳过；出站扣费（如「A站 -> B站：4.50元」）→ 放行。
 * 2. 单次弹窗刷卡（如一票制公交、部分厂商仅出站弹窗）：单条正金额扣费通知 → 直接放行，不强依赖进站通知。
 * 3. 非消费类交通卡通知（充值成功、余额不足提醒、门禁卡/车钥匙、钱包营销立减券）→ 跳过，防止重复记账或误记余额。
 * 4. 微信/支付宝/云闪付/银行/短信常规收支通知 → 保持原有关键词 + 金额规则。
 */
object NotificationBillingFilter {

    data class FilterResult(
        val accepted: Boolean,
        val amount: String?,
        val isNfcTransit: Boolean,
        val rejectReason: String? = null
    )

    val NFC_WALLET_PACKAGES: Set<String> = setOf(
        // 小米 / HyperOS / MIUI
        "com.miui.tsmclient",
        "com.mipay.wallet",
        "com.miui.nfc",
        "com.android.nfc",
        // 华为 / 荣耀
        "com.huawei.wallet",
        "com.huawei.nfc",
        "com.hihonor.wallet",
        // OPPO / 一加 / 真我
        "com.finshell.wallet",
        "com.coloros.wallet",
        "com.oplus.wallet",
        // vivo / iQOO
        "com.vivo.wallet",
        // 三星 / 魅族 / Google
        "com.samsung.android.spay",
        "com.meizu.flyme.wallet",
        "com.google.android.apps.walletnfcrel"
    )

    // 常规收支/交易特征关键词
    private val TRANSACTION_KEYWORDS = Regex(
        "支付|付款|消费|支出|扣款|扣费|收款|入账|转出|转入|到账|还款|退款|交易|账单|刷卡|转账|红包|已付|实付|扣除了|微信支付|支付宝|收钱码|赞赏码|二维码收款"
    )

    // 明显无关的验证码/安全提醒（不含强支付关键词时拦截）
    private val IGNORE_KEYWORDS = Regex(
        "验证码|动态码|校验码|登录确认|安全提醒|正在登录|取件码|快递已"
    )

    // 交通卡 / 乘车行程特征词（覆盖「长安通互联互通卡」「A -> B」等不含“消费/扣款”字样的通知）
    private val TRANSIT_CARD_KEYWORDS = Regex(
        "->|→|—>|互联互通|交通卡|一卡通|公交卡|乘车卡|地铁|公交|乘车|车费|出站|长安通|羊城通|岭南通|深圳通|上海交通卡|北京一卡通|天府通|金陵通|琴岛通|武汉通|八达通|潇湘卡|燕赵通|绿城通|甬城通|盛京通|吉林通|榕城通|江苏交通|广西交通|哈尔滨城市通|齐鲁通"
    )

    // 仅地铁进站（无出站/扣费/行程箭头）的特征
    private val TRANSIT_TAP_IN_ONLY = Regex("进站|入站|已进闸|进闸")
    private val TRANSIT_EXIT_OR_CHARGE = Regex("->|→|—>|出站|出闸|扣费|扣款|消费|实付|已付|车费|票价")

    // NFC 交通卡/钱包中的非乘车消费类通知（充值避免与微信/支付宝重复，余额不足避免把提醒阈值当消费）
    private val NFC_NON_RIDE_IGNORE = Regex(
        "充值成功|已充值|充值到账|自动充值|开卡成功|领卡成功|迁卡|删卡|退卡|余额不足|请及时充值|请充值|低余额|门禁|门卡|车钥匙|校园卡|eID|医保"
    )

    // 钱包类 App 的营销推送（除非含明确扣费/行程箭头）
    private val WALLET_PROMO_IGNORE = Regex(
        "优惠券|立减券|满减|红包雨|活动|抽奖|积分|签到|广告|推荐|借钱|贷款|额度|分期|信用卡申请|免费领|最高省|立减|限时"
    )

    // 余额片段：提取交通卡扣费金额前先剥离，防止将「余额 32.50元」误识别为本次车费
    private val BALANCE_SEGMENT_REGEX = Regex(
        "(?i)(?:卡内余额|可用余额|当前余额|剩余余额|卡余额|余额|余)\\s*[:：]?\\s*(?:¥|￥|RMB|CNY|HK\\$|\\$)?\\s*\\d+(?:,\\d{3})*(?:\\.\\d{1,2})?\\s*(?:元|块)?"
    )

    // 金额提取正则（带币种符号、“元/块”后缀，或带两位小数的金额数字如 4.50）
    private val AMOUNT_REGEX = Regex(
        "(?i)(?:¥|￥|RMB|CNY|HK\\$|USD|\\$)\\s*(\\d+(?:,\\d{3})*(?:\\.\\d{1,2})?)|(\\d+(?:,\\d{3})*(?:\\.\\d{1,2})?)\\s*(?:元|块)|(?:^|[^\\d.])(\\d+(?:,\\d{3})*\\.\\d{2})(?!\\d)"
    )

    fun isNfcWalletPackage(packageName: String): Boolean {
        if (NFC_WALLET_PACKAGES.contains(packageName)) return true
        val lower = packageName.lowercase(Locale.ROOT)
        return lower.contains("tsmclient") ||
            lower.endsWith(".nfc") ||
            lower.contains(".nfc.")
    }

    fun evaluate(packageName: String, title: String, content: String): FilterResult {
        val combined = buildString {
            if (title.isNotBlank()) append(title.trim())
            if (title.isNotBlank() && content.isNotBlank()) append('\n')
            if (content.isNotBlank()) append(content.trim())
        }
        if (combined.isBlank()) {
            return FilterResult(false, null, false, "通知内容为空")
        }

        val isNfcPackage = isNfcWalletPackage(packageName)
        if (isNfcPackage) {
            return evaluateNfcWalletNotification(combined)
        }

        val amount = extractNormalizedAmount(combined)
        if (amount == null) {
            return FilterResult(false, null, false, "未提取到有效金额")
        }
        if (!TRANSACTION_KEYWORDS.containsMatchIn(combined)) {
            return FilterResult(false, amount, false, "未命中收支关键词")
        }
        if (IGNORE_KEYWORDS.containsMatchIn(combined) &&
            !Regex("支付|付款|消费|支出|扣款|收款|入账|转出|到账|还款|退款").containsMatchIn(combined)
        ) {
            return FilterResult(false, amount, false, "命中验证码或安全提醒忽略词")
        }
        return FilterResult(true, amount, false)
    }

    private fun evaluateNfcWalletNotification(combined: String): FilterResult {
        // 1. 过滤充值、余额不足提醒、门禁卡等非乘车消费通知
        if (NFC_NON_RIDE_IGNORE.containsMatchIn(combined)) {
            return FilterResult(false, null, true, "跳过充值/提醒/门禁类NFC通知")
        }

        // 2. 过滤钱包营销推送（无明确扣费/行程特征时）
        if (WALLET_PROMO_IGNORE.containsMatchIn(combined) &&
            !TRANSIT_EXIT_OR_CHARGE.containsMatchIn(combined)
        ) {
            return FilterResult(false, null, true, "跳过钱包营销通知")
        }

        // 3. 过滤两段式地铁刷卡中的「仅进站」通知（含进站字样但无出站/箭头/扣费）
        if (TRANSIT_TAP_IN_ONLY.containsMatchIn(combined) &&
            !TRANSIT_EXIT_OR_CHARGE.containsMatchIn(combined)
        ) {
            return FilterResult(false, null, true, "跳过地铁进站通知")
        }

        // 4. 先剥离「余额 XX 元」片段再提取扣费金额，避免把 0 元进站+余额 误判为消费
        val withoutBalance = BALANCE_SEGMENT_REGEX.replace(combined, " ")
        val amount = extractNormalizedAmount(withoutBalance)
            ?: return FilterResult(false, null, true, "交通卡通知无有效扣费金额(含0元进站)")

        // 5. 需命中交通卡/行程特征或通用交易关键词（支持两段式出站与单次弹窗公交扣费）
        val matchedTransitOrTx = TRANSIT_CARD_KEYWORDS.containsMatchIn(combined) ||
            TRANSACTION_KEYWORDS.containsMatchIn(combined)
        if (!matchedTransitOrTx) {
            return FilterResult(false, amount, true, "未命中交通卡或交易关键词")
        }

        return FilterResult(true, amount, true)
    }

    fun extractNormalizedAmount(text: String): String? {
        for (match in AMOUNT_REGEX.findAll(text)) {
            val raw = (match.groupValues[1]
                .ifEmpty { match.groupValues[2] }
                .ifEmpty { match.groupValues[3] })
                .replace(",", "")
                .trim()
            val parsed = raw.toDoubleOrNull() ?: continue
            if (parsed > 0.0) {
                return String.format(Locale.US, "%.2f", parsed)
            }
        }
        return null
    }
}
