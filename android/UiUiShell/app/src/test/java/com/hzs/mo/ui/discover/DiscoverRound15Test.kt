package com.hzs.mo.ui.discover

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.time.LocalDate
import java.time.ZoneId
import java.util.TimeZone

/** 第十五轮：发现 5 子模块内页（ONE 日历选项 / 黄果分类契约 / 订阅来源页参数）纯逻辑回归。 */
class DiscoverRound15Test {
    private lateinit var previousZone: TimeZone

    @Before
    fun setUp() {
        previousZone = TimeZone.getDefault()
        TimeZone.setDefault(TimeZone.getTimeZone("Asia/Shanghai"))
    }

    @After
    fun tearDown() {
        TimeZone.setDefault(previousZone)
    }

    @Test
    fun oneDateOptions_firstIsToday_thenDescendingSevenDays() {
        val now = LocalDate.of(2026, 12, 26).atTime(12, 0)
            .atZone(ZoneId.of("Asia/Shanghai")).toInstant().toEpochMilli()
        val options = DiscoverViewModel.oneDateOptions(now, 7)
        assertEquals(7, options.size)
        assertEquals("2026-12-26", options[0].first)
        assertEquals("今天 · 12-26", options[0].second)
        assertEquals("2026-12-25", options[1].first)
        assertEquals("12-25", options[1].second)
        assertEquals("2026-12-20", options[6].first)
        assertEquals(7, options.map { it.first }.distinct().size)
    }

    @Test
    fun oneDateOptions_clampsDaysAndKeepsDateShape() {
        val now = LocalDate.of(2026, 12, 26).atTime(12, 0)
            .atZone(ZoneId.of("Asia/Shanghai")).toInstant().toEpochMilli()
        val single = DiscoverViewModel.oneDateOptions(now, 0)
        assertEquals(1, single.size)
        assertEquals("2026-12-26", single[0].first)
        val capped = DiscoverViewModel.oneDateOptions(now, 99)
        assertEquals(31, capped.size)
        assertTrue(capped.all { Regex("""\d{4}-\d{2}-\d{2}""").matches(it.first) })
    }
}
