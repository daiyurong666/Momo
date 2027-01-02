package com.hzs.mo.domain.usecase

import com.hzs.mo.domain.model.ShellAppearance
import com.hzs.mo.domain.repository.ShellRepository
import kotlinx.coroutines.flow.Flow
import javax.inject.Inject

/** 观察当前外观偏好（冷流，由 ViewModel 在 viewModelScope 中转为 StateFlow）。 */
class ObserveShellAppearanceUseCase @Inject constructor(
    private val repository: ShellRepository,
) {
    operator fun invoke(): Flow<ShellAppearance> = repository.appearance
}