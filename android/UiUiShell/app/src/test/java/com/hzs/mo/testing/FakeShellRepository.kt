package com.hzs.mo.testing

import com.hzs.mo.domain.model.ShellAppearance
import com.hzs.mo.domain.model.ShellTab
import com.hzs.mo.domain.repository.ShellRepository
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow

/** 内存仓库替身：记录最后一次写入，并允许测试直接推送上游值。 */
class FakeShellRepository(
    initial: ShellAppearance = ShellAppearance.System,
    initialTab: ShellTab = ShellTab.MediaLibrary,
) : ShellRepository {

    private val appearanceState = MutableStateFlow(initial)
    private val selectedTabState = MutableStateFlow(initialTab)

    var lastWritten: ShellAppearance? = null
        private set

    var writeCount: Int = 0
        private set

    var lastWrittenTab: ShellTab? = null
        private set

    var writeTabCount: Int = 0
        private set

    override val appearance: Flow<ShellAppearance> = appearanceState

    override val selectedTab: Flow<ShellTab> = selectedTabState

    override suspend fun setAppearance(appearance: ShellAppearance) {
        lastWritten = appearance
        writeCount += 1
        appearanceState.value = appearance
    }

    override suspend fun setSelectedTab(tab: ShellTab) {
        lastWrittenTab = tab
        writeTabCount += 1
        selectedTabState.value = tab
    }

    /** 模拟远端/其他数据源更新外观。 */
    fun emit(appearance: ShellAppearance) {
        appearanceState.value = appearance
    }

    /** 模拟远端/其他数据源更新选中 tab。 */
    fun emitTab(tab: ShellTab) {
        selectedTabState.value = tab
    }
}