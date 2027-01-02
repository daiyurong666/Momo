package com.hzs.mo.domain.subscription

/** 订阅类型：Hub（JSON 订阅包）与 BOX（WeBox JS / 来源合集）严格隔离，不混用存储、解析与播放。 */
enum class SubscriptionKind(val wireName: String, val formatLabel: String) {
    Hub("hub", "JSON"),
    Box("box", "BOX");

    companion object {
        fun fromWireName(value: String?): SubscriptionKind? = entries.firstOrNull { it.wireName == value }
    }
}

/** 订阅包内声明的网络来源（离线展示与过门链路预判用）。 */
data class SubscriptionSource(
    val name: String,
    val url: String,
    val type: String = "js",
)

/**
 * 已导入订阅的统一索引记录。
 * 字段对齐 MOMHub.ImportedSubscription 与 MOMBox.BOXSubscription 的可展示信息，并用 [kind] 隔离两侧。
 */
data class SubscriptionRecord(
    val id: String,
    val kind: SubscriptionKind,
    val name: String,
    val version: String,
    val summary: String,
    val author: String,
    val tags: List<String>,
    val fileName: String,
    val importedAt: Long,
    val moduleIds: List<String> = emptyList(),
    val sourceCount: Int = 0,
    val sources: List<SubscriptionSource> = emptyList(),
    val runtimeKind: String = "",
) {
    val formatLabel: String get() = kind.formatLabel

    /** 需要过门能力的来源（目前为 LTX 的 ltxlib 域名；按 host 匹配，大小写不敏感）。 */
    fun gateCandidateUrl(): String? {
        val all = sources.map { it.url } + listOf("https://$name")
        for (raw in all) {
            val lower = raw.lowercase()
            if ("ltxlib.dpdns.org" in lower) return raw
        }
        return null
    }
}

/** 解析/导入错误的中文可读消息。 */
class SubscriptionParseException(message: String) : IllegalArgumentException(message)

/** 订阅导入结果：成功返回记录，失败返回中文错误。 */
sealed interface SubscriptionImportResult {
    data class Success(val record: SubscriptionRecord) : SubscriptionImportResult
    data class Failure(val message: String) : SubscriptionImportResult
}

/** Hub 包内频道（manifest.catalog.channels）。 */
data class HubChannel(
    val id: String,
    val name: String,
    val kind: String = "video",
)

/** 解码后的 Hub 订阅包（保留上游 HubStore.decodedPackage 需要的字段）。 */
data class DecodedHubPackage(
    val id: String,
    val name: String,
    val version: String,
    val description: String,
    val author: String,
    val apiVersion: String,
    val baseUrl: String,
    val origins: List<String>,
    val mediaOrigins: List<String>,
    val publishOrigins: List<String>,
    val networkMode: String,
    val channels: List<HubChannel>,
    val supportsSearch: Boolean,
    val supportsPosts: Boolean,
    val isPostFirstSource: Boolean,
    val code: String,
)

/** 解码后的 BOX 订阅：单 JS 内容源或来源合集（每条来源对应一个可单独安装/运行的模块）。 */
sealed interface DecodedBoxPackage {
    data class SingleSource(
        val moduleId: String,
        val title: String,
        val code: String,
    ) : DecodedBoxPackage

    data class Collection(
        val name: String,
        val sources: List<SubscriptionSource>,
    ) : DecodedBoxPackage
}

/** 订阅广场条目（HubCatalogClient.fetchSources 的展示模型）。 */
data class HubCatalogEntry(
    val id: String,
    val name: String,
    val author: String,
    val version: String,
    val summary: String,
    val tags: List<String>,
    val path: String,
    val installed: Boolean,
    val unlockCost: Int = 10,
)

/** Hub 来源页统一条目（对齐 HubModels.HubItem 的字段别名与去重键）。 */
data class HubItem(
    val id: String,
    val title: String,
    val cover: String = "",
    val tags: List<String> = emptyList(),
    val score: Double = 0.0,
    val episodeCount: Int = 1,
    val cateName: String = "",
    val subtitle: String = "",
    val metricLabel: String = "",
    val metricValue: String = "",
    val kind: String = "video",
    val seriesId: String = "",
    val season: Int = 0,
    val author: String = "",
) {
    val isPost: Boolean get() = kind == "post"
    val uid: String get() = if (isPost) "post:$id" else "video:$id"
}

/** Hub 来源页分页结果（对齐 HubModels.HubPage）。 */
data class HubPage(
    val items: List<HubItem>,
    val page: Int,
    val pages: Int,
    val total: Int,
    val hasMore: Boolean,
)

/** Hub 播放解析结果（对齐 MOMHub/HubModels.swift 的 HubPlayback）。 */
data class HubPlayback(
    val videoUrl: String,
    val streams: Map<String, String> = emptyMap(),
    val headers: Map<String, String> = emptyMap(),
    val title: String = "",
    val episode: Int = 1,
    val poster: String = "",
    /** `playback` 返回的 `playlist` / `playlistHevc` 内联 m3u8 文本；非空时经回环网关直接提供 index.m3u8。 */
    val inlinePlaylist: String = "",
    /** 内联 m3u8 相对分片的基准地址（playlistBaseUrl / playlist_base_url / referer）。 */
    val inlineBaseUrl: String = "",
)

/** Hub 详情解析（对齐 HubModels.HubDetail）。 */
data class HubDetail(
    val item: HubItem,
    val description: String,
    val episodes: List<Pair<Int, String>>,
    val createdAt: String = "",
    val ratingText: String = "",
    val kind: String = "video",
    /** 图文详情正文中的图片（images/image_urls/media 与 HTML `<img src>` 去重合并），顺序与 Swift HubPostDetail.images 一致。 */
    val images: List<String> = emptyList(),
    /** 图文详情内嵌视频 URL（media[].kind=video）。 */
    val videos: List<String> = emptyList(),
    /** Hub 详情接口返回的相关推荐（runtime.call("related") / detail.related）。 */
    val related: List<HubItem> = emptyList(),
    /** 对齐 HubDetail.seasons：源声明的季/续作列表，配合当前 item 生成季切换条。 */
    val seasons: List<HubItem> = emptyList(),
)
