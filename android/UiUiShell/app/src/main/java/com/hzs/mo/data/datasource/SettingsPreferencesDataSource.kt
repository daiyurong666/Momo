package com.hzs.mo.data.datasource

import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.stringPreferencesKey
import com.hzs.mo.domain.model.SettingsPersisted
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import javax.inject.Inject
import javax.inject.Singleton

/**
 * 设置持久化数据源：整份 SettingsPersisted 以 key=value 文本保存在 DataStore 的一个字符串键下，
 * 避免为几十个字段重复声明 Preferences.Key；仓库层只暴露领域模型。
 */
@Singleton
class SettingsPreferencesDataSource @Inject constructor(
    private val dataStore: DataStore<Preferences>,
) {
    val settings: Flow<SettingsPersisted> = dataStore.data
        .map { SettingsPersisted.decode(it[SETTINGS_KEY]) }
        .distinctUntilChanged()

    suspend fun current(): SettingsPersisted = settings.first()

    suspend fun update(transform: (SettingsPersisted) -> SettingsPersisted) {
        dataStore.edit { preferences ->
            val current = SettingsPersisted.decode(preferences[SETTINGS_KEY])
            preferences[SETTINGS_KEY] = transform(current).encode()
        }
    }

    private companion object {
        val SETTINGS_KEY = stringPreferencesKey("shell_settings_v1")
    }
}