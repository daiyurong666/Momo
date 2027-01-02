package com.hzs.mo.data

import com.hzs.mo.data.datasource.SettingsPreferencesDataSource
import com.hzs.mo.domain.model.SettingsPersisted
import com.hzs.mo.domain.repository.SettingsRepository
import kotlinx.coroutines.flow.Flow
import javax.inject.Inject
import javax.inject.Singleton

@Singleton
class SettingsRepositoryImpl @Inject constructor(
    private val dataSource: SettingsPreferencesDataSource,
) : SettingsRepository {
    override val settings: Flow<SettingsPersisted> = dataSource.settings
    override suspend fun current(): SettingsPersisted = dataSource.current()
    override suspend fun update(transform: (SettingsPersisted) -> SettingsPersisted) {
        dataSource.update(transform)
    }
}