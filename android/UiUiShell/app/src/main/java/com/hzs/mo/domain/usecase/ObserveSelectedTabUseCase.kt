package com.hzs.mo.domain.usecase

import com.hzs.mo.domain.model.ShellTab
import com.hzs.mo.domain.repository.ShellRepository
import kotlinx.coroutines.flow.Flow
import javax.inject.Inject

/** 观察当前选中的底栏 tab（冷流，由 ViewModel 在 viewModelScope 中转为 StateFlow）。 */
class ObserveSelectedTabUseCase @Inject constructor(
    private val repository: ShellRepository,
) {
    operator fun invoke(): Flow<ShellTab> = repository.selectedTab
}