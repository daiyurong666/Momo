package com.hzs.mo.data.discover

import com.hzs.mo.domain.discover.DiscoverCategory
import com.hzs.mo.domain.discover.DiscoverContentBlock
import com.hzs.mo.domain.discover.DiscoverDetail
import com.hzs.mo.domain.discover.DiscoverException
import com.hzs.mo.domain.discover.DiscoverFeed
import com.hzs.mo.domain.discover.DiscoverItem
import com.hzs.mo.domain.discover.DiscoverResource
import java.net.URLEncoder

/**
 * 发现 → LTX精选（对齐 iOS MOMLTXSelect 全部功能）：
 *  - 原站 LTX 专区：最近加入 / 评分最高；
 *  - 原站三榜：日热度榜 / 周热度榜 / 销量榜；
 *  - 对齐 iOS 0.13.0 LTX精选：榜单、详情、磁力/ed2k 与源站 HLS 全部本机直连 javcosmos，
 *    不再经 MOM-Cloud 中转；详情打开即在后台预取源站播放线路，点击播放直接复用缓存。
 */
class LtxSelectSource {

    enum class Category(
        val id: String,
        val title: String,
        val summary: String,
        val heatLabel: String,
        val pagePath: String,
        val isZoneListing: Boolean,
    ) {
        Recent("recent", "最近加入", "原站 LTX 专区最近加入", "最近加入", "/zones/ltx", true),
        Rated("rated", "评分最高", "原站 LTX 专区评分最高", "评分", "/zones/ltx?sort=rated", true),
        Daily("daily", "日热度榜", "当日播放热度", "当日播放", "/rankings/daily", false),
        Weekly("weekly", "周热度榜", "近 7 天播放热度", "近 7 天播放", "/rankings/weekly", false),
        Sales("sales", "销量榜", "FANZA 周销量榜", "FANZA 周榜", "/rankings/dmm", false),
        ;

        companion object {
            fun fromId(id: String): Category = entries.firstOrNull { it.id == id } ?: Recent
        }
    }

    data class Card(
        val rank: Int,
        val workId: String,
        val code: String,
        val title: String,
        val actor: String = "",
        val heat: Int = 0,
        val coverUrl: String = "",
        val detailUrl: String = "",
        val score: Double = 0.0,
        val releaseDate: String = "",
    ) {
        val displayCode: String get() = code.ifBlank { "#$rank" }
        val displayTitle: String get() = title.ifBlank { code }
    }

    private val cardCache = HashMap<String, List<Card>>()
    private val syncAt = HashMap<String, Long>()
    private val playbackCache = java.util.concurrent.ConcurrentHashMap<String, JavcosmosSource.Playback>()
    private val playbackInflight = java.util.concurrent.ConcurrentHashMap<String, java.util.concurrent.CompletableFuture<JavcosmosSource.Playback>>()
    private val playbackPool = java.util.concurrent.Executors.newFixedThreadPool(2) { runnable ->
        Thread(runnable, "ltx-select-playback").apply { isDaemon = true }
    }

    fun categories(): List<DiscoverCategory> = Category.entries.map { DiscoverCategory(it.id, it.title) }

    fun feed(categoryId: String, query: String = ""): DiscoverFeed {
        val category = Category.fromId(categoryId)
        val cards = loadCards(category).let { cards ->
            val needle = query.trim()
            if (needle.isEmpty()) cards else cards.filter { card ->
                card.code.contains(needle, ignoreCase = true) ||
                    card.title.contains(needle, ignoreCase = true) ||
                    card.actor.contains(needle, ignoreCase = true) ||
                    card.workId == needle
            }
        }
        if (cards.isEmpty()) {
            throw DiscoverException("javcosmos ${category.title}未解析到作品，站点可能改版或网络受限")
        }
        val items = cards.mapIndexed { index, card ->
            val meta = buildList {
                add(card.releaseDate.takeIf { it.isNotBlank() }.orEmpty())
                add(when {
                    card.heat > 0 -> "${category.heatLabel} ${formatHeat(card.heat)}"
                    card.score > 0.0 -> "评分 ${formatScore(card.score)}"
                    else -> category.heatLabel
                })
                add(card.actor.takeIf { it.isNotBlank() }.orEmpty())
            }.filter { it.isNotBlank() }.joinToString(" · ")
            val tags = buildList {
                add(card.displayCode)
                add("LTX")
                if (card.score > 0.0) add("★${formatScore(card.score)}")
                if (card.heat > 0) add(formatHeat(card.heat))
            }.joinToString(" · ")
            DiscoverItem(
                id = card.workId,
                title = card.displayTitle,
                subtitle = meta,
                coverUrl = card.coverUrl,
                tags = listOf(tags),
                badge = "#${card.rank.coerceAtLeast(index + 1)}",
                url = card.detailUrl.ifBlank { "${JavcosmosSource.ORIGIN}/work/${card.workId}" },
                description = card.actor,
            )
        }
        return DiscoverFeed(
            items = items,
            page = 1,
            hasMore = false,
            totalLabel = "${category.title} · ${category.summary} · ${items.size} 部",
        )
    }

    fun detail(itemId: String, url: String, codeHint: String? = null): DiscoverDetail {
        val fallbackCode = codeHint.orEmpty().trim().ifBlank { codeFromUrl(url) }
        val loaded = JavcosmosSource.loadWork(itemId, fallbackCode, "")
        val detail = loaded.detail
        val resources = ArrayList<DiscoverResource>()
        val code = detail.code.trim()
        if (code.isNotBlank()) prefetchPlayback(detail.workId, code)
        if (code.isNotBlank()) {
            val playUrl = "ltxselect://play/${detail.workId}?code=${URLEncoder.encode(code, "UTF-8")}"
            resources.add(DiscoverResource("播放正片 · javcosmos 源站 HLS", playUrl, "video"))
        }
        for (link in loaded.magnets.resources) {
            val suffix = buildList {
                add(link.sizeText.takeIf { it.isNotBlank() }.orEmpty())
                add(link.provider.takeIf { it.isNotBlank() }.orEmpty())
                addAll(link.tags)
            }.filter { it.isNotBlank() }.distinct().joinToString(" · ")
            val title = link.title.ifBlank { "${detail.code} · ${link.kind.uppercase()}" }.take(64)
            val label = buildString {
                append(link.kind.uppercase())
                append(" · ")
                append(title)
                if (suffix.isNotBlank()) {
                    append(" · ")
                    append(suffix)
                }
            }
            resources.add(DiscoverResource(label.take(120), link.link, link.kind))
        }
        val meta = buildList {
            add(detail.code)
            if (detail.score > 0.0) add("评分 ${formatScore(detail.score)}")
            if (detail.releaseDate.isNotBlank()) add(detail.releaseDate)
            if (detail.maker.isNotBlank()) add(detail.maker)
            if (detail.durationMinutes > 0) add("${detail.durationMinutes} 分钟")
        }.filter { it.isNotBlank() }.joinToString(" · ")
        val synopsis = buildList {
            if (detail.titleJa.isNotBlank()) add("日文原名：${detail.titleJa}")
            if (detail.series.isNotBlank()) add("系列：${detail.series}")
            if (detail.actresses.isNotEmpty()) add("出演：${detail.actresses.joinToString(" / ")}")
            if (detail.genres.isNotEmpty()) add("类别：${detail.genres.joinToString(" / ")}")
            if (loaded.linkError.isNotBlank()) add("磁力 / ed2k 读取提示：${loaded.linkError}")
            else if (loaded.magnets.resources.isEmpty()) add("源站暂未返回可用磁力 / ed2k 链接，仍可直接播放源站 HLS。")
        }.joinToString("\n")
        val blocks = detail.stills.take(8).map { DiscoverContentBlock("image", it, "剧照") }
        val tags = buildList {
            if (detail.code.isNotBlank()) add(detail.code)
            add("LTX精选")
            if (detail.score > 0.0) add("★${formatScore(detail.score)}")
            addAll(detail.actresses.take(3))
            addAll(detail.genres.take(3))
        }.distinct()
        val cover = detail.coverUrl
        return DiscoverDetail(
            id = detail.workId,
            moduleId = "ltxSelect",
            title = detail.title.ifBlank { detail.code.ifBlank { "LTX精选 #${detail.workId}" } },
            subtitle = detail.code,
            coverUrl = cover,
            meta = meta,
            synopsis = synopsis,
            pageUrl = detail.detailUrl,
            resources = resources,
            tags = tags,
            blocks = blocks,
            dateText = detail.releaseDate,
        )
    }

    fun prefetchPlayback(workId: String, codeHint: String) {
        val workIdValue = workId.trim()
        val code = codeHint.trim()
        if (workIdValue.isEmpty() || code.isEmpty() || playbackCache.containsKey(workIdValue)) return
        playbackInflight.computeIfAbsent(workIdValue) { key ->
            java.util.concurrent.CompletableFuture.supplyAsync({
                JavcosmosSource.fetchPlayback(key, code)
            }, playbackPool).whenComplete { playback, error ->
                if (error == null && playback != null) {
                    playbackCache[key] = playback
                    JavPlaybackGateway.prewarm(playback.url, playback.headers)
                }
                playbackInflight.remove(key)
            }
        }
    }

    fun playback(workId: String, code: String): JavcosmosSource.Playback {
        val workIdValue = workId.trim()
        playbackCache[workIdValue]?.let { return it }
        prefetchPlayback(workIdValue, code)
        val future = playbackInflight[workIdValue]
        if (future != null) {
            return try {
                val playback = future.get(15000, java.util.concurrent.TimeUnit.MILLISECONDS)
                playbackCache[workIdValue] = playback
                playback
            } catch (error: Exception) {
                val cause = (error as? java.util.concurrent.ExecutionException)?.cause
                throw (cause as? Exception) ?: DiscoverException("javcosmos 源站线路解析超时")
            }
        }
        return JavcosmosSource.fetchPlayback(workIdValue, code).also {
            playbackCache[workIdValue] = it
            JavPlaybackGateway.prewarm(it.url, it.headers)
        }
    }

    private fun loadCards(category: Category): List<Card> {
        val now = System.currentTimeMillis()
        val cached = cardCache[category.id]
        val cachedAt = syncAt[category.id] ?: 0L
        if (cached != null && now - cachedAt <= CACHE_TTL_MS && cached.isNotEmpty()) return cached
        val cards = run {
            val html = fetchLocalPage(category)
            if (category.isZoneListing) {
                // 对齐 iOS LTXSelectLocalClient：最近加入与评分最高同属 LTX 专区卡片，统一走 parseZoneHTML。
                parseZoneHtml(html, category)
            } else {
                parseRankingHtml(html)
            }
        }.let { list ->
            val capped = list.take(120).mapIndexed { index, card -> if (card.rank > 0) card else card.copy(rank = index + 1) }
            capped.sortedBy { it.rank }
        }
        if (cards.isEmpty()) return cached.orEmpty()
        cardCache[category.id] = cards
        syncAt[category.id] = now
        return cards
    }

    private fun fetchLocalPage(category: Category): String = JavcosmosSource.fetchPageHtml(
        category.pagePath,
        if (category.isZoneListing) "/zones/ltx" else "/rankings",
    )

    fun parseZoneHtml(html: String, category: Category = Category.Recent): List<Card> {
        val regex = Regex("<a\\b([^>]*)>([\\s\\S]*?)</a>", RegexOption.IGNORE_CASE)
        val cards = ArrayList<Card>()
        val seen = HashSet<String>()
        for (match in regex.findAll(html)) {
            val attrs = match.groupValues[1]
            val inner = match.groupValues[2]
            val classMatch = Regex("class=\"[^\"]*work-card[^\"]*\"", RegexOption.IGNORE_CASE).containsMatchIn(attrs)
            if (!classMatch) continue
            if (attrs.contains("data-work-playable=\"false\"", ignoreCase = true)) continue
            val workId = JavcosmosSource.firstMatch(attrs, "href=\"/work/(\\d+)")
            if (workId.isEmpty() || !seen.add(workId)) continue
            val imgTag = JavcosmosSource.firstMatch(inner, "(<img\\b[^>]*>)")
            val coverRaw = if (imgTag.isEmpty()) "" else JavcosmosSource.firstMatch(imgTag, "\\bsrc=\"([^\"]+)\"")
            val alt = JavcosmosSource.decodeEntities(JavcosmosSource.firstMatch(imgTag, "\\balt=\"([^\"]*)\""))
            var code = alt.trim().removeSuffix("封面").trim()
            if (code.isEmpty()) {
                code = JavcosmosSource.decodeEntities(
                    JavcosmosSource.firstMatch(inner, "class=\"code-plate[^\"]*\"[^>]*aria-label=\"([^\"]+)\"")
                )
            }
            val scoreRaw = JavcosmosSource.firstMatch(inner, "class=\"rating-value\"[^>]*>\\s*([0-9]+(?:\\.[0-9]+)?)")
            val score = scoreRaw.toDoubleOrNull() ?: 0.0
            val titleRaw = JavcosmosSource.firstMatch(inner, "<h3\\b[^>]*>([\\s\\S]*?)</h3>")
            val title = JavcosmosSource.stripTags(titleRaw)
            val date = JavcosmosSource.firstMatch(inner, "\\b(20\\d{2}-\\d{2}-\\d{2})\\b")
            if (code.isEmpty() && title.isEmpty()) continue
            val cover = JavcosmosSource.decodeEntities(coverRaw)
            cards.add(Card(cards.size + 1, workId, code, title.ifBlank { code }, "", 0, cover,
                "${JavcosmosSource.ORIGIN}/work/$workId", score, date))
            if (cards.size >= 120) break
        }
        return cards
    }

    fun parseRankingHtml(html: String): List<Card> {
        val regex = Regex("<a\\b([^>]*)>([\\s\\S]*?)</a>", RegexOption.IGNORE_CASE)
        val cards = ArrayList<Card>()
        val seen = HashSet<String>()
        for (match in regex.findAll(html)) {
            val attrs = match.groupValues[1]
            val inner = match.groupValues[2]
            val classMatch = Regex("class=\"[^\"]*rank-(?:lead|pair-card|row)[^\"]*\"", RegexOption.IGNORE_CASE).containsMatchIn(attrs)
            if (!classMatch) continue
            if (attrs.contains("data-work-playable=\"false\"", ignoreCase = true)) continue
            val workId = JavcosmosSource.firstMatch(attrs, "href=\"/work/(\\d+)")
            if (workId.isEmpty() || !seen.add(workId)) continue
            val imgTag = JavcosmosSource.firstMatch(inner, "(<img\\b[^>]*>)")
            val coverRaw = if (imgTag.isEmpty()) "" else JavcosmosSource.firstMatch(imgTag, "\\bsrc=\"([^\"]+)\"")
            val alt = JavcosmosSource.decodeEntities(JavcosmosSource.firstMatch(imgTag, "\\balt=\"([^\"]*)\""))
            val plateCode = JavcosmosSource.decodeEntities(
                JavcosmosSource.firstMatch(inner, "class=\"code-plate[^\"]*\"[^>]*aria-label=\"([^\"]+)\"")
            )
            var code = plateCode
            if (code.isEmpty()) code = alt.trim().removeSuffix("封面").trim()
            val rankRaw = JavcosmosSource.firstMatch(inner, "class=\"rank-num\"[^>]*>\\s*(\\d+)")
            val titleRaw = JavcosmosSource.firstMatch(inner, "class=\"rank-(?:lead|row|pair)-title\"[^>]*>([\\s\\S]*?)</p>")
            val actorRaw = JavcosmosSource.firstMatch(inner, "class=\"ready-who\"[^>]*>([\\s\\S]*?)</p>")
            val heatRaw = JavcosmosSource.firstMatch(inner, "class=\"heat-count\"[^>]*>[\\s\\S]*?<strong[^>]*>\\s*([\\d,]+)")
            var title = JavcosmosSource.stripTags(titleRaw)
            if (title.isEmpty()) title = alt
            if (code.isEmpty() && title.isEmpty()) continue
            val rank = rankRaw.toIntOrNull() ?: (cards.size + 1)
            val heat = heatRaw.replace(",", "").toIntOrNull() ?: 0
            cards.add(Card(rank, workId, code, title, JavcosmosSource.stripTags(actorRaw), heat,
                JavcosmosSource.decodeEntities(coverRaw), "${JavcosmosSource.ORIGIN}/work/$workId", 0.0, ""))
            if (cards.size >= 120) break
        }
        val sorted = cards.sortedBy { it.rank }
        return sorted.mapIndexed { index, card -> if (card.rank > 0) card else card.copy(rank = index + 1) }
    }

    private fun firstNonBlank(vararg values: String?): String = values.firstOrNull { !it.isNullOrBlank() }.orEmpty().trim()

    private fun codeFromUrl(url: String): String {
        val decoded = runCatching { java.net.URLDecoder.decode(url, "UTF-8") }.getOrDefault(url)
        return Regex("(?i)\\b([a-z]{2,8}[-_ ]?\\d{2,6})\\b").find(decoded)?.groupValues?.getOrNull(1)
            ?.replace('_', '-')?.uppercase().orEmpty()
    }

    private fun formatHeat(heat: Int): String = when {
        heat >= 10_000 -> String.format(java.util.Locale.US, "%.1f万", heat / 10_000.0)
        else -> heat.toString()
    }

    private fun formatScore(score: Double): String = String.format(java.util.Locale.US, "%.1f", score)

    companion object {
        private const val CACHE_TTL_MS = 120_000L
    }
}
