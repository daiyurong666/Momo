package com.hzs.mo.domain.gate

import com.hzs.mo.domain.model.SettingsPersisted
import com.hzs.mo.ui.settings.SettingsReducer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** 第二十九轮：设置页延伸能力（翻牌来源语义 + 过门能力 6 站点/34 刮削源/12h 账本）门禁夹具。 */
class SettingsExtensionRound29Test {

    private val now = 1_800_000_000_000L
    private val hour = 3_600_000L

    @Test
    fun scrapeCatalogMatchesUpstreamCountsAndCategories() {
        val sources = GateCatalog.scrapeSources
        assertEquals(34, sources.size)
        assertEquals(10, sources.count { it.category == "official" })
        assertEquals(9, sources.count { it.category == "fc2Amateur" })
        assertEquals(12, sources.count { it.category == "index" })
        assertEquals(3, sources.count { it.category == "western" })
        assertEquals(34, sources.map { it.id }.toSet().size)
        assertTrue(sources.first { it.id == "stashdb" }.needsCredential)
        assertTrue(sources.first { it.id == "theporndb" }.needsCredential)
        assertFalse(sources.first { it.id == "vixen-network" }.needsCredential)
        assertEquals(
            listOf("javranking.cc", "javplaypro.cc", "www.javday.one", "jable.tv", "javlibrary.com", "supjav.com"),
            GateCatalog.siteTargets.map { it.host },
        )
    }

    @Test
    fun gateProfileMatchesUpstreamInteractiveAndSkipHosts() {
        val ltx = GateCatalog.profileFor("ltxlib.dpdns.org")
        assertEquals("interactive", ltx.challengeKind)
        assertEquals(90, ltx.timeoutSeconds)
        assertTrue(ltx.requiresVisibleWebView)
        assertFalse(ltx.skipAutomaticPass)

        val jable = GateCatalog.profileFor("www.jable.tv")
        assertEquals(75, jable.timeoutSeconds)
        assertFalse(jable.skipAutomaticPass)

        assertTrue(GateCatalog.profileFor("www.javday.one").skipAutomaticPass)
        assertTrue(GateCatalog.profileFor("api.video.dmm.co.jp").skipAutomaticPass)
        assertTrue(GateCatalog.profileFor("foo.dev").skipAutomaticPass)
        assertTrue(GateCatalog.profileFor("sub.javday.one").skipAutomaticPass)
        assertFalse(GateCatalog.profileFor("javranking.cc").skipAutomaticPass)
    }

    @Test
    fun credentialLedgerKeeps12HoursAndDropsExpiredEntries() {
        val encoded = GateCredentialLedger.encode(
            mapOf("JavRanking.cc" to now, "jable.tv" to now - 13 * hour, "javlibrary.com" to now - 1 * hour)
        )
        assertTrue(encoded.contains("javranking.cc|$now"))
        val decoded = GateCredentialLedger.decode(encoded, now)
        assertEquals(setOf("javranking.cc", "javlibrary.com"), decoded.keys)
        assertNull(decoded["jable.tv"])
        assertEquals(12 * 60, GateCredentialLedger.remainingMinutes(now, now))
        assertEquals(11 * 60, GateCredentialLedger.remainingMinutes(now - hour, now))
        assertEquals(0, GateCredentialLedger.remainingMinutes(0, now))
        assertFalse(GateCredentialLedger.isFresh(now - 12 * hour, now))
        assertTrue(GateCredentialLedger.isFresh(now - 12 * hour + 1, now))
        // 非法行不崩且被忽略。
        assertTrue(GateCredentialLedger.decode(setOf("bad", "|123", "host|abc", "a|1|2"), now).keys.contains("a") == false)
    }

    @Test
    fun gateStatusesReflectValidClearanceSkipAndCredentialRules() {
        val jav = GateCatalog.siteTargets.first { it.host == "javranking.cc" }
        val valid = GateCatalog.buildHostStatus(jav, now - hour, now, hasClearance = true)
        assertTrue(valid.valid)
        assertEquals("已过门", valid.statusLabel)
        assertEquals(660, valid.remainingMinutes)
        assertEquals("已过门 · cf_clearance · 剩余 660 分钟", valid.statusText)
        assertTrue(valid.canOpen)
        assertTrue(valid.canClear)

        val sessionOnly = GateCatalog.buildHostStatus(jav, now - hour, now, hasClearance = false)
        assertEquals("已保存会话 · 剩余 660 分钟", sessionOnly.statusText)

        val pending = GateCatalog.buildHostStatus(jav, 0L, now, hasClearance = false)
        assertEquals("待验证", pending.statusLabel)
        assertEquals("尚未过门 · 可自动或手动验证", pending.statusText)
        assertTrue(pending.canOpen)
        assertFalse(pending.canClear)

        val direct = GateCatalog.buildHostStatus(
            GateCatalog.siteTargets.first { it.host == "www.javday.one" }, 0L, now, false
        )
        assertEquals("直连", direct.statusLabel)
        assertEquals("直连源 · 未启用自动过门", direct.statusText)
        assertFalse(direct.canOpen)

        val stash = GateCatalog.buildScrapeStatus(
            GateCatalog.scrapeSources.first { it.id == "stashdb" }, 0L, now
        )
        assertEquals("需 API Key", stash.statusLabel)
        assertFalse(stash.canOpen)
        assertFalse(stash.canClear)

        val dmm = GateCatalog.buildScrapeStatus(
            GateCatalog.scrapeSources.first { it.id == "dmm" }, 0L, now
        )
        assertEquals("直连", dmm.statusLabel)
        assertFalse(dmm.canOpen)

        val rank = GateCatalog.buildScrapeStatus(
            GateCatalog.scrapeSources.first { it.id == "javranking" }, now - hour, now
        )
        assertEquals("已过门", rank.statusLabel)
        assertEquals("已保存会话 · 剩余 660 分钟", rank.statusText)
        assertTrue(rank.canOpen && rank.canClear)
    }

    @Test
    fun flipSourceUsesLibraryAndJavSemanticsWithLegacyMigration() {
        assertEquals("library", SettingsPersisted().flipSource)
        assertEquals("媒体库", SettingsPersisted().flipSourceLabel)
        assertEquals("JAV", SettingsPersisted(flipSource = "jav").flipSourceLabel)
        assertTrue(SettingsPersisted(flipSource = "jav").flipSourceIsJav)

        // 旧版 follow/client/server 编码统一迁移到媒体库。
        assertEquals("library", SettingsPersisted.decode("flipSource=follow").flipSource)
        assertEquals("library", SettingsPersisted.decode("flipSource=client").flipSource)
        assertEquals("library", SettingsPersisted.decode("flipSource=server").flipSource)
        assertEquals("jav", SettingsPersisted.decode("flipSource=jav").flipSource)
        assertTrue(SettingsPersisted(flipSource = "jav").encode().contains("flipSource=jav"))

        assertEquals("jav", SettingsReducer.reduce(SettingsPersisted(), "set|flipSource|jav")?.flipSource)
        assertEquals("library", SettingsReducer.reduce(SettingsPersisted(flipSource = "jav"), "set|flipSource|library")?.flipSource)
        assertEquals("library", SettingsReducer.reduce(SettingsPersisted(flipSource = "jav"), "set|flipSource|follow")?.flipSource)
    }
}