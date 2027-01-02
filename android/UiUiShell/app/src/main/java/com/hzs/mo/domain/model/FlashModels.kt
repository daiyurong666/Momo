package com.hzs.mo.domain.model

import java.net.URLDecoder
import java.util.Locale

/**
 * 快闪条目（等价 MOM 0.11.9 `MOMFlash/FlashItem.swift`）。
 * 站点是 Next.js 的 RSC 页面，条目以内嵌 JSON 对象形式出现，由 [com.hzs.mo.domain.flash.FlashParser] 逐字段解析。
 */
data class FlashItem(
    val id: Int,
    /** 站点短码（url_cd），用于查询轻量媒体元数据确认标签/动漫归属。 */
    val urlCode: String?,
    val videoUrl: String,
    val thumbUrl: String?,
    /** 时长（秒）。 */
    val duration: Int,
    val account: String?,
    /** 站点记录直接标注的动漫标题；非空即属于动漫内容。 */
    val animeTitle: String?,
    val views: Int,
    val favorites: Int,
) {
    /** 下载文件名使用原文件标题：优先取原始视频 URL 的文件名，空时回退站点编号。 */
    val downloadTitle: String
        get() {
            val file = videoUrl.substringBefore('?').substringAfterLast('/')
            val stem = file.substringBeforeLast('.', file)
            val decoded = try {
                URLDecoder.decode(stem, "UTF-8")
            } catch (_: Exception) {
                stem
            }
            val trimmed = decoded.trim()
            return if (trimmed.isNotEmpty() && trimmed != "/" && trimmed.length > 1) trimmed else "快闪-$id"
        }
}

/** 轻量媒体元数据（/api/media/{url_cd}）。 */
data class FlashMediaTag(
    val tagId: Int,
    val name: String?,
    val nameZhCn: String?,
    val nameZhTw: String?,
    val code: String?,
)

data class FlashMediaMetadata(
    val time: Int?,
    val animeTitle: String?,
    val tags: List<FlashMediaTag>?,
)

/** 快速流快照（Schema v2，12 小时有效）。 */
data class FlashFeedSnapshot(
    val schemaVersion: Int,
    val items: List<FlashItem>,
    val nextPage: Int,
    val savedAtMs: Long,
)

/** Cloud 随机池响应，字段等价 iOS FlashCloudRandomService.fetch。 */
data class FlashCloudRandomPage(
    val items: List<FlashItem>,
    val exhausted: Boolean = false,
    val reset: Boolean = false,
)

/** 元数据判定缓存条目（24 小时有效）。 */
data class FlashFilterCacheEntry(
    val blocked: Boolean,
    val checkedAtMs: Long,
)

/** 当前条目的下载状态（映射为 native 侧 download 0..3）。 */
enum class FlashDownloadState(val nativeValue: Int) {
    Idle(0),
    Downloading(1),
    Done(2),
    Failed(3),
}

/** 快闪条目在 UI 状态中的浅快照：用于解析状态载荷与单元测试断言。 */
fun FlashItem.toPayloadLine(): String =
    "item=$id\t$duration\t$videoUrl\t${thumbUrl.orEmpty()}\t${(account ?: "").replace('\n', ' ').replace('\t', ' ')}"

/** 与 FlashContentFilter 保持一致的最小判断，便于展示层做占位/调试。 */
fun FlashMediaTag.searchableText(): String =
    listOfNotNull(name, nameZhCn, nameZhTw, code)
        .map { it.trim() }
        .filter { it.isNotEmpty() && it.lowercase(Locale.ROOT) != "null" }
        .joinToString(" ")