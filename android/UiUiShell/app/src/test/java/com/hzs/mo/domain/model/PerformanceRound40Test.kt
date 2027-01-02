package com.hzs.mo.domain.model

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * 第四十轮静态契约单测（第四十二轮更新玻璃背板策略）：
 *  - 卡顿：详情封面布局重建收敛（等全部封面 + 避让滚动）、UiUi 玻璃材质不降级
 *    （第四十二轮取消列表页整页共享 backdrop group，避免整页并集巨型缓冲）、
 *    IPR SceneSnapshot 节点标志未变时跳过全量 admit/build/cull；
 *  - 日志：SUMMARY 区分真实绘制帧率 fps 与 tick 频率 tickHz，并输出 anaAvg，CPU 重时优先报 SCENE_ANALYSIS；
 *  - 无法播放：买瓜空 URL 资源不再被 MainActivity 提前拦截，播放解析/候选/失败全部写入 app.log。
 */
class PerformanceRound40Test {

    private fun locate(vararg candidates: String): File {
        for (candidate in candidates) {
            val file = File(candidate)
            if (file.exists()) return file
        }
        return File(candidates.last())
    }

    private fun pages(): File = locate(
        "src/main/cpp/DiscoverSubscriptionPages.cpp",
        "UiUiShell/app/src/main/cpp/DiscoverSubscriptionPages.cpp",
    )

    private fun sceneCpp(): File = locate(
        "../../UiUi/External/IPR/Source/Core/Rendering/SceneSnapshot.cpp",
        "../UiUi/External/IPR/Source/Core/Rendering/SceneSnapshot.cpp",
        "UiUi/External/IPR/Source/Core/Rendering/SceneSnapshot.cpp",
    )

    private fun rootFile(relative: String): File = locate(
        "../../$relative",
        "../$relative",
        relative,
    )

    private fun appFile(relativeToApp: String): File = locate(
        relativeToApp,
        "UiUiShell/app/$relativeToApp",
    )

    @Test
    fun detailCoverLayoutWaitsForAllCoversAndScrollIdle() {
        val source = pages().readText()
        assertEquals(2, Regex("void scheduleCoverLayoutRefresh\\(\\)").findAll(source).count())
        assertTrue(source.contains("pendingCoverLayoutPaths.empty()"))
        assertTrue(source.contains("isDragging() || self->scroll->isDecelerating()"))
        assertTrue(source.contains("if (!entry.image) {"))
        assertTrue(source.contains("pendingCoverLayoutPaths.erase(path)"))
        // 原来的发现页每批封面解码完成就 deferOnOwner 立即整页重建的逻辑必须消失。
        assertFalse(source.contains("bool detailLayoutReady = false;"))
        assertFalse(source.contains("bool layoutReady = false;"))
    }

    @Test
    fun pageGlassCardsUseNativeGlassWithoutWholePageBackdropGroup() {
        val source = pages().readText()
        assertTrue(source.contains("makePageGlassCard("))
        assertFalse(source.contains("kPageBackdropGroup = \"mom.page.glass\""))
        assertFalse(source.contains("mom.page.glass"))
        assertTrue(source.contains("列表页卡片不再跨整页共享一个 backdrop group"))
        // 第五十轮：播放器 15 个玻璃控件不再共享整屏 backdrop group，改为每控件独立紧贴捕获。
        assertFalse(source.contains("kPlayerBackdropGroup"))
        assertFalse(source.contains("mom.player.glass"))
        // 第五十五轮：只使用 UiUi 官方 GlassEffectStyle（Regular/Clear），不再引用外部液态玻璃材质参数。
        assertTrue(source.contains("uiui::GlassEffectStyle::Regular"))
        assertFalse(source.contains("GlassEffectStyle::Liquid"))
        assertTrue(source.contains("std::make_shared<VisualEffectView>(effect, groupName)"))
        assertTrue(source.contains("uiui::GlassEffect::effectWithStyle(style)"))
        assertFalse(source.contains("class GlassSurfaceView"))
        assertFalse(source.contains("makeContentCard("))
        val allCalls = Regex("make(?:Page)?GlassCard\\(").findAll(source).count()
        assertTrue("玻璃卡片调用数量异常: $allCalls", allCalls >= 80)
    }

    @Test
    fun sceneSnapshotSkipsAdmitAndCullWhenRawFlagsUnchanged() {
        val header = rootFile("UiUi/External/IPR/Source/Core/Rendering/SceneSnapshot.h").readText()
        val cpp = sceneCpp().readText()
        assertTrue(header.contains("previousRawNodes_"))
        assertTrue(header.contains("conservativeUnchanged_"))
        assertTrue(header.contains("previousCullThreshold_"))
        assertTrue(cpp.contains("const bool rawUnchanged = !forceCompositionRebuild_ && composition_.valid && dependenciesReusable && failedReusable &&"))
        assertTrue(cpp.contains("std::equal(nodes_.begin(), nodes_.end(), previousRawNodes_.begin())"))
        assertTrue(cpp.contains("nodes_ = previousNodes_;"))
        assertTrue(cpp.contains("if (conservativeUnchanged_ && opacityCullThreshold == previousCullThreshold_)"))
    }

    @Test
    fun perfSummarySeparatesDrawFpsFromTickHz() {
        val host = rootFile("UiUi/Platform/Android/UiUiAndroidHost.cpp").readText()
        assertTrue(host.contains("tickHz=%.1f"))
        assertTrue(host.contains("anaAvg=%.2f"))
        assertTrue(host.contains("drawn / std::max(0.001, elapsed)"))
        assertTrue(host.contains("frames / std::max(0.001, elapsed)"))
        val analysisPriority = host.indexOf("causeIndex = 9; // SCENE_ANALYSIS")
        val backdrop = host.indexOf("causeIndex = 6; // GLASS_BACKDROP")
        assertTrue("SCENE_ANALYSIS 优先判断必须位于 GLASS_BACKDROP 之前", analysisPriority in 1 until backdrop)
    }

    @Test
    fun buyguaEmptyUrlReachesViewModelAndPlaybackLogsExist() {
        val main = appFile("src/main/java/com/hzs/mo/MainActivity.kt").readText()
        val start = main.indexOf("private fun openDiscoverResource(")
        val end = main.indexOf("private fun handleSubscriptionEvent(", start)
        assertTrue(start > 0 && end > start)
        val block = main.substring(start, end)
        val onDetail = block.indexOf("discoverViewModel.onDetailResource(index)")
        assertTrue(onDetail > 0)
        assertFalse("openDiscoverResource 不得在 onDetailResource 之前因空 URL 提前 return",
            block.substring(0, onDetail).contains("if (url.isEmpty()) return"))
        assertTrue(block.contains("资源未打开：地址为空且未被应用内播放器接管"))

        val vm = appFile("src/main/java/com/hzs/mo/ui/discover/DiscoverViewModel.kt").readText()
        for (needle in listOf(
            "详情资源点击：",
            "买瓜播放解析开始：",
            "播放解析成功：",
            "播放解析结果为空：",
            "播放解析失败：",
            "播放器报错：",
            "切换备用线路：",
            "播放失败：全部",
            "ONE 播放开始：",
        )) {
            assertTrue("缺少播放日志埋点 $needle", vm.contains(needle))
        }
    }
}
