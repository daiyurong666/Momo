package com.hzs.mo.domain.usecase

import com.hzs.mo.domain.model.ShellTab
import com.hzs.mo.domain.repository.ShellRepository
import javax.inject.Inject

/** 记录用户选择的底栏 tab；只负责把意图转交给仓库，不接触 UI。 */
class SetSelectedTabUseCase @Inject constructor(
    private val repository: ShellRepository,
) {
    suspend operator fun invoke(tab: ShellTab) {
        repository.setSelectedTab(tab)
    }
}