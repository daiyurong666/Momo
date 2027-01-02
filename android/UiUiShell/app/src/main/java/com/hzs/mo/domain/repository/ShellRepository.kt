package com.hzs.mo.domain.repository

import com.hzs.mo.domain.model.ShellAppearance
import com.hzs.mo.domain.model.ShellTab
import kotlinx.coroutines.flow.Flow

/**
 * 空壳应用状态的仓库契约（单一数据源入口）。
 *
 * Domain / UI 层只依赖这个接口，不关心数据来自 DataStore、网络还是内存。
 */
interface ShellRepository {

    /** 外观偏好的唯一事实来源；订阅后应立即收到当前值，写入后自动推送新值。 */
    val appearance: Flow<ShellAppearance>

    /** 当前选中底栏 tab 的唯一事实来源；订阅后应立即收到当前值，写入后自动推送新值。 */
    val selectedTab: Flow<ShellTab>

    /** 持久化外观偏好。 */
    suspend fun setAppearance(appearance: ShellAppearance)

    /** 持久化当前选中的底栏 tab。 */
    suspend fun setSelectedTab(tab: ShellTab)
}