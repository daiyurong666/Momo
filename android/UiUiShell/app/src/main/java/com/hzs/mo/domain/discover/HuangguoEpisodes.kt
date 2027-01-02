package com.hzs.mo.domain.discover

/**
 * 黄果短剧选集延伸能力（对齐 MOM 0.12.1 `HGDetailStore.orderedEpisodes` / `toggleEpisodeOrder` /
 * `toggleAutoNext` 与 `MOMPlayerView` 的 `currentEpisode < totalEpisodes` 自动下一集语义）。
 */
object HuangguoEpisodes {
    const val PREFS_NAME = "mom_huangguo_prefs"
    const val AUTO_NEXT_KEY = "PeachHuangguo.autoNext"

    /** 解析分集编号：`huangguo://video/<id>/<ep>` 优先，其次从“第 N 集”标签提取。 */
    fun episodeNumber(resource: DiscoverResource): Int? {
        if (resource.kind != "episode" && !resource.url.startsWith("huangguo://")) return null
        val url = resource.url.trim()
        if (url.startsWith("huangguo://video/")) {
            val tail = url.substringAfterLast('/').substringBefore('?').substringBefore('#')
            tail.toIntOrNull()?.takeIf { it > 0 }?.let { return it }
        }
        val fromLabel = Regex("""(\d+)""").find(resource.label)?.groupValues?.getOrNull(1)?.toIntOrNull()
        return fromLabel?.takeIf { it > 0 }
    }

    /** 按分集编号升/降序排列；非分集资源保持原顺序并排在分集之后，避免丢失异常条目。 */
    fun ordered(resources: List<DiscoverResource>, ascending: Boolean): List<DiscoverResource> {
        if (resources.size <= 1) return resources
        val episodes = resources.filter { episodeNumber(it) != null }
        if (episodes.isEmpty()) return resources
        val others = resources.filter { episodeNumber(it) == null }
        val comparator = compareBy<DiscoverResource> { episodeNumber(it) ?: Int.MAX_VALUE }
        return if (ascending) episodes.sortedWith(comparator) + others
        else episodes.sortedWith(comparator.reversed()) + others
    }

    /** 自动下一集始终按集号 +1 查找，不依赖当前列表是正序还是倒序展示。 */
    fun nextEpisodeIndex(resources: List<DiscoverResource>, currentEpisode: Int): Int? {
        if (currentEpisode <= 0) return null
        val target = currentEpisode + 1
        return resources.indexOfFirst { episodeNumber(it) == target }.takeIf { it >= 0 }
    }
}