package com.hzs.mo.domain.gate

/** 过门阶段（与 native 状态协议 `gatePhase=` 对齐）。 */
enum class GatePhase(val wireValue: String) {
    Idle("idle"),
    Loading("loading"),
    Challenge("challenge"),
    Confirming("confirming"),
    Verifying("verifying"),
    Ready("ready"),
    Failed("failed");

    companion object {
        fun fromWireValue(value: String?): GatePhase = entries.firstOrNull { it.wireValue == value } ?: Idle
    }
}

/** 过门结果状态（页面展示用）。 */
data class GateUiState(
    val phase: GatePhase = GatePhase.Idle,
    val url: String = "",
    val message: String = "",
    val verifiedAtMs: Long = 0L,
) {
    val isRunning: Boolean
        get() = phase == GatePhase.Loading || phase == GatePhase.Challenge ||
            phase == GatePhase.Confirming || phase == GatePhase.Verifying
    val hasStatus: Boolean get() = phase != GatePhase.Idle
}

object GateTargets {
    const val LTX_URL = "https://ltxlib.dpdns.org/"
    const val LTX_HOST = "ltxlib.dpdns.org"
    const val VERIFIED_TTL_MS = 12L * 60L * 60L * 1000L
}
