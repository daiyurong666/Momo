package com.hzs.mo.domain.flash

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PerformanceRound46Test {

    private fun index(vararg codes: String): String {
        val rows = codes.mapIndexed { i, code ->
            val id = "v${i + 1}"
            """["$id","$code","Title $code","${9 - i}","https://example.invalid/$id.jpg","2025-01-01",[["a1","Actor A",1]],0,[]]"""
        }.joinToString(",")
        return """{"cols":["id","code","title","score","cover","date","actors","maker","directors"],"entities":[{"kind":"maker","name":"Maker A"}],"videos":[$rows]}"""
    }

    @Test
    fun searchCachesAreIsolatedPerIndexAndPreserveOrdering() {
        val first = index("ABC-001", "ABC-002", "ABC-003")
        val second = index("ABC-777")
        val pageA = JavSearchIndex.search(first, "abc", page = 1, pageSize = 2)
        assertEquals(listOf("ABC-001", "ABC-002"), pageA.items.map { it.code })
        assertTrue(pageA.hasMore)
        val pageB = JavSearchIndex.search(second, "abc", page = 1, pageSize = 2)
        assertEquals(listOf("ABC-777"), pageB.items.map { it.code })
        assertFalse(pageB.hasMore)
        val secondPageA = JavSearchIndex.search(first, "abc", page = 2, pageSize = 2)
        assertEquals(listOf("ABC-003"), secondPageA.items.map { it.code })
        assertFalse(secondPageA.hasMore)
    }

    @Test
    fun paginationUsesSameSortedUniqueListAndMalformedFallsBackToEmpty() {
        val sample = index("ABC-001", "ABC-002", "ABC-003", "ABC-004", "ABC-005")
        val all = JavSearchIndex.search(sample, "ABC", page = 1, pageSize = 20)
        assertEquals(5, all.items.size)
        val paged = (1..3).flatMap { page ->
            JavSearchIndex.search(sample, "ABC", page = page, pageSize = 2).items
        }
        assertEquals(all.items.map { it.code }, paged.map { it.code })
        assertTrue(JavSearchIndex.search("not json", "ABC").items.isEmpty())
        assertTrue(JavSearchIndex.search("""{"videos":[]}""", "ABC").items.isEmpty())
    }
}
