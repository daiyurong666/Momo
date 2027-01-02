package com.hzs.mo.domain.subscription

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** 第六十四轮：对齐 iOS HubValueParser.playback 的 Hub 播放解析单测。 */
class HubPlaybackParityTest {
    @Test
    fun parsesInlinePlaylistAndBaseUrl() {
        val raw = """
            {"playback":{"title":"内联片名","ep":3,"poster":"https://img/p.jpg",
              "headers":{"Referer":"https://site.example/","X-Token":"t1"},
              "playlist":"#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI=\"k.bin\"\n#EXTINF:1,\nseg.ts",
              "playlistBaseUrl":"https://cdn.example/hls/index.m3u8"}}
        """.trimIndent()
        val parsed = HubValueParser.playback(raw, "兜底标题", 1, "https://fallback.example")
        assertNotNull(parsed)
        assertEquals("", parsed!!.videoUrl)
        assertEquals("内联片名", parsed.title)
        assertEquals(3, parsed.episode)
        assertEquals("https://img/p.jpg", parsed.poster)
        assertEquals("https://site.example/", parsed.headers["Referer"])
        assertEquals("https://cdn.example/hls/index.m3u8", parsed.inlineBaseUrl)
        assertTrue(parsed.inlinePlaylist.contains("#EXTM3U"))
    }

    @Test
    fun parsesStreamsMainPriorityAndLinesFallback() {
        val raw = """
            {"data":{"streams":{"hd":"https://cdn.example/1080.m3u8","sd":"https://cdn.example/480.m3u8"},
              "headers":{"Cookie":"a=1"}}}
        """.trimIndent()
        val streamed = HubValueParser.playback(raw, "标题", 2, "https://site.example/")
        assertNotNull(streamed)
        assertEquals("https://cdn.example/1080.m3u8", streamed!!.videoUrl)
        assertEquals("https://cdn.example/480.m3u8", streamed.streams["sd"])
        assertEquals(2, streamed.episode)
        assertEquals("a=1", streamed.headers["Cookie"])

        val linesRaw = """
            {"playback":{"lines":[{"name":"线路B","video_url":"https://cdn.example/line-b.mp4"},
              {"name":"线路C","url":"https://cdn.example/line-c.mp4"}]}}
        """.trimIndent()
        val fromLines = HubValueParser.playback(linesRaw, "标题", 1)
        assertEquals("https://cdn.example/line-b.mp4", fromLines!!.videoUrl)
    }

    @Test
    fun parsesStringInlineManifestAndPlainUrl() {
        val inline = HubValueParser.playback("\"#EXTM3U\\n#EXTINF:1,\\na.ts\"", "T", 4, "https://site.example/")
        assertNotNull(inline)
        assertTrue(inline!!.inlinePlaylist.startsWith("#EXTM3U"))
        assertEquals("https://site.example/", inline.inlineBaseUrl)
        assertEquals(4, inline.episode)

        val direct = HubValueParser.playback("\"https://cdn.example/v.mp4\"", "T", 1)
        assertEquals("https://cdn.example/v.mp4", direct!!.videoUrl)
        assertNull(HubValueParser.playback("{\"data\":{\"token\":\"x\"}}", "T", 1))
    }

    @Test
    fun legacySourcesArrayStillFallsBack() {
        val legacy = HubValueParser.playback(
            """{"data":{"playback":{"sources":[{"url":"https://cdn.example/nested.m3u8"}],"headers":{"Referer":"https://ref.example/"}}}}""",
            "T", 2, "https://fallback.example/",
        )
        assertNotNull(legacy)
        assertEquals("https://cdn.example/nested.m3u8", legacy!!.videoUrl)
        assertEquals("https://ref.example/", legacy.headers["Referer"])
    }
}
