package com.hzs.mo.data

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

class AtomicCacheWriterTest {

    @Test
    fun simultaneousWritersOwnDifferentTemporaryFiles() {
        val dir = Files.createTempDirectory("mom-r82-atomic-unique").toFile()
        val target = File(dir, "cover.img")
        val opened = CountDownLatch(2)
        val release = CountDownLatch(1)
        val executor = Executors.newFixedThreadPool(2)
        try {
            val futures = listOf("first-complete-payload", "second-complete-payload").map { text ->
                executor.submit {
                    AtomicCacheWriter.write(target) { output ->
                        output.write(text.substring(0, 5).toByteArray())
                        opened.countDown()
                        check(opened.await(5, TimeUnit.SECONDS))
                        check(release.await(5, TimeUnit.SECONDS))
                        output.write(text.substring(5).toByteArray())
                    }
                }
            }
            assertTrue(opened.await(5, TimeUnit.SECONDS))
            val temps = dir.listFiles().orEmpty().filter { it.name.endsWith(".tmp") }
            assertEquals("并发写入必须各拿一个临时文件", 2, temps.size)
            release.countDown()
            futures.forEach { it.get(5, TimeUnit.SECONDS) }
            assertTrue(target.readText() in setOf("first-complete-payload", "second-complete-payload"))
            assertTrue(dir.listFiles().orEmpty().none { it.name.endsWith(".tmp") })
        } finally {
            release.countDown()
            executor.shutdownNow()
            dir.deleteRecursively()
        }
    }

    @Test
    fun readersOnlyObserveCompleteRevisions() {
        val dir = Files.createTempDirectory("mom-r82-atomic-read").toFile()
        val target = File(dir, "snapshot.json")
        val revisions = listOf(
            ByteArray(256 * 1024) { 'A'.code.toByte() },
            ByteArray(384 * 1024) { 'B'.code.toByte() },
            ByteArray(512 * 1024) { 'C'.code.toByte() },
        )
        AtomicCacheWriter.writeBytes(target, revisions[0])
        val executor = Executors.newFixedThreadPool(3)
        try {
            val futures = revisions.map { bytes ->
                executor.submit {
                    repeat(20) { AtomicCacheWriter.writeBytes(target, bytes) }
                }
            }
            var reads = 0
            while (futures.any { !it.isDone }) {
                val observed = target.readBytes()
                assertTrue(
                    "读取者看到了半写入或混合内容，长度=${observed.size}",
                    revisions.any { it.contentEquals(observed) },
                )
                reads++
            }
            futures.forEach { it.get(5, TimeUnit.SECONDS) }
            assertTrue("压力窗口过短，未形成有效读取观察", reads > 0)
            assertTrue(revisions.any { it.contentEquals(target.readBytes()) })
        } finally {
            executor.shutdownNow()
            dir.deleteRecursively()
        }
    }

    @Test
    fun failedWritePreservesPreviousFileAndCleansTemporaryFile() {
        val dir = Files.createTempDirectory("mom-r82-atomic-failure").toFile()
        val target = File(dir, "index.json")
        val previous = "previous-valid-json"
        AtomicCacheWriter.writeText(target, previous)
        assertThrows(IOException::class.java) {
            AtomicCacheWriter.write(target) { output ->
                output.write("partial-new-value".toByteArray())
                throw IOException("fixture write failure")
            }
        }
        assertArrayEquals(previous.toByteArray(), target.readBytes())
        assertEquals(listOf(target.name), dir.listFiles().orEmpty().map { it.name })
        dir.deleteRecursively()
    }
}
