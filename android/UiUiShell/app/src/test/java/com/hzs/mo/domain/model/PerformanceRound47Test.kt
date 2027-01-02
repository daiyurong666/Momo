package com.hzs.mo.domain.model

import com.hzs.mo.data.AsyncLogQueue
import java.util.Collections
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 第四十七轮 P2-8 回归夹具：诊断日志有界异步队列。
 *  - 调用线程只入队，不执行文件写入；
 *  - 队列有界，满时直接丢弃并计数，不阻塞主线程；
 *  - flush 屏障等待此前入队日志按顺序交给写线程批量落盘。
 */
class PerformanceRound47Test {
    @Test
    fun boundedQueueOffloadsWritesAndFlushesInOrder() {
        val written = Collections.synchronizedList(mutableListOf<String>())
        val batches = Collections.synchronizedList(mutableListOf<Int>())
        val queue = AsyncLogQueue(capacity = 16) { lines ->
            batches.add(lines.size)
            written.addAll(lines)
        }
        assertTrue(queue.enqueue("line-1\n"))
        assertTrue(queue.enqueue("line-2\n"))
        assertTrue(queue.enqueue("line-3\n"))
        assertTrue(queue.flush(2_000L))
        assertEquals(listOf("line-1\n", "line-2\n", "line-3\n"), written.toList())
        assertEquals(0, queue.droppedCount())
        // 写线程按批写入且批次上限 64，三行总量完整且顺序不变。
        assertTrue(batches.all { it in 1..64 })
        assertEquals(3, batches.sum())
    }

    @Test
    fun fullQueueDropsWithoutBlockingProducer() {
        val writerEntered = CountDownLatch(1)
        val releaseWriter = CountDownLatch(1)
        val written = Collections.synchronizedList(mutableListOf<String>())
        val queue = AsyncLogQueue(capacity = 2) { lines ->
            writerEntered.countDown()
            releaseWriter.await(2, TimeUnit.SECONDS)
            written.addAll(lines)
        }
        assertTrue(queue.enqueue("first\n"))
        assertTrue(writerEntered.await(2, TimeUnit.SECONDS))
        val startedAt = System.nanoTime()
        val accepted = (1..10).count { queue.enqueue("extra-$it\n") }
        val elapsedMs = (System.nanoTime() - startedAt) / 1_000_000L
        assertTrue("入队不应阻塞调用线程，耗时 ${elapsedMs}ms", elapsedMs < 500L)
        assertEquals(2, accepted)
        assertEquals(8, queue.droppedCount())
        releaseWriter.countDown()
        assertTrue(queue.flush(2_000L))
        assertEquals(3, written.size)
        assertEquals("first\n", written.first())
        assertFalse(written.contains("extra-3\n"))
    }
}