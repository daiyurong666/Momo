package com.hzs.mo.domain.model

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class UpdateRound26Test {

    private val shaA = "ad919ae2f6c6ce422b748a90d67ea8bf1af6410f64f92a5ae80588c3018595c3"
    private val shaB = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

    @Test
    fun manifestParserExtractsBuildAndUpdatedAt() {
        val manifest = UpdateManifestParser.parse(
            """{"version":"0.4.3","build":8,"updated_at":"2026-12-27T10:00:00+08:00","apk_url":"https://github.com/daiyurong666/Momo/releases/download/android-v0.4.3/UiUiShell-Android-0.4.3-release.apk"}"""
        )
        assertEquals(8, manifest.build)
        assertEquals("2026-12-27T10:00:00+08:00", manifest.updatedAt)
    }

    @Test
    fun sameVersionDifferentInstalledShaIsDetectedAsRebuild() {
        val decision = UpdateDecision.evaluate(
            manifestVersion = "0.4.3",
            manifestBuild = 7,
            manifestSha256 = shaB,
            currentVersion = "0.4.3",
            currentBuild = 7,
            installedSha256 = shaA,
        )
        assertTrue(decision.available)
        assertTrue(decision.sameVersionRebuild)
        assertTrue(decision.reason.contains("SHA-256"))
    }

    @Test
    fun sameVersionSameShaIsLatest() {
        val decision = UpdateDecision.evaluate(
            manifestVersion = "0.4.3",
            manifestBuild = 8,
            manifestSha256 = shaA,
            currentVersion = "0.4.3",
            currentBuild = 7,
            installedSha256 = shaA,
        )
        assertFalse(decision.available)
        assertFalse(decision.sameVersionRebuild)
    }

    @Test
    fun installedShaUnavailableFallsBackToHigherBuild() {
        val decision = UpdateDecision.evaluate(
            manifestVersion = "0.4.3",
            manifestBuild = 8,
            manifestSha256 = shaB,
            currentVersion = "0.4.3",
            currentBuild = 7,
            installedSha256 = "",
        )
        assertTrue(decision.available)
        assertTrue(decision.sameVersionRebuild)
        assertTrue(decision.reason.contains("build=8"))
    }

    @Test
    fun higherVersionStillWinsAndLowerVersionNeverOffersDowngrade() {
        val upgrade = UpdateDecision.evaluate("0.4.4", 1, shaB, "0.4.3", 7, shaA)
        assertTrue(upgrade.available)
        assertFalse(upgrade.sameVersionRebuild)
        val downgrade = UpdateDecision.evaluate("0.4.2", 99, shaB, "0.4.3", 7, shaA)
        assertFalse(downgrade.available)
        assertFalse(downgrade.sameVersionRebuild)
    }
}
