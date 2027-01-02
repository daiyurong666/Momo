package com.hzs.mo.domain.performance

/**
 * 刷新率策略（纯 Kotlin，可 JVM 单测）：
 *  - 以设备当前显示模式为基准（默认就跟随系统当前 60/90/120/144/165Hz），不把低刷面板强拉高刷；
 *    设备面板支持 165Hz（如 REDMI K Pad 2）且当前处于 120Hz 及以上时，升到同分辨率 165Hz 档，
 *    系统当前是 60Hz（省电/手动）时仍保持 60Hz 不打扰；
 *  - 上限 165Hz（覆盖 REDMI K Pad 2 的 165Hz 面板）；当前模式高于 165Hz 时降到同分辨率 ≤165Hz 档；
 *  - `fallbackLadder` 返回设备自身支持、且不高于目标刷新率的降档阶梯（如 165 → 144 → 120 → 90 → 60），
 *    供 native 在连续慢帧窗口后按设备实际承载能力自动降档；
 */
data class DisplayModeCandidate(
    val modeId: Int,
    val width: Int,
    val height: Int,
    val refreshRate: Float,
)

object RefreshRatePolicy {
    const val MAX_TARGET_HZ: Float = 165f
    const val DEFAULT_TARGET_HZ: Float = 60f
    const val MIN_FALLBACK_HZ: Float = 60f
    const val HIGH_REFRESH_ENTRY_HZ: Float = 120f
    const val PAD_165_HZ: Float = 165f

    /**
     * 选择渲染目标刷新率（Hz）。
     *
     * @param modes 设备支持的所有显示模式刷新率
     * @param currentHz 设备当前正在使用的显示模式刷新率；无效/未知时回退到 60Hz，不向上猜测
     * @param preferred 应用允许的最高目标（默认 165Hz，覆盖 REDMI K Pad 2 的 165Hz 面板）
     */
    fun selectTarget(
        modes: FloatArray,
        currentHz: Float = 0f,
        preferred: Float = MAX_TARGET_HZ,
    ): Float {
        val valid = modes.filter { it.isFinite() && it > 0f }
        val cap = if (preferred.isFinite() && preferred > 0f) {
            kotlin.math.min(preferred, MAX_TARGET_HZ)
        } else {
            MAX_TARGET_HZ
        }
        val base = if (currentHz.isFinite() && currentHz > 0f) {
            currentHz
        } else {
            // 未知当前模式时不强拉最高档，贴近系统默认 60Hz，并确保该刷新率受设备支持。
            if (valid.any { kotlin.math.abs(it - DEFAULT_TARGET_HZ) <= 0.5f } || valid.isEmpty()) {
                DEFAULT_TARGET_HZ
            } else {
                valid.minOrNull() ?: DEFAULT_TARGET_HZ
            }
        }
        // REDMI K Pad 2 等 165Hz 面板：系统当前已在高刷档（≥120Hz）时升到设备真实支持的 165Hz；
        // 当前 60Hz（省电/手动锁 60）保持 60Hz，不强制拉高。
        val has165 = valid.any { kotlin.math.abs(it - PAD_165_HZ) <= 1f } && cap >= PAD_165_HZ - 0.5f
        if (has165 && base + 0.5f >= HIGH_REFRESH_ENTRY_HZ && base <= cap + 0.5f) {
            return PAD_165_HZ
        }
        if (base <= cap + 0.5f) {
            return base
        }
        val supportedBelowCap = valid.filter { it <= cap + 0.5f }
        return supportedBelowCap.maxOrNull() ?: DEFAULT_TARGET_HZ
    }

    /**
     * 降档阶梯：只收设备真实支持、≥60Hz 且不高于当前目标的刷新率，按从高到低排列，
     * 并确保目标值本身位于首位（native 从该阶梯逐级降档，不凭空创造刷新率）。
     */
    fun fallbackLadder(modes: FloatArray, targetHz: Float): FloatArray {
        val values = mutableListOf<Float>()
        if (targetHz.isFinite() && targetHz >= MIN_FALLBACK_HZ) {
            values.add(targetHz)
        }
        for (mode in modes) {
            if (!mode.isFinite() || mode < MIN_FALLBACK_HZ - 0.5f || mode > targetHz + 0.5f) continue
            if (values.none { kotlin.math.abs(it - mode) <= 0.5f }) {
                values.add(mode)
            }
        }
        if (values.isEmpty()) {
            values.add(kotlin.math.max(MIN_FALLBACK_HZ, DEFAULT_TARGET_HZ))
        }
        return values.sortedDescending().toFloatArray()
    }

    /**
     * 仅在“与当前分辨率一致”的显示模式里挑目标刷新率，避免高刷只存在于另一分辨率档时强制切换面板分辨率
     * 造成整窗重建与额外合成开销。165Hz 升档、当前模式高于 165Hz 降档都走这里。
     */
    fun selectModeForTarget(
        modes: List<DisplayModeCandidate>,
        target: Float,
        currentWidth: Int,
        currentHeight: Int,
    ): DisplayModeCandidate? {
        if (currentWidth <= 0 || currentHeight <= 0) return null
        return modes
            .filter {
                it.width == currentWidth && it.height == currentHeight &&
                    kotlin.math.abs(it.refreshRate - target) <= 0.5f
            }
            .maxByOrNull { it.refreshRate }
    }
}