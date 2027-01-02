package com.hzs.mo.data

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.BufferedReader
import java.io.Closeable
import java.io.File
import java.io.InputStreamReader
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.security.MessageDigest
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger

/**
 * 第六十轮：更新安装包多路并发 Range 下载单测（本地纯 JDK ServerSocket HTTP 夹具，不依赖外网/安卓 SDK）。
 *
 * 覆盖：
 *  1. 302 重定向后仍保留 Range 头（HttpURLConnection 自动跳转会丢 Range，因此客户端手动跟跳）；
 *  2. Range 探测 206 → 8 路并发分片 → 合并文件 SHA-256/大小校验通过、进度最终 100%；
 *  3. 单分片首次返回 500 会自动重试并成功（进度不重复计数）；
 *  4. 不支持 Range 返回 200 的镜像自动回退单流下载，同样完成大小与 SHA-256 校验；
 *  5. SHA-256 不匹配的候选被丢弃并自动切到下一个候选。
 */
class UpdateClientMultiRangeTest {

    @Test
    fun downloadsWithEightConcurrentRangesAfterRedirectAndRetriesOnePart() {
        val payload = ByteArray(1_000_123) { index -> ((index * 31 + 7) % 251).toByte() }
        val expectedSha = sha256(payload)
        val sawRangeAtTarget = ConcurrentLinkedQueue<String>()
        val failedOnce = AtomicInteger(0)
        val server = MiniHttpServer { request ->
            when (request.path) {
                "/redirect.apk" -> HttpResponse(302, mapOf("Location" to "/range.apk"))
                "/range.apk" -> {
                    val range = request.headers["range"]
                        ?: return@MiniHttpServer HttpResponse(200, emptyMap(), payload)
                    sawRangeAtTarget += range
                    if (range == "bytes=0-0") {
                        return@MiniHttpServer HttpResponse(
                            206,
                            mapOf("Content-Range" to "bytes 0-0/${payload.size}"),
                            payload.copyOfRange(0, 1),
                        )
                    }
                    // 让第二个分片第一次失败一次，验证单分片重试与进度回滚。
                    if (range.startsWith("bytes=125016-") && failedOnce.compareAndSet(0, 1)) {
                        return@MiniHttpServer HttpResponse(500, emptyMap())
                    }
                    val match = Regex("""bytes=(\d+)-(\d+)""").matchEntire(range)
                        ?: return@MiniHttpServer HttpResponse(400, emptyMap())
                    val start = match.groupValues[1].toInt()
                    val end = match.groupValues[2].toInt()
                    HttpResponse(
                        206,
                        mapOf("Content-Range" to "bytes $start-$end/${payload.size}"),
                        payload.copyOfRange(start, end + 1),
                    )
                }
                else -> HttpResponse(404, emptyMap())
            }
        }
        val target = File.createTempFile("mom-update-multirange-", ".apk").also { it.delete() }
        val progress = mutableListOf<Triple<Long, Long, Int>>()
        try {
            val url = "http://127.0.0.1:${server.port}/redirect.apk"
            val result = UpdateClient.downloadApkFromCandidates(
                currentVersion = "0.4.4",
                candidates = listOf(url),
                expectedSha256 = expectedSha,
                expectedSizeBytes = payload.size.toLong(),
                targetFile = target,
                onProgress = { done, total, percent ->
                    synchronized(progress) { progress += Triple(done, total, percent) }
                },
            )
            assertTrue(target.exists())
            assertArrayEquals(payload, target.readBytes())
            assertEquals(expectedSha, result.sha256)
            assertEquals(payload.size.toLong(), result.sizeBytes)
            assertEquals(payload.size.toLong(), target.length())
            assertTrue("应完成 100% 进度回调", progress.isNotEmpty() && progress.last().third == 100)
            assertTrue("进度总长度应等于安装包大小", progress.all { it.second == payload.size.toLong() })
            assertTrue("重试后不应出现负进度/超界进度", progress.all { it.first in 0L..payload.size.toLong() })
            val partRanges = sawRangeAtTarget.filter { it != "bytes=0-0" }.toSet()
            assertEquals("应发起 8 个不同分片的 Range 请求", 8, partRanges.size)
            assertTrue("首个分片应为 0 起点", partRanges.any { it.startsWith("bytes=0-") })
            assertTrue("重定向后 Range 头仍应保留", sawRangeAtTarget.contains("bytes=0-0"))
            assertEquals("第二个分片应恰好失败一次后重试成功", 1, failedOnce.get())
        } finally {
            target.delete()
            server.stop()
        }
    }

    @Test
    fun fallsBackToSingleStreamWhenMirrorIgnoresRange() {
        val payload = ByteArray(321_123) { index -> ((index * 17 + 3) % 239).toByte() }
        val expectedSha = sha256(payload)
        val requests = AtomicInteger(0)
        val server = MiniHttpServer { request ->
            if (request.path != "/full.apk") return@MiniHttpServer HttpResponse(404, emptyMap())
            requests.incrementAndGet()
            // 模拟不支持 Range 的镜像：无论是否带 Range 都返回完整 200。
            HttpResponse(200, emptyMap(), payload)
        }
        val target = File.createTempFile("mom-update-singlestream-", ".apk").also { it.delete() }
        val progress = mutableListOf<Triple<Long, Long, Int>>()
        try {
            val url = "http://127.0.0.1:${server.port}/full.apk"
            val result = UpdateClient.downloadApkFromCandidates(
                currentVersion = "0.4.4",
                candidates = listOf(url),
                expectedSha256 = expectedSha,
                expectedSizeBytes = payload.size.toLong(),
                targetFile = target,
                onProgress = { done, total, percent ->
                    synchronized(progress) { progress += Triple(done, total, percent) }
                },
            )
            assertArrayEquals(payload, target.readBytes())
            assertEquals(expectedSha, result.sha256)
            assertEquals(1, requests.get())
            assertTrue(progress.isNotEmpty() && progress.last().third == 100)
            assertFalse("单流回退不应残留 .part 文件", File(target.parentFile, target.name + ".part").exists())
        } finally {
            target.delete()
            server.stop()
        }
    }

    @Test
    fun rejectsBadShaAndFallsBackToNextCandidate() {
        val badPayload = ByteArray(64_000) { 1 }
        val goodPayload = ByteArray(80_123) { index -> ((index * 5 + 11) % 241).toByte() }
        val goodSha = sha256(goodPayload)
        val server = MiniHttpServer { request ->
            when (request.path) {
                "/bad.apk" -> HttpResponse(200, emptyMap(), badPayload)
                "/good.apk" -> {
                    val range = request.headers["range"]
                        ?: return@MiniHttpServer HttpResponse(200, emptyMap(), goodPayload)
                    val match = Regex("""bytes=(\d+)-(\d+)""").matchEntire(range)
                        ?: return@MiniHttpServer HttpResponse(400, emptyMap())
                    val start = match.groupValues[1].toInt()
                    val end = match.groupValues[2].toInt()
                    HttpResponse(
                        206,
                        mapOf("Content-Range" to "bytes $start-$end/${goodPayload.size}"),
                        goodPayload.copyOfRange(start, end + 1),
                    )
                }
                else -> HttpResponse(404, emptyMap())
            }
        }
        val target = File.createTempFile("mom-update-fallback-", ".apk").also { it.delete() }
        val logs = mutableListOf<String>()
        try {
            val base = "http://127.0.0.1:${server.port}"
            val result = UpdateClient.downloadApkFromCandidates(
                currentVersion = "0.4.4",
                candidates = listOf("$base/bad.apk", "$base/good.apk"),
                expectedSha256 = goodSha,
                expectedSizeBytes = goodPayload.size.toLong(),
                targetFile = target,
                log = { synchronized(logs) { logs += it } },
            )
            assertArrayEquals(goodPayload, target.readBytes())
            assertEquals(goodSha, result.sha256)
            assertTrue("校验失败镜像应记录并继续下一个候选", logs.any { it.contains("SHA-256") || it.contains("大小不一致") })
        } finally {
            target.delete()
            server.stop()
        }
    }

    private fun sha256(bytes: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(bytes)
        return digest.joinToString("") { "%02x".format(it.toInt() and 0xff) }
    }

    private data class HttpRequest(val method: String, val path: String, val headers: Map<String, String>)

    private data class HttpResponse(
        val status: Int,
        val headers: Map<String, String>,
        val body: ByteArray = ByteArray(0),
    )

    /** 纯 JDK ServerSocket 的单连接短响应 HTTP/1.1 夹具（Connection: close，无 keep-alive）。 */
    private class MiniHttpServer(
        private val handler: (HttpRequest) -> HttpResponse,
    ) : Closeable {
        private val socket = ServerSocket(0, 64, InetAddress.getByName("127.0.0.1"))
        private val pool = Executors.newCachedThreadPool { runnable ->
            Thread(runnable, "test-update-http").apply { isDaemon = true }
        }
        @Volatile private var running = true
        val port: Int get() = socket.localPort

        init {
            pool.execute {
                while (running) {
                    val client = try {
                        socket.accept()
                    } catch (_: Exception) {
                        break
                    }
                    pool.execute { serve(client) }
                }
            }
        }

        private fun serve(client: Socket) {
            client.use { connection ->
                connection.soTimeout = 5000
                val reader = BufferedReader(InputStreamReader(connection.getInputStream(), Charsets.ISO_8859_1))
                val requestLine = reader.readLine() ?: return
                val parts = requestLine.split(' ')
                if (parts.size < 2) return
                val headers = LinkedHashMap<String, String>()
                while (true) {
                    val line = reader.readLine() ?: break
                    if (line.isEmpty()) break
                    val colon = line.indexOf(':')
                    if (colon > 0) {
                        headers[line.substring(0, colon).trim().lowercase()] = line.substring(colon + 1).trim()
                    }
                }
                val response = handler(HttpRequest(parts[0], parts[1].substringBefore('?'), headers))
                val out = connection.getOutputStream()
                val reason = when (response.status) {
                    200 -> "OK"
                    206 -> "Partial Content"
                    302 -> "Found"
                    400 -> "Bad Request"
                    404 -> "Not Found"
                    500 -> "Internal Server Error"
                    else -> "Response"
                }
                val head = StringBuilder()
                head.append("HTTP/1.1 ${response.status} $reason\r\n")
                for ((key, value) in response.headers) head.append("$key: $value\r\n")
                head.append("Content-Length: ${response.body.size}\r\n")
                head.append("Connection: close\r\n\r\n")
                out.write(head.toString().toByteArray(Charsets.ISO_8859_1))
                if (response.body.isNotEmpty()) out.write(response.body)
                out.flush()
            }
        }

        override fun close() = stop()

        fun stop() {
            running = false
            runCatching { socket.close() }
            pool.shutdownNow()
        }
    }
}
