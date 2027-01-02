package com.hzs.mo.ui.shell

import com.hzs.mo.domain.model.ShellAppearance
import com.hzs.mo.domain.model.ShellTab

/**
 * 空壳界面的完整 UI 状态（不可变）。
 * UDF 约定：状态只能由 ViewModel 通过 StateFlow 向下游推送，UI 只能通过事件向上游回传。
 */
data class ShellUiState(
    val appearance: ShellAppearance = ShellAppearance.System,
    /** 当前选中的底栏 tab：冷启动首帧固定「发现」，避免首帧落在空白媒体库占位页。 */
    val selectedTab: ShellTab = ShellTab.Discover,
)