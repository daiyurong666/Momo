package com.hzs.mo.data.discover

import com.hzs.mo.data.cloud.MOMCloudClient
import com.hzs.mo.domain.discover.DiscoverCategory
import com.hzs.mo.domain.discover.DiscoverContentBlock
import com.hzs.mo.domain.discover.DiscoverDetail
import com.hzs.mo.domain.discover.DiscoverException
import com.hzs.mo.domain.discover.DiscoverFeed
import com.hzs.mo.domain.discover.DiscoverItem
import com.hzs.mo.domain.discover.DiscoverResource
import com.hzs.mo.domain.discover.JavActorPreview
import com.hzs.mo.domain.discover.JavHomeData
import com.hzs.mo.domain.discover.JavHomeSection
import com.hzs.mo.domain.discover.JavHomeVideo
import com.hzs.mo.domain.discover.JavRankingLink

/**
 * JAV 模块（MOM 0.12.1 MOMJav 的 JavRanking 主源完整移植）：
 *  - 列表解析 article.video-card[data-video-card]：code / 标题 / 封面 / 详情页；
 *  - 详情页解析 og:title、og:image、简介与 magnet / PikPak 链接；
 *  - 分类、关键词搜索、翻页全部走 https://javranking.cc/zh-hans。
 */
class JavRankingSource(
    private val cloud: MOMCloudClient? = null,
) {
    private val base = "https://javranking.cc"

    private fun cloudOn(): Boolean = cloud?.enabled == true

    private fun fetchHtml(target: String, timeoutMs: Int = 12000, referer: String = "$base/zh-hans/"): DomainHttp.Response {
        val client = cloud
        if (client != null && client.enabled) {
            // 云端优先；云端不可达/超时则掉落本机抓取（关闭 Cloud 时直接走这里）。
            runCatching {
                val body = client.javRelay(target)
                return DomainHttp.Response(200, body, target)
            }
        }
        return DomainHttp.get(
            target,
            mapOf("Referer" to referer, "Accept" to "text/html,application/xhtml+xml"),
            timeoutMs = timeoutMs,
        )
    }
    @Volatile private var homeCachedAt = 0L
    @Volatile private var homeCached: JavHomeData? = null

    fun categories(): List<DiscoverCategory> = listOf(
        DiscoverCategory("home", "首页"),
        DiscoverCategory("rankings", "全部榜单"),
        DiscoverCategory("curated", "精选专栏"),
        DiscoverCategory("awarded", "神作榜"),
        DiscoverCategory("actors", "女优榜"),
        DiscoverCategory("4k", "4K 专区"),
        DiscoverCategory("makers", "片商榜"),
        DiscoverCategory("explore", "探索"),
    )

    fun feed(categoryId: String, page: Int, query: String): DiscoverFeed {
        val pageNumber = page.coerceAtLeast(1)
        val url = if (query.isNotBlank()) {
            "$base/zh-hans/search/?q=${encode(query)}&page=$pageNumber"
        } else {
            val path = when (categoryId) {
                "rankings" -> "/zh-hans/rankings/"
                "curated" -> "/zh-hans/curated/"
                "awarded" -> "/zh-hans/most-awarded-videos/?tab=jav"
                "actors" -> "/zh-hans/most-awarded-actors/?tab=jav"
                "makers" -> "/zh-hans/most-awarded-makers/?tab=jav"
                "explore" -> "/zh-hans/explore/"
                "4k" -> "/zh-hans/4k/"
                else -> "/zh-hans/"
            }
            "$base$path" + if (pageNumber > 1) "?page=$pageNumber" else ""
        }
        val response = fetchHtml(url)
        if (!response.isSuccessful) throw DiscoverException("JavRanking 返回 HTTP ${response.status}")
        val items = parseCards(response.body)
        if (items.isEmpty() && pageNumber == 1) {
            throw DiscoverException("JavRanking 暂无该分类内容（可能被站点风控拦截）")
        }
        val hasMore = items.size >= 12 && (response.body.contains("rel=\"next\"") || response.body.contains("page=${pageNumber + 1}"))
        return DiscoverFeed(items = items, page = pageNumber, hasMore = hasMore, totalLabel = "JavRanking · ${items.size} 条")
    }

    fun detail(url: String, fallbackId: String, fallbackTitle: String, codeHint: String? = null): DiscoverDetail {
        val target = url.ifBlank { "$base/zh-hans/videos/$fallbackId/" }
        val client = cloud
        if (client != null && client.enabled && !target.contains("/curated/")) {
            val hinted = JavPlaybackSource.normalizeCode(codeHint.orEmpty())
            val derived = listOf(hinted, JavPlaybackSource.normalizeCode(fallbackId))
                .firstOrNull { it.length >= 3 && it.any(Char::isLetter) && it.any(Char::isDigit) }
            if (derived != null) {
                runCatching { cloudDetail(client, derived, fallbackTitle, target) }
                    .onSuccess { return it }
            }
        }
        // 云端关闭或云端未收录时回退本机/中转页面解析（relay 模式仍不直接访问 JavRanking）。
        val okResponse = fetchHtml(target, timeoutMs = 14000)
        if (!okResponse.isSuccessful) throw DiscoverException("JavRanking 详情返回 HTTP ${okResponse.status}")
        val html = okResponse.body
        if (target.contains("/curated/")) return curatedDetail(html, target, fallbackId, fallbackTitle)
        val title = HtmlText.firstGroup(html, """<meta[^>]+property=["']og:title["'][^>]+content=["']([^"']+)["']""")
            .ifBlank { HtmlText.firstGroup(html, """<title[^>]*>([\s\S]*?)</title>""") }
            .substringBefore(" - 【").substringBefore(" - JavRanking")
            .ifBlank { fallbackTitle }
        val cover = HtmlText.firstGroup(html, """<meta[^>]+property=["']og:image["'][^>]+content=["']([^"']+)["']""")
        val description = HtmlText.firstGroup(html, """<meta[^>]+name=["']description["'][^>]+content=["']([^"']+)["']""")
        val code = HtmlText.firstGroup(html, """data-video-card-code[^>]*>([^<]+)<""").ifBlank { fallbackId }
        val magnets = LinkedHashMap<String, String>()
        val anchorRegex = Regex("""<a\b[^>]*href=["']([^"']+)["'][^>]*>([\s\S]*?)</a>""", RegexOption.IGNORE_CASE)
        for (match in anchorRegex.findAll(html)) {
            val href = HtmlText.decode(match.groupValues[1])
            if (!href.startsWith("magnet:", ignoreCase = true) && !href.contains("keepshare.cc/")) continue
            val label = HtmlText.plain(match.groupValues[2]).ifBlank { "资源链接" }
            if (href !in magnets) magnets[href] = label.take(42)
        }
        val resources = ArrayList<DiscoverResource>()
        val playableCode = JavPlaybackSource.normalizeCode(code)
        if (playableCode.isNotBlank()) {
            resources.add(
                DiscoverResource(
                    label = "播放正片 · JavPlayPro",
                    url = JavPlaybackSource.PLAY_SCHEME + playableCode,
                    kind = "video",
                )
            )
        }
        for ((link, label) in magnets) {
            val kind = if (link.startsWith("magnet:", ignoreCase = true)) "magnet" else "pikpak"
            resources.add(DiscoverResource(label = if (kind == "magnet") "磁力 · $label" else "PikPak · $label", url = link, kind = kind))
        }
        return DiscoverDetail(
            id = fallbackId.ifBlank { code },
            moduleId = "jav",
            title = title,
            subtitle = "JAV · $code",
            coverUrl = cover,
            meta = "JavRanking 详情 · ${resources.size} 个资源链接",
            synopsis = description,
            pageUrl = target,
            resources = resources,
        )
    }

    /**
     * JAV 首页完整解析（对齐 JavRankingParser.parseHomeData）：
     *  - quick entries 由 UI 固定渲染；这里解析 discovery-pool、各 content-section、榜单入口、女优战力榜；
     *  - home-random-recommendations 用 pool 按 seed 洗牌取前 8（「换一批」只换 seed 不重请求）；
     *  - 其他 section 取 10 条，空时回退 ltx-pool / western-pool / 4k-pool / weekly-hot-pool 等 script 池。
     */
    fun home(shuffleSeed: Long = 0L, force: Boolean = false): JavHomeData {
        val cached = homeCached
        if (!force && cached != null && System.currentTimeMillis() - homeCachedAt < 60_000L) return cached
        val response = fetchHtml("$base/zh-hans/", timeoutMs = 14000)
        if (!response.isSuccessful) throw DiscoverException("JavRanking 首页返回 HTTP ${response.status}")
        val parsed = parseHomeHtml(response.body, shuffleSeed)
        homeCached = parsed
        homeCachedAt = System.currentTimeMillis()
        return parsed
    }

    fun parseHomeHtml(html: String, shuffleSeed: Long = 0L): JavHomeData {
        fun scriptBody(id: String): String? {
            val regex = Regex("""<script[^>]*id=["']${Regex.escape(id)}["'][^>]*>([\s\S]*?)</script>""", RegexOption.IGNORE_CASE)
            return regex.find(html)?.groupValues?.getOrNull(1)?.trim()?.takeIf { it.isNotEmpty() }
        }
        fun decodePool(id: String): List<JavHomeVideo> {
            val body = scriptBody(id) ?: return emptyList()
            return parsePoolJson(body)
        }
        val discoveryPool = decodePool("discovery-pool")
        val sections = ArrayList<JavHomeSection>()
        val rankingLinks = ArrayList<JavRankingLink>()
        val actorPreviews = ArrayList<JavActorPreview>()

        val sectionRegex = Regex("""<section\b[^>]*class=["'][^"']*content-section[^"']*["'][^>]*>[\s\S]*?</section>""", RegexOption.IGNORE_CASE)
        var index = 0
        for (match in sectionRegex.findAll(html)) {
            val block = match.value
            val classAttr = HtmlText.attr(HtmlText.firstGroup(block, """(<section\b[^>]*>)"""), "class")
            val classes = classAttr.lowercase()
            val title = HtmlText.plain(HtmlText.firstGroup(block, """<h2[^>]*>([\s\S]*?)</h2>""")).trim()
            if (classes.contains("home-browse-rankings")) {
                val cardRegex = Regex("""<article\b[^>]*class=["'][^"']*ranking-card[^"']*["'][^>]*>[\s\S]*?</article>""", RegexOption.IGNORE_CASE)
                for (card in cardRegex.findAll(block)) {
                    val anchorTag = HtmlText.firstGroup(card.value, """(<a\b[^>]*href=["'][^"']*/rankings/[^"']*["'][^>]*>)""")
                    val href = HtmlText.absolute(base, HtmlText.attr(anchorTag, "href"))
                    val slug = href.substringAfter("/rankings/", "").trim('/').substringBefore('/')
                    if (slug.isBlank()) continue
                    val cardTitle = HtmlText.attr(anchorTag, "title").ifBlank {
                        HtmlText.attr(anchorTag, "aria-label").removePrefix("查看榜单: ").trim()
                    }
                    val badge = HtmlText.plain(HtmlText.firstGroup(card.value, """class=["'][^"']*ranking-card__badge[^"']*["'][^>]*>([\s\S]*?)</span>""")).trim()
                    val cover = resolveImage(HtmlText.firstGroup(card.value, """<img[^>]+src=["']([^"']+)["']"""))
                    rankingLinks.add(JavRankingLink(slug, cardTitle, badge, cover, href))
                }
                continue
            }
            if (classes.contains("home-most-awarded-actors")) {
                val parts = block.split("awarded-actor-section").drop(1)
                for (part in parts) {
                    val anchorTag = HtmlText.firstGroup(part, """(<a\b[^>]*href=["'][^"']*/actors/[^"']*["'][^>]*>)""")
                    val href = HtmlText.absolute(base, HtmlText.attr(anchorTag, "href"))
                    val slug = href.substringAfter("/actors/", "").trim('/').substringBefore('/')
                    if (slug.isBlank()) continue
                    val name = HtmlText.plain(HtmlText.firstGroup(part, """<a\b[^>]*href=["'][^"']*/actors/[^"']*["'][^>]*>([\s\S]*?)</a>""")).trim()
                    val score = HtmlText.plain(HtmlText.firstGroup(part, """ranking-stats__item--score[^>]*>[\s\S]*?<strong[^>]*>([\s\S]*?)</strong>""")).trim()
                    val specs = HtmlText.plain(HtmlText.firstGroup(part, """data-actor-specs-value[^>]*>([\s\S]*?)<""")).trim()
                    val videos = parseHomeCards(part).take(4)
                    actorPreviews.add(JavActorPreview(slug, name.ifBlank { slug }, score, specs, href, videos))
                }
                continue
            }
            if (title.isEmpty()) continue
            val moreTag = HtmlText.firstGroup(block, """(<a\b[^>]*class=["'][^"']*(?:section-heading__action|text-link)[^"']*["'][^>]*>)""")
            var moreHref = HtmlText.attr(moreTag, "href")
            if (moreHref.isBlank()) {
                val alt = HtmlText.firstGroup(block, """(<a\b[^>]*href=["'][^"']+["'][^>]*class=["'][^"']*(?:section-heading__action|text-link)[^"']*["'][^>]*>)""")
                moreHref = HtmlText.attr(alt, "href")
            }
            moreHref = if (moreHref.isBlank()) "" else HtmlText.absolute(base, moreHref)
            if (classes.contains("home-random-recommendations")) {
                var pool = discoveryPool
                if (pool.isEmpty()) pool = parseHomeCards(block)
                val shuffled = if (shuffleSeed == 0L) pool.shuffled() else pool.shuffled(kotlin.random.Random(shuffleSeed))
                sections.add(JavHomeSection("random", title, moreHref, shuffled.take(8), isRandom = true))
                continue
            }
            var videos = parseHomeCards(block)
            if (videos.isEmpty()) {
                val poolId = when {
                    classes.contains("home-ltx-videos") -> "ltx-pool"
                    classes.contains("home-western-videos") -> "western-pool"
                    classes.contains("home-4k-videos") -> "4k-pool"
                    classes.contains("home-weekly-hot-videos") -> "weekly-hot-pool"
                    classes.contains("home-javlibrary-monthly-videos") -> "javlibrary-monthly-pool"
                    classes.contains("home-dmm-monthly-videos") -> "dmm-monthly-pool"
                    else -> "discovery-pool"
                }
                videos = decodePool(poolId).take(10)
            }
            if (videos.isNotEmpty()) {
                val sectionId = classAttr.split(Regex("\\s+")).firstOrNull { it.startsWith("home-") } ?: "section-$index"
                sections.add(JavHomeSection(sectionId, title, moreHref, videos.take(10), isRandom = false))
            }
            index += 1
        }
        return JavHomeData(sections, rankingLinks, actorPreviews, discoveryPool)
    }

    /** 按任意 JavRanking 页面 URL 加载卡片（榜单详情 / 分类 / 更多链接）。 */
    fun page(url: String, pageNumber: Int = 1): DiscoverFeed {
        val target = if (pageNumber > 1) {
            val separator = if (url.contains('?')) "&" else "?"
            "$url${separator}page=$pageNumber"
        } else url
        val response = fetchHtml(target)
        if (!response.isSuccessful) throw DiscoverException("JavRanking 页面返回 HTTP ${response.status}")
        val items = parseCards(response.body)
        val hasMore = items.size >= 12 && (response.body.contains("rel=\"next\"") || response.body.contains("page=${pageNumber + 1}"))
        return DiscoverFeed(items = items, page = pageNumber, hasMore = hasMore, totalLabel = "JavRanking · ${items.size} 条")
    }

    private fun parseHomeCards(block: String): List<JavHomeVideo> {
        val out = ArrayList<JavHomeVideo>()
        val seen = HashSet<String>()
        val articleRegex = Regex("""<article\b[^>]*class=["'][^"']*video-card[^"']*["'][^>]*>[\s\S]*?</article>""", RegexOption.IGNORE_CASE)
        for (match in articleRegex.findAll(block)) {
            val card = match.value
            val classes = HtmlText.attr(HtmlText.firstGroup(card, """(<article\b[^>]*>)"""), "class").lowercase()
            if (classes.contains("spot-b-card") || classes.contains("sponsored")) continue
            val anchorRegex = Regex("""(<a\b[^>]*href=["'][^"']*/videos/[^"']*["'][^>]*>)""", RegexOption.IGNORE_CASE)
            val anchorTag = anchorRegex.find(card)?.groupValues?.getOrNull(1).orEmpty()
            val href = HtmlText.attr(anchorTag, "href").trim()
            if (href.isEmpty()) continue
            val id = HtmlText.firstGroup(href, """/videos/([0-9]+)""")
                .ifBlank { href.trim('/').substringAfterLast('/') }
            if (id.isNotEmpty() && !seen.add(id)) continue
            val code = HtmlText.plain(
                HtmlText.firstGroup(card, """data-video-card-code[^>]*>([\s\S]*?)</span>""")
                    .ifBlank { HtmlText.firstGroup(card, """data-video-card-code[^>]*>([\s\S]*?)<""") }
            ).trim()
            var title = HtmlText.plain(
                Regex("""<([a-zA-Z0-9]+)\b[^>]*data-video-card-title[^>]*>([\s\S]*?)</\1>""", RegexOption.IGNORE_CASE)
                    .find(card)?.groupValues?.getOrNull(2).orEmpty()
            ).trim()
            if (title.isEmpty()) {
                title = HtmlText.attr(anchorTag, "aria-label").trim()
                title = title.substringAfter(':', title).trim()
                title = title.substringBefore(". 中字").substringBefore(". 当前榜单").substringBefore(". 评分").trim()
            }
            if (code.isNotBlank() && title.startsWith(code, ignoreCase = true)) {
                title = title.substring(code.length).trimStart(' ', '-', ':', '：', '|', '/')
            }
            if (title.isEmpty()) title = code
            if (title.isEmpty()) continue
            var cover = ""
            val imgTag = HtmlText.firstGroup(card, """(<img\b[^>]*>)""")
            for (attr in listOf("src", "data-src", "data-lazy-src")) {
                val value = HtmlText.attr(imgTag, attr).trim()
                if (value.isNotEmpty() && !value.startsWith("data:")) {
                    cover = resolveImage(value)
                    break
                }
            }
            val score = HtmlText.plain(HtmlText.firstGroup(card, """data-video-card-score-value[^>]*>([\s\S]*?)<""")).trim()
            val badge = when {
                card.contains("data-video-card-4k") && !card.contains("data-video-card-4k hidden") -> "4K"
                card.contains("data-video-card-sub") && !card.contains("data-video-card-sub hidden") -> "中字"
                else -> ""
            }
            out.add(JavHomeVideo(id.ifBlank { href }, title, code, cover, HtmlText.absolute(base, href), score, badge))
            if (out.size >= 60) break
        }
        return out
    }

    private fun parsePoolJson(body: String): List<JavHomeVideo> {
        val parsed = runCatching { org.json.JSONTokener(body).nextValue() }.getOrNull() ?: return emptyList()
        val rows = ArrayList<Any>()
        if (parsed is org.json.JSONArray) {
            for (i in 0 until parsed.length()) parsed.opt(i)?.let { rows.add(it) }
        } else if (parsed is org.json.JSONObject) {
            val array = parsed.optJSONArray("videos") ?: return emptyList()
            for (i in 0 until array.length()) array.opt(i)?.let { rows.add(it) }
        }
        val out = ArrayList<JavHomeVideo>()
        for (row in rows) {
            val obj = row as? org.json.JSONObject ?: continue
            val title = obj.optString("title").trim()
            if (title.isEmpty()) continue
            val videoId = obj.optString("videoId").ifBlank { obj.optString("id") }
            val code = obj.optString("code")
            val cover = resolveImage(obj.optString("coverUrl").ifBlank { obj.optString("cover") }.ifBlank { obj.optString("poster") })
            val score = if (obj.has("score") && !obj.isNull("score")) obj.optString("score") else ""
            val url = if (videoId.isNotBlank()) "$base/zh-hans/videos/$videoId/" else ""
            out.add(JavHomeVideo(videoId.ifBlank { code }, title, code, cover, url, score, if (obj.optBoolean("has4k")) "4K" else ""))
        }
        return out
    }

    private fun resolveImage(raw: String): String {
        val absolute = HtmlText.absolute(base, raw.trim())
        val client = cloud
        return if (client != null && client.enabled && absolute.startsWith("http")) client.coverUrl(absolute) else absolute
    }

    fun parseCards(html: String): List<DiscoverItem> {
        val result = ArrayList<DiscoverItem>()
        val articleRegex = Regex("""<article\b[^>]*class=["'][^"']*video-card[^"']*["'][^>]*>[\s\S]*?</article>""", RegexOption.IGNORE_CASE)
        for (match in articleRegex.findAll(html)) {
            val block = match.value
            if (block.contains("spot-b-commercial") || block.contains("spot-b-card")) continue
            if (!block.contains("data-video-card")) continue
            val href = HtmlText.firstGroup(block, """<a[^>]+class=["'][^"']*video-card__cover[^"']*["'][^>]+href=["']([^"']+)["']""")
                .ifBlank { HtmlText.firstGroup(block, """<a[^>]+href=["']([^"']*/videos/[0-9]+/[^"']*)["']""") }
            val id = HtmlText.firstGroup(href, """/videos/([0-9]+)/""").ifBlank { HtmlText.firstGroup(block, """data-video-(?:id|card-id)=["']([^"']+)["']""") }
            if (href.isBlank()) continue
            val title = HtmlText.plain(HtmlText.firstGroup(block, """<(?:h3|div|a)[^>]*(?:data-video-card-title|video-card__title)[^>]*>([\s\S]*?)</(?:h3|div|a)>"""))
                .ifBlank {
                    HtmlText.plain(HtmlText.firstGroup(block, """<h3[^>]*>([\s\S]*?)</h3>"""))
                }
                .ifBlank { HtmlText.attr(HtmlText.firstGroup(block, """(<a[^>]+class=["'][^"']*video-card__cover[^"']*["'][^>]*>)"""), "aria-label") }
                .substringBefore(". 当前榜单")
                .substringBefore(". 评分")
                .trim()
            val code = HtmlText.plain(HtmlText.firstGroup(block, """data-video-card-code[^>]*>([\s\S]*?)</span>"""))
            val cover = resolveImage(HtmlText.firstGroup(block, """<img[^>]+src=["']([^"']+)["']"""))
            val score = HtmlText.plain(HtmlText.firstGroup(block, """data-video-card-score-value[^>]*>([\s\S]*?)</(?:strong|span)>"""))
            if (title.isBlank() && code.isBlank()) continue
            val tags = ArrayList<String>()
            if (code.isNotBlank()) tags.add(code)
            if (score.isNotBlank()) tags.add("评分 $score")
            val badge = HtmlText.plain(HtmlText.firstGroup(block, """class=["'][^"']*video-card__badge[^"']*["'][^>]*>([\s\S]*?)</span>"""))
            result.add(
                DiscoverItem(
                    id = id.ifBlank { href },
                    title = title.ifBlank { code.ifBlank { "JAV 视频" } },
                    subtitle = listOf(code, score.takeIf { it.isNotBlank() }?.let { "评分 $it" }).filterNotNull().filter { it.isNotBlank() }.joinToString(" · "),
                    coverUrl = cover,
                    tags = tags,
                    badge = badge.take(8),
                    url = HtmlText.absolute(base, href),
                )
            )
            if (result.size >= 60) break
        }
        if (result.isEmpty()) {
            val curatedRegex = Regex("""<article\b[^>]*class=["'][^"']*curated-card[^"']*["'][^>]*>[\s\S]*?</article>""", RegexOption.IGNORE_CASE)
            for (match in curatedRegex.findAll(html)) {
                val block = match.value
                val href = HtmlText.firstGroup(block, """<a[^>]+href=["']([^"']*/curated/[^"']+)["']""")
                if (href.isBlank()) continue
                val slug = href.trimEnd('/').substringAfterLast('/')
                val title = HtmlText.plain(HtmlText.firstGroup(block, """curated-card__title[^>]*>([\s\S]*?)</""")).ifBlank { "精选专栏" }
                val subtitle = HtmlText.plain(HtmlText.firstGroup(block, """curated-card__subtitle[^>]*>([\s\S]*?)</"""))
                val cover = HtmlText.firstGroup(block, """curated-card__hero-img[^>]+src=["']([^"']+)["']""")
                    .ifBlank { HtmlText.firstGroup(block, """curated-card__ambient-img[^>]+src=["']([^"']+)["']""") }
                val codes = Regex("""curated-card__item-code[^>]*>([^<]+)<""").findAll(block)
                    .map { it.groupValues[1].trim() }.filter { it.isNotEmpty() }.take(6).toList()
                result.add(
                    DiscoverItem(
                        id = slug, title = title,
                        subtitle = listOf(subtitle, "精选专栏").filter { it.isNotBlank() }.joinToString(" · "),
                        coverUrl = resolveImage(cover), tags = codes.take(3),
                        badge = "专栏", url = HtmlText.absolute(base, href),
                    )
                )
                if (result.size >= 30) break
            }
        }
        return result
    }

    private fun curatedDetail(html: String, target: String, fallbackId: String, fallbackTitle: String): DiscoverDetail {
        val title = HtmlText.plain(HtmlText.firstGroup(html, """<h1[^>]*>([\s\S]*?)</h1>"""))
            .ifBlank { HtmlText.plain(HtmlText.firstGroup(html, """curated-hub-title[^>]*>([\s\S]*?)</h1>""")).ifBlank { fallbackTitle.ifBlank { "精选专栏" } } }
        val cover = resolveImage(HtmlText.firstGroup(html, """<meta[^>]+property=["']og:image["'][^>]+content=["']([^"']+)["']"""))
        val description = HtmlText.firstGroup(html, """<meta[^>]+name=["']description["'][^>]+content=["']([^"']+)["']""")
        val resources = ArrayList<DiscoverResource>()
        val seen = HashSet<String>()
        val linkRegex = Regex("""<a\b[^>]+href=["'](/zh-hans/videos/([0-9]+)/)["'][^>]*>([\s\S]*?)</a>""", RegexOption.IGNORE_CASE)
        for (match in linkRegex.findAll(html)) {
            val id = match.groupValues[2]
            if (!seen.add(id)) continue
            val label = HtmlText.plain(match.groupValues[3]).ifBlank { "视频 #$id" }.take(48)
            resources.add(DiscoverResource(label, HtmlText.absolute(base, match.groupValues[1]), "video"))
            if (resources.size >= 24) break
        }
        val codes = Regex("""curated-card__item-code[^>]*>([^<]+)<""").findAll(html).map { it.groupValues[1].trim() }.filter { it.isNotEmpty() }.toList()
        if (resources.isEmpty() && codes.isNotEmpty()) {
            resources.add(DiscoverResource("在 JavRanking 打开专栏", target, "web"))
        }
        return DiscoverDetail(
            id = fallbackId.ifBlank { target.substringAfterLast('/') },
            moduleId = "jav",
            title = title,
            subtitle = "JAV · 精选专栏 · ${resources.size} 条",
            coverUrl = cover,
            meta = "JavRanking 精选专栏 · ${resources.size} 条",
            synopsis = listOf(description, codes.joinToString(" / ")).filter { it.isNotBlank() }.joinToString("\n"),
            pageUrl = target,
            resources = resources,
        )
    }

    private fun cloudDetail(client: MOMCloudClient, code: String, fallbackTitle: String, target: String): DiscoverDetail {
        val item = client.javResolveItem(code, "metadata", timeoutMs = 14000)
        val title = item.optString("title").trim().ifBlank { fallbackTitle.ifBlank { code } }
        val actresses = item.optJSONArray("actresses")?.let { array ->
            (0 until array.length()).mapNotNull { array.optString(it).trim().takeIf(String::isNotEmpty) }
        }.orEmpty()
        val genres = item.optJSONArray("genres")?.let { array ->
            (0 until array.length()).mapNotNull { array.optString(it).trim().takeIf(String::isNotEmpty) }
        }.orEmpty()
        val studio = item.optString("studio").trim()
        val release = item.optString("release_date").trim()
        val cover = client.coverUrl(item.optString("cover_url"))
        val stills = item.optJSONArray("stills")?.let { array ->
            (0 until array.length()).mapNotNull { client.coverUrl(array.optString(it)).takeIf(String::isNotBlank) }
        }.orEmpty()
        val payload = item.optJSONObject("payload")
        val magnetLinks = ArrayList<Pair<String, String>>()
        payload?.optJSONArray("magnets")?.let { array ->
            for (i in 0 until array.length()) {
                when (val entry = array.opt(i)) {
                    is String -> if (entry.startsWith("magnet:", true)) magnetLinks.add(entry to "磁力链接")
                    is org.json.JSONObject -> {
                        val link = listOf("link", "magnet", "url").map { entry.optString(it).trim() }.firstOrNull { it.startsWith("magnet:", true) }
                        val name = listOf("name", "title", "label").map { entry.optString(it).trim() }.firstOrNull { it.isNotEmpty() }
                        if (link != null) magnetLinks.add(link to (name ?: "磁力链接"))
                    }
                }
            }
        }
        val resources = ArrayList<DiscoverResource>()
        resources.add(DiscoverResource("播放正片 · MOM-Cloud 多源", JavPlaybackSource.PLAY_SCHEME + code, "video"))
        val seenLinks = HashSet<String>()
        for ((link, label) in magnetLinks) {
            if (seenLinks.add(link)) resources.add(DiscoverResource(label.take(42), link, "magnet"))
        }
        val meta = buildList {
            add("JAV · $code")
            if (studio.isNotEmpty()) add(studio)
            if (release.isNotEmpty()) add(release)
            if (actresses.isNotEmpty()) add("演员 " + actresses.take(4).joinToString(" / "))
            if (genres.isNotEmpty()) add("类型 " + genres.take(4).joinToString(" / "))
            add("MOM-Cloud · ${resources.size} 个资源")
        }.joinToString(" · ")
        val reviews = item.optJSONArray("reviews")?.let { array ->
            (0 until array.length()).take(3).mapNotNull { idx ->
                val review = array.optJSONObject(idx) ?: return@mapNotNull null
                val content = review.optString("content").trim()
                if (content.isEmpty()) null else content.take(160)
            }
        }.orEmpty()
        val synopsis = buildList {
            if (actresses.isNotEmpty()) add("演员：" + actresses.joinToString("、"))
            if (genres.isNotEmpty()) add("类型：" + genres.joinToString("、"))
            if (reviews.isNotEmpty()) add("热门评论：\n" + reviews.joinToString("\n"))
        }.joinToString("\n\n")
        return DiscoverDetail(
            id = code,
            moduleId = "jav",
            title = title,
            subtitle = "JAV · $code",
            coverUrl = cover,
            meta = meta,
            synopsis = synopsis,
            pageUrl = target,
            resources = resources,
            tags = listOf(code) + actresses.take(3),
            blocks = stills.take(6).mapIndexed { index, url -> DiscoverContentBlock("image", url, "剧照 ${index + 1}") },
            dateText = release,
        )
    }

    private fun encode(value: String): String = java.net.URLEncoder.encode(value, "UTF-8")
}