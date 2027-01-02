package com.hzs.mo.domain.flash

import android.media.MediaMetadataRetriever
import com.hzs.mo.data.FlashFrameCapture
import org.junit.Assert.assertEquals
import org.junit.Test

/** 等价 Swift FlashActions.captureRecognitionFrame 的截帧时间表/缩放纯逻辑单测。 */
class FlashFrameCaptureTest {

    @Test
    fun targetSeconds_matchesSwiftNilAndNegativeFallback() {
        assertEquals(1.0, FlashFrameCapture.targetSeconds(null), 0.0)
        assertEquals(0.0, FlashFrameCapture.targetSeconds(-3.0), 0.0)
        assertEquals(0.0, FlashFrameCapture.targetSeconds(Double.NaN), 0.0)
        assertEquals(12.34, FlashFrameCapture.targetSeconds(12.34), 0.0)
    }

    @Test
    fun attempts_useExactCurrentTimeThenToleranceWindow() {
        val attempts = FlashFrameCapture.attempts(12.34)
        assertEquals(4, attempts.size)
        assertEquals(12_340_000L, attempts[0].timeUs)
        assertEquals(MediaMetadataRetriever.OPTION_CLOSEST, attempts[0].option)
        assertEquals(12_340_000L, attempts[1].timeUs)
        assertEquals(MediaMetadataRetriever.OPTION_CLOSEST_SYNC, attempts[1].option)
        assertEquals(12_220_000L, attempts[2].timeUs)
        assertEquals(12_460_000L, attempts[3].timeUs)
    }

    @Test
    fun attempts_nullSecondsFallbackToOneSecondAndSkipNegativeTolerance() {
        val fallback = FlashFrameCapture.attempts(null)
        assertEquals(1_000_000L, fallback.first().timeUs)
        assertEquals(880_000L, fallback[2].timeUs)
        assertEquals(1_120_000L, fallback[3].timeUs)

        val nearZero = FlashFrameCapture.attempts(0.05)
        assertEquals(3, nearZero.size)
        assertEquals(50_000L, nearZero.first().timeUs)
        assertEquals(170_000L, nearZero.last().timeUs)
    }

    @Test
    fun scaledSize_capsLongestSideAt960AndNeverUpscales() {
        assertEquals(960 to 540, FlashFrameCapture.scaledSize(1920, 1080))
        assertEquals(540 to 960, FlashFrameCapture.scaledSize(1080, 1920))
        assertEquals(640 to 360, FlashFrameCapture.scaledSize(640, 360))
        assertEquals(0 to 0, FlashFrameCapture.scaledSize(0, 1080))
    }
}