package com.hzs.mo.domain.flash

import com.hzs.mo.domain.model.FlashItem
import com.hzs.mo.domain.model.FlashMediaMetadata
import com.hzs.mo.domain.model.FlashMediaTag
import com.hzs.mo.domain.model.searchableText
import java.util.Locale

/**
 * 快闪内容过滤规则（等价移植 MOM 0.11.9 `FlashItem.swift` 的 `FlashContentFilter`）。
 *
 * 规则：时长必须大于 20 秒（20 秒及以下全部剔除），并剔除动漫、动画内容。
 * 动漫/动画判定同时覆盖：列表 anime_title、账号关键词、媒体元数据 anime_title、站点动漫标签（tag_id = 7）
 * 与标签文字关键词。
 */
object FlashContentFilter {

    const val MINIMUM_EXCLUSIVE_DURATION = 20

    /** 站点“动漫 / 二次元”分类标签 ID。 */
    val ANIME_TAG_IDS: Set<Int> = setOf(7)

    /** 账号名/标签名/标题命中的动漫、动画关键词。 */
    val ANIME_KEYWORDS: List<String> = listOf(
        "anime",
        "animation",
        "animated",
        "cartoon",
        "hentai",
        "mmd",
        "3dcg",
        "2dcg",
        "acg",
        "动漫",
        "动画",
        "二次元",
        "里番",
        "アニメ",
    )

    /** 仅凭列表字段即可完成的过滤：时长 > 20 秒，且列表未标注动漫或命中动漫关键词。 */
    fun allowsBeforeMetadata(item: FlashItem): Boolean {
        if (item.duration <= MINIMUM_EXCLUSIVE_DURATION) {
            return false
        }
        normalized(item.animeTitle)?.let { if (containsAnimeKeyword(it)) return false }
        normalized(item.account)?.let { if (containsAnimeKeyword(it)) return false }
        return true
    }

    /** 解析 /api/media/{url_cd} 返回的轻量 JSON；非 JSON 对象或解析失败返回 null。 */
    fun parseMetadata(json: String): FlashMediaMetadata? {
        val root = MiniJson.parseOrNull(json) as? Map<*, *> ?: return null
        val time = (root["time"] as? Number)?.toInt()
        val animeTitle = root["anime_title"] as? String
        val tags = (root["tags"] as? List<*>)?.mapNotNull { raw ->
            val tag = raw as? Map<*, *> ?: return@mapNotNull null
            val id = (tag["tag_id"] as? Number)?.toInt() ?: return@mapNotNull null
            FlashMediaTag(
                tagId = id,
                name = tag["name"] as? String,
                nameZhCn = tag["name_zh_cn"] as? String,
                nameZhTw = tag["name_zh_tw"] as? String,
                code = tag["code"] as? String,
            )
        }
        return FlashMediaMetadata(time = time, animeTitle = animeTitle, tags = tags)
    }

    /** 元数据判定：时长为 20 秒及以下、带 anime_title、或带站点动漫标签/动漫关键词标签均视为应过滤。 */
    fun isBlocked(metadata: FlashMediaMetadata): Boolean {
        metadata.time?.let { if (it <= MINIMUM_EXCLUSIVE_DURATION) return true }
        normalized(metadata.animeTitle)?.let { if (containsAnimeKeyword(it)) return true }
        for (tag in metadata.tags.orEmpty()) {
            if (tag.tagId in ANIME_TAG_IDS) {
                return true
            }
            if (containsAnimeKeyword(tag.searchableText())) {
                return true
            }
        }
        return false
    }

    fun containsAnimeKeyword(raw: String): Boolean {
        val lower = raw.lowercase(Locale.ROOT)
        return ANIME_KEYWORDS.any { lower.contains(it) }
    }

    /** 元数据查询地址：https://pektino.com/api/media/{url_cd}（url_cd 按 URL path 规则编码）。 */
    fun metadataUrl(code: String): String {
        val encoded = code.replace(" ", "%20")
        return "https://pektino.com/api/media/$encoded"
    }

    private fun normalized(value: String?): String? {
        if (value == null) return null
        val trimmed = value.trim()
        if (trimmed.isEmpty() || trimmed.lowercase(Locale.ROOT) == "null") return null
        return trimmed
    }
}