package com.hzs.mo.domain.subscription

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** 第三十一轮：Hub 源广场首次下载/导入积分自动同意（/api/points/unlock）纯逻辑夹具。 */
class HubPointsRound31Test {

    @Test
    fun pointsRequiredFixtureParsesCostBalanceAndMissingSlugs() {
        val body = """{"error":"获取所选视频源需要先消耗 10 积分进行解锁（当前余额 1360 积分）","code":"POINTS_REQUIRED","cost":10,"balance":1360,"missingSlugs":["cc.18porn.videos.v1"]}"""
        val required = HubPointsPolicy.parsePointsRequired(body)
        assertEquals("POINTS_REQUIRED", required.code)
        assertEquals(10, required.cost)
        assertEquals(1360, required.balance)
        assertEquals(listOf("cc.18porn.videos.v1"), required.missingSlugs)
        assertTrue(required.error.contains("10 积分"))
        assertEquals(listOf("cc.18porn.videos.v1"), HubPointsPolicy.unlockSlugs("fallback.slug", required.missingSlugs))
        assertEquals(listOf("fallback.slug"), HubPointsPolicy.unlockSlugs("fallback.slug", emptyList()))
    }

    @Test
    fun unlockFixtureUpdatesBalanceAndUnlockedSlugsWithoutDialog() {
        val body = """{"ok":true,"unlockedCount":1,"cost":10,"balance":1350,"unlockedSlugs":["cc.18porn.videos.v1"]}"""
        val result = HubPointsPolicy.parseUnlock(body, listOf("cc.18porn.videos.v1"), 10, 1360, "18成人")
        assertEquals(10, result.cost)
        assertEquals(1350, result.balance)
        assertEquals(listOf("cc.18porn.videos.v1"), result.unlockedSlugs)
        assertTrue(result.notice.contains("已自动同意消耗 10 积分"))
        assertTrue(result.notice.contains("18成人"))
        assertTrue(result.notice.contains("1350"))
        // 服务端未回传 unlockedSlugs 时回退本次请求的 slug 列表。
        val fallback = HubPointsPolicy.parseUnlock("""{"ok":true,"balance":990}""", listOf("x"), 10, 1000, "源")
        assertEquals(listOf("x"), fallback.unlockedSlugs)
        assertEquals(990, fallback.balance)
        assertEquals(10, fallback.cost)
    }

    @Test
    fun insufficientPointsRejectedBeforeNetworkAndMessageExplainsDeficit() {
        val message = HubPointsPolicy.insufficientMessage(balance = 5, cost = 10, entryName = "黄果短剧")
        assertTrue(message.contains("当前余额 5 积分"))
        assertTrue(message.contains("需要 10 积分"))
        assertTrue(message.contains("还差 5 积分"))
        assertTrue(HubPointsPolicy.isInsufficient(402, "POINTS_REQUIRED"))
        assertTrue(HubPointsPolicy.isInsufficient(402, "POINTS_INSUFFICIENT"))
        assertFalse(HubPointsPolicy.isInsufficient(200, "POINTS_REQUIRED"))
    }

    @Test
    fun effectiveCostPrefersReportedThenEntryThenSaved() {
        assertEquals(10, HubPointsPolicy.effectiveCost(10, 20, 30))
        assertEquals(20, HubPointsPolicy.effectiveCost(-1, 20, 30))
        assertEquals(30, HubPointsPolicy.effectiveCost(0, 0, 30))
    }

    @Test
    fun accountStateFixtureParsesPointsAndUnlockedSlugs() {
        val me = """{"authed":true,"points":1350,"unlockedSlugs":["cc.18porn.videos.v1"],"sources":[]}"""
        val state = HubPointsPolicy.parseAccountPoints(me)!!
        assertEquals(1350, state.points)
        assertEquals(listOf("cc.18porn.videos.v1"), state.unlockedSlugs)
        assertNull(HubPointsPolicy.parseAccountPoints("""{"authed":false}"""))
        assertNull(HubPointsPolicy.parseAccountPoints("not-json"))
    }

    @Test
    fun catalogSitePointsUnlockCostParsedWithEntryOverride() {
        val catalog = """{"items":[],"site":{"points":{"unlockCost":10}}}"""
        assertEquals(10, HubPointsPolicy.catalogUnlockCost(catalog, 99))
        assertEquals(15, HubPointsPolicy.catalogUnlockCost("""{"site":{"points":{"unlockCost":15}}}""", 10))
        assertEquals(10, HubPointsPolicy.catalogUnlockCost("{}", 10))
        val entry = JSONObject("""{"slug":"a"}""")
        assertEquals(12, HubPointsPolicy.entryUnlockCost(JSONObject("""{"points":{"unlockCost":12}}"""), entry, 10))
        assertEquals(10, HubPointsPolicy.entryUnlockCost(entry, JSONObject("{}"), 10))
        assertEquals(10, HubCatalogEntry("a", "A", "作者", "1.0", "", emptyList(), "/s/a.json", false).unlockCost)
    }

    @Test
    fun importHitSemanticsMatchOfficialPendingAndHeaderConfirmation() {
        assertTrue(HubPointsPolicy.importHitPending(emptySet(), "slug"))
        assertFalse(HubPointsPolicy.importHitPending(setOf("slug"), "slug"))
        assertTrue(HubPointsPolicy.hitsConfirmed("slug", "slug"))
        assertTrue(HubPointsPolicy.hitsConfirmed("other, slug ", "slug"))
        assertFalse(HubPointsPolicy.hitsConfirmed("", "slug"))
    }

    @Test
    fun gzipEncodedPackageIsDecodedBeforeJsonValidation() {
        val plain = """{"schemaVersion":1,"manifest":{"name":"测试源"}}""".toByteArray(Charsets.UTF_8)
        val gzipped = java.io.ByteArrayOutputStream().use { out ->
            java.util.zip.GZIPOutputStream(out).use { it.write(plain) }
            out.toByteArray()
        }
        val decoded = com.hzs.mo.data.discover.DomainHttp.decodeContentEncoding(gzipped, "gzip")
        assertEquals(String(plain, Charsets.UTF_8), String(decoded, Charsets.UTF_8))
        assertTrue(JSONObject(String(decoded, Charsets.UTF_8)).has("manifest"))
        // 没有 gzip 编码头或纯文本响应保持原样，避免二次解压。
        assertEquals(String(plain, Charsets.UTF_8), String(com.hzs.mo.data.discover.DomainHttp.decodeContentEncoding(plain, null), Charsets.UTF_8))
        assertEquals(String(plain, Charsets.UTF_8), String(com.hzs.mo.data.discover.DomainHttp.decodeContentEncoding(plain, "identity"), Charsets.UTF_8))
    }

    @Test
    fun unlockPayloadAndHttpErrorDetection() {
        val payload = JSONObject(HubPointsPolicy.unlockPayload(listOf("a", "b"), 20))
        assertEquals(20, payload.getInt("expectedCost"))
        assertEquals(2, payload.getJSONArray("slugs").length())
        assertEquals("b", payload.getJSONArray("slugs").getString(1))
    }
}
