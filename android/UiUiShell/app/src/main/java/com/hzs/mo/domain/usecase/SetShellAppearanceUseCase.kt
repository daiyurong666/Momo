package com.hzs.mo.domain.usecase

import com.hzs.mo.domain.model.ShellAppearance
import com.hzs.mo.domain.repository.ShellRepository
import javax.inject.Inject

/** 切换外观偏好；只负责把意图转交给仓库，不接触 UI。 */
class SetShellAppearanceUseCase @Inject constructor(
    private val repository: ShellRepository,
) {
    suspend operator fun invoke(appearance: ShellAppearance) {
        repository.setAppearance(appearance)
    }
}