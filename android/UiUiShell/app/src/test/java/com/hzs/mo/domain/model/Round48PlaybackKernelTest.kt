package com.hzs.mo.domain.model

import com.hzs.mo.ui.subscription.BoxFilterParser
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 第四十八轮回归夹具：
 *  - WeBox 0.2.4(175) 双播放内核设置项（system / exo / mpv）与 MPV 硬解模式的持久化、回退；
 *  - BOX 来源筛选解析/请求对象与 MOM 0.12.1 上游 BOXValueParser / BOXCatalogViewModel 等价。
 */
class Round48PlaybackKernelTest {
    @Test
    fun playbackKernelWireRoundTripAndFallback() {
        assertEquals(PlaybackKernel.System, PlaybackKernel.fromWire(null))
        assertEquals(PlaybackKernel.System, PlaybackKernel.fromWire("unknown"))
        assertEquals(PlaybackKernel.ExoPlayer, PlaybackKernel.fromWire("exo"))
        assertEquals(PlaybackKernel.Mpv, PlaybackKernel.fromWire(" MPV "))
        assertEquals("exo", PlaybackKernel.ExoPlayer.wire)
        assertEquals("mpv", PlaybackKernel.Mpv.wire)
        assertEquals("mediacodec-copy", MpvHwdec.Copy.mpvValue)
        assertEquals("mediacodec,mediacodec-copy", MpvHwdec.ZeroCopy.mpvValue)
        assertEquals("no", MpvHwdec.Off.mpvValue)
        assertEquals(MpvHwdec.Copy, MpvHwdec.fromWire("bad"))
        assertEquals(MpvHwdec.ZeroCopy, MpvHwdec.fromWire("zero"))
    }

    @Test
    fun settingsRoundTripPersistsKernelAndMpvHwdec() {
        val original = SettingsPersisted(
            playback = PlaybackSettings(kernel = PlaybackKernel.Mpv, mpvHwdec = MpvHwdec.ZeroCopy),
        )
        val decoded = SettingsPersisted.decode(original.encode())
        assertEquals(PlaybackKernel.Mpv, decoded.playback.kernel)
        assertEquals(MpvHwdec.ZeroCopy, decoded.playback.mpvHwdec)
        assertEquals("MPV", decoded.playback.kernelLabel)
        assertEquals("硬解零拷贝", decoded.playback.mpvHwdecLabel)
        assertTrue(decoded.playback.kernelSummary.startsWith("MPV · "))
        assertTrue(decoded.playback.kernelDetail.contains("硬解零拷贝"))

        val defaultDecoded = SettingsPersisted.decode(null)
        assertEquals(PlaybackKernel.System, defaultDecoded.playback.kernel)
        assertEquals(MpvHwdec.Copy, defaultDecoded.playback.mpvHwdec)
    }

    @Test
    fun boxFilterParserMatchesUpstreamSelectRules() {
        val definitions = listOf(
            JSONObject(
                """{"type":"select","key":"area","label":"地区","options":[
                    {"label":"全部","value":""},
                    {"label":"日本","value":"jp"},
                    {"label":"欧美","value":"us"}
                ]}""",
            ),
            JSONObject(
                """{"type":"input","key":"year","label":"年份","options":[{"label":"2026","value":"2026"}]}""",
            ),
            JSONObject(
                """{"type":"select","key":"sort","options":[
                    {"label":"最新","value":1},
                    {"label":"","value":"hot"}
                ]}""",
            ),
            JSONObject("""{"type":"select","key":"empty","label":"空","options":[{"label":"空值","value":""}]}"""),
        )
        val parsed = BoxFilterParser.parse(definitions)
        assertEquals(2, parsed.size)
        val area = parsed[0]
        assertEquals("area", area.key)
        assertEquals("地区", area.label)
        // 上游 BOXCatalogViewModel.selectFilters 对 value 为空字符串的选项直接丢弃（guard !value.isEmpty）。
        assertEquals(listOf("日本", "欧美"), area.options.map { it.label })
        assertEquals(listOf("jp", "us"), area.options.map { it.value })
        val sort = parsed[1]
        assertEquals("sort", sort.label)
        assertEquals(listOf("1", "hot"), sort.options.map { it.value })
        assertEquals("hot", sort.options[1].label)
    }

    @Test
    fun boxFilterRequestAndSelectedCountIgnoreClearedValues() {
        val filters = BoxFilterParser.parse(
            listOf(
                JSONObject("""{"type":"select","key":"area","label":"地区","options":[{"label":"日本","value":"jp"}]}"""),
                JSONObject("""{"type":"select","key":"sort","label":"排序","options":[{"label":"最新","value":"new"}]}"""),
            ),
        )
        val selected = linkedMapOf("area" to "jp", "sort" to "")
        val request = BoxFilterParser.toRequestObject(filters, selected)
        assertEquals("jp", request.getString("area"))
        assertFalse(request.has("sort"))
        assertEquals(1, BoxFilterParser.selectedCount(filters, selected))

        selected["sort"] = "new"
        assertEquals(2, BoxFilterParser.selectedCount(filters, selected))
        assertEquals("new", BoxFilterParser.toRequestObject(filters, selected).getString("sort"))
    }
}