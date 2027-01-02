package com.hzs.mo.domain.discover

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** 第十七轮：ONE 固定六类标签派生、计数、筛选与专区关键词匹配的 JVM 单测（对齐 Swift OneStore/OneZoneStore）。 */
class OneCategoryTaxonomyTest {
    private fun item(
        id: String,
        title: String,
        tags: List<String> = emptyList(),
        description: String = "",
        subtitle: String = "",
        badge: String = "",
    ) = DiscoverItem(
        id = id,
        title = title,
        subtitle = subtitle,
        coverUrl = "",
        tags = tags,
        badge = badge,
        description = description,
    )

    @Test
    fun categoryTitles_merges_all_tags_and_region_fallback() {
        val live = item("1", "[ONE直播] 深夜场", listOf("欧美", "抽奖", "全部"))
        val liveResult = OneCategoryTaxonomy.categoryTitles(live.title, live.tags)
        assertTrue(liveResult.contains("直播"))
        assertTrue(liveResult.contains("欧美"))
        assertFalse(liveResult.contains("全部"))
        assertFalse(liveResult.contains("抽奖"))

        val us = OneCategoryTaxonomy.categoryTitles("P站 爆款", listOf("黑丝"))
        assertTrue(us.contains("欧美"))
        assertTrue(us.contains("黑丝"))

        val cn = OneCategoryTaxonomy.categoryTitles("探花 国语", emptyList())
        assertTrue(cn.contains("国产"))

        val jp = OneCategoryTaxonomy.categoryTitles("SSIS-123 某作品", emptyList())
        assertTrue(jp.contains("日本"))

        val kana = OneCategoryTaxonomy.categoryTitles("ふたりの夜", emptyList())
        assertTrue(kana.contains("日本"))
    }

    @Test
    fun tagOptions_keepsFixedOrder_countsOnlyPositive_andSummarizesTotal() {
        val items = listOf(
            item("1", "[ONE直播] A", listOf("欧美")),
            item("2", "P站 B", listOf("日本")),
            item("3", "SSIS-123 C", listOf("LTX破解")),
            item("4", "探花 D", listOf("AI短剧")),
            item("5", "[ONE直播] E"),
        )
        val summary = OneCategoryTaxonomy.summary(items)
        assertEquals(5, summary.totalCount)
        assertEquals(
            listOf(
                OneTagOption("欧美", "欧美", 2),
                OneTagOption("日本", "日本", 2),
                OneTagOption("ltx破解", "LTX破解", 1),
                OneTagOption("国产", "国产", 1),
                OneTagOption("ai短剧", "AI短剧", 1),
                OneTagOption("直播", "直播", 2),
            ),
            summary.options,
        )
    }

    @Test
    fun tagOptions_omitsZeroCountFixedCategories() {
        val summary = OneCategoryTaxonomy.summary(listOf(item("1", "探花 1", listOf("国产"))))
        assertEquals(listOf("国产"), summary.options.map { it.label })
        assertEquals(1, summary.options.single().count)
        assertEquals(1, summary.totalCount)
        assertTrue(OneCategoryTaxonomy.summary(emptyList()).options.isEmpty())
    }

    @Test
    fun matchesTag_trims_normalizesCase_andEmptyMatchesAll() {
        val entry = item("1", "SSIS-123", listOf("  LTX破解  "))
        assertTrue(OneCategoryTaxonomy.matchesTag(entry, "ltx破解"))
        assertTrue(OneCategoryTaxonomy.matchesTag(entry, " LTX破解 "))
        assertTrue(OneCategoryTaxonomy.matchesTag(entry, "日本"))
        assertFalse(OneCategoryTaxonomy.matchesTag(entry, "欧美"))
        assertTrue(OneCategoryTaxonomy.matchesTag(entry, "   "))
    }

    @Test
    fun classifyPart_priorityAndTagFallbackAndDefaultCn() {
        assertEquals(OneCategoryTaxonomy.Part.Live, OneCategoryTaxonomy.classifyPart("[ONE直播] P站 探花 SSIS-123", listOf("欧美", "日本")))
        assertEquals(OneCategoryTaxonomy.Part.Us, OneCategoryTaxonomy.classifyPart("P站 探花", emptyList()))
        assertEquals(OneCategoryTaxonomy.Part.Cn, OneCategoryTaxonomy.classifyPart("探花 日系", listOf("日本")))
        assertEquals(OneCategoryTaxonomy.Part.Jp, OneCategoryTaxonomy.classifyPart("SSIS-123", emptyList()))
        assertEquals(OneCategoryTaxonomy.Part.Jp, OneCategoryTaxonomy.classifyPart("ふたり", emptyList()))
        assertEquals(OneCategoryTaxonomy.Part.Cn, OneCategoryTaxonomy.classifyPart("随机标题", emptyList()))
        assertEquals(OneCategoryTaxonomy.Part.Us, OneCategoryTaxonomy.classifyPart("随机标题", listOf("欧美", "日本")))
        assertEquals(OneCategoryTaxonomy.Part.Jp, OneCategoryTaxonomy.classifyPart("随机标题", listOf("日本", "日系")))
    }

    @Test
    fun zoneKeyword_matchesAllSearchableFieldsAndRejectsBlank() {
        val entry = item("1", "LTX 精选合集", tags = listOf("4K"), description = "无码破解", subtitle = "女优 · 2026-12-01", badge = "01:20")
        assertTrue(OneCategoryTaxonomy.matchesZoneKeyword(entry, "ltx"))
        assertTrue(OneCategoryTaxonomy.matchesZoneKeyword(entry, "4K"))
        assertTrue(OneCategoryTaxonomy.matchesZoneKeyword(entry, "无码"))
        assertTrue(OneCategoryTaxonomy.matchesZoneKeyword(entry, "2026-12"))
        assertTrue(OneCategoryTaxonomy.matchesZoneKeyword(entry, "01:20"))
        assertFalse(OneCategoryTaxonomy.matchesZoneKeyword(entry, "FC2"))
        assertFalse(OneCategoryTaxonomy.matchesZoneKeyword(entry, "   "))
    }

    @Test
    fun playbackAndAccountDefaults_matchSwiftSettings() {
        assertEquals(OnePlaybackSettings(true, false, false), OnePlaybackSettings())
        val account = OneAccount()
        assertEquals("游客", account.title)
        assertEquals("未连接", account.subtitle)
        assertTrue(account.isGuest)
    }
}
