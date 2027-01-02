package com.hzs.mo.data.discover

/** JavPlayPro PNG/JPLP/JPVR 尾包解包；网关与清晰度探测共用同一格式实现。 */
internal object JavContainer {
    fun extractPayload(data: ByteArray, magic: String): ByteArray? {
        val marker = magic.toByteArray(Charsets.US_ASCII)
        var location = -1
        outer@ for (i in 0..(data.size - marker.size)) {
            for (j in marker.indices) {
                if (data[i + j] != marker[j]) continue@outer
            }
            location = i
            break
        }
        if (location < 0 || location + 16 > data.size) return null
        val declared = (
            (data[location + 8].toLong() and 0xFF) or
                ((data[location + 9].toLong() and 0xFF) shl 8) or
                ((data[location + 10].toLong() and 0xFF) shl 16) or
                ((data[location + 11].toLong() and 0xFF) shl 24)
            ).toInt()
        val offset = location + 16
        val available = data.size - offset
        val length = if (declared > 0) minOf(declared, available) else available
        if (length <= 0) return null
        return data.copyOfRange(offset, offset + length)
    }
}
