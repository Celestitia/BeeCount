package com.tntlikely.beecount

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class NotificationBillingFilterTest {

    @Test
    fun xiaomiSubwayTapInZeroYuan_isRejected() {
        val result = NotificationBillingFilter.evaluate(
            packageName = "com.miui.tsmclient",
            title = "长安通互联互通卡",
            content = "西电科大南校区·未来之瞳： 0.00元"
        )
        assertFalse(result.accepted)
        assertNull(result.amount)
        assertTrue(result.isNfcTransit)
    }

    @Test
    fun xiaomiSubwayTapOutWithRouteArrow_isAccepted() {
        val result = NotificationBillingFilter.evaluate(
            packageName = "com.miui.tsmclient",
            title = "长安通互联互通卡",
            content = "西电科大南校区·未来之瞳 -> 延平门： 4.50元"
        )
        assertTrue(result.accepted)
        assertEquals("4.50", result.amount)
        assertTrue(result.isNfcTransit)
    }

    @Test
    fun subwayTapInWithBalanceOnly_isRejected() {
        val result = NotificationBillingFilter.evaluate(
            packageName = "com.huawei.wallet",
            title = "羊城通",
            content = "珠江新城 进站成功，卡内余额 48.50元"
        )
        assertFalse(result.accepted)
        assertNull(result.amount)
        assertTrue(result.isNfcTransit)
    }

    @Test
    fun subwayExitWithFareAndBalance_extractsFareNotBalance() {
        val result = NotificationBillingFilter.evaluate(
            packageName = "com.huawei.wallet",
            title = "北京一卡通",
            content = "西二旗 -> 中关村 扣费 4.00元，余额 26.00元"
        )
        assertTrue(result.accepted)
        assertEquals("4.00", result.amount)
        assertTrue(result.isNfcTransit)
    }

    @Test
    fun singleTapBusWithoutPriorTapIn_isAccepted() {
        val result = NotificationBillingFilter.evaluate(
            packageName = "com.mipay.wallet",
            title = "长安通互联互通卡",
            content = "320路公交：2.00元，余额 24.50元"
        )
        assertTrue(result.accepted)
        assertEquals("2.00", result.amount)
        assertTrue(result.isNfcTransit)
    }

    @Test
    fun oppoSinglePopupTransitCharge_isAccepted() {
        val result = NotificationBillingFilter.evaluate(
            packageName = "com.finshell.wallet",
            title = "深圳通互联互通卡",
            content = "乘车扣费 ¥3.00，当前余额 ¥31.20"
        )
        assertTrue(result.accepted)
        assertEquals("3.00", result.amount)
        assertTrue(result.isNfcTransit)
    }

    @Test
    fun transitRechargeAndLowBalance_areRejected() {
        val recharge = NotificationBillingFilter.evaluate(
            packageName = "com.mipay.wallet",
            title = "长安通互联互通卡",
            content = "充值成功 50.00元，当前余额 74.50元"
        )
        assertFalse(recharge.accepted)

        val lowBalance = NotificationBillingFilter.evaluate(
            packageName = "com.miui.tsmclient",
            title = "长安通互联互通卡",
            content = "余额不足 10.00元，请及时充值"
        )
        assertFalse(lowBalance.accepted)
    }

    @Test
    fun walletPromoPush_isRejected() {
        val promo = NotificationBillingFilter.evaluate(
            packageName = "com.mipay.wallet",
            title = "小米钱包",
            content = "限时领 5.00元 交通卡立减券"
        )
        assertFalse(promo.accepted)
    }

    @Test
    fun regularWechatPayment_stillWorks() {
        val result = NotificationBillingFilter.evaluate(
            packageName = "com.tencent.mm",
            title = "微信支付",
            content = "微信支付凭证：向星巴克付款¥36.50元"
        )
        assertTrue(result.accepted)
        assertEquals("36.50", result.amount)
        assertFalse(result.isNfcTransit)
    }
}
