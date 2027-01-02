package com.hzs.mo.domain.repository

import com.hzs.mo.domain.model.SettingsPersisted
import kotlinx.coroutines.flow.Flow

/** 设置页的唯一数据源入口。 */
interface SettingsRepository {
    val settings: Flow<SettingsPersisted>
    suspend fun current(): SettingsPersisted
    suspend fun update(transform: (SettingsPersisted) -> SettingsPersisted)
}