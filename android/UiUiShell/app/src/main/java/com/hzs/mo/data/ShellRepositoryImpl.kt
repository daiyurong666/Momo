package com.hzs.mo.data

import com.hzs.mo.data.datasource.ShellPreferencesDataSource
import com.hzs.mo.domain.model.ShellAppearance
import com.hzs.mo.domain.model.ShellTab
import com.hzs.mo.domain.repository.ShellRepository
import kotlinx.coroutines.flow.Flow
import javax.inject.Inject
import javax.inject.Singleton

/**
 * 仓库实现：当前只有一个本地数据源；后续若接入远端或缓存，只需在此组合，
 * 保持「离线优先 / 单一数据源（SSOT）」语义，接口不变。
 */
@Singleton
class ShellRepositoryImpl @Inject constructor(
    private val localDataSource: ShellPreferencesDataSource,
) : ShellRepository {

    override val appearance: Flow<ShellAppearance> = localDataSource.appearance

    override val selectedTab: Flow<ShellTab> = localDataSource.selectedTab

    override suspend fun setAppearance(appearance: ShellAppearance) {
        localDataSource.setAppearance(appearance)
    }

    override suspend fun setSelectedTab(tab: ShellTab) {
        localDataSource.setSelectedTab(tab)
    }
}