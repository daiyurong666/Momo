package com.hzs.mo.domain.model

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * 第五十一轮静态契约单测：
 *  - 播放器与发现页浮层关闭即从 owner 摘离，不再以 hidden 子树常驻场景树；
 *  - 列表窗口化余量收紧到 0.10 屏，已构建卡片摘离复用（缓存上限 16），窗口变化不再排队额外 owner layout；
 *  - 平台与渲染层液态玻璃不降级、动态背景保持删除。
 */
class PerformanceRound51Test {

    private fun rootFile(relative: String): File {
        val candidates = listOf("../../$relative", "../$relative", relative)
        for (candidate in candidates) {
            val file = File(candidate)
            if (file.exists()) return file
        }
        return File(candidates.last())
    }

    private fun pages(): String =
        rootFile("UiUiShell/app/src/main/cpp/DiscoverSubscriptionPages.cpp").readText()

    @Test
    fun hiddenPlayerAndOverlaysAreDetachedFromOwner() {
        val source = pages()
        assertTrue(source.contains("void showOverlay(const std::shared_ptr<View> &overlay, bool topmost = false)"))
        assertTrue(source.contains("void hideOverlay(const std::shared_ptr<View> &overlay)"))
        assertTrue(source.contains("if (owner && onePlayerOverlay->superview().get() == owner)"))
        assertTrue(source.contains("onePlayerOverlay->removeFromSuperview();"))
        assertTrue(source.contains("showOverlay(onePlayerOverlay, true);"))
        assertTrue(source.contains("hideOverlay(filterMenuOverlay);"))
        assertTrue(source.contains("hideOverlay(onePanelOverlay);"))
        assertTrue(source.contains("hideOverlay(oneSheetOverlay);"))
        assertTrue(source.contains("hideOverlay(ltxAccountOverlay);"))
        assertTrue(source.contains("hideOverlay(ltxMenuOverlay);"))
        assertFalse(source.contains("owner->addSubview(onePlayerOverlay);"))
        assertFalse(source.contains("owner->addSubview(ltxMenuOverlay);"))
        assertFalse(source.contains("owner->addSubview(filterMenuOverlay);"))
        assertFalse(source.contains("owner->addSubview(onePanelOverlay);"))
        assertFalse(source.contains("owner->addSubview(ltxAccountOverlay);"))
        assertFalse(source.contains("owner->addSubview(oneSheetOverlay);"))
    }

    @Test
    fun cardWindowKeepsCachedCardsAndUsesTightMargin() {
        val source = pages()
        assertTrue(source.contains("std::shared_ptr<View> card;"))
        assertTrue(source.contains("long long cacheStamp = 0;"))
        assertTrue(source.contains("if (!slot.card && slot.build)"))
        assertTrue(source.contains("slot.card->removeFromSuperview();"))
        assertTrue(source.contains("while (cardCacheCount > kMaxCachedCards)"))
        assertTrue(source.contains("static constexpr size_t kMaxCachedCards = 16;"))
        assertTrue(source.contains("const double margin = viewport * 0.10;"))
        assertTrue(source.contains("slot.top + slot.height >= low && slot.top <= high"))
        assertFalse(source.contains("viewport * 0.35"))
        assertFalse(source.contains("clearChildren(slot.host)"))
        assertFalse(source.contains("if (hierarchyChanged && owner) owner->setNeedsLayout();"))
    }

    @Test
    fun liquidGlassAndRemovedDynamicBackgroundStayIntact() {
        val source = pages()
        assertFalse(source.contains("GlassEffectStyle::Liquid"))
        assertTrue(source.contains("return makeGlassCard(radius, interactive, style);"))
        assertFalse(source.contains("makeContentCard"))
        assertFalse(source.contains("GlassSurfaceView"))
        assertFalse(source.contains("AmbientBackdropAnimator"))
    }
}
