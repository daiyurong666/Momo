package com.hzs.mo.ui.player

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** 第二十五轮续：SRT/VTT/ASS 解析、时间偏移命中、中文检测与番号提取的宿主机单测。 */
class PlayerSubtitleStoreTest {

    @Test
    fun parsesSrtCuesAndLookup() {
        val srt = """
            1
            00:00:01,000 --> 00:00:03,500
            第一句
            第二行

            2
            00:00:04.000 --> 00:00:06.250
            <i>Hello</i> world
        """.trimIndent()
        val cues = SubtitleParser.parseCues(srt)
        assertEquals(2, cues.size)
        assertEquals(1000L, cues[0].startMs)
        assertEquals(3500L, cues[0].endMs)
        assertEquals("第一句\n第二行", cues[0].text)
        assertEquals("Hello world", cues[1].text)
        assertEquals("第一句\n第二行", SubtitleParser.cueAt(cues, 2000)?.text)
        assertNull(SubtitleParser.cueAt(cues, 3800))
        assertEquals("Hello world", SubtitleParser.cueAt(cues, 6250 - 1)?.text)
    }

    @Test
    fun parsesVttAndAss() {
        val vtt = """
            WEBVTT

            NOTE comment

            00:01.500 --> 00:03.000
            line one
            line two
        """.trimIndent()
        val vttCues = SubtitleParser.parseCues(vtt)
        assertEquals(1, vttCues.size)
        assertEquals(1500L, vttCues[0].startMs)
        assertEquals(3000L, vttCues[0].endMs)
        assertEquals("line one\nline two", vttCues[0].text)

        val ass = """
            [Script Info]
            ScriptType: v4.00+

            [Events]
            Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
            Dialogue: 0,0:00:02.00,0:00:05.50,Default,,0,0,0,,{\an8}你好，世界\N第二行
        """.trimIndent()
        val assCues = SubtitleParser.parseCues(ass)
        assertEquals(1, assCues.size)
        assertEquals(2000L, assCues[0].startMs)
        assertEquals(5500L, assCues[0].endMs)
        assertEquals("你好，世界\n第二行", assCues[0].text)
    }

    @Test
    fun offsetShiftedLookupMatchesPlayerSemantics() {
        val cues = listOf(
            SubtitleCue(10_000, 12_000, "A"),
            SubtitleCue(12_000, 15_000, "B"),
        )
        // 字幕延后 +0.5 秒：视频到 10.5s 才显示 A；提前 -0.5 秒：9.5s 即显示 A。
        assertNull(SubtitleParser.cueAt(cues, 10_200L - 500L))
        assertEquals("A", SubtitleParser.cueAt(cues, 10_500L - 500L)?.text)
        assertEquals("A", SubtitleParser.cueAt(cues, 9_500L - (-500L))?.text)
        assertTrue(SubtitleParser.containsChineseText("这是一段足够长的中文字幕文本，用于挂载测试"))
        assertFalse(SubtitleParser.containsChineseText("これは日本語の字幕です、漢字なし"))
        assertFalse(SubtitleParser.containsChineseText("これは日本語の字幕です、字幕"))
    }

    @Test
    fun extractsCodesAndLanguagePriority() {
        assertEquals("SNOS-334", SubtitleParser.extractCode("snos 334 中文字幕"))
        assertEquals("200GANA-2245", SubtitleParser.extractCode("200GANA-2245.mp4"))
        assertNull(SubtitleParser.extractCode("普通标题"))
        assertEquals(5, SubtitleParser.languagePriority("简体中文", "x"))
        assertEquals(4, SubtitleParser.languagePriority("繁体中文", "x"))
        assertEquals(3, SubtitleParser.languagePriority("中文", "x"))
        assertEquals(1, SubtitleParser.languagePriority("English", "x"))
        assertEquals("srt", SubtitleParser.fileExtension("1\n00:00:01,000 --> 00:00:02,000\nhi"))
        assertEquals("vtt", SubtitleParser.fileExtension("WEBVTT\n\n00:01.000 --> 00:02.000\nhi"))
        assertEquals("ass", SubtitleParser.fileExtension("[Script Info]\nDialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,hi"))
        assertNull(SubtitleParser.fileExtension("not a subtitle"))
        assertNotNull(SubtitleParser.fileExtension("1\n00:00:01,000 --> 00:00:02,000\nhi"))
    }
}