package com.hzs.mo.data.discover

import java.net.URI
import java.net.URL
import java.util.Locale

/**
 * 正片线路真实清晰度探测：HLS RESOLUTION、MPEG-TS/Annex-B H.264 SPS、MP4 tkhd/avcC、
 * JPLP/JPVR 容器。失败返回 null，由界面保留未知标签，不编造清晰度。
 */
object JavQualityProbe {
    data class Dimensions(val width: Int, val height: Int)

    fun label(width: Int, height: Int): String {
        if (height <= 0) return ""
        if (height >= 2160) return "4K"
        return when (height) {
            1440 -> "1440P"
            1080 -> "1080P"
            720 -> "720P"
            480 -> "480P"
            360 -> "360P"
            else -> "${height}P"
        }
    }

    fun inferredLabel(text: String): String? {
        val upper = text.uppercase(Locale.ROOT)
        if ("4K" in upper || "2160P" in upper) return "4K"
        return listOf("1440P", "1080P", "720P", "480P", "360P").firstOrNull(upper::contains)
    }

    /** 同步阻塞实现；调用方必须在 IO 调度器执行，与 iOS async 版本一样不占用 UI 线程。 */
    fun probeStream(
        url: String,
        kind: String,
        container: String,
        headers: Map<String, String>,
        timeoutMs: Int = 5_000,
    ): String? {
        val extension = pathExtension(url)
        val lowerKind = kind.lowercase(Locale.ROOT)
        val lowerContainer = container.lowercase(Locale.ROOT)
        if (lowerContainer == "jplp" || extension in listOf("jplp", "jpvr", "png")) {
            return probeContainer(url, headers, timeoutMs)
        }
        if (lowerKind in listOf("m3u8", "hls", "m3u") || extension == "m3u8") {
            return probeHls(url, headers, timeoutMs)
        }
        val data = fetchBytes(url, headers, "bytes=0-262143", timeoutMs, MEDIA_PROBE_LIMIT)
        val dimensions = resolutionFromMedia(data) ?: return null
        return label(dimensions.width, dimensions.height)
    }

    private fun probeContainer(url: String, headers: Map<String, String>, timeoutMs: Int): String? {
        val data = fetchBytes(url, headers, "bytes=0-262143", timeoutMs, MEDIA_PROBE_LIMIT)
        if (data.isEmpty()) return null
        val playlist = JavContainer.extractPayload(data, "JPLP")
        if (playlist != null) {
            val text = String(playlist, Charsets.UTF_8)
            if ("#EXTM3U" in text.uppercase(Locale.ROOT)) return probePlaylistText(text, url, headers, timeoutMs)
        }
        val payload = JavContainer.extractPayload(data, "JPVR")
        val dimensions = (if (payload != null) resolutionFromMedia(payload) else null) ?: resolutionFromMedia(data)
        return dimensions?.let { label(it.width, it.height) }
    }

    private fun probeHls(url: String, headers: Map<String, String>, timeoutMs: Int): String? {
        val data = fetchBytes(url, headers, null, timeoutMs, PLAYLIST_PROBE_LIMIT)
        if (data.isEmpty()) return null
        val text = String(data, Charsets.UTF_8)
        if ("#EXTM3U" !in text.uppercase(Locale.ROOT)) return null
        return probePlaylistText(text, url, headers, timeoutMs)
    }

    private fun probePlaylistText(text: String, baseUrl: String, headers: Map<String, String>, timeoutMs: Int): String? {
        var firstSegment: String? = null
        var bestHeight = 0
        text.lineSequence().map(String::trim).forEach { line ->
            if (line.startsWith("#EXT-X-STREAM-INF", ignoreCase = true)) {
                resolutionHeight(line)?.let { bestHeight = maxOf(bestHeight, it) }
            } else if (line.isNotEmpty() && !line.startsWith("#") && firstSegment == null) {
                firstSegment = line
            }
        }
        if (bestHeight > 0) return label(0, bestHeight)
        val segment = firstSegment ?: return null
        val segmentUrl = runCatching { URL(URL(baseUrl), segment).toString() }.getOrNull() ?: return null
        val data = fetchBytes(segmentUrl, headers, "bytes=0-262143", timeoutMs, MEDIA_PROBE_LIMIT)
        val payload = JavContainer.extractPayload(data, "JPVR")
        val dimensions = (if (payload != null) resolutionFromMedia(payload) else null) ?: resolutionFromMedia(data)
        return dimensions?.let { label(it.width, it.height) }
    }

    private fun resolutionHeight(line: String): Int? {
        val match = Regex("RESOLUTION=", RegexOption.IGNORE_CASE).find(line) ?: return null
        val token = line.substring(match.range.last + 1).takeWhile { it != ',' && it != '"' && !it.isWhitespace() }
        val parts = token.lowercase(Locale.ROOT).split('x')
        val height = parts.getOrNull(1)?.toIntOrNull() ?: return null
        return height.takeIf { it > 0 }
    }

    private fun fetchBytes(
        url: String,
        headers: Map<String, String>,
        range: String?,
        timeoutMs: Int,
        limit: Int,
    ): ByteArray {
        val requestHeaders = LinkedHashMap<String, String>()
        requestHeaders["User-Agent"] = "Mozilla/5.0 (Linux; Android 16; Pixel 9) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36"
        requestHeaders["Accept"] = "*/*"
        requestHeaders.putAll(headers)
        if (range != null) requestHeaders["Range"] = range
        return runCatching { DomainHttp.getBytes(url, requestHeaders, timeoutMs, limit) }.getOrDefault(ByteArray(0))
    }

    private fun pathExtension(url: String): String {
        val path = runCatching { URI(url).path }.getOrNull().orEmpty()
        val name = path.substringAfterLast('/')
        return if ('.' in name) name.substringAfterLast('.').lowercase(Locale.ROOT) else ""
    }

    fun resolutionFromMedia(data: ByteArray): Dimensions? {
        if (data.size >= 5) {
            var index = 0
            while (index + 4 < data.size) {
                if (data.u(0 + index) == 0 && data.u(index + 1) == 0) {
                    val startCodeLength = when {
                        data.u(index + 2) == 1 -> 3
                        data.u(index + 2) == 0 && data.u(index + 3) == 1 -> 4
                        else -> {
                            index += 1
                            continue
                        }
                    }
                    val nalStart = index + startCodeLength
                    if (nalStart < data.size && data.u(nalStart) == 0x67) {
                        var end = nalStart + 1
                        while (end + 3 < data.size) {
                            if (data.u(end) == 0 && data.u(end + 1) == 0 &&
                                (data.u(end + 2) == 1 || (data.u(end + 2) == 0 && data.u(end + 3) == 1))
                            ) break
                            end += 1
                        }
                        val nal = data.copyOfRange(nalStart + 1, minOf(end, data.size))
                        h264SPSDimensions(nal)?.let { return it }
                    }
                }
                index += 1
            }
        }
        return tkhdDimensions(data) ?: avcCDimensions(data)
    }

    private fun tkhdDimensions(bytes: ByteArray): Dimensions? {
        val marker = byteArrayOf(0x74, 0x6B, 0x68, 0x64)
        var index = 0
        while (index + 8 < bytes.size) {
            if (bytes.matchesAt(index, marker)) {
                val boxStart = index + 4
                if (boxStart + 4 >= bytes.size) return null
                val version = bytes.u(boxStart)
                var offset = boxStart + 4 + if (version == 1) 32 else 20
                offset += 8 + 2 + 2 + 2 + 2 + 36
                if (offset + 8 > bytes.size) return null
                val width = bytes.u32(offset) ushr 16
                val height = bytes.u32(offset + 4) ushr 16
                if (width > 0 && height > 0 && width <= 8192 && height <= 8192) {
                    return Dimensions(width.toInt(), height.toInt())
                }
            }
            index += 1
        }
        return null
    }

    private fun avcCDimensions(bytes: ByteArray): Dimensions? {
        val marker = byteArrayOf(0x61, 0x76, 0x63, 0x43)
        var index = 0
        while (index + 8 < bytes.size) {
            if (bytes.matchesAt(index, marker)) {
                val config = index + 4
                if (config + 8 > bytes.size) return null
                val spsLength = (bytes.u(config + 6) shl 8) or bytes.u(config + 7)
                val spsStart = config + 8
                if (spsLength <= 4 || spsStart + spsLength > bytes.size) return null
                h264SPSDimensions(bytes.copyOfRange(spsStart + 1, spsStart + spsLength))?.let { return it }
            }
            index += 1
        }
        return null
    }

    private class BitReader(private val bytes: ByteArray) {
        private var bitIndex = 0

        fun readBit(): Int {
            if (bitIndex >= bytes.size * 8) return 0
            val value = (bytes.u(bitIndex / 8) ushr (7 - bitIndex % 8)) and 1
            bitIndex += 1
            return value
        }

        fun readBits(count: Int): Int {
            var value = 0
            repeat(count.coerceAtLeast(0)) { value = (value shl 1) or readBit() }
            return value
        }

        fun readUE(): Int {
            var leadingZeros = 0
            while (readBit() == 0 && leadingZeros < 31) leadingZeros += 1
            if (leadingZeros <= 0 || leadingZeros >= 31) return 0
            return (1 shl leadingZeros) - 1 + readBits(leadingZeros)
        }

        fun readSE(): Int {
            val code = readUE()
            val magnitude = (code + 1) / 2
            return if (code % 2 == 0) -magnitude else magnitude
        }
    }

    private fun strippedEmulationPrevention(nal: ByteArray): ByteArray {
        val result = ArrayList<Byte>(nal.size)
        var zeroCount = 0
        for (byte in nal) {
            if (zeroCount >= 2 && byte.toInt() == 0x03) {
                zeroCount = 0
                continue
            }
            result.add(byte)
            zeroCount = if (byte.toInt() == 0) zeroCount + 1 else 0
        }
        return ByteArray(result.size, result::get)
    }

    fun h264SPSDimensions(rawNAL: ByteArray): Dimensions? {
        val rbsp = strippedEmulationPrevention(rawNAL)
        if (rbsp.size < 4) return null
        val reader = BitReader(rbsp)
        val profileIDC = reader.readBits(8)
        reader.readBits(8)
        reader.readBits(8)
        reader.readUE()
        var chromaFormatIDC = 1
        var separateColourPlane = false
        if (profileIDC in listOf(100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135)) {
            chromaFormatIDC = reader.readUE()
            if (chromaFormatIDC == 3) separateColourPlane = reader.readBit() == 1
            reader.readUE()
            reader.readUE()
            reader.readBit()
            if (reader.readBit() == 1) {
                val count = if (chromaFormatIDC != 3) 8 else 12
                for (index in 0 until count) {
                    if (reader.readBit() == 1) {
                        val size = if (index < 6) 16 else 64
                        var lastScale = 8
                        var nextScale = 8
                        repeat(size) {
                            if (nextScale != 0) nextScale = (lastScale + reader.readSE() + 256) % 256
                            lastScale = if (nextScale == 0) lastScale else nextScale
                        }
                    }
                }
            }
        }
        reader.readUE()
        when (reader.readUE()) {
            0 -> reader.readUE()
            1 -> {
                reader.readBit()
                reader.readSE()
                reader.readSE()
                repeat(reader.readUE().coerceAtMost(256)) { reader.readSE() }
            }
        }
        reader.readUE()
        reader.readBit()
        val widthMbs = reader.readUE() + 1
        val heightMapUnits = reader.readUE() + 1
        val frameMbsOnly = reader.readBit()
        if (frameMbsOnly == 0) reader.readBit()
        reader.readBit()
        var cropLeft = 0
        var cropRight = 0
        var cropTop = 0
        var cropBottom = 0
        if (reader.readBit() == 1) {
            cropLeft = reader.readUE()
            cropRight = reader.readUE()
            cropTop = reader.readUE()
            cropBottom = reader.readUE()
        }
        val chromaArrayType = if (separateColourPlane) 0 else chromaFormatIDC
        val cropUnitX: Int
        val cropUnitY: Int
        if (chromaArrayType == 0) {
            cropUnitX = 1
            cropUnitY = 2 - frameMbsOnly
        } else {
            val subWidthC = if (chromaFormatIDC == 1 || chromaFormatIDC == 2) 2 else 1
            val subHeightC = if (chromaFormatIDC == 1) 2 else 1
            cropUnitX = subWidthC
            cropUnitY = subHeightC * (2 - frameMbsOnly)
        }
        val width = widthMbs * 16 - (cropLeft + cropRight) * cropUnitX
        val height = (2 - frameMbsOnly) * heightMapUnits * 16 - (cropTop + cropBottom) * cropUnitY
        if (width <= 0 || height <= 0 || width > 8192 || height > 8192) return null
        return Dimensions(width, height)
    }

    private fun ByteArray.u(index: Int): Int = this[index].toInt() and 0xFF
    private fun ByteArray.u32(index: Int): Long =
        (u(index).toLong() shl 24) or (u(index + 1).toLong() shl 16) or
            (u(index + 2).toLong() shl 8) or u(index + 3).toLong()
    private fun ByteArray.matchesAt(index: Int, marker: ByteArray): Boolean {
        if (index < 0 || index + marker.size > size) return false
        return marker.indices.all { this[index + it] == marker[it] }
    }

    private const val MEDIA_PROBE_LIMIT = 256 * 1024
    private const val PLAYLIST_PROBE_LIMIT = 3 * 1024 * 1024
}
