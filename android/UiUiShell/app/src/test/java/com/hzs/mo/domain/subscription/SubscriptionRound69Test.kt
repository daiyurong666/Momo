package com.hzs.mo.domain.subscription

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * 第六十九轮静态契约单测：
 *  - 订阅根列表 / 订阅广场 / 订阅详情统一三列海报与居中 Hero，不再只有 stage source 生效；
 *  - 订阅广场与来源海报网格接入视口窗口挂载，去掉“整卡玻璃 + 嵌套导入玻璃胶囊”与一次性全量挂载；
 *  - BOX 详情提供进入来源内容主按钮，来源行与齿轮菜单都能进入来源/分享/删除。
 */
class SubscriptionRound69Test {

    private fun appFile(relativeToApp: String): File {
        val candidates = listOf("../../UiUiShell/app/$relativeToApp", "../app/$relativeToApp", "app/$relativeToApp")
        for (candidate in candidates) {
            val file = File(candidate)
            if (file.exists()) return file
        }
        return File(candidates.last())
    }

    private fun subscriptionImpl(): String {
        val pages = appFile("src/main/cpp/DiscoverSubscriptionPages.cpp").readText()
        val start = pages.indexOf("struct SubscriptionPageView::Impl")
        assertTrue("未找到 SubscriptionPageView::Impl", start >= 0)
        return pages.substring(start)
    }

    private fun functionBody(source: String, startMarker: String, endMarker: String): String {
        val start = source.indexOf(startMarker)
        assertTrue("未找到 $startMarker", start >= 0)
        val end = source.indexOf(endMarker, start + startMarker.length)
        assertTrue("未找到 $endMarker", end > start)
        return source.substring(start, end)
    }

    @Test
    fun rootListAndCatalogUseThreeColumnWindowedPosterCards() {
        val sub = subscriptionImpl()
        val list = functionBody(sub, "void rebuildList(double width", "std::shared_ptr<View> makeCatalogFilterChip")
        val catalog = functionBody(sub, "void rebuildCatalog(double width", "void rebuildDetail(double width")
        val cardBuilder = functionBody(sub, "std::shared_ptr<VisualEffectView> buildSubscriptionCard(",
            "void buildSubscriptionSection(")
        assertTrue(list.contains("buildSubscriptionSection("))
        assertTrue(list.contains("buildEmptyCard("))
        assertTrue(cardBuilder.contains("makeCoverView(\"\", accent"))
        assertTrue(cardBuilder.contains("posterCardHeight(cardW)"))
        assertFalse(cardBuilder.contains("IconName::ChevronRight"))
        assertTrue(catalog.contains("buildCatalogPosterCard("))
        assertTrue(catalog.contains("catalogFilter"))
        assertTrue(catalog.contains("addWindowedCard("))
        assertTrue(catalog.contains("未安装 "))
        assertTrue(catalog.contains("已安装 "))
        assertFalse(catalog.contains("makePageGlassCard(16.0, !entry.installed)"))
    }

    @Test
    fun windowedMountingCoversSourcePlazaSourceGridAndScrollSync() {
        val sub = subscriptionImpl()
        val rebuild = functionBody(sub, "void rebuildContent()", "void layout()")
        val source = functionBody(sub, "void rebuildSource(double width", "void rebuildSourceDetail(double width")
        val chip = functionBody(sub, "std::shared_ptr<View> makeSourceCategoryChip(",
            "void addSourceCategoryButtons(")
        assertTrue(sub.contains("struct WindowSlot"))
        assertTrue(sub.contains("void addWindowedCard("))
        assertTrue(sub.contains("void syncWindow()"))
        assertTrue(sub.contains("void scheduleWindowSync()"))
        assertTrue(sub.contains("scheduleWindowSync();"))
        assertTrue(rebuild.contains("windowSlots.clear()"))
        assertTrue(rebuild.contains("syncWindow();"))
        assertTrue(sub.contains("windowCacheCount > 24"))
        assertTrue(sub.contains("viewport * 0.45"))
        assertTrue(source.contains("addWindowedCard("))
        assertTrue(source.contains("[this, item, index, cardW]() { return buildSourcePosterCard(item, index, cardW); }"))
        assertTrue(chip.contains("std::make_shared<View>()"))
        assertFalse(chip.contains("makePageGlassCard"))
        assertTrue(source.contains("std::make_shared<momui::SearchBarView>()"))
        assertTrue(source.contains("sourceSearchBarView = searchBar;"))
    }

    @Test
    fun subscriptionDetailUsesCenteredHeroAccentActionAndSourceEntries() {
        val sub = subscriptionImpl()
        val detail = functionBody(sub, "void rebuildDetail(double width", "std::shared_ptr<VisualEffectView> buildSourcePosterCard(")
        assertTrue(detail.contains("const double heroW = 244.0;"))
        assertTrue(detail.contains("const double heroH = 366.0;"))
        assertTrue(detail.contains("makeCoverView(\"\", accent, heroW, heroH"))
        assertTrue(detail.contains("\"进入来源内容\""))
        assertTrue(detail.contains("\"浏览来源内容\""))
        assertTrue(detail.contains("mom::design::accentControl(accent)"))
        assertTrue(detail.contains("IconName::Gear"))
        assertTrue(detail.contains("IconName::Share"))
        assertTrue(detail.contains("emit(\"sourceOpen|\" + std::to_string(index))"))
        assertTrue(detail.contains("emit(\"sourceOpen|0\")"))
        assertTrue(detail.contains("recordSynopsisExpanded"))
        assertTrue(detail.contains("channelMenuRecordMode = true"))
        assertFalse(detail.contains("makeGlassButton(\"删除此订阅\""))
        assertFalse(detail.contains("makeGlassCard(\"删除此订阅\""))
    }

    @Test
    fun recordDetailMenuAndBoxRuntimeEntryAreWired() {
        val sub = subscriptionImpl()
        val menu = functionBody(sub, "void rebuildChannelMenu()", "void rebuildPostTags(")
        assertTrue(menu.contains("if (channelMenuRecordMode)"))
        assertTrue(menu.contains("分享 JSON"))
        assertTrue(menu.contains("重新加载订阅"))
        assertTrue(menu.contains("删除此订阅"))
        assertTrue(menu.contains("\"share|\" + detailKind"))
        assertTrue(menu.contains("\"delete|\" + detailKind"))
        assertTrue(menu.contains("订阅操作"))
        assertTrue(sub.contains("channelMenuRecordMode = false;"))
    }
}
