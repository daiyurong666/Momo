package com.hzs.mo.data.discover

import android.content.Context
import android.content.SharedPreferences
import com.hzs.mo.domain.discover.DiscoverCategory
import com.hzs.mo.domain.discover.DiscoverDetail
import com.hzs.mo.domain.discover.DiscoverException
import com.hzs.mo.domain.discover.DiscoverFeed
import com.hzs.mo.domain.discover.DiscoverItem
import com.hzs.mo.domain.discover.DiscoverResource
import com.hzs.mo.domain.discover.DiscoverTopic
import org.json.JSONArray
import org.json.JSONObject
import java.net.URI
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.Callable
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors

/**
 * 黄果短剧（对齐 MOM 0.12.1 MOMHuangguo/HuangguoService.swift + HuangguoStore.swift）：
 *  - 公开 JSON 快路径：列表 / 专题 / 榜单（`/api/public/request` + X-HG-Public-JSON）；
 *  - dx150-edge-v1 加密网关：详情 `/api/videos/{id}`（dynamic）与分集播放地址
 *    `/api/videos/{id}/episodes/{ep}/playback`（playback）；旧网关 404/405 自动回退 `/api/edge/request`；
 *  - 分类与 Swift HGCategory.all 一致，并包含排行三种分类（热播 / 推荐 / 潜力）；
 *  - 线路面板完整能力：持久化当前线路、候选线路、发布页核对与关键词提取、并发测速、
 *    自动选最快、恢复自动、自定义线路、失效检测与用户确认后删除（对齐 HGLineStore）。
 */
class HuangguoSource(context: Context? = null) {
    private val prefs: SharedPreferences? = context?.getSharedPreferences("mom_huangguo_lines", Context.MODE_PRIVATE)
    private val memory = HashMap<String, String>()

    @Volatile
    private var activeLine: String = storedString(KEY_ACTIVE, DEFAULT_LINE).ifBlank { DEFAULT_LINE }

    private val clients = ConcurrentHashMap<String, HuangguoEdgeClient>()

    @Volatile
    private var lastProbes: Map<String, Int> = emptyMap()

    private fun client(line: String): HuangguoEdgeClient =
        clients.getOrPut(line) { HuangguoEdgeClient(line, UA) }

    fun categories(): List<DiscoverCategory> = listOf(
        DiscoverCategory("original", "黄果原创"),
        DiscoverCategory("recommend", "精选推荐"),
        DiscoverCategory("latest", "最近上新"),
        DiscoverCategory("ai-duanju", "AI短剧"),
        DiscoverCategory("ai-manju", "AI漫剧"),
        DiscoverCategory("all", "全部"),
        DiscoverCategory("rank_hot", "热播榜"),
        DiscoverCategory("rank_recommend", "推荐榜"),
        DiscoverCategory("rank_potential", "潜力榜"),
    )

    // MARK: - 线路（HGService 线路管理 + HGLineStore）

    fun lines(): List<String> {
        val out = ArrayList<String>()
        val seen = HashSet<String>()
        fun append(raw: String) {
            val value = raw.trim().trimEnd('/')
            if (value.isNotEmpty() && seen.add(value)) out.add(value)
        }
        val removed = removedLines()
        if (activeLine.isNotBlank() && activeLine !in removed) append(activeLine)
        append(DEFAULT_LINE)
        for (line in publishLines()) if (line !in removed) append(line)
        if (out.size <= 2) {
            for (line in STATIC_MIRRORS) if (line !in removed) append(line)
        }
        return out.take(60)
    }

    fun activeLine(): String = activeLine

    fun selectLine(host: String): Boolean = setCustomLine(host)

    fun setCustomLine(raw: String): Boolean {
        var value = raw.trim()
        while (value.endsWith("/")) value = value.dropLast(1)
        if (value.isEmpty()) {
            resetAutomaticLine()
            return true
        }
        val lower = value.lowercase(Locale.ROOT)
        if (!lower.startsWith("https://") && !lower.startsWith("http://")) return false
        activeLine = value
        storeString(KEY_ACTIVE, value)
        return true
    }

    fun resetAutomaticLine() {
        activeLine = DEFAULT_LINE
        removeStored(KEY_ACTIVE)
    }

    fun lineCandidates(): List<String> = lines()

    fun lastProbeStatus(): Map<String, Int> = lastProbes

    /** 对齐 HGService.refreshLineCandidates：从两个发布页抓取候选线路并合并持久化。 */
    fun refreshLineCandidates(): List<String> {
        val mirrors = fetchMirrorLines()
        if (mirrors.isNotEmpty()) {
            val removed = removedLines()
            val merged = ArrayList(publishLines())
            for (line in mirrors) {
                if (line.isNotBlank() && line !in removed && line !in merged) merged.add(line)
                if (merged.size >= 60) break
            }
            storeList(KEY_PUBLISH_LINES, merged)
        }
        return lines()
    }

    /** 对齐 HGService.probeLine：GET /api/videos?page=1&size=1，8 秒超时，返回毫秒；-1 表示不可用。 */
    fun probeLine(line: String): Int {
        val normalized = line.trim().trimEnd('/')
        if (normalized.isEmpty()) return -1
        val started = System.nanoTime()
        return try {
            val response = DomainHttp.get(
                "$normalized/api/videos?page=1&size=1",
                mapOf("Accept" to "application/json", "User-Agent" to UA, "Referer" to "$normalized/"),
                timeoutMs = 8000,
            )
            val elapsed = ((System.nanoTime() - started) / 1_000_000L).toInt().coerceAtLeast(1)
            if (response.isSuccessful && healthyVideoFeedData(response.body)) elapsed else -1
        } catch (_: Exception) {
            -1
        }
    }

    /** 对齐 HGService.probeLineCandidates：并发测速并缓存最近结果。 */
    fun probeLines(candidates: List<String>): Map<String, Int> {
        val values = candidates.map { it.trim().trimEnd('/') }.filter { it.isNotEmpty() }.distinct()
        if (values.isEmpty()) return emptyMap()
        val pool = Executors.newFixedThreadPool(minOf(8, values.size))
        try {
            val futures = values.map { line ->
                pool.submit(Callable { line to probeLine(line) })
            }
            val result = LinkedHashMap<String, Int>()
            for (future in futures) {
                val pair = runCatching { future.get() }.getOrNull() ?: continue
                result[pair.first] = pair.second
            }
            lastProbes = result
            return result
        } finally {
            pool.shutdownNow()
        }
    }

    /** 对齐 HGService.autoSelectLine：刷新候选 → 并发测速 → 选延迟最低的可用线路并持久化。 */
    fun autoSelectLine(): Pair<String, Boolean> {
        val mirrors = runCatching { fetchMirrorLines() }.getOrDefault(emptyList())
        val candidates = ArrayList(lines())
        for (line in mirrors) {
            if (line.isNotBlank() && line !in candidates) candidates.add(line)
            if (candidates.size >= 60) break
        }
        val results = probeLines(candidates)
        val picked = candidates.filter { line ->
            val latency = results[line] ?: -1
            latency > 0
        }.minByOrNull { line -> results[line] ?: Int.MAX_VALUE }
        if (picked.isNullOrBlank()) return activeLine to false
        setCustomLine(picked)
        return picked to true
    }

    /** 对齐 HGService.probeExistingLines：仅检测既有线路，不自动删除。 */
    fun probeExistingLines(): List<String> {
        val removed = removedLines()
        val candidates = ArrayList<String>()
        val seen = HashSet<String>()
        fun append(line: String) {
            if (line.isNotBlank() && line !in removed && seen.add(line)) candidates.add(line)
        }
        for (line in STATIC_MIRRORS) append(line)
        for (line in publishLines()) append(line)
        append(activeLine)
        val results = probeLines(candidates)
        return candidates.filter { (results[it] ?: -1) <= 0 }
    }

    /** 对齐 HGService.removeLines：记录用户确认删除的失效线路。 */
    fun removeLines(linesToRemove: List<String>) {
        if (linesToRemove.isEmpty()) return
        val merged = ArrayList(removedLines())
        for (line in linesToRemove.map { it.trim().trimEnd('/') }) {
            if (line.isNotEmpty() && line !in merged) merged.add(line)
        }
        storeList(KEY_REMOVED_LINES, merged)
        if (activeLine in merged) resetAutomaticLine()
    }

    /** 对齐 HGService.checkPublishKeywordLines(forced: true)：抓两个发布页的 publish.js 并提取关键词线路。 */
    fun checkPublishKeywordLines(): List<String> {
        val candidates = ArrayList<String>()
        val seen = HashSet<String>()
        var success = 0
        for (page in PUBLISH_PAGES) {
            val js = runCatching { fetchPublishJs(page) }.getOrDefault("")
            if (js.isBlank()) continue
            success++
            for (line in keywordLinesFromPublishJS(js)) {
                if (seen.add(line)) candidates.add(line)
            }
        }
        if (success == 0) throw DiscoverException("两个发布页均读取失败，稍后自动重试。")
        val known = HashSet<String>()
        known.addAll(STATIC_MIRRORS)
        known.addAll(publishLines())
        if (activeLine.isNotBlank()) known.add(activeLine)
        val newLines = candidates.filter { it !in known }
        if (newLines.isNotEmpty()) {
            val merged = ArrayList(publishLines())
            for (line in newLines) if (line !in merged) merged.add(line)
            storeList(KEY_PUBLISH_LINES, merged)
        }
        storeLong(KEY_LAST_PUBLISH_CHECK, System.currentTimeMillis())
        return newLines
    }

    fun publishKeywordSummaryText(): String {
        val last = storedLong(KEY_LAST_PUBLISH_CHECK, 0L)
        val whenText = if (last > 0L) SimpleDateFormat("M/d HH:mm", Locale.CHINA).format(Date(last)) else "未核对"
        return "$whenText · 已发现 ${publishLines().size} 条 · 每 24h 自动"
    }

    /** 对齐 HGService.keywordLinesFromPublishJS：解析 createFieldElem('最新地址'/'永久高速线路') 对应线路。 */
    fun keywordLinesFromPublishJS(js: String): List<String> {
        if (js.isBlank()) return emptyList()
        val out = ArrayList<String>()
        val seen = HashSet<String>()
        fun append(raw: String) {
            var line = raw.trim()
            while (line.endsWith("/")) line = line.dropLast(1)
            val uri = runCatching { URI(line) }.getOrNull() ?: return
            val host = uri.host ?: return
            if (!uri.scheme.equals("https", true) || !validDnsName(host)) return
            if (seen.add(line) && out.size < 200) out.add(line)
        }
        val pattern = Regex("""createFieldElem\(\{title:\s*'([^']*)'\s*,\s*items:\s*([A-Za-z_][A-Za-z0-9_]*)""")
        val matches = pattern.findAll(js)
        for (match in matches) {
            val title = match.groupValues[1]
            if (!title.contains("最新地址") && !title.contains("永久高速线路")) continue
            val variable = match.groupValues[2]
            val literals = literalUrlArray(js, variable)
            if (literals.isNotEmpty()) {
                literals.forEach(::append)
                continue
            }
            if (!js.contains("var $variable = []") || !js.contains("getRandomSubdomain")) continue
            val subdomains = jsStringArray(js, "var subdomains")
            val domains = jsStringArray(js, "var urls")
            for (subdomain in subdomains) {
                for (domain in domains) {
                    var clean = domain.trim()
                    while (clean.endsWith("/")) clean = clean.dropLast(1)
                    append("https://$subdomain.$clean")
                }
            }
        }
        return out
    }

    fun mirrorLinesFromPublishJS(js: String): List<String> {
        if (js.isBlank()) return emptyList()
        val out = ArrayList<String>()
        val seen = HashSet<String>()
        fun append(raw: String) {
            var line = raw.trim()
            while (line.endsWith("/")) line = line.dropLast(1)
            val uri = runCatching { URI(line) }.getOrNull() ?: return
            val host = (uri.host ?: return).lowercase(Locale.ROOT)
            if (!uri.scheme.equals("https", true) || !validDnsName(host)) return
            if (host.endsWith("pages.dev") || host == "huangguoai.com" || host == "huangguoai.ai") return
            if (seen.add(line) && out.size < 60) out.add(line)
        }
        val urls = literalUrlArray(js, "urls")
        val subdomains = jsStringArray(js, "var subdomains")
        if (urls.isNotEmpty() && subdomains.isNotEmpty()) {
            for (sub in subdomains) for (domain in urls) {
                append("https://$sub.${domain.removePrefix("https://").removePrefix("http://").trimEnd('/')}")
            }
        }
        if (out.isEmpty()) {
            val regex = Regex("""https://[A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?""")
            for (match in regex.findAll(js)) append(match.value)
        }
        return out
    }

    private fun fetchMirrorLines(): List<String> {
        val collected = ArrayList<String>()
        val seen = HashSet<String>()
        for (page in PUBLISH_PAGES) {
            val js = runCatching { fetchPublishJs(page) }.getOrDefault("")
            for (line in mirrorLinesFromPublishJS(js)) {
                if (seen.add(line)) collected.add(line)
            }
        }
        val removed = removedLines()
        for (line in publishLines()) {
            if (line !in removed && seen.add(line)) collected.add(line)
        }
        if (collected.isEmpty()) {
            for (line in STATIC_MIRRORS) {
                if (line !in removed && seen.add(line)) collected.add(line)
            }
        }
        return collected
    }

    private fun fetchPublishJs(page: String): String {
        val pageUrl = page.trimEnd('/') + "/"
        val htmlResponse = DomainHttp.get(pageUrl, mapOf("Accept" to "text/html", "User-Agent" to UA), timeoutMs = 10000)
        if (!htmlResponse.isSuccessful) return ""
        val script = HtmlText.firstGroup(htmlResponse.body, """src="([^"]*\.js[^"]*)"""")
            .ifBlank { "publish.js" }
        val clean = script.lowercase(Locale.ROOT)
        if (clean.contains("://") || clean.contains("@") || clean.contains("#") || clean.contains(" ") ||
            clean.contains("..") || clean.contains("\\")) return ""
        val resolved = runCatching { URI(pageUrl).resolve(script).toString() }.getOrNull() ?: return ""
        val js = DomainHttp.get(resolved, mapOf("Accept" to "application/javascript", "User-Agent" to UA), timeoutMs = 10000)
        return if (js.isSuccessful) js.body else ""
    }

    private fun literalUrlArray(js: String, name: String): List<String> {
        val pattern = Regex("""(?:var|let|const)\s+${Regex.escape(name)}\s*=\s*\[([\s\S]*?)\]""")
        val body = pattern.find(js)?.groupValues?.getOrNull(1) ?: return emptyList()
        if (body.contains("(") || body.contains("+") || body.contains("concat") || body.contains("`") || body.contains("\${")) return emptyList()
        return Regex("""['"]([^'"]*)['"]""").findAll(body).map { it.groupValues[1].trim() }
            .filter { it.startsWith("https://") }.distinct().toList()
    }

    private fun jsStringArray(js: String, declaration: String): List<String> {
        val name = declaration.substringAfterLast(' ').trim()
        if (name.isEmpty()) return emptyList()
        val body = Regex("""(?:var|let|const)\s+${Regex.escape(name)}\s*=\s*\[([\s\S]*?)\]""")
            .find(js)?.groupValues?.getOrNull(1) ?: return emptyList()
        if (body.contains("(") || body.contains("+") || body.contains("concat") || body.contains("`") || body.contains("\${")) return emptyList()
        return Regex("""['"]([^'"]*)['"]""").findAll(body).map { it.groupValues[1].trim() }
            .filter { it.isNotEmpty() && it != "JumpPage" && !it.startsWith("http") }.toList()
    }

    private fun validDnsName(host: String): Boolean =
        host.length in 4..253 && Regex("""^[A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?\.[A-Za-z]{2,}$""").matches(host)

    private fun healthyVideoFeedData(body: String): Boolean {
        val root = runCatching { JSONObject(body) }.getOrNull()
        if (root != null) {
            if (root.optInt("status", 1) == 0) return false
            val data = root.optJSONObject("data")
            val items = data?.optJSONArray("items") ?: data?.optJSONObject("videos")?.optJSONArray("items") ?: root.optJSONArray("items")
            if (items != null) return items.length() > 0
            return root.optInt("status", 0) == 1 || data != null
        }
        return body.trim().startsWith("[")
    }

    // MARK: - 列表 / 专题 / 详情

    fun feed(categoryId: String, page: Int, query: String): DiscoverFeed {
        val pageNumber = page.coerceAtLeast(1)
        if (query.isNotBlank()) {
            val root = request("GET", "/api/search?q=${percentEncode(query)}&page=1&size=30")
            val items = parseCards(root)
            return DiscoverFeed(items, pageNumber, false, "黄果短剧 · 搜索 · ${items.size} 条 · ${hostLabel()}")
        }
        return when (categoryId) {
            "recommend", "latest", "ai-duanju", "ai-manju", "rank_hot", "rank_recommend", "rank_potential" -> {
                val ssrPath = when (categoryId) {
                    "recommend" -> if (pageNumber > 1) "/recommend/$pageNumber/" else "/recommend/"
                    "latest" -> if (pageNumber > 1) "/newest/$pageNumber/" else "/newest/"
                    "ai-duanju" -> if (pageNumber > 1) "/ai-duanju/$pageNumber/" else "/ai-duanju/"
                    "ai-manju" -> if (pageNumber > 1) "/ai-manju/$pageNumber/" else "/ai-manju/"
                    "rank_hot" -> "/ranks/hot/"
                    "rank_recommend" -> "/ranks/recommend/"
                    else -> "/ranks/potential/"
                }
                val isRank = categoryId.startsWith("rank_")
                var items = if (isRank) {
                    // 对齐 HGService.rankItems：SSR 偶发 503/挑战/改版时用公开 JSON 榜单接口兜底。
                    runCatching { ssrItems(ssrPath, ranking = true, pageNumber) }.getOrDefault(emptyList())
                } else {
                    ssrItems(ssrPath, ranking = false, pageNumber)
                }
                if (items.isEmpty() && isRank) {
                    val apiPath = when (categoryId) {
                        "rank_hot" -> "/api/ranks/hot"
                        "rank_recommend" -> "/api/ranks/recommend"
                        else -> "/api/ranks/potential"
                    }
                    items = parseCards(request("GET", apiPath))
                    if (items.isEmpty()) throw DiscoverException("该榜单当前没有返回可展示的内容；请切换榜单或稍后重试")
                }
                val hasMore = !isRank && items.size >= 12
                DiscoverFeed(items, pageNumber, hasMore, "黄果短剧 · ${items.size} 条 · ${hostLabel()}")
            }
            "original" -> {
                val root = request("GET", "/api/videos?is_original=1&page=$pageNumber&size=30")
                val items = parseCards(root)
                DiscoverFeed(items, pageNumber, items.size >= 24 && pageNumber < 20, "黄果短剧 · ${items.size} 条 · ${hostLabel()}")
            }
            else -> {
                val root = request("GET", "/api/videos?page=$pageNumber&size=30")
                val items = parseCards(root)
                DiscoverFeed(items, pageNumber, items.size >= 24 && pageNumber < 20, "黄果短剧 · ${items.size} 条 · ${hostLabel()}")
            }
        }
    }

    fun topics(): List<DiscoverTopic> {
        val root = request("GET", "/api/topics?size=100")
        val data = root.optJSONObject("data") ?: root
        val array = data.optJSONArray("items") ?: root.optJSONArray("items") ?: return emptyList()
        val out = ArrayList<DiscoverTopic>()
        for (i in 0 until array.length()) {
            val card = array.optJSONObject(i) ?: continue
            val title = text(card, "title")
            val slug = text(card, "slug")
            if (title.isEmpty() || slug.isEmpty()) continue
            val count = intOf(card, "video_count")
            val cover = resolveCover(text(card, "cover").ifBlank { text(card, "poster") })
            out.add(DiscoverTopic(slug, title, "$count 部", text(card, "intro"), cover))
        }
        return out
    }

    fun topicItems(slug: String): List<DiscoverItem> {
        val target = slug.trim()
        if (target.isEmpty()) return emptyList()
        return parseCards(request("GET", "/api/topics/${percentEncode(target)}"))
    }

    /** 分集播放地址（dx150 playback 作用域）：返回 HLS/MP4 直链。 */
    fun playback(videoId: String, episode: Int): String {
        val id = videoId.trim()
        if (id.isEmpty() || episode <= 0) throw DiscoverException("缺少有效的剧集与分集编号")
        val root = try {
            request("POST", "/api/videos/${percentEncode(id)}/episodes/$episode/playback", JSONObject())
        } catch (error: Exception) {
            try {
                request("GET", "/api/videos/${percentEncode(id)}/play?ep=$episode&page_texts=0")
            } catch (_: Exception) {
                throw error
            }
        }
        val data = root.optJSONObject("data") ?: root
        val streams = data.optJSONObject("streams")
        val candidates = listOf(
            streams?.optString("main").orEmpty(),
            streams?.optString("preview").orEmpty(),
            data.optString("video_url").orEmpty(),
            data.optString("url").orEmpty(),
        )
        val url = candidates.firstOrNull { it.startsWith("http") || it.startsWith("//") }.orEmpty()
        if (url.isBlank()) {
            val locked = data.optString("message").ifBlank { data.optString("error") }
            throw DiscoverException(locked.ifBlank { "该分集暂未返回可播放地址（可能需要登录）" })
        }
        return if (url.startsWith("//")) "https:$url" else url
    }

    fun detail(id: String): DiscoverDetail {
        if (id.isBlank()) throw DiscoverException("缺少黄果短剧编号")
        val root = request("GET", "/api/videos/${percentEncode(id)}")
        val detail = root.optJSONObject("data")?.takeIf { it.has("title") || it.has("episodes") } ?: root
        val title = text(detail, "title").ifBlank { "黄果短剧" }
        val cover = resolveCover(text(detail, "cover").ifBlank { text(detail, "poster") })
        val description = text(detail, "description").ifBlank { text(detail, "synopsis") }
        val tags = stringList(detail.opt("tags"))
        val episodes = detail.optJSONArray("episodes") ?: JSONArray()
        val resources = ArrayList<DiscoverResource>()
        for (index in 0 until episodes.length()) {
            val episode = episodes.optJSONObject(index) ?: continue
            val number = intOf(episode, "ep_num", index + 1)
            resources.add(DiscoverResource(label = "第 $number 集", url = "huangguo://video/$id/$number", kind = "episode"))
        }
        if (resources.isEmpty()) {
            val total = intOf(detail, "episode_count", 0)
            for (number in 1..total.coerceIn(0, 200)) {
                resources.add(DiscoverResource("第 $number 集", "huangguo://video/$id/$number", "episode"))
            }
        }
        val metaParts = ArrayList<String>()
        val count = intOf(detail, "episode_count", episodes.length())
        if (count > 0) metaParts.add("共 $count 集")
        val score = doubleOf(detail, "score")
        if (score > 0) metaParts.add("评分 ${String.format(Locale.ROOT, "%.1f", score)}")
        if (detail.has("is_finished")) metaParts.add(if (boolOf(detail, "is_finished")) "已完结" else "连载中")
        val date = text(detail, "created_at").take(10)
        if (date.isNotBlank()) metaParts.add(date)
        val meta = metaParts.joinToString(" · ").ifBlank { "黄果短剧" }
        return DiscoverDetail(
            id = id,
            moduleId = "huangguo",
            title = title,
            subtitle = meta,
            coverUrl = cover,
            meta = meta,
            synopsis = description,
            pageUrl = "https://huangguoai.com/",
            resources = resources,
            tags = tags,
        )
    }

    // ---- 请求：线路轮转 + dx150 网关 ----

    private fun request(method: String, path: String, body: JSONObject? = null): JSONObject {
        var lastError = "黄果短剧线路不可用"
        val ordered = listOf(activeLine) + lines().filter { it != activeLine }
        for (line in ordered.distinct()) {
            try {
                val root = client(line).call(method, path, body)
                if (method == "GET" && root.has("status") && root.optInt("status", 0) != 1) {
                    lastError = root.optString("msg").ifBlank { "黄果接口返回失败" }
                    continue
                }
                if (activeLine != line) {
                    activeLine = line
                    storeString(KEY_ACTIVE, line)
                }
                return root
            } catch (error: Exception) {
                lastError = error.message ?: "黄果线路请求失败"
            }
        }
        throw DiscoverException(lastError)
    }

    private fun fetchHtml(path: String): String {
        var lastError = "黄果页面不可用"
        val ordered = (listOf(activeLine) + lines()).filter { it.isNotBlank() }.distinct()
        for (line in ordered) {
            try {
                val response = DomainHttp.get("$line$path", mapOf(
                    "Accept" to "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
                    "User-Agent" to UA,
                    "Referer" to "$line/",
                ), timeoutMs = 14000)
                if (!response.isSuccessful || response.body.length < 500) {
                    lastError = "黄果页面 HTTP ${response.status}"
                    continue
                }
                if (activeLine != line) {
                    activeLine = line
                    storeString(KEY_ACTIVE, line)
                }
                return response.body
            } catch (error: Exception) {
                lastError = error.message ?: "黄果页面请求失败"
            }
        }
        throw DiscoverException(lastError)
    }

    private fun ssrItems(path: String, ranking: Boolean, page: Int): List<DiscoverItem> {
        val html = fetchHtml(path)
        val scope = html.indexOf("<main").let { if (it >= 0) html.substring(it) else html }
        val cardClass = if (ranking) "hg-rank-item" else "hg-drama-card"
        val regex = Regex("""<[^>]+class=["'][^"']*$cardClass[^"']*["'][\s\S]*?(?=<[^>]+class=["'][^"']*$cardClass[^"']*["']|</main>|$)""")
        val result = ArrayList<DiscoverItem>()
        val seen = HashSet<String>()
        for (match in regex.findAll(scope)) {
            val chunk = match.value
            val id = HtmlText.firstGroup(chunk, """/(?:video|detail)/(\d+)""")
            if (id.isBlank() || !seen.add(id)) continue
            var cover = HtmlText.attr(HtmlText.firstGroup(chunk, """(<[^>]+data-src=[^>]+>)"""), "data-src")
            if (cover.isBlank() || cover.contains("placeholder")) {
                cover = HtmlText.attr(HtmlText.firstGroup(chunk, """(<img[^>]+src=[^>]+>)"""), "src")
            }
            if (cover.contains("placeholder")) cover = ""
            val title = HtmlText.plain(HtmlText.firstGroup(chunk, """${cardClass}__title[^>]*>([\s\S]*?)</"""))
                .ifBlank { HtmlText.attr(HtmlText.firstGroup(chunk, """(<img[^>]+alt=[^>]+>)"""), "alt") }
            if (title.isBlank()) continue
            val score = HtmlText.plain(HtmlText.firstGroup(chunk, """${cardClass}__score[^>]*>([\s\S]*?)</""")).toDoubleOrNull() ?: 0.0
            val episodeText = HtmlText.plain(HtmlText.firstGroup(chunk, """${cardClass}__episode[^>]*>([\s\S]*?)</"""))
            val episodes = episodeText.filter { it.isDigit() }.toIntOrNull() ?: 0
            val tags = ArrayList<String>()
            if (score > 0) tags.add("评分 ${String.format(Locale.ROOT, "%.1f", score)}")
            val subtitle = buildString {
                if (episodes > 0) append("共 $episodes 集")
                if (episodes > 0 && score > 0) append(" · ")
                if (score > 0) append("评分 ${String.format(Locale.ROOT, "%.1f", score)}")
                if (isEmpty()) append("黄果短剧")
            }
            result.add(DiscoverItem(
                id = id, title = title, subtitle = subtitle,
                coverUrl = resolveCover(cover), tags = tags,
                badge = if (episodes > 0) "共 $episodes 集" else "", url = "huangguo://video/$id",
            ))
            if (result.size >= 60) break
        }
        if (result.isEmpty()) throw DiscoverException("该分类当前没有返回可展示的剧集卡片；请切换分类或检查线路")
        return result
    }

    private fun parseCards(root: JSONObject): List<DiscoverItem> {
        val data = root.optJSONObject("data")
        var array = data?.optJSONArray("items")
        if (array == null || array.length() == 0) array = data?.optJSONObject("videos")?.optJSONArray("items")
        if (array == null || array.length() == 0) (root.opt("data") as? JSONArray)?.let { array = it }
        if (array == null || array.length() == 0) array = root.optJSONArray("items")
        if (array == null) return emptyList()
        val result = ArrayList<DiscoverItem>()
        for (i in 0 until array.length()) {
            val card = array.optJSONObject(i) ?: continue
            val id = text(card, "id").ifBlank { text(card, "video_id") }
            if (id.isBlank()) continue
            val title = text(card, "title").ifBlank { "黄果短剧" }
            val cover = resolveCover(text(card, "cover").ifBlank { text(card, "poster") })
            val episodes = intOf(card, "episode_count", intOf(card, "total_episodes", 0))
            val finished = boolOf(card, "is_finished")
            val score = doubleOf(card, "score")
            val subtitle = buildString {
                if (episodes > 0) append("共 $episodes 集 · ")
                append(if (finished) "已完结" else "连载中")
                if (score > 0) append(" · 评分 ${String.format(Locale.ROOT, "%.1f", score)}")
            }
            result.add(
                DiscoverItem(
                    id = id,
                    title = title,
                    subtitle = subtitle,
                    coverUrl = cover,
                    tags = stringList(card.opt("tags")).take(4),
                    badge = if (finished) "完结" else "连载中",
                    url = "huangguo://video/$id",
                    description = text(card, "description"),
                )
            )
        }
        return result
    }

    private fun resolveCover(raw: String): String {
        val value = raw.trim()
        if (value.isEmpty()) return ""
        if (value.startsWith("//")) return "https:$value"
        if (value.startsWith("http://") || value.startsWith("https://")) return value
        return "$activeLine/${value.trimStart('/')}"
    }

    private fun hostLabel(): String = activeLine.removePrefix("https://")

    private fun text(obj: JSONObject, key: String): String {
        val value = obj.opt(key) ?: return ""
        if (value == JSONObject.NULL) return ""
        return value.toString().trim()
    }

    private fun intOf(obj: JSONObject, key: String, fallback: Int = 0): Int {
        val value = obj.opt(key) ?: return fallback
        if (value == JSONObject.NULL) return fallback
        return when (value) {
            is Number -> value.toInt()
            is Boolean -> if (value) 1 else 0
            else -> value.toString().trim().toIntOrNull()
                ?: value.toString().trim().toDoubleOrNull()?.toInt()
                ?: fallback
        }
    }

    private fun doubleOf(obj: JSONObject, key: String): Double {
        val value = obj.opt(key) ?: return 0.0
        if (value == JSONObject.NULL) return 0.0
        return when (value) {
            is Number -> value.toDouble()
            else -> value.toString().trim().toDoubleOrNull() ?: 0.0
        }
    }

    private fun boolOf(obj: JSONObject, key: String): Boolean {
        val value = obj.opt(key) ?: return false
        return when (value) {
            is Boolean -> value
            is Number -> value.toInt() != 0
            else -> value.toString().trim().lowercase(Locale.ROOT) in setOf("1", "true", "yes")
        }
    }

    private fun stringList(value: Any?): List<String> {
        val array = value as? JSONArray ?: return emptyList()
        val out = ArrayList<String>()
        for (i in 0 until array.length()) {
            val entry = array.opt(i)
            val label = when (entry) {
                is JSONObject -> listOf("name", "title", "label").map { entry.optString(it).trim() }.firstOrNull { it.isNotEmpty() }.orEmpty()
                null -> ""
                else -> entry.toString().trim()
            }
            if (label.isNotEmpty()) out.add(label)
        }
        return out
    }

    // MARK: - 线路偏好持久化（SharedPreferences；无 Context 的纯单测走内存 Map）

    private fun storedString(key: String, fallback: String): String =
        prefs?.getString(key, fallback) ?: memory[key] ?: fallback

    private fun storeString(key: String, value: String) {
        memory[key] = value
        prefs?.edit()?.putString(key, value)?.apply()
    }

    private fun removeStored(key: String) {
        memory.remove(key)
        prefs?.edit()?.remove(key)?.apply()
    }

    private fun storedLong(key: String, fallback: Long): Long =
        prefs?.getLong(key, fallback) ?: memory[key]?.toLongOrNull() ?: fallback

    private fun storeLong(key: String, value: Long) {
        memory[key] = value.toString()
        prefs?.edit()?.putLong(key, value)?.apply()
    }

    private fun storedListText(key: String): String = storedString(key, "[]")

    private fun storedList(key: String): List<String> {
        val raw = storedListText(key)
        val out = ArrayList<String>()
        runCatching {
            val array = JSONArray(raw)
            for (i in 0 until array.length()) {
                val value = array.optString(i).trim()
                if (value.isNotEmpty()) out.add(value)
            }
        }
        return out
    }

    private fun storeList(key: String, values: List<String>) {
        val array = JSONArray()
        values.distinct().forEach { array.put(it) }
        storeString(key, array.toString())
    }

    private fun publishLines(): List<String> = storedList(KEY_PUBLISH_LINES)

    private fun removedLines(): List<String> = storedList(KEY_REMOVED_LINES)

    private fun percentEncode(value: String): String =
        java.net.URLEncoder.encode(value, "UTF-8").replace("+", "%20")

    companion object {
        const val DEFAULT_LINE = "https://huangguoai.com"
        private const val KEY_ACTIVE = "line"
        private const val KEY_PUBLISH_LINES = "publishLines"
        private const val KEY_REMOVED_LINES = "removedLines"
        private const val KEY_LAST_PUBLISH_CHECK = "lastPublishCheck"
        const val UA = "Mozilla/5.0 (Linux; Android 16; Pixel 9) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36"
        val PUBLISH_PAGES = listOf("https://huangguoai.pages.dev/", "https://huang-guo.pages.dev/")
        val STATIC_MIRRORS = listOf(
            "https://fdu.zekpkeusp.cc",
            "https://pku.kplsifomz.cc",
            "https://hust.zekpkeusp.cc",
            "https://fdu.kplsifomz.cc",
            "https://pku.zekpkeusp.cc",
            "https://hust.kplsifomz.cc",
            "https://hust.uvtpxsjs.cc",
            "https://bnu.qdzsjtzsb.cc",
            "https://nku.uvtpxsjs.cc",
            "https://nju.qdzsjtzsb.cc",
            "https://thu.uvtpxsjs.cc",
            "https://whu.qdzsjtzsb.cc",
            "https://d2f1636icqru0f.cloudfront.net",
            "https://d2prlw64zv3q3a.cloudfront.net",
        )
    }
}