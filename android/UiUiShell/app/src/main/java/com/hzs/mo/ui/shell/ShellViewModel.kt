package com.hzs.mo.ui.shell

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.hzs.mo.domain.model.ShellAppearance
import com.hzs.mo.domain.model.ShellTab
import com.hzs.mo.domain.usecase.ObserveSelectedTabUseCase
import com.hzs.mo.domain.usecase.ObserveShellAppearanceUseCase
import com.hzs.mo.domain.usecase.SetSelectedTabUseCase
import com.hzs.mo.domain.usecase.SetShellAppearanceUseCase
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch
import javax.inject.Inject

/**
 * 唯一的状态容器：把仓库的 Flow 转成 UI 状态（StateFlow），并承接 UI 事件。
 * ViewModel 的生命周期长于配置变更，因此旋转/深浅模式切换不会丢失状态。
 */
@HiltViewModel
class ShellViewModel @Inject constructor(
    observeAppearance: ObserveShellAppearanceUseCase,
    observeSelectedTab: ObserveSelectedTabUseCase,
    private val setAppearance: SetShellAppearanceUseCase,
    private val setSelectedTab: SetSelectedTabUseCase,
) : ViewModel() {

    val uiState: StateFlow<ShellUiState> = combine(
        observeAppearance(),
        observeSelectedTab(),
    ) { appearance, selectedTab ->
        ShellUiState(appearance = appearance, selectedTab = selectedTab)
    }.stateIn(
        scope = viewModelScope,
        started = SharingStarted.WhileSubscribed(STOP_TIMEOUT_MILLIS),
        initialValue = ShellUiState(),
    )

    /** 事件：用户选择了外观。 */
    fun onAppearanceSelected(appearance: ShellAppearance) {
        viewModelScope.launch {
            setAppearance(appearance)
        }
    }

    /** 事件：用户点按了底栏 tab（来自 native 底栏的选中回调）。 */
    fun onTabSelected(tab: ShellTab) {
        viewModelScope.launch {
            setSelectedTab(tab)
        }
    }

    private companion object {
        /** UI 不可见后保留上游订阅 5 秒，避免配置变更/屏间切换导致重复读取。 */
        const val STOP_TIMEOUT_MILLIS = 5_000L
    }
}