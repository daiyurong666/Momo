package com.hzs.mo.domain.performance

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class RefreshRatePolicyTest {
    @Test fun `120Hz panel current mode keeps 120`() {
        assertEquals(120f, RefreshRatePolicy.selectTarget(floatArrayOf(60f, 90f, 120f), 120f), 0.001f)
    }

    @Test fun `90Hz panel current mode keeps 90`() {
        assertEquals(90f, RefreshRatePolicy.selectTarget(floatArrayOf(60f, 90f), 90f), 0.001f)
    }

    @Test fun `60Hz current system mode is not forced to 120`() {
        assertEquals(60f, RefreshRatePolicy.selectTarget(floatArrayOf(60f, 90f, 120f), 60f), 0.001f)
        assertEquals(60f, RefreshRatePolicy.selectTarget(floatArrayOf(60f, 120f, 165f), 60f), 0.001f)
    }

    @Test fun `144Hz panel current mode is kept within 165 cap`() {
        assertEquals(144f, RefreshRatePolicy.selectTarget(floatArrayOf(60f, 120f, 144f), 144f), 0.001f)
    }

    @Test fun `redmi k pad 2 165Hz panel raises 120 system mode to 165`() {
        val modes = floatArrayOf(60f, 90f, 120f, 144f, 165f)
        assertEquals(165f, RefreshRatePolicy.selectTarget(modes, 120f), 0.001f)
        assertEquals(165f, RefreshRatePolicy.selectTarget(modes, 165f), 0.001f)
        assertEquals(165f, RefreshRatePolicy.selectTarget(modes, 144f), 0.001f)
    }

    @Test fun `165Hz panel fallback ladder keeps device supported rates`() {
        assertArrayEquals(
            floatArrayOf(165f, 144f, 120f, 90f, 60f),
            RefreshRatePolicy.fallbackLadder(floatArrayOf(60f, 90f, 120f, 144f, 165f), 165f),
            0.001f,
        )
    }

    @Test fun `empty or invalid modes fall back to 60`() {
        assertEquals(60f, RefreshRatePolicy.selectTarget(floatArrayOf(), 0f), 0.001f)
        assertEquals(60f, RefreshRatePolicy.selectTarget(floatArrayOf(Float.NaN, -1f, 0f), 0f), 0.001f)
    }

    @Test fun `fallback ladder uses only device supported rates`() {
        assertArrayEquals(
            floatArrayOf(120f, 90f, 60f),
            RefreshRatePolicy.fallbackLadder(floatArrayOf(60f, 90f, 120f), 120f),
            0.001f,
        )
        assertArrayEquals(
            floatArrayOf(120f, 60f),
            RefreshRatePolicy.fallbackLadder(floatArrayOf(60f, 120f, 144f), 120f),
            0.001f,
        )
        assertArrayEquals(
            floatArrayOf(60f),
            RefreshRatePolicy.fallbackLadder(floatArrayOf(60f, 90f, 120f), 60f),
            0.001f,
        )
    }

    @Test fun `preferred cap never forces a higher unsupported mode`() {
        assertEquals(90f, RefreshRatePolicy.selectTarget(floatArrayOf(60f, 90f, 120f), 120f, 90f), 0.001f)
        assertEquals(60f, RefreshRatePolicy.selectTarget(floatArrayOf(60f, 120f), 120f, 75f), 0.001f)
        assertEquals(120f, RefreshRatePolicy.selectTarget(floatArrayOf(60f, 120f, 165f), 165f, 120f), 0.001f)
    }

    @Test fun `display mode picker only picks matching resolution`() {
        val modes = listOf(
            DisplayModeCandidate(1, 1440, 3200, 60f),
            DisplayModeCandidate(2, 1080, 2400, 120f),
            DisplayModeCandidate(3, 1440, 3200, 90f),
            DisplayModeCandidate(4, 2560, 1600, 120f),
            DisplayModeCandidate(5, 2560, 1600, 165f),
        )
        assertEquals(3, RefreshRatePolicy.selectModeForTarget(modes, 90f, 1440, 3200)?.modeId)
        assertNull(RefreshRatePolicy.selectModeForTarget(modes, 120f, 1440, 3200))
        assertEquals(2, RefreshRatePolicy.selectModeForTarget(modes, 120f, 1080, 2400)?.modeId)
        assertEquals(5, RefreshRatePolicy.selectModeForTarget(modes, 165f, 2560, 1600)?.modeId)
    }
}