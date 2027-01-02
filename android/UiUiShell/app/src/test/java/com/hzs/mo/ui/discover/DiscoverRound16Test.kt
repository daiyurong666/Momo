package com.hzs.mo.ui.discover

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Calendar

class DiscoverRound16Test {
    private fun timestamp(year: Int, month: Int, day: Int): Long = Calendar.getInstance().apply {
        clear()
        set(year, month - 1, day, 10, 0, 0)
    }.timeInMillis

    @Test fun oneMonthOptions_startsAtCurrentMonth_andDescends() {
        val options = DiscoverViewModel.oneMonthOptions(timestamp(2026, 12, 26), 3)
        assertEquals(listOf("2026-12", "2026-11", "2026-10"), options.map { it.first })
        assertEquals("本月 · 12月", options.first().second)
        assertEquals("2026年11月", options[1].second)
    }

    @Test fun oneMonthOptions_clampsMonthsToOne() {
        val options = DiscoverViewModel.oneMonthOptions(timestamp(2026, 1, 15), 0)
        assertEquals(1, options.size)
        assertEquals("2026-01", options.first().first)
    }

    @Test fun oneMonthDays_coversLeapFebruary_andDescends() {
        val days = DiscoverViewModel.oneMonthDays("2024-02", timestamp(2026, 12, 26))
        assertEquals(29, days.size)
        assertEquals("2024-02-29", days.first().first)
        assertEquals("2024-02-01", days.last().first)
        assertTrue(days.all { it.second.isNotBlank() })
    }

    @Test fun oneMonthDays_marksTodayInCurrentMonth() {
        val days = DiscoverViewModel.oneMonthDays("2026-12", timestamp(2026, 12, 26))
        assertEquals(31, days.size)
        assertEquals("今天 · 12月26日", days.first { it.first == "2026-12-26" }.second)
        assertTrue(DiscoverViewModel.oneMonthDays("bad", timestamp(2026, 12, 26)).isEmpty())
    }
}
