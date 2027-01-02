package com.hzs.mo.domain.model

import java.time.OffsetDateTime
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class UpdateRound33Test {

    private val shaA = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    private val shaB = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    private val primary = SettingsFormat.UI_UI_SHELL_UPDATE_MANIFEST_URL
    private val proxy = "https://gh-proxy.com/$primary"
    private val jsdelivr = "https://cdn.jsdelivr.net/gh/daiyurong666/Momo@main/UiUiShellUpdate.json"

    private fun candidate(
        version: String = "0.4.3",
        build: Int = 7,
        updatedAt: String = "2026-12-28T11:45:11+08:00",
        buildId: String = "",
        sha: String = shaB,
        source: String = primary,
    ) = UpdateManifestCandidate(
        UpdateManifest(
            version = version,
            apkSha256 = sha,
            build = build,
            updatedAt = updatedAt,
            buildId = buildId,
        ),
        source,
    )

    @Test
    fun manifestParserReadsBuildIdAndNormalizesCase() {
        val manifest = UpdateManifestParser.parse(
            """{"version":"0.4.3","build":7,"build_id":"0123456789ABCDEF","updated_at":"2026-12-28T12:00:00+08:00","apk_url":"https://github.com/daiyurong666/Momo/releases/download/android-v0.4.3/a.apk","apk_sha256":"$shaB"}"""
        )
        assertEquals(7, manifest.build)
        assertEquals("0123456789abcdef", manifest.buildId)
        assertEquals("2026-12-28T12:00:00+08:00", manifest.updatedAt)
        assertEquals(shaB, manifest.apkSha256)
    }

    @Test
    fun manifestParserDropsInvalidBuildId() {
        val manifest = UpdateManifestParser.parse(
            """{"version":"0.4.3","build_id":"bad id!","buildId":"abc"}"""
        )
        assertEquals("", manifest.buildId)
    }

    @Test
    fun newestSelectorPrefersNewerUpdatedAtWhenMirrorsDisagree() {
        val staleProxy = candidate(updatedAt = "2026-12-28T10:17:22+08:00", sha = shaA, source = proxy)
        val freshPrimary = candidate(updatedAt = "2026-12-28T11:45:11+08:00", sha = shaB, source = primary)
        val best = UpdateManifestSelector.newest(listOf(staleProxy, freshPrimary))
        assertNotNull(best)
        assertEquals(freshPrimary.sourceUrl, best?.sourceUrl)
        assertEquals(shaB, best?.manifest?.apkSha256)
        // 顺序反过来也必须选到同一份新清单，避免依赖镜像返回顺序。
        val reversed = UpdateManifestSelector.newest(listOf(freshPrimary, staleProxy))
        assertEquals(freshPrimary.sourceUrl, reversed?.sourceUrl)
    }

    @Test
    fun newestSelectorPrefersHigherVersionEvenWithOlderTimestamp() {
        val newerVersion = candidate(version = "0.4.4", updatedAt = "2026-12-28T09:00:00+08:00", source = proxy)
        val olderVersion = candidate(version = "0.4.3", updatedAt = "2026-12-28T12:00:00+08:00", source = primary)
        val best = UpdateManifestSelector.newest(listOf(olderVersion, newerVersion))
        assertEquals("0.4.4", best?.manifest?.version)
    }

    @Test
    fun newestSelectorPrefersManifestWithBuildIdAtSameTimestamp() {
        val legacy = candidate(buildId = "", updatedAt = "2026-12-28T11:45:11+08:00", source = primary)
        val identified = candidate(buildId = "0123456789abcdef", updatedAt = "2026-12-28T11:45:11+08:00", source = proxy)
        val best = UpdateManifestSelector.newest(listOf(legacy, identified))
        assertEquals("0123456789abcdef", best?.manifest?.buildId)
    }

    @Test
    fun newestSelectorBreaksTimestampTieBySourcePriority() {
        val proxyHit = candidate(updatedAt = "2026-12-28T11:45:11+08:00", source = proxy)
        val primaryHit = candidate(updatedAt = "2026-12-28T11:45:11+08:00", source = primary)
        val jsdelivrHit = candidate(updatedAt = "2026-12-28T11:45:11+08:00", source = jsdelivr)
        val best = UpdateManifestSelector.newest(listOf(jsdelivrHit, proxyHit, primaryHit))
        assertEquals(primaryHit.sourceUrl, best?.sourceUrl)
    }

    @Test
    fun newestSelectorReturnsNullForEmptyInput() {
        assertNull(UpdateManifestSelector.newest(emptyList()))
    }

    @Test
    fun sameVersionDifferentBuildIdDetectedWithoutSha() {
        val decision = UpdateDecision.evaluate(
            manifestVersion = "0.4.3",
            manifestBuild = 7,
            manifestSha256 = "",
            currentVersion = "0.4.3",
            currentBuild = 7,
            installedSha256 = "",
            manifestBuildId = "0123456789abcdef",
            currentBuildId = "fedcba9876543210",
        )
        assertTrue(decision.available)
        assertTrue(decision.sameVersionRebuild)
        assertTrue(decision.reason.contains("构建标识"))
    }

    @Test
    fun sameBuildIdKeepsLatestEvenWhenDebugReleaseShaDiffers() {
        val decision = UpdateDecision.evaluate(
            manifestVersion = "0.4.3",
            manifestBuild = 7,
            manifestSha256 = shaB,
            currentVersion = "0.4.3",
            currentBuild = 7,
            installedSha256 = shaA,
            manifestBuildId = "0123456789abcdef",
            currentBuildId = "0123456789abcdef",
            manifestUpdatedAt = "2026-12-28T12:00:00+08:00",
            installedLastUpdateTimeMs = 1L,
        )
        assertFalse(decision.available)
        assertFalse(decision.sameVersionRebuild)
        assertTrue(decision.reason.contains("构建标识一致"))
    }

    @Test
    fun updatedAtFallsBackWhenNoBuildIdAndNoSha() {
        val installedAt = OffsetDateTime.parse("2026-12-28T10:00:00+08:00").toInstant().toEpochMilli()
        val decision = UpdateDecision.evaluate(
            manifestVersion = "0.4.3",
            manifestBuild = 7,
            manifestSha256 = "",
            currentVersion = "0.4.3",
            currentBuild = 7,
            installedSha256 = "",
            manifestUpdatedAt = "2026-12-28T12:00:00+08:00",
            installedLastUpdateTimeMs = installedAt,
        )
        assertTrue(decision.available)
        assertTrue(decision.sameVersionRebuild)
        assertTrue(decision.reason.contains("发布时间"))
    }

    @Test
    fun manifestOlderThanInstallTimeRemainsLatest() {
        val installedAt = OffsetDateTime.parse("2026-12-28T12:00:00+08:00").toInstant().toEpochMilli()
        val decision = UpdateDecision.evaluate(
            manifestVersion = "0.4.3",
            manifestBuild = 7,
            manifestSha256 = "",
            currentVersion = "0.4.3",
            currentBuild = 7,
            installedSha256 = "",
            manifestUpdatedAt = "2026-12-28T10:00:00+08:00",
            installedLastUpdateTimeMs = installedAt,
        )
        assertFalse(decision.available)
        assertFalse(decision.sameVersionRebuild)
    }

    @Test
    fun higherBuildStillWinsWithoutBuildIdOrSha() {
        val decision = UpdateDecision.evaluate(
            manifestVersion = "0.4.3",
            manifestBuild = 8,
            manifestSha256 = "",
            currentVersion = "0.4.3",
            currentBuild = 7,
            installedSha256 = "",
        )
        assertTrue(decision.available)
        assertTrue(decision.sameVersionRebuild)
        assertTrue(decision.reason.contains("build=8"))
    }

    @Test
    fun higherVersionStillWinsEvenWhenBuildIdPresent() {
        val decision = UpdateDecision.evaluate(
            manifestVersion = "0.4.4",
            manifestBuild = 7,
            manifestSha256 = shaB,
            currentVersion = "0.4.3",
            currentBuild = 7,
            installedSha256 = shaA,
            manifestBuildId = "0123456789abcdef",
            currentBuildId = "fedcba9876543210",
        )
        assertTrue(decision.available)
        assertFalse(decision.sameVersionRebuild)
    }
}