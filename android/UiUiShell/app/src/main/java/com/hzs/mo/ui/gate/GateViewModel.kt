package com.hzs.mo.ui.gate

import androidx.lifecycle.ViewModel
import com.hzs.mo.domain.gate.GatePhase
import com.hzs.mo.domain.gate.GateUiState
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import javax.inject.Inject

/** 全局过门状态（发现页 LTX 入口与订阅页共用，最终由 native 两页的状态卡显示）。 */
@HiltViewModel
class GateViewModel @Inject constructor() : ViewModel() {
    private val _uiState = MutableStateFlow(GateUiState())
    val uiState: StateFlow<GateUiState> = _uiState.asStateFlow()

    fun begin(url: String) {
        _uiState.value = GateUiState(phase = GatePhase.Loading, url = url, message = "正在打开过门页面…")
    }

    fun update(phase: GatePhase, message: String) {
        val current = _uiState.value
        if (current.url.isEmpty() && phase == GatePhase.Idle) return
        _uiState.value = current.copy(phase = phase, message = message)
    }

    fun markVerified(message: String) {
        val current = _uiState.value
        _uiState.value = current.copy(
            phase = GatePhase.Ready,
            message = message,
            verifiedAtMs = System.currentTimeMillis(),
        )
    }

    fun fail(message: String) {
        val current = _uiState.value
        _uiState.value = current.copy(phase = GatePhase.Failed, message = message)
    }
}
