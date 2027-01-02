package com.hzs.mo.testing

import com.hzs.mo.domain.model.SettingsPersisted
import com.hzs.mo.domain.repository.SettingsRepository
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow

/** 设置仓库内存假实现，供 FlashViewModel 单测注入。 */
class FakeSettingsRepository(
    initial: SettingsPersisted = SettingsPersisted(),
) : SettingsRepository {

    private val flow = MutableStateFlow(initial)
    override val settings: Flow<SettingsPersisted> = flow

    override suspend fun current(): SettingsPersisted = flow.value

    override suspend fun update(transform: (SettingsPersisted) -> SettingsPersisted) {
        flow.value = transform(flow.value)
    }
}