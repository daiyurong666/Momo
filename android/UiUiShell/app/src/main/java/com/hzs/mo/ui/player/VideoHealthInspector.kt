package com.hzs.mo.ui.player

import android.media.MediaCodecList
import android.media.MediaMetadataRetriever
import java.util.Locale
import kotlin.math.max

/**
 * 第二十六轮：Android 平台等价的 MOMVideoHealth / MOMPlaybackStats 数据源。
 *
 * - 预检编码：MediaMetadataRetriever 读取 mime / 分辨率 / 帧率 / 文件码率 / 旋转，
 *   并对照 MediaCodecList 判断设备是否真的有该 mime 的解码器；没有则交给 ViewModel 走同源候选切换。
 * - 黑帧健康：对离屏 EGL 回传的 RGBA 帧抽样计算平均亮度，持续黑屏由 ViewModel 计数判定。
 * 纯函数（mime 归一化、解码器匹配、亮度采样）可在 JVM 单测直接验证。
 */
object VideoHealthInspector {
    const val UNKNOWN_LUMA: Double = -1.0

    data class Inspection(
        val mime: String,
        val width: Int,
        val height: Int,
        val rotationDegrees: Int,
        val fps: Float,
        val bitrateKbps: Int,
        val unsupportedReason: String?,
    )

    fun normalizeMime(mime: String?): String =
        mime?.substringBefore(';')?.trim()?.lowercase(Locale.ROOT).orEmpty()

    fun hasDecoderFor(mime: String, decoderMimes: Collection<String>): Boolean {
        val target = normalizeMime(mime)
        if (target.isEmpty()) return true
        return decoderMimes.any { normalizeMime(it) == target }
    }

    /**
     * 抽样平均亮度（0..255）。输入为 RGBA8888 帧，忽略 alpha < 128 的透明像素；
     * 没有可采样不透明像素时返回 [UNKNOWN_LUMA]，不把透明帧误判成黑屏。
     */
    fun luminanceOf(rgba: ByteArray): Double {
        val bytesPerPixel = 4
        val pixels = rgba.size / bytesPerPixel
        if (pixels <= 0) return UNKNOWN_LUMA
        val step = max(1, pixels / 2048)
        var sum = 0.0
        var count = 0
        var p = 0
        while (p < pixels) {
            val i = p * bytesPerPixel
            val a = rgba[i + 3].toInt() and 0xFF
            if (a >= 128) {
                val r = rgba[i].toInt() and 0xFF
                val g = rgba[i + 1].toInt() and 0xFF
                val b = rgba[i + 2].toInt() and 0xFF
                sum += 0.2126 * r + 0.7152 * g + 0.0722 * b
                count += 1
            }
            p += step
        }
        return if (count == 0) UNKNOWN_LUMA else sum / count
    }

    fun inspect(url: String, headers: Map<String, String>): Inspection? {
        if (url.isBlank()) return null
        val retriever = MediaMetadataRetriever()
        return try {
            if (headers.isEmpty()) retriever.setDataSource(url) else retriever.setDataSource(url, headers)
            val mime = normalizeMime(retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_MIMETYPE))
            val width = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)?.toIntOrNull() ?: 0
            val height = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toIntOrNull() ?: 0
            val rotation = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toIntOrNull() ?: 0
            val fps = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_CAPTURE_FRAMERATE)?.toFloatOrNull() ?: 0f
            val bitrate = (retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_BITRATE)?.toLongOrNull() ?: 0L) / 1000L
            val decoderMimes = runCatching {
                MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos
                    .filter { info -> !info.isEncoder && info.supportedTypes.isNotEmpty() }
                    .flatMap { it.supportedTypes.toList() }
            }.getOrDefault(emptyList())
            val unsupported = if (mime.isNotEmpty() && !hasDecoderFor(mime, decoderMimes)) {
                "设备缺少 $mime 解码器"
            } else null
            Inspection(mime, width, height, rotation, fps, bitrate.coerceAtLeast(0).toInt(), unsupported)
        } catch (_: Throwable) {
            null
        } finally {
            runCatching { retriever.release() }
        }
    }
}
