package com.hzs.mo.data

import android.graphics.Bitmap
import android.graphics.Matrix
import android.media.MediaMetadataRetriever
import java.io.ByteArrayOutputStream
import kotlin.math.max
import kotlin.math.roundToInt
import kotlin.math.roundToLong

/**
 * 按播放时间精确截帧（等价 MOM 0.12.1 FlashActions.captureRecognitionFrame）：
 *  - 默认取当前播放秒数；播放器未激活（null）时回退到 1.0 秒；
 *  - 先按零误差定位当前时间点，失败再围绕同一时间点 ±0.12 秒重试，不退回视频首帧；
 *  - 最大边缩放到 960，JPEG 质量 0.84。
 *
 * 纯计算部分（目标时间、重试时间表、缩放尺寸）抽成 internal 函数，可在 JVM 单测直接验证；
 * 实际 MediaMetadataRetriever 解码在真机执行。
 */
object FlashFrameCapture {

    const val MAX_SIDE = 960
    const val JPEG_QUALITY = 84
    const val TOLERANCE_SECONDS = 0.12
    const val DEFAULT_SECONDS = 1.0
    const val IPHONE_USER_AGENT =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) " +
            "Version/18.6 Mobile/15E148 Safari/604.1"

    data class FrameAttempt(val timeUs: Long, val option: Int)

    /** Swift `max(0, seconds ?? 1.0)`。 */
    fun targetSeconds(seconds: Double?): Double {
        val raw = seconds ?: DEFAULT_SECONDS
        return if (raw.isFinite() && raw > 0.0) raw else 0.0
    }

    /**
     * 抽帧尝试顺序：目标时间精确帧 → 目标时间最近关键帧 → 目标时间 ±0.12 秒精确帧。
     * 与 Swift「先零误差、失败再 ±0.12 秒重试」保持同一语义，仍围绕当前播放位置。
     */
    fun attempts(seconds: Double?): List<FrameAttempt> {
        val targetUs = max(0L, (targetSeconds(seconds) * 1_000_000.0).roundToLong())
        val toleranceUs = (TOLERANCE_SECONDS * 1_000_000.0).roundToLong()
        val result = ArrayList<FrameAttempt>(4)
        result.add(FrameAttempt(targetUs, MediaMetadataRetriever.OPTION_CLOSEST))
        result.add(FrameAttempt(targetUs, MediaMetadataRetriever.OPTION_CLOSEST_SYNC))
        if (targetUs - toleranceUs >= 0L) {
            result.add(FrameAttempt(targetUs - toleranceUs, MediaMetadataRetriever.OPTION_CLOSEST))
        }
        result.add(FrameAttempt(targetUs + toleranceUs, MediaMetadataRetriever.OPTION_CLOSEST))
        return result
    }

    /** 长边不超过 [MAX_SIDE]，小图不放大。 */
    fun scaledSize(width: Int, height: Int, maxSide: Int = MAX_SIDE): Pair<Int, Int> {
        if (width <= 0 || height <= 0 || maxSide <= 0) return 0 to 0
        val longest = max(width, height)
        if (longest <= maxSide) return width to height
        val scale = maxSide.toDouble() / longest.toDouble()
        return max(1, (width * scale).roundToInt()) to max(1, (height * scale).roundToInt())
    }

    /** 实际截帧（阻塞调用，调用方在 IO 线程执行）；任一步失败返回 null。 */
    fun capture(videoUrl: String, seconds: Double?): ByteArray? {
        val url = videoUrl.trim()
        if (url.isEmpty()) return null
        val retriever = MediaMetadataRetriever()
        try {
            try {
                retriever.setDataSource(
                    url,
                    mapOf("User-Agent" to IPHONE_USER_AGENT),
                )
            } catch (_: Throwable) {
                retriever.setDataSource(url)
            }
            for (attempt in attempts(seconds)) {
                val raw = try {
                    retriever.getFrameAtTime(attempt.timeUs, attempt.option)
                } catch (_: Throwable) {
                    null
                } ?: continue
                val jpeg = encodeFrame(retriever, raw)
                if (jpeg == null || jpeg.isEmpty()) continue
                return jpeg
            }
            return null
        } catch (_: Throwable) {
            return null
        } finally {
            runCatching { retriever.release() }
        }
    }

    private fun encodeFrame(retriever: MediaMetadataRetriever, raw: Bitmap): ByteArray? {
        var working = raw
        try {
            val rotation = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)
                ?.toIntOrNull() ?: 0
            if (rotation % 360 != 0) {
                val matrix = Matrix()
                matrix.postRotate(rotation.toFloat())
                val rotated = Bitmap.createBitmap(working, 0, 0, working.width, working.height, matrix, true)
                if (rotated !== working) {
                    working.recycle()
                    working = rotated
                }
            }
            val (targetWidth, targetHeight) = scaledSize(working.width, working.height)
            if (targetWidth > 0 && targetHeight > 0 &&
                (targetWidth != working.width || targetHeight != working.height)
            ) {
                val scaled = Bitmap.createScaledBitmap(working, targetWidth, targetHeight, true)
                if (scaled !== working) {
                    working.recycle()
                    working = scaled
                }
            }
            val output = ByteArrayOutputStream()
            val ok = working.compress(Bitmap.CompressFormat.JPEG, JPEG_QUALITY, output)
            return if (ok) output.toByteArray() else null
        } catch (_: Throwable) {
            return null
        } finally {
            if (working !== raw && !working.isRecycled) working.recycle()
            if (!raw.isRecycled) raw.recycle()
        }
    }
}