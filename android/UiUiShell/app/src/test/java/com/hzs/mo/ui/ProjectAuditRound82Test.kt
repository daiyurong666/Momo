package com.hzs.mo.ui

import android.content.ContextWrapper
import com.hzs.mo.data.discover.CoverCache
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.nio.file.Files
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

/** 第八十二轮：全项目架构审查发现的跨模块状态、生命周期与文件提交回归。 */
class ProjectAuditRound82Test {

    private fun projectRoot(): File {
        for (candidate in listOf("../..", "..", ".")) {
            val dir = File(candidate)
            if (File(dir, "UiUiShell").exists()) return dir
        }
        return File(".")
    }

    private fun projectFile(relative: String): File = File(projectRoot(), relative)

    @Test
    fun concurrentCoverPrefetchDoesNotShareTemporaryFile() = runBlocking {
        val entered = CountDownLatch(2)
        val requestIndex = AtomicInteger(0)
        val executor = Executors.newCachedThreadPool()
        val server = ServerSocket(0, 8, InetAddress.getLoopbackAddress())
        val cacheDir = Files.createTempDirectory("mom-r82-cover").toFile()
        val serve: (Socket, Int) -> Unit = { socket, index ->
            socket.use {
                val reader = it.getInputStream().bufferedReader(Charsets.ISO_8859_1)
                while (true) {
                    val line = reader.readLine() ?: break
                    if (line.isEmpty()) break
                }
                entered.countDown()
                entered.await(5, TimeUnit.SECONDS)
                val marker = if (index == 1) 'A'.code.toByte() else 'B'.code.toByte()
                val payload = ByteArray(512 * 1024) { marker }
                byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A).copyInto(payload)
                val output = it.getOutputStream()
                output.write(
                    "HTTP/1.1 200 OK\r\nContent-Length: ${payload.size}\r\nConnection: close\r\n\r\n"
                        .toByteArray(Charsets.US_ASCII),
                )
                var offset = 0
                while (offset < payload.size) {
                    val count = minOf(4096, payload.size - offset)
                    output.write(payload, offset, count)
                    output.flush()
                    offset += count
                    Thread.sleep(1)
                }
            }
        }
        executor.execute {
            repeat(2) {
                val socket = server.accept()
                val index = requestIndex.incrementAndGet()
                executor.execute { serve(socket, index) }
            }
        }
        try {
            val url = "http://127.0.0.1:${server.localPort}/cover-${System.nanoTime()}"
            val context = object : ContextWrapper(null) {
                override fun getCacheDir(): File = cacheDir
            }
            val cache = CoverCache(context)
            val target = File(cache.expectedPath(url))
            target.delete()
            val callbacks = AtomicInteger(0)
            val results = withTimeout(25_000) {
                listOf(
                    async(Dispatchers.Default) {
                        cache.prefetch(listOf(url), limit = 1, concurrency = 1, onFile = { callbacks.incrementAndGet() })
                    },
                    async(Dispatchers.Default) {
                        cache.prefetch(listOf(url), limit = 1, concurrency = 1, onFile = { callbacks.incrementAndGet() })
                    },
                ).awaitAll()
            }
            assertEquals("并发的两个调用都已发起下载，不能因共享临时文件而吞掉其中一个", listOf(1, 1), results)
            assertEquals(2, callbacks.get())
            val bytes = target.readBytes()
            assertEquals(512 * 1024, bytes.size)
            assertTrue(
                "最终文件必须来自一次完整提交，不能混合两个响应",
                bytes.copyOfRange(8, bytes.size).all { it == 'A'.code.toByte() } ||
                    bytes.copyOfRange(8, bytes.size).all { it == 'B'.code.toByte() },
            )
        } finally {
            server.close()
            executor.shutdownNow()
            cacheDir.deleteRecursively()
        }
    }

    @Test
    fun javHomeRefreshSuccessAndFailureBothClearRefreshing() {
        val source = projectFile("UiUiShell/app/src/main/java/com/hzs/mo/ui/discover/DiscoverViewModel.kt").readText()
        val start = source.indexOf("private fun loadJavHome")
        val end = source.indexOf("fun onJavShuffle", start)
        assertTrue("找不到 JAV 首页加载实现", start >= 0 && end > start)
        val block = source.substring(start, end)
        val success = block.indexOf("result.onSuccess")
        val failure = block.indexOf(".onFailure", success)
        assertTrue("找不到 JAV 首页成功/失败分支", success >= 0 && failure > success)
        assertTrue("成功分支必须结束 refreshing", block.substring(success, failure).contains("refreshing = false"))
        assertTrue("失败分支必须结束 refreshing", block.substring(failure).contains("refreshing = false"))
    }

    @Test
    fun onClearedDetachesOneArchiveListener() {
        val source = projectFile("UiUiShell/app/src/main/java/com/hzs/mo/ui/discover/DiscoverViewModel.kt").readText()
        val start = source.indexOf("override fun onCleared()")
        val end = source.indexOf("private data class FeedOutcome", start)
        assertTrue("找不到 DiscoverViewModel.onCleared", start >= 0 && end > start)
        assertTrue(
            "单例 OneSource 不得长期持有已销毁 ViewModel",
            source.substring(start, end).contains("repository.setOneArchiveUpdatedListener(null)"),
        )
    }

    @Test
    fun nonResumableSnapshotsUseOneAtomicCommitPath() {
        val relativePaths = listOf(
            "app/src/main/java/com/hzs/mo/data/AtomicCacheWriter.kt",
            "app/src/main/java/com/hzs/mo/data/SubscriptionStore.kt",
            "app/src/main/java/com/hzs/mo/data/FlashRepositoryImpl.kt",
            "app/src/main/java/com/hzs/mo/data/FlashSearchRepositoryImpl.kt",
            "app/src/main/java/com/hzs/mo/data/box/BoxCollectionInstaller.kt",
            "app/src/main/java/com/hzs/mo/data/box/BoxMediaSupport.kt",
            "app/src/main/java/com/hzs/mo/data/discover/CoverCache.kt",
            "app/src/main/java/com/hzs/mo/data/discover/DiscoverDetailCache.kt",
            "app/src/main/java/com/hzs/mo/data/discover/DiscoverFeedCache.kt",
            "app/src/main/java/com/hzs/mo/data/discover/LtxSource.kt",
            "app/src/main/java/com/hzs/mo/data/discover/LtxExportManager.kt",
        )
        for (relative in relativePaths) {
            val file = projectFile("UiUiShell/$relative")
            assertTrue("缺少 $relative", file.isFile)
            val text = file.readText()
            if (!relative.endsWith("AtomicCacheWriter.kt")) {
                assertTrue("$relative 未接统一原子提交", text.contains("AtomicCacheWriter."))
                assertTrue("$relative 仍使用固定临时文件名", !text.contains("target.name + \".tmp\"") &&
                    !text.contains("index.json.tmp") && !text.contains("catalog.json.tmp") &&
                    !text.contains("\"\$index.js.tmp\"") && !text.contains("\"\$name.tmp\""))
            }
        }
    }

    @Test
    fun nativeHostBuildHasDeterministicGeometryAndPortableTypes() {
        val sourceFile = projectFile("UiUi/External/IPR/Source/Core/Rendering/LayerGeometry.cpp")
        val mirrorFile = projectFile("UiUiShell/uiui-overlay/External/IPR/Source/Core/Rendering/LayerGeometry.cpp")
        assertTrue("缺少 LayerGeometry 源文件或覆盖镜像", sourceFile.isFile && mirrorFile.isFile)
        val source = sourceFile.readText()
        assertEquals("UiUi 与覆盖镜像必须逐字节一致", source, mirrorFile.readText())
        val start = source.indexOf("Rect rectForBounds(ProjectionBounds bounds)")
        val end = source.indexOf("ProjectionBounds boundsForRect", start)
        assertTrue("找不到 rectForBounds", start >= 0 && end > start)
        val block = source.substring(start, end)
        assertTrue("非法枚举不得跌出非 void 函数", block.contains("corrupted or foreign enum"))
        assertTrue("防御返回必须保持空边界语义", block.substringAfterLast("return nullRect").contains("}"))
        assertTrue(block.indexOf("return nullRect", block.indexOf("case ProjectionBoundsKind::Finite")) > 0)

        val colorsFile = projectFile("UiUi/Source/Colors/Internal/SystemColors.cpp")
        val colorsMirror = projectFile("UiUiShell/uiui-overlay/Source/Colors/Internal/SystemColors.cpp")
        assertTrue("缺少 SystemColors 源文件或覆盖镜像", colorsFile.isFile && colorsMirror.isFile)
        val colors = colorsFile.readText()
        assertEquals("SystemColors 与覆盖镜像必须逐字节一致", colors, colorsMirror.readText())
        assertTrue("std::size_t 必须显式包含标准头", colors.contains("#include <cstddef>"))
        assertTrue("数组下标必须使用 std::size_t", colors.contains("static_cast<std::size_t>(color)"))
        assertTrue("不得依赖非标准的全局 size_t 注入", !colors.contains("static_cast<size_t>(color)"))
    }

    @Test
    fun round82DocsAndGateRegistered() {
        for (relative in listOf(
            "docs/ROUND82_PROJECT_AUDIT.md",
            "docs/GATES.md",
            "docs/BUILD_REPORT.md",
            "AGENTS.md",
        )) {
            val file = projectFile("UiUiShell/$relative")
            assertTrue("缺少 $relative", file.isFile)
            assertTrue("$relative 未登记 BH98", file.readText().contains("BH98"))
        }
        val gates = projectFile("UiUiShell/tools/gates/run_gates.py").readText()
        assertTrue(gates.contains("def gate_round82"))
        assertTrue(gates.contains("(\"BH98\", \"round82_project_audit\", gate_round82)"))
        assertTrue(gates.contains("\"com.hzs.mo.ui.ProjectAuditRound82Test\": 6"))
        assertTrue(gates.contains("\"com.hzs.mo.data.AtomicCacheWriterTest\": 3"))
    }
}
