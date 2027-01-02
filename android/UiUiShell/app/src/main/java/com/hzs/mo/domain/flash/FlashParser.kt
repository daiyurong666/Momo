package com.hzs.mo.domain.flash

import com.hzs.mo.domain.model.FlashItem

/**
 * 快闪页面 HTML 解析（等价移植 MOM 0.11.9 `MOMFlash/FlashItem.swift` 的 `FlashParser`）。
 *
 * HTML 里的双引号被转义成 `\"`，先还原；以 `"id":123,"url_cd":` 作为一条记录的开头切块，
 * 再逐字段用正则取第一个捕获组。纯 Kotlin、无 Android 依赖，可直接跑 JVM 单测。
 */
object FlashParser {

    private val unescapedQuote = Regex("\\\\\"")
    private val headPattern = Regex("\"id\":(\\d+),\"url_cd\":")
    private val videoPattern = Regex("\"url\":\"(https://video\\.twimg\\.com/[^\"]+)\"")
    private val timePattern = Regex("\"time\":(\\d+),")
    private val thumbPattern = Regex("\"thumbnail\":\"(https://pbs\\.twimg\\.com/[^\"]+)\"")
    private val accountPattern = Regex("\"tweet_account\":\"([^\"]+)\"")
    private val urlCodePattern = Regex("\"url_cd\":\"([^\"]+)\"")
    private val animeTitlePattern = Regex("\"anime_title\":\"((?:[^\"\\\\]|\\\\.)*)\"")
    private val pvPattern = Regex("\"pv\":\"?(\\d+)\"?")
    private val favoritePattern = Regex("\"favorite\":\"?(\\d+)\"?")

    private const val LAST_CHUNK_WINDOW = 4000

    fun parse(html: String): List<FlashItem> {
        val text = unescapedQuote.replace(html, "\"")
        val heads = headPattern.findAll(text).map { it.range.first to it.groupValues[1].toIntOrNull() }.toList()
        if (heads.isEmpty()) {
            return emptyList()
        }
        val seen = HashSet<Int>()
        val items = ArrayList<FlashItem>()
        for ((i, head) in heads.withIndex()) {
            val (start, id) = head
            if (id == null || !seen.add(id)) {
                continue
            }
            val limit = if (i + 1 < heads.size) {
                heads[i + 1].first
            } else {
                minOf(text.length, start + LAST_CHUNK_WINDOW)
            }
            if (limit <= start) {
                continue
            }
            val chunk = text.substring(start, limit)
            val video = field(videoPattern, chunk) ?: continue
            val secs = field(timePattern, chunk)?.toIntOrNull() ?: 0
            val thumb = field(thumbPattern, chunk)
            val account = field(accountPattern, chunk)
            val urlCode = field(urlCodePattern, chunk)
            val animeTitle = field(animeTitlePattern, chunk)
            val pv = field(pvPattern, chunk)?.toIntOrNull() ?: 0
            val fav = field(favoritePattern, chunk)?.toIntOrNull() ?: 0
            items.add(
                FlashItem(
                    id = id,
                    urlCode = normalizedOptional(urlCode),
                    videoUrl = video,
                    thumbUrl = normalizedOptional(thumb),
                    duration = secs,
                    account = normalizedOptional(account),
                    animeTitle = normalizedOptional(animeTitle),
                    views = pv,
                    favorites = fav,
                )
            )
        }
        return items
    }

    private fun field(pattern: Regex, text: String): String? {
        val match = pattern.find(text) ?: return null
        val value = match.groupValues.getOrNull(1) ?: return null
        return value.ifEmpty { null }
    }

    internal fun normalizedOptional(value: String?): String? {
        if (value == null) return null
        val trimmed = value.trim()
        if (trimmed.isEmpty() || trimmed.lowercase() == "null") return null
        return trimmed
    }
}