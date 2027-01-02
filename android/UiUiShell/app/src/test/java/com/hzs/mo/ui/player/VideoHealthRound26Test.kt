package com.hzs.mo.ui.player

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class VideoHealthRound26Test {

    @Test
    fun decoderLookupNormalizesMimeParametersAndCase() {
        val decoders = listOf("video/avc", "video/hevc; codecs=hevc")
        assertTrue(VideoHealthInspector.hasDecoderFor("VIDEO/AVC", decoders))
        assertTrue(VideoHealthInspector.hasDecoderFor("video/hevc", decoders))
        assertFalse(VideoHealthInspector.hasDecoderFor("video/x-prores", decoders))
        assertTrue(VideoHealthInspector.hasDecoderFor("", decoders))
    }

    @Test
    fun luminanceOfBlackAndWhiteFrames() {
        val black = ByteArray(16 * 4) { index -> if (index % 4 == 3) 0xFF.toByte() else 0 }
        val white = ByteArray(16 * 4) { 0xFF.toByte() }
        assertEquals(0.0, VideoHealthInspector.luminanceOf(black), 0.001)
        assertEquals(255.0, VideoHealthInspector.luminanceOf(white), 0.001)
    }

    @Test
    fun transparentFramesAreUnknownNotBlack() {
        val transparent = ByteArray(64)
        assertEquals(VideoHealthInspector.UNKNOWN_LUMA, VideoHealthInspector.luminanceOf(transparent), 0.001)
        assertEquals(VideoHealthInspector.UNKNOWN_LUMA, VideoHealthInspector.luminanceOf(ByteArray(2)), 0.001)
    }

    @Test
    fun darkGrayStaysBelowBlackScreenThreshold() {
        val dark = ByteArray(32 * 4)
        for (i in 0 until 32) {
            dark[i * 4] = 3
            dark[i * 4 + 1] = 3
            dark[i * 4 + 2] = 3
            dark[i * 4 + 3] = 0xFF.toByte()
        }
        assertTrue(VideoHealthInspector.luminanceOf(dark) < 5.0)
    }
}
