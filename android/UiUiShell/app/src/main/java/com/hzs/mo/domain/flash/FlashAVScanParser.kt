package com.hzs.mo.domain.flash

import com.hzs.mo.domain.model.FlashAVScanFrame
import com.hzs.mo.domain.model.FlashAVScanResult

/** avscan 识图响应解析与错误文案（与 MOM 0.12.1 FlashAVScan.swift 等价，纯 Kotlin 可单测）。 */
object FlashAVScanParser {

    const val BASE_URL = "https://www.avscan.cc"

    fun parse(data: String, baseUrl: String = BASE_URL): List<FlashAVScanResult> {
        // 与 Swift FlashAVScanClient.parseResults 一致：非对象 JSON 视为无识别结果（返回空列表）。
        val root = MiniJson.parseOrNull(data) as? Map<*, *> ?: return emptyList()
        val rows: List<*> = when {
            root["results"] is List<*> -> root["results"] as List<*>
            (root["data"] as? Map<*, *>)?.get("results") is List<*> ->
                (root["data"] as Map<*, *>)["results"] as List<*>
            else -> emptyList<Any?>()
        }
        val seen = HashSet<String>()
        val results = ArrayList<FlashAVScanResult>()
        for (raw in rows) {
            val row = raw as? Map<*, *> ?: continue
            val code = stringValue(row["video_code"] ?: row["code"]).trim()
            if (code.isEmpty() || !seen.add(code)) continue
            val best = doubleValue(row["best_similarity"] ?: row["similarity"])
            val frameRows = row["frames"] as? List<*> ?: emptyList<Any?>()
            val frames = ArrayList<FlashAVScanFrame>()
            val frameSeen = HashSet<String>()
            for (frameRaw in frameRows) {
                val frame = frameRaw as? Map<*, *> ?: continue
                val imageName = stringValue(frame["image_name"] ?: frame["name"])
                val thumb = absoluteThumb(stringValue(frame["thumb"] ?: frame["thumb_url"] ?: frame["image"]), baseUrl)
                if (thumb.isEmpty() || imageName.isEmpty()) continue
                val key = "$imageName|$thumb"
                if (!frameSeen.add(key)) continue
                frames.add(
                    FlashAVScanFrame(
                        imageName = imageName,
                        similarity = doubleValue(frame["similarity"]),
                        thumbUrl = thumb,
                        timestampText = timestampText(imageName),
                    )
                )
            }
            results.add(
                FlashAVScanResult(
                    videoCode = code,
                    bestSimilarity = if (best > 0.0) best else (frames.firstOrNull()?.similarity ?: 0.0),
                    frames = frames,
                )
            )
        }
        return results
    }

    fun errorDetail(data: String): String {
        val root = MiniJson.parseOrNull(data) as? Map<*, *> ?: return ""
        for (key in listOf("detail", "error", "message", "msg")) {
            val text = root[key] as? String
            if (!text.isNullOrBlank()) return text.trim()
        }
        return ""
    }

    fun normalizeError(status: Int, detail: String): String = when {
        status == 429 -> "识图请求过于频繁（HTTP 429），请稍后重试"
        status !in 200..299 -> detail.ifEmpty { "avscan 识图服务返回 HTTP $status" }
        else -> ""
    }

    private fun absoluteThumb(raw: String, baseUrl: String): String {
        val value = raw.trim()
        if (value.isEmpty()) return ""
        val lower = value.lowercase()
        if (lower.startsWith("https://") || lower.startsWith("http://")) return value
        return if (value.startsWith("/")) baseUrl + value else "$baseUrl/$value"
    }

    fun timestampText(imageName: String): String {
        val fileName = imageName.substringAfterLast('/')
        val dot = fileName.lastIndexOf('.')
        val stem = if (dot > 0) fileName.substring(0, dot) else fileName
        val underscore = stem.lastIndexOf('_')
        if (underscore < 0) return ""
        val parts = stem.substring(underscore + 1).split('-')
        if (parts.size < 2 || parts.any { it.toIntOrNull() == null }) return ""
        return parts.joinToString(":")
    }

    private fun stringValue(any: Any?): String = when (any) {
        null -> ""
        is String -> any
        is Number -> if (any.toDouble() % 1.0 == 0.0) any.toLong().toString() else any.toString()
        else -> ""
    }

    private fun doubleValue(any: Any?): Double = when (any) {
        is Number -> any.toDouble()
        is String -> any.toDoubleOrNull() ?: 0.0
        else -> 0.0
    }
}