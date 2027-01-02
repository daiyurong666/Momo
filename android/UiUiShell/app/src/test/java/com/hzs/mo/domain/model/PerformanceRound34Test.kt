package com.hzs.mo.domain.model

import com.hzs.mo.ui.settings.SettingsUiState
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class PerformanceRound34Test {

    private fun diffPayloadKeys(before: String, after: String): Set<String> {
        fun parse(text: String): Map<String, String> = text.lineSequence()
            .filter { it.contains('=') }
            .associate { line ->
                val index = line.indexOf('=')
                line.substring(0, index) to line.substring(index + 1)
            }
        val a = parse(before)
        val b = parse(after)
        val keys = HashSet<String>()
        for (key in a.keys + b.keys) {
            if (a[key] != b[key]) keys.add(key)
        }
        return keys
    }

    @Test
    fun appearancePayloadIgnoresUpdateProgressChanges() {
        val base = SettingsUiState(updateDownloading = true, updateProgress = 10)
        val next = base.copy(updateProgress = 55)
        assertEquals(base.appearancePayload(), next.appearancePayload())
    }

    @Test
    fun progressOnlyPayloadChangesAreLimitedToVolatileKeys() {
        val base = SettingsUiState(updateDownloading = true, updateProgress = 10)
        val next = base.copy(updateProgress = 55)
        assertEquals(
            setOf("updateProgress", "updateProgressText", "updateStatusText"),
            diffPayloadKeys(base.toNativePayload(), next.toNativePayload()),
        )
    }

    @Test
    fun nonProgressStateStillChangesStructuralPayload() {
        val base = SettingsUiState(updateDownloading = true, updateProgress = 10)
        val next = base.copy(updateDownloading = false, updateReady = true, updateProgress = 100)
        val changed = diffPayloadKeys(base.toNativePayload(), next.toNativePayload())
        assertTrue("updateReady" in changed)
        assertTrue("updateDownloading" in changed)
    }
}