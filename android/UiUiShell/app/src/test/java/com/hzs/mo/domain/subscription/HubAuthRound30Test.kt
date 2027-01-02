package com.hzs.mo.domain.subscription

import com.hzs.mo.data.subscription.HubCatalogClient
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** 第三十轮：Hub 源广场内置账号（咔咔）、频道认证刷新与错误文案夹具。 */
class HubAuthRound30Test {

    @Test
    fun loginFixtureParsesAuthorNicknameAndChannelFrozen() {
        val body = """{"ok":true,"isAdmin":false,"channelFrozen":true,"author":{"id":"au_JmmUSjibt8sx","nickname":"咔咔","createdAt":1796799834}}"""
        val snapshot = HubAuthResponseParser.parseLogin(body)
        assertEquals("au_JmmUSjibt8sx", snapshot.account)
        assertEquals("咔咔", snapshot.nickname)
        assertEquals(true, snapshot.channelFrozen)
    }

    @Test
    fun meAndRefreshFixturesParseChannelState() {
        val me = """{"authed":true,"author":{"id":"au_JmmUSjibt8sx","nickname":"咔咔"},"channelFrozen":true,"channelVerifiedAt":0,"telegramBound":true,"points":750}"""
        val frozen = HubAuthResponseParser.parseStatus(me)
        assertEquals("au_JmmUSjibt8sx", frozen.account)
        assertEquals("咔咔", frozen.nickname)
        assertEquals(true, frozen.channelFrozen)

        val refreshFrozen = """{"ok":false,"channelFrozen":true,"code":"CHANNEL_AUTH_REQUIRED","error":"请先关注官方频道 @HGhubX 后重试"}"""
        assertEquals(true, HubAuthResponseParser.parseStatus(refreshFrozen).channelFrozen)
        val refreshOk = """{"ok":true,"channelFrozen":false}"""
        assertEquals(false, HubAuthResponseParser.parseStatus(refreshOk).channelFrozen)
        assertNull(HubAuthResponseParser.parseStatus("""{"ok":true}""").channelFrozen)
    }

    @Test
    fun builtInCredentialsMatchUserAndUpstream() {
        assertEquals("hgak_eoLq417KgzayYDR4Q2Dhe1EvOSfqefAm", HubCatalogClient.DEFAULT_KEY)
        assertEquals("au_JmmUSjibt8sx", HubCatalogClient.DEFAULT_AUTHOR_ID)
        assertEquals("咔咔", HubCatalogClient.DEFAULT_NICKNAME)
        assertEquals("咔咔（au_JmmUSjibt8sx）", HubAuthResponseParser.displayAccount("au_JmmUSjibt8sx", "咔咔"))
        assertEquals("咔咔", HubAuthResponseParser.displayAccount("", "咔咔"))
    }

    @Test
    fun channelLabelExplainsFollowAndRefresh() {
        assertEquals("", HubAuthResponseParser.channelLabel(frozen = true, checked = false))
        val frozen = HubAuthResponseParser.channelLabel(frozen = true, checked = true)
        assertTrue(frozen.contains("@HGhubX"))
        assertTrue(frozen.contains("刷新认证状态"))
        val ok = HubAuthResponseParser.channelLabel(frozen = false, checked = true)
        assertTrue(ok.contains("@HGhubX"))
        assertFalse(ok.contains("未关注"))
    }
}