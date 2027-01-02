package com.hzs.mo.data.discover

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Collections

/** LTX 导出批量补链：50 条/批、24 worker 并发领取、批内返回缺失计数、401/403 快速失败。 */
class LtxExportEnricherTest {

    @Test
    fun fetch_chunksByFiftyAcrossWorkers() {
        val seen = Collections.synchronizedList(ArrayList<Int>())
        val codes = (1..123).map { "CODE-%03d".format(it) }
        val enricher = LtxExportEnricher(
            gateCookie = "ltx_pass=test",
            workerCount = 24,
            batchSize = 50,
            minIntervalMs = 0L,
            fetchBatch = { batch ->
                synchronized(seen) { seen.add(batch.size) }
                batch.map { code -> JSONObject().put("code", code).put("link", "magnet:?xt=$code") }
            },
        )
        var lastProgress = 0
        val outcome = enricher.fetch(codes) { processed, _ -> lastProgress = maxOf(lastProgress, processed) }
        assertEquals(123, outcome.queriedCodes)
        assertEquals(123, outcome.fetchedItems.size)
        assertEquals(0, outcome.failedCodes)
        assertEquals(3, outcome.batchCount)
        assertEquals(listOf(50, 50, 23), seen.sortedDescending())
        assertEquals(123, lastProgress)
    }

    @Test
    fun fetch_reportsMissingAndForbiddenBatches() {
        val enricher = LtxExportEnricher(
            gateCookie = "ltx_pass=test",
            workerCount = 4,
            batchSize = 2,
            minIntervalMs = 0L,
            fetchBatch = { batch ->
                if (batch.any { it.startsWith("B") }) throw LtxClient.HttpException(403, "forbidden")
                batch.take(1).map { code -> JSONObject().put("code", code) }
            },
        )
        val outcome = enricher.fetch(listOf("A1", "A2", "B1", "B2"))
        assertEquals(4, outcome.queriedCodes)
        assertEquals(2, outcome.batchCount)
        assertEquals(1, outcome.fetchedItems.size)
        assertEquals(3, outcome.failedCodes)
        assertEquals(1, outcome.failedBatches)
        assertTrue(outcome.fetchedItems.single().optString("code") == "A1")
    }

    @Test
    fun fetch_deduplicatesAndUpperCasesCodes() {
        val captured = Collections.synchronizedList(ArrayList<String>())
        val enricher = LtxExportEnricher(
            gateCookie = "ltx_pass=test",
            workerCount = 1,
            batchSize = 50,
            minIntervalMs = 0L,
            fetchBatch = { batch ->
                captured.addAll(batch)
                batch.map { code -> JSONObject().put("code", code) }
            },
        )
        val outcome = enricher.fetch(listOf(" abc-001 ", "ABC-001", "", "def-002"))
        assertEquals(2, outcome.queriedCodes)
        assertEquals(listOf("ABC-001", "DEF-002"), captured)
    }
}
