package com.hzs.mo.data.discover

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** 第八十四轮：iOS 四源优先级、云端多线路与本机站点解析的可复核回归。 */
class JavSourceSelectionAndParsingTest {
    @Test
    fun automaticSelectionPrefersProImmediately() {
        assertEquals("javplaypro", JavPlaybackSource.automaticSource(setOf("123av", "javday"), setOf("javplaypro", "javday")))
    }

    @Test
    fun automaticSelectionWaitsForProBeforeUsingLowerSources() {
        assertNull(JavPlaybackSource.automaticSource(setOf("javplaypro", "123av"), setOf("javday", "jable")))
    }

    @Test
    fun automaticSelectionWaitsFor123AfterProFails() {
        assertNull(JavPlaybackSource.automaticSource(setOf("123av"), setOf("javday", "jable")))
        assertEquals("javday", JavPlaybackSource.automaticSource(emptySet(), setOf("javday", "jable")))
    }

    @Test
    fun automaticSelectionUsesJableOnlyAfterHigherSourcesFinish() {
        assertNull(JavPlaybackSource.automaticSource(setOf("javday"), setOf("jable")))
        assertEquals("jable", JavPlaybackSource.automaticSource(emptySet(), setOf("jable")))
        assertNull(JavPlaybackSource.automaticSource(emptySet(), emptySet()))
    }

    @Test
    fun cloudParserKeepsAllVariantsOrderQualitiesAndPerEntryHeaders() {
        val item = JSONObject(
            """
            {"playback":[
              {"source_id":"javplaypro","url":"https://wrong.example/master.m3u8"},
              {"source_id":"123av","headers":{"Referer":"https://embed.example/","Origin":"https://embed.example"},"streams":[
                {"url":"https://media.example/720/index.m3u8","quality":"720p"},
                {"url":"https://media.example/1080/index.m3u8","resolution":"1920x1080"}
              ]},
              {"source_id":"123av","headers":{"Referer":"https://second.example/"},"url":"https://media.example/full.mp4","quality":"1080P"}
            ]}
            """.trimIndent()
        )
        val playback = JavPlaybackSource.parseCloudPlayback(item, "https://cloud.example", "123av")!!
        assertEquals(listOf("https://media.example/720/index.m3u8", "https://media.example/1080/index.m3u8", "https://media.example/full.mp4"), playback.candidates)
        assertEquals(listOf("720P", "1080P", "1080P"), playback.variants.map { it.quality })
        assertEquals("https://embed.example/", playback.variants[0].headers["Referer"])
        assertEquals("https://second.example/", playback.variants[2].headers["Referer"])
        assertEquals("123av", playback.sourceId)
        assertTrue(playback.variants.take(2).all { it.kind == "m3u8" })
    }

    @Test
    fun cloudParserDoesNotMixEntryUrlIntoExistingVariantList() {
        val item = JSONObject("""{"playback":[{"source_id":"javday","url":"https://media.example/duplicate.m3u8","streams":[{"url":"https://media.example/only.m3u8","quality":"自动"}]}]}""")
        val playback = JavPlaybackSource.parseCloudPlayback(item, "https://cloud.example", "javday")!!
        assertEquals(listOf("https://media.example/only.m3u8"), playback.candidates)
        assertEquals("未知", playback.variants.single().quality)
    }

    @Test
    fun search123MatchesCodeRatherThanUnrelatedRecommendation() {
        val html = """
            <a href="/cn/v/abc-999"><span>ABC-999 推荐</span></a>
            <a href="/cn/v/ssni-802"><span>SSNI-802 正片</span></a>
        """.trimIndent()
        assertEquals("ssni-802", JavLocalSources.match123SearchSlug(html, "SSNI-802"))
    }

    @Test
    fun parses123EpisodesAndBuildsStreamEndpoint() {
        val html = """<div x-data="player(JSON.parse('[{\"name\":\"1\",\"number\":1,\"url\":\"https:\\/\\/embed.example\\/e\\/abc123\"}]'))"></div>"""
        val episodes = JavLocalSources.parse123Episodes(html)
        assertEquals(1, episodes.size)
        assertEquals("https://embed.example/e/abc123", episodes.single().url)
        assertEquals("https://embed.example/stream?id=abc123&token=xyz", JavLocalSources.streamEndpoint("https://embed.example/e/abc123?token=xyz"))
    }

    @Test
    fun parses123MasterPlaylistWithEveryQualitySorted() {
        val playlist = """
            #EXTM3U
            #EXT-X-STREAM-INF:BANDWIDTH=900000,RESOLUTION=1280x720
            720/index.m3u8
            #EXT-X-STREAM-INF:BANDWIDTH=2400000,RESOLUTION=1920x1080
            1080/index.m3u8
        """.trimIndent()
        val variants = JavLocalSources.parse123MasterPlaylist(playlist, "https://media.example/master.m3u8")
        assertEquals(listOf("1080P", "720P"), variants.map { it.quality })
        assertEquals("https://media.example/1080/index.m3u8", variants.first().url)
    }

    @Test
    fun javDayParserKeepsFeatureStreamsAndRejectsPreviewOrAlternateLine() {
        val html = """
            <button data-name="正片" data-url="https://media.example/full.m3u8"></button>
            <source src="https://media.example/full.mp4">
            <source src="https://media.example/full.m3u8?line=2">
            <source src="https://media.example/preroll_card.mp4">
        """.trimIndent()
        assertEquals(listOf("https://media.example/full.m3u8", "https://media.example/full.mp4"), JavLocalSources.parseJavDayStreams(html, "https://javday.app/videos/1"))
    }

    @Test
    fun jableParserFindsEscapedHlsAndExactSearchHit() {
        val html = """<script>const hlsUrl = "https:\/\/media.example\/hls\/master.m3u8?token=1";</script>"""
        assertEquals("https://media.example/hls/master.m3u8?token=1", JavLocalSources.extractJableMedia(html))
        val search = """
            <div class="video-img-box"><a href="/videos/abc-999/">ABC-999 推荐</a></div>
            <div class="video-img-box"><a href="/videos/ssni-802/">SSNI-802 正片</a></div>
        """.trimIndent()
        assertEquals("https://jable.tv/videos/ssni-802/", JavLocalSources.matchJableDetail(search, "SSNI-802"))
    }

    @Test
    fun jableSearchDoesNotBorrowTargetCodeFromAdjacentCard() {
        val search = """
            <div class="video-img-box"><a href="/videos/popular-random/"> unrelated recommendation </a></div>
            <div class="video-img-box"><a href="/videos/other-slug/">SSNI-802 belongs only to this card</a></div>
        """.trimIndent()
        assertEquals("https://jable.tv/videos/other-slug/", JavLocalSources.matchJableDetail(search, "SSNI-802"))
    }
}
