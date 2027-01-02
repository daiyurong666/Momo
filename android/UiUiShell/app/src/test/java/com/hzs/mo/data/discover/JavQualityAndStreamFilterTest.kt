package com.hzs.mo.data.discover

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.BufferedReader
import java.io.InputStreamReader
import java.net.InetSocketAddress
import java.net.ServerSocket

class JavStreamFilterTest {
    @Test
    fun previewAdvertisingAndNonHttpLinksMatchIosRules() {
        for (raw in listOf(
            "https://cdn.example/feature-preview.m3u8",
            "https://cdn.example/SAMPLE.mp4",
            "https://cdn.example/trailer.mp4",
            "https://cdn.example/vast.xml",
            "https://cdn.example/preroll_card.mp4",
            "magnet:?xt=urn:btih:test",
            "ed2k://file",
        )) {
            assertTrue(raw, JavStreamFilter.isAdOrPreview(raw, raw))
        }
        assertTrue(JavStreamFilter.isAdOrPreview("https://growcdnssedge.example/v.m3u8", "feature"))
        assertFalse(JavStreamFilter.isAdOrPreview("https://media.example/v.m3u8", "feature"))
        assertTrue(JavStreamFilter.isDirectMedia("https://media.example/v.m3u8?token=1"))
        assertTrue(JavStreamFilter.isDirectMedia("http://media.example/v.mp4"))
        assertFalse(JavStreamFilter.isDirectMedia("file:///tmp/v.mp4"))
        assertFalse(JavStreamFilter.isDirectMedia("https://media.example/v.png"))
    }
}

class JavQualityProbeTest {
    @Test
    fun labelsAndTextHintsDoNotInventUnknownValues() {
        assertEquals("4K", JavQualityProbe.label(3840, 2160))
        assertEquals("1080P", JavQualityProbe.label(1920, 1080))
        assertEquals("900P", JavQualityProbe.label(1600, 900))
        assertEquals("", JavQualityProbe.label(0, 0))
        assertEquals("4K", JavQualityProbe.inferredLabel("Ultra 2160p"))
        assertEquals("720P", JavQualityProbe.inferredLabel("HD 720P"))
        assertNull(JavQualityProbe.inferredLabel("自动"))
    }

    @Test
    fun h264SpsAndMp4TkhdProduceRealDimensions() {
        // x264 High 4.0 SPS，去除起始码和 NAL header 后应解析为 1920×1080。
        val sps1080 = byteArrayOf(
            0x64, 0x00, 0x28, 0xAC.toByte(), 0xD9.toByte(), 0x40, 0x78, 0x02,
            0x27, 0xE5.toByte(), 0xC0.toByte(), 0x44, 0x00, 0x00, 0x03, 0x00,
            0x04, 0x00, 0x00, 0x03, 0x00, 0xF1.toByte(), 0x83.toByte(), 0x19, 0x60,
        )
        assertEquals(JavQualityProbe.Dimensions(1920, 1080), JavQualityProbe.h264SPSDimensions(sps1080))

        val tkhd = ByteArray(128)
        byteArrayOf(0x74, 0x6B, 0x68, 0x64).copyInto(tkhd, 0)
        writeFixed1616(tkhd, 80, 1920)
        writeFixed1616(tkhd, 84, 1080)
        assertEquals(JavQualityProbe.Dimensions(1920, 1080), JavQualityProbe.resolutionFromMedia(tkhd))
    }

    @Test
    fun hlsMasterUsesHighestResolutionAndForwardsHeaders() {
        val server = MasterServer("""#EXTM3U
#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=1280x720
720.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=2400000,RESOLUTION=1920x1080
1080.m3u8
""")
        try {
            assertEquals("1080P", JavQualityProbe.probeStream(server.url, "hls", "", mapOf("Referer" to "https://detail.example/"), 2_000))
            assertNull("HLS 主列表不应携带 Range", server.range)
            assertEquals("https://detail.example/", server.referer)
        } finally {
            server.close()
        }
    }

    private class MasterServer(body: String) : AutoCloseable {
        private val socket = ServerSocket()
        @Volatile var range: String? = null
        @Volatile var referer: String? = null
        private val payload = body.trimIndent().toByteArray()
        val url: String get() = "http://127.0.0.1:${socket.localPort}/master.m3u8"

        init {
            socket.bind(InetSocketAddress("127.0.0.1", 0), 1)
            Thread({
                runCatching {
                    socket.accept().use { client ->
                        val reader = BufferedReader(InputStreamReader(client.getInputStream(), Charsets.ISO_8859_1))
                        while (true) {
                            val line = reader.readLine()
                            if (line.isNullOrEmpty()) break
                            if (line.startsWith("Range:", true)) range = line.substringAfter(':').trim()
                            if (line.startsWith("Referer:", true)) referer = line.substringAfter(':').trim()
                        }
                        val head = "HTTP/1.1 200 OK\r\nContent-Type: application/vnd.apple.mpegurl\r\nContent-Length: ${payload.size}\r\nConnection: close\r\n\r\n".toByteArray(Charsets.ISO_8859_1)
                        client.getOutputStream().apply {
                            write(head)
                            write(payload)
                            flush()
                        }
                    }
                }
            }, "jav-quality-test-server").apply { isDaemon = true }.start()
        }

        override fun close() = socket.close()
    }

    private fun writeFixed1616(target: ByteArray, offset: Int, value: Int) {
        val raw = value.toLong() shl 16
        target[offset] = ((raw ushr 24) and 0xFF).toByte()
        target[offset + 1] = ((raw ushr 16) and 0xFF).toByte()
        target[offset + 2] = ((raw ushr 8) and 0xFF).toByte()
        target[offset + 3] = (raw and 0xFF).toByte()
    }
}
