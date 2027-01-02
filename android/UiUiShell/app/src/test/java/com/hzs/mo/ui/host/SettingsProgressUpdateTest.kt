package com.hzs.mo.ui.host

import com.hzs.mo.ui.settings.SettingsUiState
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class SettingsProgressUpdateTest {
    @Test fun `only update progress change is fast path`() {
        val a = SettingsUiState(updateProgress = 10)
        val b = a.copy(updateProgress = 42)
        assertTrue(SettingsProgressUpdate.isProgressOnly(a, b))
    }

    @Test fun `unchanged progress is not a progress update`() {
        val a = SettingsUiState(updateProgress = 10)
        assertFalse(SettingsProgressUpdate.isProgressOnly(a, a.copy(toast = "x")))
    }

    @Test fun `other state change rebuilds page`() {
        val a = SettingsUiState(updateProgress = 10)
        val b = a.copy(updateProgress = 42, taskStatus = "扫描中")
        assertFalse(SettingsProgressUpdate.isProgressOnly(a, b))
        assertFalse(SettingsProgressUpdate.isProgressOnly(a, a.copy(updateDownloading = false)))
    }
}
