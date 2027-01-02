package com.hzs.mo.data.box

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.InetAddress
import java.net.ServerSocket
import java.net.URL
import java.net.URLEncoder
import java.util.Collections
import kotlin.concurrent.thread

/**
 * 第六十四轮：BOX/Hub 回环 HLS 网关单测。
 * 覆盖主/子播放列表递归改写（含无扩展名、octet-stream 内容嗅探）、KEY/MAP/MEDIA URI、
 * Content-Steering/DATERANGE 清理、Referer/Cookie 注入、Range/206 透传和带查询路由不串线。
 */
class BoxLoopbackGatewayTest {
    private data class SeenRequest(val path: String, val headers: Map<String, String>)

    private class Upstream {
        val server = ServerSocket(0, 32, InetAddress.getByName("127.0.0.1"))
        val seen: MutableList<SeenRequest> = Collections.synchronizedList(ArrayList())
        val port: Int get() = server.localPort
        private val worker = thread(isDaemon = true) {
            while (!server.isClosed) {
                val client = runCatching { server.accept() }.getOrNull() ?: break
                thread(isDaemon = true) { client.use { socket -> handle(socket) } }
            }
        }

        private fun handle(socket: java.net.Socket) {
            val input = BufferedInputStream(socket.getInputStream())
            val requestLine = readLine(input) ?: return
            val parts = requestLine.split(' ')
            val method = parts.getOrNull(0).orEmpty()
            val path = parts.getOrNull(1).orEmpty()
            val headers = LinkedHashMap<String, String>()
            while (true) {
                val line = readLine(input) ?: break
                if (line.isEmpty()) break
                val colon = line.indexOf(':')
                if (colon > 0) headers[line.substring(0, colon).trim().lowercase()] = line.substring(colon + 1).trim()
            }
            seen.add(SeenRequest(path, headers))
            val output = socket.getOutputStream()
            fun send(status: String, contentType: String, body: ByteArray, extra: Map<String, String> = emptyMap(), omitBody: Boolean = false) {
                val head = buildString {
                    append("HTTP/1.1 ").append(status).append("\r\n")
                    append("Content-Type: ").append(contentType).append("\r\n")
                    append("Content-Length: ").append(body.size).append("\r\n")
                    for ((k, v) in extra) append(k).append(": ").append(v).append("\r\n")
                    append("Connection: close\r\n\r\n")
                }
                output.write(head.toByteArray(Charsets.ISO_8859_1))
                if (!omitBody) output.write(body)
                output.flush()
            }
            when (path) {
                "/master.m3u8" -> send(
                    "200 OK",
                    "application/vnd.apple.mpegurl",
                    """
                    #EXTM3U
                    #EXT-X-CONTENT-STEERING:SERVER-URI="https://cdn.example/steer"
                    #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",URI="audio/index.m3u8"
                    #EXT-X-STREAM-INF:BANDWIDTH=1280000,AUDIO="a"
                    video/index
                    """.trimIndent().toByteArray(),
                )
                "/audio/index.m3u8" -> send(
                    "200 OK",
                    "application/vnd.apple.mpegurl",
                    "#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI=\"audio.key\"\n#EXTINF:2.0,\nstream/seg.ts\n".toByteArray(),
                )
                "/video/index" -> send(
                    "200 OK",
                    "application/octet-stream",
                    """
                    #EXTM3U
                    #EXT-X-KEY:METHOD=AES-128,URI="stream/key.bin"
                    #EXT-X-MAP:URI="stream/init.mp4"
                    #EXT-X-DATERANGE:ID="ad",START-DATE="2026-01-01T00:00:00Z",URI="https://ads.example/ad"
                    #EXTINF:4.0,
                    stream/seg.ts
                    """.trimIndent().toByteArray(),
                )
                "/video/stream/seg.ts", "/video/stream/init.mp4", "/audio/stream/seg.ts" -> {
                    val full = "0123456789ABCDEF".toByteArray()
                    val range = headers["range"]
                    if (range != null && range.startsWith("bytes=") && path == "/video/stream/seg.ts") {
                        val end = range.removePrefix("bytes=").substringAfter('-').toIntOrNull() ?: 3
                        val part = full.copyOfRange(0, (end + 1).coerceAtMost(full.size))
                        send("206 Partial Content", "video/mp2t", part, mapOf("Content-Range" to "bytes 0-${part.size - 1}/${full.size}", "Accept-Ranges" to "bytes"), method == "HEAD")
                    } else {
                        send("200 OK", "application/octet-stream", full, mapOf("Accept-Ranges" to "bytes"), method == "HEAD")
                    }
                }
                "/video/stream/key.bin", "/audio/audio.key" -> send("200 OK", "application/octet-stream", byteArrayOf(1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16))
                else -> send("404 Not Found", "text/plain", "missing".toByteArray())
            }
        }

        private fun readLine(input: BufferedInputStream): String? {
            val out = ByteArrayOutputStream()
            while (true) {
                val b = input.read()
                if (b < 0) return if (out.size() == 0) null else out.toString("ISO-8859-1")
                if (b == '\n'.code) break
                if (b != '\r'.code) out.write(b)
            }
            return out.toString("ISO-8859-1")
        }

        fun close() {
            runCatching { server.close() }
            worker.interrupt()
        }
    }

    private fun get(url: String, headers: Map<String, String> = emptyMap()): Triple<Int, Map<String, String>, ByteArray> {
        val connection = URL(url).openConnection() as HttpURLConnection
        connection.connectTimeout = 5000
        connection.readTimeout = 5000
        connection.instanceFollowRedirects = false
        for ((k, v) in headers) connection.setRequestProperty(k, v)
        val status = connection.responseCode
        val response = HashMap<String, String>()
        for ((k, v) in connection.headerFields) if (k != null && v.isNotEmpty()) response[k.lowercase()] = v.first()
        val stream = if (status in 200..299) connection.inputStream else connection.errorStream
        val body = stream?.use { it.readBytes() } ?: ByteArray(0)
        connection.disconnect()
        return Triple(status, response, body)
    }

    @Test
    fun rewritesNestedHlsAndForwardsHeadersAndRange() {
        val upstream = Upstream()
        try {
            val gateway = BoxLoopbackGateway.register(
                url = "http://127.0.0.1:${upstream.port}/master.m3u8",
                manifest = "",
                baseUrl = "",
                headers = mapOf("Referer" to "https://ref.example/watch", "Cookie" to "sid=abc"),
            )
            assertTrue(gateway.startsWith("http://127.0.0.1:"))
            val (status, _, masterBytes) = get(gateway)
            assertEquals(200, status)
            val master = masterBytes.toString(Charsets.UTF_8)
            assertFalse("Content-Steering 必须剔除", master.contains("CONTENT-STEERING"))
            assertTrue("MEDIA URI 必须重写", master.contains("URI=\"http://127.0.0.1:"))
            assertTrue("变体列表必须重写", master.contains("/seg?u=") || master.contains("/res?u="))
            val variantUrl = master.lineSequence().first { it.startsWith("http://127.0.0.1:") && it.contains("video") }
            assertNotNull(variantUrl)

            // 无扩展名 + octet-stream 变体列表：/res 内容嗅探后仍应递归改写为 m3u8。
            val (variantStatus, _, variantBytes) = get(variantUrl)
            assertEquals(200, variantStatus)
            val variant = variantBytes.toString(Charsets.UTF_8)
            assertTrue(variant.startsWith("#EXTM3U"))
            assertFalse("DATERANGE URI 必须移除", variant.contains("ad.example") || variant.contains("URI=\"https://ads.example"))
            assertTrue(variant.contains("#EXT-X-DATERANGE:ID=\"ad\""))
            assertTrue(variant.contains("URI=\"http://127.0.0.1:"))
            val rewrittenUris = Regex("http://127\\.0\\.0\\.1:\\d+/box/[^\"\\s]+").findAll(variant).map { it.value }.toList()
            assertTrue(rewrittenUris.size >= 3)
            val keyUrl = rewrittenUris.first { it.contains("key.bin") }
            val mapUrl = rewrittenUris.first { it.contains("init.mp4") }
            val segUrl = rewrittenUris.first { it.contains("stream%2Fseg.ts") || it.contains("stream/seg.ts") }

            val (keyStatus, _, keyBody) = get(keyUrl)
            assertEquals(200, keyStatus)
            assertEquals(16, keyBody.size)
            val keySeen = upstream.seen.last { it.path == "/video/stream/key.bin" }
            assertEquals("https://ref.example/watch", keySeen.headers["referer"])
            assertEquals("sid=abc", keySeen.headers["cookie"])

            val (mapStatus, _, mapBody) = get(mapUrl)
            assertEquals(200, mapStatus)
            assertEquals(16, mapBody.size)

            // 关键回归：/res?u=http%3A%2F%2F...%2Fstream%2Fseg.ts 不能被误判为 /stream 路由。
            val (segStatus, segHeaders, segBody) = get(segUrl, mapOf("Range" to "bytes=0-3"))
            assertEquals(206, segStatus)
            assertEquals("bytes 0-3/16", segHeaders["content-range"])
            assertEquals("0123", segBody.toString(Charsets.ISO_8859_1))
            val segSeen = upstream.seen.last { it.path == "/video/stream/seg.ts" }
            assertEquals("bytes=0-3", segSeen.headers["range"])
            assertEquals("https://ref.example/watch", segSeen.headers["referer"])
        } finally {
            upstream.close()
        }
    }

    @Test
    fun inlineManifestAndUnicodeQuerySurviveRewrite() {
        val upstream = Upstream()
        try {
            val tokenUrl = BoxLoopbackGateway.register(
                url = "",
                manifest = "#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI=\"k.bin\"\n#EXTINF:1,\nseg 1.ts?x=1&y=2\n",
                baseUrl = "http://127.0.0.1:${upstream.port}/path/index.m3u8",
                headers = emptyMap(),
            )
            assertTrue(tokenUrl.endsWith("/index.m3u8"))
            val (status, _, bodyBytes) = get(tokenUrl)
            assertEquals(200, status)
            val body = bodyBytes.toString(Charsets.UTF_8)
            assertTrue(body.contains("/box/"))
            val encodedSeg = URLEncoder.encode("http://127.0.0.1:${upstream.port}/path/seg%201.ts?x=1&y=2", "UTF-8")
            assertTrue("分片 URL 的 & 必须先编码再放进 u 查询参数", body.contains(encodedSeg))
            assertTrue("KEY URI 必须重写为本地回环地址", body.contains("URI=\"http://127.0.0.1:"))
        } finally {
            upstream.close()
        }
    }
}
