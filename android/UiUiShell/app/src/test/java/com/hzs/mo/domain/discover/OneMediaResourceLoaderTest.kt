package com.hzs.mo.domain.discover

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.BufferedReader
import java.io.InputStreamReader
import java.net.ServerSocket
import java.net.URL
import java.util.concurrent.CopyOnWriteArrayList
import kotlin.concurrent.thread

/** 第二十轮：ONE 回环媒体加载器 HLS 改写、Range 透传与请求头注入 JVM 单测。 */
class OneMediaResourceLoaderTest {
    @Test
    fun rewriteManifest_routesSegmentsKeysAndMapsThroughLoopback() {
        val loader = OneMediaResourceLoader()
        try {
            val manifest = """
                #EXTM3U
                #EXT-X-VERSION:7
                #EXT-X-KEY:METHOD=AES-128,URI="key.bin",IV=0x01
                #EXT-X-MAP:URI="/init.mp4"
                #EXTINF:6.0,
                seg-1.ts
                #EXTINF:6.0,
                https://cdn.example.com/hls/seg-2.ts
                #EXT-X-STREAM-INF:BANDWIDTH=800000
                low/index.m3u8
            """.trimIndent()
            val out = loader.rewriteManifest(manifest, "https://cdn.example.com/hls/master.m3u8")
            assertTrue(out.contains("http://127.0.0.1:${loader.port}/one?u="))
            assertFalse(out.contains("URI=\"key.bin\""))
            assertFalse(out.contains("\nseg-1.ts"))
            assertFalse(out.contains("\nhttps://cdn.example.com/hls/seg-2.ts"))
            val decoded = Regex("""[?&]u=([^"\s]+)""").findAll(out).map { match ->
                java.net.URLDecoder.decode(match.groupValues[1], "UTF-8")
            }.toList()
            assertTrue(decoded.contains("https://cdn.example.com/hls/seg-1.ts"))
            assertTrue(decoded.contains("https://cdn.example.com/hls/seg-2.ts"))
            assertTrue(decoded.contains("https://cdn.example.com/hls/key.bin"))
            assertTrue(decoded.contains("https://cdn.example.com/init.mp4"))
            assertTrue(decoded.contains("https://cdn.example.com/hls/low/index.m3u8"))
        } finally {
            loader.close()
        }
    }

    @Test
    fun proxy_injectsCustomUpstreamHeaders_andInheritsIntoManifestSegments() {
        val seen = CopyOnWriteArrayList<String>()
        val upstream = ServerSocket(0, 8, java.net.InetAddress.getByName("127.0.0.1"))
        val serverThread = thread(isDaemon = true) {
            repeat(2) {
                upstream.accept().use { socket ->
                    val reader = BufferedReader(InputStreamReader(socket.getInputStream()))
                    val local = CopyOnWriteArrayList<String>()
                    while (true) {
                        val line = reader.readLine() ?: break
                        if (line.isEmpty()) break
                        local.add(line)
                    }
                    seen.addAll(local)
                    val isManifest = local.firstOrNull()?.contains("index.m3u8") == true
                    val payload = if (isManifest) "#EXTM3U\n#EXTINF:4.0,\nseg-1.ts\n" else "DATA"
                    val head = "HTTP/1.1 200 OK\r\nContent-Type: ${if (isManifest) "application/vnd.apple.mpegurl" else "video/mp2t"}\r\n" +
                        "Content-Length: ${payload.toByteArray().size}\r\nConnection: close\r\n\r\n"
                    socket.getOutputStream().write(head.toByteArray())
                    socket.getOutputStream().write(payload.toByteArray())
                    socket.getOutputStream().flush()
                }
            }
        }
        val loader = OneMediaResourceLoader()
        try {
            val base = "http://127.0.0.1:${upstream.localPort}"
            val headers = mapOf("Cookie" to "UID=1; SEID=3", "Referer" to "https://115.com/")
            val manifestUrl = loader.proxyUrl("$base/index.m3u8", headers)
            assertTrue(manifestUrl.contains("&h=h"))
            val text = URL(manifestUrl).openStream().use { it.readBytes().toString(Charsets.UTF_8) }
            assertTrue(text.contains("h="))
            val rewritten = Regex("""(http://127\.0\.0\.1:\d+/one\?[^\s]+)""").find(text)?.groupValues?.get(1)
            assertTrue(rewritten != null && rewritten.contains("seg-1.ts"))
            val seg = URL(rewritten).openStream().use { it.readBytes().toString(Charsets.UTF_8) }
            assertEquals("DATA", seg)
            assertTrue(seen.any { it == "Cookie: UID=1; SEID=3" })
            assertTrue(seen.any { it == "Referer: https://115.com/" })
            assertTrue(seen.filter { it.startsWith("Cookie: ") }.size == 2)
            serverThread.join(2000)
        } finally {
            loader.close()
            runCatching { upstream.close() }
        }
    }

    @Test
    fun proxy_passesRange_andInjectsRefererAndUserAgent() {
        val seen = CopyOnWriteArrayList<String>()
        val upstream = ServerSocket(0, 8, java.net.InetAddress.getByName("127.0.0.1"))
        val body = ByteArray(1000) { it.toByte() }
        val serverThread = thread(isDaemon = true) {
            upstream.accept().use { socket ->
                val reader = BufferedReader(InputStreamReader(socket.getInputStream()))
                while (true) {
                    val line = reader.readLine() ?: break
                    if (line.isEmpty()) break
                    seen.add(line)
                }
                val range = seen.firstOrNull { it.lowercase().startsWith("range:") }
                val start = range?.substringAfter("bytes=")?.substringBefore('-')?.toIntOrNull() ?: 0
                val slice = body.copyOfRange(start, minOf(body.size, start + 100))
                val head = "HTTP/1.1 206 Partial Content\r\nContent-Type: video/mp4\r\n" +
                    "Content-Length: ${slice.size}\r\nContent-Range: bytes $start-${start + slice.size - 1}/${body.size}\r\n" +
                    "Accept-Ranges: bytes\r\nConnection: close\r\n\r\n"
                socket.getOutputStream().write(head.toByteArray())
                socket.getOutputStream().write(slice)
                socket.getOutputStream().flush()
            }
        }
        val loader = OneMediaResourceLoader()
        try {
            val target = "http://127.0.0.1:${upstream.localPort}/video.mp4"
            val connection = URL(loader.proxyUrl(target)).openConnection() as java.net.HttpURLConnection
            connection.setRequestProperty("Range", "bytes=100-199")
            assertEquals(206, connection.responseCode)
            val data = connection.inputStream.use { it.readBytes() }
            assertEquals(100, data.size)
            assertEquals(100.toByte(), data[0])
            assertEquals(199.toByte(), data[99])
            assertEquals("bytes 100-199/1000", connection.getHeaderField("Content-Range"))
            assertTrue(seen.any { it.startsWith("User-Agent: ") && it.contains("Chrome/131") })
            assertFalse(seen.any { it.lowercase().startsWith("referer:") })
            serverThread.join(2000)
        } finally {
            loader.close()
            runCatching { upstream.close() }
        }
    }
}
