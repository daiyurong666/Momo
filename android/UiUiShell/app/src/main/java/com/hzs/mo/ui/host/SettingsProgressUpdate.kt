package com.hzs.mo.ui.host

import com.hzs.mo.ui.settings.SettingsUiState

/** 设置页“仅下载进度变化”判定：只刷新更新 Sheet 的进度文本，不重建整页液态玻璃视图树。 */
object SettingsProgressUpdate {
    fun isProgressOnly(previous: SettingsUiState, next: SettingsUiState): Boolean {
        if (previous.updateProgress == next.updateProgress) return false
        return previous.copy(updateProgress = next.updateProgress) == next
    }
}
