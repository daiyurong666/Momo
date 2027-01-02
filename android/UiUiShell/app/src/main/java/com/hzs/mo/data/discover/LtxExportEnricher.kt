package com.hzs.mo.data.discover

import org.json.JSONObject
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

/**
 * LTX 导出批量补链（对齐 MOM 0.12.1 LTXExportManager）：
 *  - 每批 50 个番号调用加密 `/api/items/query`；
 *  - 24 个 worker 并发领取批次，但共享同一个全局串行节流器（默认 0.8s/批）；
 *  - 任意 worker 收到 429 时通知所有 worker 全局冷却，并将节流间隔逐步拉长至 2s；
 *  - 401/403 停止当前批次，不进行无意义重试。
 */
class LtxExportEnricher(
    private val gateCookie: String,
    private val workerCount: Int = MAX_CONCURRENT_WORKERS,
    private val batchSize: Int = BATCH_SIZE,
    minIntervalMs: Long = 800L,
    private val fetchBatch: ((List<String>) -> List<JSONObject>)? = null,
) {
    data class Outcome(
        val queriedCodes: Int,
        val fetchedItems: List<JSONObject>,
        val failedCodes: Int,
        val batchCount: Int,
        val failedBatches: Int,
    )

    private val limiter = SharedRateLimiter(minIntervalMs)

    fun fetch(codes: List<String>, onProgress: (processed: Int, total: Int) -> Unit = { _, _ -> }): Outcome {
        val wanted = codes.map { it.trim().uppercase() }.filter { it.isNotEmpty() }.distinct()
        if (wanted.isEmpty()) return Outcome(0, emptyList(), 0, 0, 0)
        val batches = wanted.chunked(batchSize.coerceAtLeast(1))
        val queue = ConcurrentLinkedQueue(batches)
        val fetched = ConcurrentLinkedQueue<JSONObject>()
        val processed = AtomicInteger(0)
        val failedCodes = AtomicInteger(0)
        val failedBatches = AtomicInteger(0)
        val total = wanted.size
        val workers = workerCount.coerceIn(1, maxOf(1, batches.size))
        val pool = Executors.newFixedThreadPool(workers) { runnable ->
            Thread(runnable, "ltx-export-worker").apply { isDaemon = true }
        }
        repeat(workers) {
            pool.execute {
                val client = if (fetchBatch == null) {
                    LtxClient(gateCookie, onRateLimit = { seconds -> limiter.noteRateLimit(seconds) })
                } else {
                    null
                }
                while (true) {
                    val batch = queue.poll() ?: break
                    var batchItems: List<JSONObject> = emptyList()
                    var rateLimitRetries = 0
                    var transportRetries = 0
                    while (true) {
                        limiter.acquire()
                        try {
                            batchItems = fetchBatch?.invoke(batch) ?: client?.fetchItems(batch) ?: emptyList()
                            break
                        } catch (error: LtxClient.HttpException) {
                            if (error.status == 401 || error.status == 403) break
                            if (error.status == 429) {
                                if (rateLimitRetries >= 6) break
                                rateLimitRetries += 1
                                val retryAfter = runCatching {
                                    JSONObject(error.messageText.substringAfter("："))
                                        .optInt("retry_after", 0).takeIf { it > 0 }
                                }.getOrNull()
                                limiter.noteRateLimit(retryAfter)
                                continue
                            }
                            if (transportRetries >= 3) break
                            transportRetries += 1
                            runCatching { Thread.sleep((600L shl (transportRetries - 1)).coerceAtMost(5000L)) }
                        } catch (_: InterruptedException) {
                            Thread.currentThread().interrupt()
                            break
                        } catch (_: Exception) {
                            if (transportRetries >= 3) break
                            transportRetries += 1
                            runCatching { Thread.sleep((600L shl (transportRetries - 1)).coerceAtMost(5000L)) }
                        }
                    }
                    if (batchItems.isEmpty()) {
                        failedBatches.incrementAndGet()
                        failedCodes.addAndGet(batch.size)
                    } else {
                        fetched.addAll(batchItems)
                        val returnedCodes = batchItems.mapNotNull { it.optString("code").takeIf { c -> c.isNotBlank() } }
                            .map { it.uppercase() }.toSet()
                        val missing = batch.count { it !in returnedCodes }
                        if (missing > 0) failedCodes.addAndGet(missing)
                    }
                    onProgress(processed.addAndGet(batch.size), total)
                }
            }
        }
        pool.shutdown()
        if (!pool.awaitTermination(20, TimeUnit.MINUTES)) {
            pool.shutdownNow()
        }
        return Outcome(
            queriedCodes = total,
            fetchedItems = fetched.toList(),
            failedCodes = failedCodes.get(),
            batchCount = batches.size,
            failedBatches = failedBatches.get(),
        )
    }

    /** 24 个 worker 共享的全局节流 + 冷却窗口。 */
    class SharedRateLimiter(private val initialIntervalMs: Long) {
        private val lock = Any()
        private var minIntervalMs: Long = initialIntervalMs
        private var nextSlotMs: Long = 0L
        private var cooldownUntilMs: Long = 0L

        fun acquire() {
            while (!Thread.currentThread().isInterrupted) {
                var waitMs = 0L
                synchronized(lock) {
                    val now = System.currentTimeMillis()
                    if (now < cooldownUntilMs) {
                        waitMs = minOf(cooldownUntilMs - now, 70_000L)
                    } else {
                        val slot = maxOf(now, nextSlotMs)
                        nextSlotMs = slot + minIntervalMs
                        waitMs = slot - now
                    }
                }
                if (waitMs <= 0L) return
                try {
                    Thread.sleep(waitMs)
                } catch (_: InterruptedException) {
                    Thread.currentThread().interrupt()
                    return
                }
            }
        }

        fun noteRateLimit(retryAfterSeconds: Int?) {
            synchronized(lock) {
                val seconds = (retryAfterSeconds ?: 60).coerceIn(2, 90)
                val until = System.currentTimeMillis() + seconds * 1000L
                if (until > cooldownUntilMs) cooldownUntilMs = until
                minIntervalMs = minOf(2_000L, maxOf(initialIntervalMs, minIntervalMs * 3 / 2))
                nextSlotMs = maxOf(nextSlotMs, cooldownUntilMs)
            }
        }
    }

    companion object {
        const val MAX_CONCURRENT_WORKERS = 24
        const val BATCH_SIZE = 50
    }
}
