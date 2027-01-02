package com.hzs.mo.ui.flash

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import java.io.ByteArrayOutputStream

/**
 * 第四十六轮：快闪缩略图在 IO 线程压缩到最长边 420px 的 JPEG，避免主线程 JNI 同步解码原图。
 * 解码失败时返回原始字节，由 native 侧容错处理。
 */
object ThumbnailCodec {
    private const val MAX_SIDE = 420
    private const val JPEG_QUALITY = 80

    fun downscaleForNative(bytes: ByteArray): ByteArray {
        if (bytes.isEmpty()) return bytes
        return runCatching {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
            if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return bytes
            var sample = 1
            while (bounds.outWidth / (sample * 2) >= MAX_SIDE || bounds.outHeight / (sample * 2) >= MAX_SIDE) {
                sample *= 2
            }
            val decoded = BitmapFactory.decodeByteArray(
                bytes, 0, bytes.size, BitmapFactory.Options().apply { inSampleSize = sample },
            ) ?: return bytes
            val bitmap = if (decoded.width > MAX_SIDE || decoded.height > MAX_SIDE) {
                val maxSide = maxOf(decoded.width, decoded.height).toFloat()
                val scale = MAX_SIDE / maxSide
                val width = (decoded.width * scale).toInt().coerceAtLeast(1)
                val height = (decoded.height * scale).toInt().coerceAtLeast(1)
                val scaled = Bitmap.createScaledBitmap(decoded, width, height, true)
                if (scaled !== decoded) decoded.recycle()
                scaled
            } else {
                decoded
            }
            val output = ByteArrayOutputStream(bitmap.byteCount.coerceAtMost(256 * 1024))
            val ok = bitmap.compress(Bitmap.CompressFormat.JPEG, JPEG_QUALITY, output)
            bitmap.recycle()
            if (ok && output.size() > 0) output.toByteArray() else bytes
        }.getOrDefault(bytes)
    }
}
