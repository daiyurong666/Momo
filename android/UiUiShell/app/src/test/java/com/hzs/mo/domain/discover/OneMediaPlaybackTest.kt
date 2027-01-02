package com.hzs.mo.domain.discover

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** 第十八轮：ONE 播放计划/字段排序/域名展开/封面候选/计数与合集相似度的 JVM 单测（对齐 Swift OneArticle/OneStore）。 */
class OneMediaPlaybackTest {
    @Test
    fun directVideoPaths_model6_prefersFullDownload_andSkipsPlaceholder() {
        val ordered = OneMediaPlayback.directVideoPaths(
            modelId = 6,
            videoDownload = "/full/download.mp4",
            video = "/video/live.mp4",
            videoFile = "/file/legacy.mp4",
            previewVideo = "/preview/pre.mp4",
        )
        assertEquals(
            listOf("/full/download.mp4", "/file/legacy.mp4", "/preview/pre.mp4", "/video/live.mp4"),
            ordered,
        )
        val placeholderOnly = OneMediaPlayback.directVideoPaths(
            modelId = 6,
            videoDownload = "/v/onefxxku0326.mp4",
            video = "/v/onefxxku0326.mp4",
            videoFile = "",
            previewVideo = "/preview/real.mp4",
        )
        assertEquals(listOf("/preview/real.mp4"), placeholderOnly)
        assertFalse(placeholderOnly.any { it.contains(OneMediaPlayback.PLACEHOLDER_VIDEO) })
    }

    @Test
    fun directVideoPaths_nonModel6_order_andDedupe() {
        val ordered = OneMediaPlayback.directVideoPaths(
            modelId = 3,
            videoDownload = "/download.mp4",
            video = "/main.mp4",
            videoFile = "/main.mp4",
            previewVideo = "/preview.mp4",
        )
        assertEquals(listOf("/download.mp4", "/main.mp4", "/preview.mp4"), ordered)
    }

    @Test
    fun preferredHlsPath_prefersH264_thenFallsBackToH265() {
        assertEquals("/hls/index.m3u8", OneMediaPlayback.preferredHlsPath("/hls/index.m3u8", "/hls/h265.m3u8", true))
        assertEquals("/hls/h265.m3u8", OneMediaPlayback.preferredHlsPath("", "/hls/h265.m3u8", true))
        assertEquals("/hls/h265.m3u8", OneMediaPlayback.preferredHlsPath("/hls/index.m3u8", "/hls/h265.m3u8", false))
        assertNull(OneMediaPlayback.preferredHlsPath("  ", "", true))
    }

    @Test
    fun hasFullVideoDownload_andVideoRichness_scoreFullDownloadHigher() {
        assertTrue(OneMediaPlayback.hasFullVideoDownload("/v/download.mp4"))
        assertFalse(OneMediaPlayback.hasFullVideoDownload("/v/onefxxku0326.mp4"))
        assertFalse(OneMediaPlayback.hasFullVideoDownload(""))
        val withFull = OneMediaPlayback.videoRichness("/download.mp4", "/v.mp4", "", "", "", "")
        val previewOnly = OneMediaPlayback.videoRichness("", "/v.mp4", "", "/preview.mp4", "", "")
        assertTrue(withFull > previewOnly)
    }

    @Test
    fun expand_generatesAllHosts_inOrder_andDedupesAbsoluteUrls() {
        val urls = OneMediaPlayback.expand(
            listOf("/v/a.mp4", "https://cdn.example.com/v/a.mp4", "v/b.mp4"),
            listOf("https://h1.example.com/", "https://h2.example.com", "https://h1.example.com"),
        )
        assertEquals(
            listOf(
                "https://h1.example.com/v/a.mp4",
                "https://h2.example.com/v/a.mp4",
                "https://cdn.example.com/v/a.mp4",
                "https://h1.example.com/v/b.mp4",
                "https://h2.example.com/v/b.mp4",
            ),
            urls,
        )
    }

    @Test
    fun playbackHeaders_containsOnlyBasicHeaders_andSlashReferer() {
        val headers = OneMediaPlayback.playbackHeaders("https://api.example.com/")
        assertEquals(OneMediaPlayback.DEFAULT_MEDIA_UA, headers["User-Agent"])
        assertEquals("*/*", headers["Accept"])
        assertEquals("https://api.example.com/", headers["Referer"])
        assertEquals(3, headers.size)
        assertFalse(headers.keys.any { it.contains("Authorization", ignoreCase = true) || it.contains("token", ignoreCase = true) })
    }

    @Test
    fun coverCandidates_stripsThumbnailSuffix_andFallbackOrder() {
        val covers = OneMediaPlayback.coverCandidates(
            thumb = "https://img.example.com/a_thumbnail.jpg",
            thumbnail = "",
            videoCover = "https://img.example.com/b_thumbnail.png?w=1",
            cover = "https://img.example.com/c.jpg",
            coverPath = "",
        )
        assertEquals(
            listOf(
                "https://img.example.com/a.jpg",
                "https://img.example.com/a_thumbnail.jpg",
                "https://img.example.com/b.png?w=1",
                "https://img.example.com/b_thumbnail.png?w=1",
                "https://img.example.com/c.jpg",
            ),
            covers,
        )
    }

    @Test
    fun countText_formatsChineseUnits() {
        assertEquals("0", OneMediaPlayback.countText(0))
        assertEquals("0", OneMediaPlayback.countText(-5))
        assertEquals("9999", OneMediaPlayback.countText(9_999))
        assertEquals("1.0万", OneMediaPlayback.countText(10_000))
        assertEquals("12.3万", OneMediaPlayback.countText(123_456))
        assertEquals("1.5亿", OneMediaPlayback.countText(150_000_000))
    }

    @Test
    fun clock_formatsUnderAndOverOneHour() {
        assertEquals("00:00", OneMediaPlayback.clock(-10))
        assertEquals("00:59", OneMediaPlayback.clock(59_900))
        assertEquals("01:00", OneMediaPlayback.clock(60_000))
        assertEquals("01:00:01", OneMediaPlayback.clock(3_601_000))
    }

    @Test
    fun titleSimilarity_ignoresCaseAndPunctuation_andCollectionTitleSharesPrefix() {
        assertEquals(1.0, OneMediaPlayback.titleSimilarity("【合集】测试 Vol.1", "合集 测试vol1"), 0.0001)
        assertTrue(OneMediaPlayback.titleSimilarity("深夜系列 第1集", "深夜系列 第2集") > 0.6)
        assertTrue(OneMediaPlayback.titleSimilarity("完全不同的标题", "SSIS-123") < 0.3)
        assertEquals("深夜系列", OneMediaPlayback.collectionTitle("深夜系列 第1集", listOf("深夜系列 第2集", "深夜系列 番外")))
        assertEquals("独立标题", OneMediaPlayback.collectionTitle("独立标题", listOf("另一个标题")))
    }

    @Test
    fun speedPolicy_cyclesAndClampsLikeNativePlayer() {
        assertEquals(1.0f, OneMediaPlayback.speedClamp(Float.NaN))
        assertEquals(0.5f, OneMediaPlayback.speedClamp(0.1f))
        assertEquals(2.0f, OneMediaPlayback.speedClamp(9f))
        assertEquals(1.25f, OneMediaPlayback.speedNext(1.0f))
        assertEquals(1.5f, OneMediaPlayback.speedNext(1.25f))
        assertEquals(2.0f, OneMediaPlayback.speedNext(1.5f))
        assertEquals(0.75f, OneMediaPlayback.speedNext(2.0f))
        assertEquals(1.0f, OneMediaPlayback.speedNext(0.75f))
        assertEquals(0.75f, OneMediaPlayback.speedNext(0.3f))
        assertEquals("1x", OneMediaPlayback.speedLabel(1.0f))
        assertEquals("0.75x", OneMediaPlayback.speedLabel(0.75f))
        assertEquals("1.25x", OneMediaPlayback.speedLabel(1.25f))
        assertEquals("1.5x", OneMediaPlayback.speedLabel(1.5f))
        assertEquals("2x", OneMediaPlayback.speedLabel(2.0f))
    }
}
