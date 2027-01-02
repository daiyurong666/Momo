package com.hzs.mo.domain.flash

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** FlashParser：忠实移植 MOM 0.11.9 RSC 页面条目解析的回归测试。 */
class FlashParserTest {

    @Test
    fun parse_extractsEveryFieldFromEscapedRscPayload() {
        val html = """
            <script>self.__next_f.push([1,"{\"id\":101,\"url_cd\":\"ab12\",\"url\":\"https://video.twimg.com/ext_tw_video/101/pu/vid/avc1/720x1280/abc.mp4?tag=12\",\"time\":42,\"thumbnail\":\"https://pbs.twimg.com/ext_tw_video_thumb/101/pu/img/xyz.jpg\",\"tweet_account\":\"studio_one\",\"pv\":\"1234\",\"favorite\":\"56\"}"])
        """.trimIndent()

        val items = FlashParser.parse(html)

        assertEquals(1, items.size)
        val item = items.single()
        assertEquals(101, item.id)
        assertEquals("ab12", item.urlCode)
        assertEquals("https://video.twimg.com/ext_tw_video/101/pu/vid/avc1/720x1280/abc.mp4?tag=12", item.videoUrl)
        assertEquals(42, item.duration)
        assertEquals("https://pbs.twimg.com/ext_tw_video_thumb/101/pu/img/xyz.jpg", item.thumbUrl)
        assertEquals("studio_one", item.account)
        assertNull(item.animeTitle)
        assertEquals(1234, item.views)
        assertEquals(56, item.favorites)
    }

    @Test
    fun parse_handlesMultipleRecordsAndUnescapedQuotes() {
        val html = """
            {"id":7,"url_cd":"c7","url":"https://video.twimg.com/a.mp4","time":33,"thumbnail":"https://pbs.twimg.com/a.jpg","tweet_account":"acc_a","pv":10,"favorite":2}
            {"id":8,"url_cd":"c8","url":"https://video.twimg.com/b.mp4","time":61,"thumbnail":"https://pbs.twimg.com/b.jpg","tweet_account":"acc_b","pv":20,"favorite":3}
        """.trimIndent()

        val items = FlashParser.parse(html)

        assertEquals(listOf(7, 8), items.map { it.id })
        assertEquals(33, items[0].duration)
        assertEquals(61, items[1].duration)
        assertEquals("acc_b", items[1].account)
    }

    @Test
    fun parse_deduplicatesByIdAndSkipsEntriesWithoutVideo() {
        val html = """
            {"id":5,"url_cd":"c5","url":"https://video.twimg.com/first.mp4","time":30,"tweet_account":"a","pv":1,"favorite":0}
            {"id":5,"url_cd":"c5","url":"https://video.twimg.com/dup.mp4","time":30,"tweet_account":"a","pv":1,"favorite":0}
            {"id":6,"url_cd":"c6","url":"https://cdn.example.com/not-twimg.mp4","time":30,"tweet_account":"a","pv":1,"favorite":0}
            {"id":7,"url_cd":"c7","url":"https://video.twimg.com/third.mp4","time":30,"tweet_account":"a","pv":1,"favorite":0}
        """.trimIndent()

        val items = FlashParser.parse(html)

        assertEquals(listOf(5, 7), items.map { it.id })
        assertEquals("https://video.twimg.com/first.mp4", items.first().videoUrl)
    }

    @Test
    fun parse_extractsAnimeTitleAndTreatsLiteralNullAsAbsent() {
        val html = """
            {"id":9,"url_cd":"c9","url":"https://video.twimg.com/x.mp4","time":45,"tweet_account":"a","anime_title":"Some Show","pv":1,"favorite":0}
            {"id":10,"url_cd":"c10","url":"https://video.twimg.com/y.mp4","time":45,"tweet_account":"a","anime_title":"null","pv":1,"favorite":0}
        """.trimIndent()

        val items = FlashParser.parse(html)

        assertEquals(2, items.size)
        assertEquals("Some Show", items[0].animeTitle)
        assertNull(items[1].animeTitle)
    }

    @Test
    fun parse_missingOptionalFieldsFallBackToDefaults() {
        val html = """{"id":11,"url_cd":"c11","url":"https://video.twimg.com/z.mp4"}"""

        val item = FlashParser.parse(html).single()

        assertEquals(11, item.id)
        assertEquals(0, item.duration)
        assertNull(item.thumbUrl)
        assertNull(item.account)
        assertEquals("c11", item.urlCode)
        assertEquals(0, item.views)
        assertEquals(0, item.favorites)
    }

    @Test
    fun parse_returnsEmptyListWhenNothingMatches() {
        assertTrue(FlashParser.parse("").isEmpty())
        assertTrue(FlashParser.parse("<html><body>no records</body></html>").isEmpty())
        assertTrue(FlashParser.parse("\"id\":123,\"url_cd\":\"x\"").isEmpty())
    }
}