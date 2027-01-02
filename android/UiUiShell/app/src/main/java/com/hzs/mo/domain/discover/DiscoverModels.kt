package com.hzs.mo.domain.discover

/**
 * 发现页模块入口（等价 MOM 0.12.1 DiscoverSection.swift 的 5 个 ModuleEntry）。
 * 第十一轮起子模块内部页面已完整接入：ONE 视频时间线、黄果短剧、JAV、LTX专区、买瓜。
 */
enum class DiscoverModule(
    val id: String,
    val title: String,
    val subtitle: String,
    val icon: String,
    val opticalScale: Double,
    val gateHost: String? = null,
) {
    One(
        id = "one",
        title = "视频时间线",
        subtitle = "ONE 模块 · 全部分类",
        icon = "one",
        opticalScale = 1.08,
    ),
    Huangguo(
        id = "huangguo",
        title = "黄果短剧",
        subtitle = "分类 · 排行 · 专题 · 线路",
        icon = "huangguo",
        opticalScale = 1.10,
    ),
    Jav(
        id = "jav",
        title = "JAV",
        subtitle = "JavRanking · JavPlayPro · JavDay · Jable",
        icon = "jav",
        opticalScale = 1.00,
    ),
    LtxSelect(
        id = "ltxSelect",
        title = "LTX精选",
        subtitle = "javcosmos · 日/周/销量榜 · 磁力 / ed2k · 源站 HLS",
        icon = "ltx",
        opticalScale = 0.95,
    ),
    Ltx(
        id = "ltx",
        title = "LTX专区",
        subtitle = "ltxlib · 磁力 / ed2k · PikPak 秒播",
        icon = "ltx",
        opticalScale = 0.95,
        gateHost = "ltxlib.dpdns.org",
    ),
    BuyGua(
        id = "buygua",
        title = "买瓜",
        subtitle = "51吃瓜 · 图文 · 视频",
        icon = "buygua",
        opticalScale = 0.98,
    );

    companion object {
        fun fromId(id: String): DiscoverModule? = entries.firstOrNull { it.id == id }
    }
}

/** 子模块分类/频道入口（对应上游 HGCategory、OneContentKind、JavCategory、LTX 搜索分类）。 */
data class DiscoverCategory(
    val id: String,
    val label: String,
)

/** 列表卡片（跨模块统一展示字段，来源解析器映射到该结构）。 */
data class DiscoverItem(
    val id: String,
    val title: String,
    val subtitle: String = "",
    val coverUrl: String = "",
    val tags: List<String> = emptyList(),
    val badge: String = "",
    val url: String = "",
    val description: String = "",
    /** ONE 条目发布日期（yyyy-MM-dd），仅 ONE 来源填充；整月归档按日筛选使用。 */
    val publishedDay: String = "",
    /** ONE 归属 model_id（3=影视，6=点播），归档合并后用于本地分类过滤。 */
    val group: String = "",
)

/** 黄果专题（对齐 MOMHuangguo/HuangguoModels.swift 的 HGTopic）。 */
data class DiscoverTopic(
    val slug: String,
    val title: String,
    val countText: String = "",
    val intro: String = "",
    val coverUrl: String = "",
)

/** JAV 首页分区、榜单入口与女优战力榜（对齐 MOMJav/JavRankingModels.swift）。 */
data class JavHomeVideo(
    val id: String,
    val title: String,
    val code: String = "",
    val coverUrl: String = "",
    val url: String = "",
    val score: String = "",
    val badge: String = "",
)

data class JavHomeSection(
    val id: String,
    val title: String,
    val moreUrl: String = "",
    val videos: List<JavHomeVideo> = emptyList(),
    val isRandom: Boolean = false,
)

data class JavRankingLink(
    val slug: String,
    val title: String,
    val badge: String = "",
    val coverUrl: String = "",
    val url: String = "",
)

data class JavActorPreview(
    val slug: String,
    val name: String,
    val score: String = "",
    val specs: String = "",
    val url: String = "",
    val videos: List<JavHomeVideo> = emptyList(),
)

data class JavHomeData(
    val sections: List<JavHomeSection> = emptyList(),
    val rankingLinks: List<JavRankingLink> = emptyList(),
    val actorPreviews: List<JavActorPreview> = emptyList(),
    val discoveryPool: List<JavHomeVideo> = emptyList(),
)

/** 详情页资源动作：打开在线播放/源页、复制磁力/ed2k 链接。 */
data class DiscoverResource(
    val label: String,
    val url: String,
    val kind: String = "link",
)

/** 买瓜正文块：text / image / video / link（link 时 value 为显示文字、url 为 http(s) 目标地址）。 */
data class DiscoverContentBlock(
    val kind: String,
    val value: String,
    val alt: String = "",
    val url: String = "",
)

/** 子模块详情（对应上游 OneArticle 详情、HGDetail、Jav 详情、LTXDetail、BuyGuaDetail）。 */
data class DiscoverDetail(
    val id: String,
    val moduleId: String,
    val title: String,
    val subtitle: String = "",
    val coverUrl: String = "",
    val meta: String = "",
    val synopsis: String = "",
    val pageUrl: String = "",
    val resources: List<DiscoverResource> = emptyList(),
    /** 黄果标签 / 买瓜正文块 / 发布日期（新增字段均有默认值，旧缓存与调用方兼容）。 */
    val tags: List<String> = emptyList(),
    val blocks: List<DiscoverContentBlock> = emptyList(),
    val dateText: String = "",
)

/** 单页结果。 */
data class DiscoverFeed(
    val items: List<DiscoverItem>,
    val page: Int,
    val hasMore: Boolean,
    val totalLabel: String = "",
)

/** 发现页统一失败（中文可读消息）。 */
class DiscoverException(message: String) : IllegalStateException(message)

/** ONE 固定六类标签的当前归档计数（对齐 Swift OneStore.monthCategoryCounts / availableTags）。 */
data class OneTagOption(
    val key: String,
    val label: String,
    val count: Int,
)

/** 当前整月归档（可按日切片）的分类汇总：全部分类总数 + 固定六类中计数大于 0 的标签。 */
data class OneTagSummary(
    val totalCount: Int = 0,
    val options: List<OneTagOption> = emptyList(),
)

/** ONE 账号快照（对齐 Swift OneUser.displayName / accountTitle / accountSubtitle）。 */
data class OneAccount(
    val displayName: String = "游客",
    val id: String = "",
    val title: String = "游客",
    val subtitle: String = "未连接",
    val isGuest: Boolean = true,
)

/** ONE 起播速度设置（对齐 OnePlaybackSettings 的三个开关与默认值）。 */
data class OnePlaybackSettings(
    val hlsPlayback: Boolean = true,
    val showStartupDuration: Boolean = false,
    val fastStart: Boolean = false,
)

/** ONE 详情页完整文章模型（对齐 Swift OneArticle 的全部展示/播放字段）。 */
data class OneDetail(
    val id: Int,
    val modelId: Int = 0,
    val title: String = "",
    val author: String = "",
    val publishedDay: String = "",
    val description: String = "",
    val views: Int = 0,
    val likeNumber: Int = 0,
    val collectionNumber: Int = 0,
    val replyCounts: Int = 0,
    val tags: List<String> = emptyList(),
    val coverUrl: String = "",
    val coverUrls: List<String> = emptyList(),
    val videoLength: String = "",
    val seriesId: Int = 0,
    val vol: Int = 0,
    /** 已按 OneArticle.directVideoPaths 排序、去重并剔除占位视频的相对路径。 */
    val mp4Paths: List<String> = emptyList(),
    /** 已按 H.264 优先选择的 HLS 相对路径（0 或 1 条）。 */
    val hlsPaths: List<String> = emptyList(),
)

/** 一次 ONE 播放候选计划（MP4 先、HLS 兜底；headers 只含 UA / Accept / Referer，不带 token）。 */
data class OnePlaybackPlan(
    val mp4Urls: List<String> = emptyList(),
    val hlsUrls: List<String> = emptyList(),
    val headers: Map<String, String> = emptyMap(),
    val hlsKey: String = "",
) {
    val hasSource: Boolean get() = mp4Urls.isNotEmpty() || hlsUrls.isNotEmpty()
    val preferredMp4: String? get() = mp4Urls.firstOrNull()
}

/** ONE 评论（详情页预览与展开列表使用；images 为去重后的绝对地址）。 */
data class OneCommentItem(
    val id: Int,
    val author: String,
    val text: String,
    val createdDay: String,
    val likes: Int = 0,
    val replyCount: Int = 0,
    val avatarUrl: String = "",
    val images: List<String> = emptyList(),
)

/** ONE 剧集章节（详情页横向剧集条）。 */
data class OneSeriesChapter(
    val id: Int,
    val index: Int,
    val title: String,
    val thumbUrl: String = "",
    val description: String = "",
    val publishedDay: String = "",
)

/** ONE 剧集详情（series/chapters）。 */
data class OneSeriesInfo(
    val title: String,
    val author: String = "",
    val end: Int = 0,
    val chapters: List<OneSeriesChapter> = emptyList(),
)

/** ONE 合集条目（基于全时间线标题搜索 + 相似度过滤）。 */
data class OneCollectionItem(
    val id: String,
    val title: String,
    val coverUrl: String = "",
    val summary: String = "",
    val modelId: Int = 0,
    val author: String = "",
)

/** ONE 合集结果：共享标题前缀 + 相似条目。 */
data class OneCollectionBundle(
    val title: String = "",
    val items: List<OneCollectionItem> = emptyList(),
)
