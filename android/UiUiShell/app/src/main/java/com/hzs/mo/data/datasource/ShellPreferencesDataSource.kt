package com.hzs.mo.data.datasource

import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.stringPreferencesKey
import com.hzs.mo.domain.model.ShellAppearance
import com.hzs.mo.domain.model.ShellTab
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.map
import javax.inject.Inject
import java.util.concurrent.atomic.AtomicBoolean
import javax.inject.Singleton

/**
 * 本地数据源：封装 DataStore Preferences 的键与读写细节。
 * 仓库层组合数据源，UI 层永远看不到这里的 key 与存储格式。
 */
@Singleton
class ShellPreferencesDataSource @Inject constructor(
    private val dataStore: DataStore<Preferences>,
) {
    val appearance: Flow<ShellAppearance> = dataStore.data.map { preferences ->
        ShellAppearance.fromName(preferences[APPEARANCE_KEY])
    }

    /** 冷启动（进程首次读取）固定回「发现」，让软件打开首帧就是发现页；之后点按底栏仍正常持久化切换。 */
    private val coldStartTabConsumed = AtomicBoolean(false)
    val selectedTab: Flow<ShellTab> = dataStore.data.map { preferences ->
        val saved = ShellTab.fromStorageKey(preferences[TAB_KEY])
        if (coldStartTabConsumed.compareAndSet(false, true)) ShellTab.Discover else saved
    }

    suspend fun setAppearance(appearance: ShellAppearance) {
        dataStore.edit { preferences ->
            preferences[APPEARANCE_KEY] = appearance.name
        }
    }

    suspend fun setSelectedTab(tab: ShellTab) {
        dataStore.edit { preferences ->
            preferences[TAB_KEY] = tab.storageKey
        }
    }

    private companion object {
        val APPEARANCE_KEY = stringPreferencesKey("shell_appearance")
        val TAB_KEY = stringPreferencesKey("shell_selected_tab")
    }
}