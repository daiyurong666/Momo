package com.hzs.mo.di

import android.content.Context
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.preferencesDataStore
import com.hzs.mo.data.FlashRepositoryImpl
import com.hzs.mo.data.FlashSearchRepositoryImpl
import com.hzs.mo.data.SettingsRepositoryImpl
import com.hzs.mo.data.ShellRepositoryImpl
import com.hzs.mo.domain.repository.FlashRepository
import com.hzs.mo.domain.repository.FlashSearchRepository
import com.hzs.mo.domain.repository.SettingsRepository
import com.hzs.mo.domain.repository.ShellRepository
import com.hzs.mo.ui.flash.AndroidFlashClipboard
import com.hzs.mo.ui.flash.FlashClipboard
import dagger.Binds
import dagger.Module
import dagger.Provides
import dagger.hilt.InstallIn
import dagger.hilt.android.qualifiers.ApplicationContext
import dagger.hilt.components.SingletonComponent
import javax.inject.Singleton

/** DataStore 文件名；同一进程内只允许一个 activity 级别的 DataStore 实例，因此挂在 Application Context 上。 */
private const val SHELL_PREFERENCES_NAME = "shell_preferences"

private val Context.shellPreferencesDataStore: DataStore<Preferences> by preferencesDataStore(
    name = SHELL_PREFERENCES_NAME,
)

/** 提供进程级单例依赖：DataStore。 */
@Module
@InstallIn(SingletonComponent::class)
object DataStoreModule {

    @Provides
    @Singleton
    fun providePreferencesDataStore(@ApplicationContext context: Context): DataStore<Preferences> =
        context.shellPreferencesDataStore
}

/** 把仓库实现绑定到 Domain 层接口（含 0.12.1 识图搜索仓库）。 */
@Module
@InstallIn(SingletonComponent::class)
abstract class RepositoryModule {

    @Binds
    @Singleton
    abstract fun bindShellRepository(impl: ShellRepositoryImpl): ShellRepository

    @Binds
    @Singleton
    abstract fun bindFlashRepository(impl: FlashRepositoryImpl): FlashRepository

    @Binds
    @Singleton
    abstract fun bindFlashSearchRepository(impl: FlashSearchRepositoryImpl): FlashSearchRepository

    @Binds
    @Singleton
    abstract fun bindSettingsRepository(impl: SettingsRepositoryImpl): SettingsRepository

    @Binds
    @Singleton
    abstract fun bindFlashClipboard(impl: AndroidFlashClipboard): FlashClipboard
}