package com.hzs.mo.domain.model

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * 第四十二轮静态契约单测：
 *  - 列表页取消整页 mom.page.glass 共享背板组，避免整页并集巨型缓冲（43-60Mpx），材质不降级；
 *  - SDF 缓存容忍滚动翻译抖动（包围盒尺寸跳变 >2px 才重置）；
 *  - Perf SLOW/SUMMARY 输出 SDF 缓存命中/写入/未存与背板捕获组快照。
 */
class PerformanceRound42Test {
    private fun locate(vararg candidates: String): File {
        for (candidate in candidates) {
            val file = File(candidate)
            if (file.exists()) return file
        }
        return File(candidates.last())
    }

    private fun shellFile(relativeToApp: String): File = locate(
        relativeToApp,
        "app/$relativeToApp",
        "UiUiShell/app/$relativeToApp",
    )

    private fun rootFile(relative: String): File = locate(
        "../../$relative",
        "../$relative",
        relative,
    )

    @Test
    fun pageCardsDoNotJoinWholePageBackdropGroup() {
        val pages = shellFile("src/main/cpp/DiscoverSubscriptionPages.cpp").readText()
        assertFalse(pages.contains("mom.page.glass"))
        assertFalse(pages.contains("kPageBackdropGroup"))
        assertTrue(pages.contains("return makeGlassCard(radius, interactive, style);"))
        assertTrue(pages.contains("列表页卡片不再跨整页共享一个 backdrop group"))
    }

    @Test
    fun sdfCacheToleratesScrollTranslationJitter() {
        val sdf = rootFile("UiUi/External/IPR/Source/Core/Rendering/SDFState.cpp").readText()
        assertTrue(sdf.contains("translation jitter"))
        assertTrue(sdf.contains("boundsSizeJump"))
        assertTrue(sdf.contains("> 2"))
        assertTrue(sdf.contains("onlyTranslate(transform, transform_)"))
    }

    @Test
    fun perfLogsExposeBackdropGroupsAndSdfCacheHits() {
        val host = rootFile("UiUi/Platform/Android/UiUiAndroidHost.cpp").readText()
        assertTrue(host.contains("sc=%llu/%llu/%llu"))
        assertTrue(host.contains("scHit=%.1f scStore=%.1f scUn=%.1f"))
        assertTrue(host.contains("bd%u=%s/%um/%ux%u"))
        assertTrue(host.contains("perfWindowSdfHits"))
        val metrics = rootFile("UiUi/External/IPR/Source/Core/Rendering/FrameMetrics.h").readText()
        assertTrue(metrics.contains("BackdropCaptureSample"))
        assertTrue(metrics.contains("backdropSamples"))
        val backdrops = rootFile("UiUi/External/IPR/Source/Core/Rendering/FrameBackdrops.cpp").readText()
        assertTrue(backdrops.contains("sample.group"))
    }
}
