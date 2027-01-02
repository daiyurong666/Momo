package com.hzs.mo.data.discover

import com.hzs.mo.domain.discover.OneHlsCrypto
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.BufferedReader
import java.io.InputStreamReader
import java.net.InetAddress
import java.net.ServerSocket
import java.net.URL
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.CopyOnWriteArrayList
import javax.crypto.Cipher
import javax.crypto.spec.SecretKeySpec
import kotlin.concurrent.thread

/** 第五十九轮：ONE 动图封面首帧、JAV 回环网关容器解包/广告过滤、ONE AES 解密回归。 */
class DiscoverRound59Test {
    private fun le32(value: Int): ByteArray = ByteBuffer.allocate(4).order(ByteOrder.LITTLE_ENDIAN).putInt(value).array()

    private fun syntheticAnimatedWebp(frameFourcc: String, framePayload: ByteArray): ByteArray {
        val subChunk = frameFourcc.toByteArray(Charsets.US_ASCII) + le32(framePayload.size) + framePayload
        val anmfPayload = ByteArray(16) + subChunk
        val anmf = "ANMF".toByteArray(Charsets.US_ASCII) + le32(anmfPayload.size) + anmfPayload
        val body = "WEBPVP8X".toByteArray(Charsets.US_ASCII) + le32(0) + "ANIM".toByteArray(Charsets.US_ASCII) + le32(0) + anmf
        return "RIFF".toByteArray(Charsets.US_ASCII) + le32(body.size) + body
    }

    @Test
    fun coverCache_extractsVp8lAndVp8FirstFrames() {
        for (fourcc in listOf("VP8L", "VP8 ")) {
            val bitstream = ByteArray(40) { (it + 1).toByte() }
            val extracted = CoverCache.extractFirstAnimatedWebpFrame(syntheticAnimatedWebp(fourcc, bitstream))
            assertNotNull("应提取 $fourcc 首帧", extracted)
            assertEquals(12 + 8 + bitstream.size, extracted!!.size)
            assertEquals("RIFF", String(extracted, 0, 4, Charsets.US_ASCII))
            assertEquals("WEBP", String(extracted, 8, 4, Charsets.US_ASCII))
            assertEquals(fourcc, String(extracted, 12, 4, Charsets.US_ASCII))
            assertArrayEquals(bitstream, extracted.copyOfRange(20, extracted.size))
        }
    }

    @Test
    fun coverCache_rejectsTruncatedAlphaAndPlainWebp() {
        val animated = syntheticAnimatedWebp("VP8L", ByteArray(40) { 7 })
        assertNull(CoverCache.extractFirstAnimatedWebpFrame(animated.copyOfRange(0, animated.size - 12)))
        assertNull(CoverCache.extractFirstAnimatedWebpFrame(syntheticAnimatedWebp("ALPH", ByteArray(32) { 1 })))
        val plain = "RIFF".toByteArray() + le32(4) + "WEBPVP8L".toByteArray() + le32(0)
        assertNull(CoverCache.extractFirstAnimatedWebpFrame(plain))
    }

    @Test
    fun oneHlsCrypto_decryptsAesEcbSegmentsAndPassesThroughPlaintext() {
        val key = "saIZXc4yMvq0Iz56".toByteArray(Charsets.UTF_8)
        val plain = ByteArray(188 * 3) { if (it % 188 == 0) 0x47 else (it and 0xFF).toByte() }
        val cipher = Cipher.getInstance("AES/ECB/PKCS5Padding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"))
        val encrypted = cipher.doFinal(plain)
        assertArrayEquals(plain, OneHlsCrypto.plainOrDecrypted(encrypted, isManifest = false))
        assertArrayEquals(plain, OneHlsCrypto.plainOrDecrypted(plain, isManifest = false))
        val manifest = "#EXTM3U\n#EXTINF:4.0,\nseg.ts\n".toByteArray(Charsets.UTF_8)
        assertArrayEquals(manifest, OneHlsCrypto.plainOrDecrypted(manifest, isManifest = true))
    }

    @Test
    fun javPlaylistFilter_removesAdDirectorySegmentsAndKeepsVariantDirectory() {
        val base = "https://dadi2026.com/20261009/RCP0FQBQ/index.m3u8"
        val playlist = """
            #EXTM3U
            #EXT-X-VERSION:3
            #EXT-X-TARGETDURATION:4
            #EXTINF:4.0,
            seg-1.ts
            #EXT-X-DISCONTINUITY
            #EXTINF:4.0,
            /20261009/RCP0FQBQ/ads/ad-1.ts
            #EXTINF:4.0,
            https://dadi2026.com/20261009/RCP0FQBQ/seg-2.ts
            #EXT-X-ENDLIST
        """.trimIndent()
        val result = JavPlaylistFilter.filterAdSegments(playlist, base)
        assertEquals(2, result.keptSegments)
        assertEquals(1, result.removedSegments)
        assertTrue(result.text.contains("seg-1.ts"))
        assertTrue(result.text.contains("seg-2.ts"))
        assertFalse(result.text.contains("ad-1.ts"))
        assertFalse(result.text.contains("#EXT-X-DISCONTINUITY"))
        assertTrue(JavPlaylistFilter.shouldFilter(playlist, base))
        // iOS 同款：文本含目标目录时，非 dadi 主机也进入过滤（由目录匹配决定保留/剔除）
        assertTrue(JavPlaylistFilter.shouldFilter(playlist, "https://example.com/a/index.m3u8"))
        assertFalse(JavPlaylistFilter.shouldFilter("#EXTM3U\n#EXTINF:4.0,\nseg.ts", "https://example.com/a/index.m3u8"))
    }

    @Test
    fun javPlaybackGateway_unpacksPngContainerPlaylistThroughLoopback() {
        val requests = CopyOnWriteArrayList<String>()
        val upstream = ServerSocket(0, 8, InetAddress.getByName("127.0.0.1"))
        val thread = thread(isDaemon = true) {
            runCatching {
                upstream.accept().use { socket ->
                    val reader = BufferedReader(InputStreamReader(socket.getInputStream()))
                    while (true) {
                        val line = reader.readLine() ?: break
                        if (line.isNotEmpty()) requests.add(line)
                        if (line.isEmpty()) break
                    }
                    val playlist = "#EXTM3U\n#EXTINF:5.0,\nseg-1.ts\n#EXT-X-ENDLIST\n".toByteArray(Charsets.UTF_8)
                    val container = "89504E470D0A1A0A".toByteArray(Charsets.US_ASCII) + ByteArray(8) +
                        "JPLP".toByteArray(Charsets.US_ASCII) + ByteArray(4) + le32(playlist.size) + ByteArray(4) + playlist
                    val head = "HTTP/1.1 200 OK\r\nContent-Type: image/png\r\nContent-Length: ${container.size}\r\n" +
                        "Connection: close\r\n\r\n"
                    socket.getOutputStream().write(head.toByteArray(Charsets.ISO_8859_1))
                    socket.getOutputStream().write(container)
                    socket.getOutputStream().flush()
                }
            }
        }
        val remote = "http://127.0.0.1:${upstream.localPort}/sp/3464/3464.png"
        val lease = JavPlaybackGateway.lease(remote, mapOf("Referer" to "https://javplaypro.cc/"))
        assertNotNull("回环租约应创建成功", lease)
        try {
            val text = URL(lease!!.url).openStream().use { it.readBytes().toString(Charsets.UTF_8) }
            assertTrue(text.contains("#EXTM3U"))
            assertTrue(text.contains("127.0.0.1:${lease.url.substringAfter("127.0.0.1:").substringBefore("/")}"))
            assertTrue(text.contains("/s/"))
            assertFalse(text.contains("seg-1.ts\n") && !text.contains("127.0.0.1"))
            assertTrue(requests.isNotEmpty())
        } finally {
            runCatching { upstream.close() }
            thread.join(1000)
        }
    }
}
