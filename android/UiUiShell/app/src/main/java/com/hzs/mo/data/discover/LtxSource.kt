package com.hzs.mo.data.discover

import android.content.Context
import com.hzs.mo.data.AtomicCacheWriter
import com.hzs.mo.data.MomStorage
import com.hzs.mo.data.cloud.MOMCloudClient
import com.hzs.mo.domain.discover.DiscoverCategory
import com.hzs.mo.domain.discover.DiscoverDetail
import com.hzs.mo.domain.discover.DiscoverException
import com.hzs.mo.domain.discover.DiscoverFeed
import com.hzs.mo.domain.discover.DiscoverItem
import com.hzs.mo.domain.discover.DiscoverResource
import com.hzs.mo.domain.flash.LtxCatalog
import com.hzs.mo.domain.model.FlashLtxResource
import com.hzs.mo.domain.model.FlashLtxSearchItem
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.net.URLDecoder
import java.net.URLEncoder
import java.util.Locale

/**
 * LTX 专区（MOM 0.12.1 MOMLTX 目录与同步链路移植）：
 *  - 内置 `assets/ltx_catalog.json` 只做首次安装/断网兜底；
 *  - 运行期目录写入 `mom/LTX/catalog.json`，合并优先级 内置种子 < 持久目录 < 最新远端；
 *  - 手动过门后使用 [LtxClient] 加密接口 `/api/items` 做权威全量对账（新增/更新/下架）；
 *  - 未过门或加密接口失败时回退公开通道：sitemap.xml + 首页 `__LTX_INIT__` firstPage + 新增番号详情 SSR；
 *  - 目录页 / 搜索读取合并后的目录；详情在过门后调用 `/api/items/query` 补链并回写资源。
 */
class LtxSource(
    private val context: Context?,
    private val testCatalogDir: File? = null,
    private val cloud: MOMCloudClient? = null,
) {
    private fun cloudOn(): Boolean = testCatalogDir == null && cloud?.enabled == true
    private val lock = Any()
    private val appContext = context?.applicationContext
    @Volatile
    private var cached: List<FlashLtxSearchItem>? = null
    @Volatile
    private var lastSummary: String = ""
    // 目录同步的网络阶段不持有 lock：列表/详情可立即读取本地目录，不必等待 sitemap/API 超时。
    private var syncInFlight = false

    private val catalogFile: File
        get() {
            if (testCatalogDir != null) return File(File(testCatalogDir, "LTX"), "catalog.json")
            val ctx = appContext ?: return File(File(System.getProperty("java.io.tmpdir") ?: "/tmp", "mom_ltx_jvm"), "catalog.json")
            val root = runCatching { MomStorage.momRoot(ctx) }.getOrElse { ctx.filesDir }
            return File(File(root, "LTX"), "catalog.json")
        }

    /** 对齐 LTXSection.swift：LTX 专区无分类 chips，只有全站目录 + 搜索；4K 是封面徽标而非筛选分类。 */
    fun categories(): List<DiscoverCategory> = emptyList()

    fun feed(categoryId: String, page: Int, query: String): DiscoverFeed {
        val client = cloud
        if (client != null && cloudOn()) {
            runCatching { return cloudFeed(client, page, query) }
        }
        val all = items()
        if (query.isNotBlank()) {
            val found = LtxCatalog.search(all, query, limit = 200)
            val from = ((page - 1).coerceAtLeast(0)) * PAGE_SIZE
            val slice = if (from >= found.size) emptyList() else found.subList(from, minOf(from + PAGE_SIZE, found.size))
            return DiscoverFeed(
                items = slice.map(::toItem),
                page = page,
                hasMore = from + slice.size < found.size,
                totalLabel = "命中 ${found.size} 条",
            )
        }
        val source = when (categoryId) {
            "new" -> all.sortedWith(compareByDescending<FlashLtxSearchItem> { it.date }.thenByDescending { it.code })
            else -> all
        }
        val from = ((page - 1).coerceAtLeast(0)) * PAGE_SIZE
        val slice = if (from >= source.size) emptyList() else source.subList(from, minOf(from + PAGE_SIZE, source.size))
        return DiscoverFeed(
            items = slice.map(::toItem),
            page = page,
            hasMore = from + slice.size < source.size,
            totalLabel = "共 ${all.size} 条",
        )
    }

    /** 详情：云端开启时优先读 MOM-Cloud 实时条目；关闭时读本地合并目录并按需过门补链。 */
    fun detail(id: String, gateCookie: String? = null): DiscoverDetail {
        val target = id.trim()
        val client = cloud
        if (client != null && cloudOn()) {
            runCatching {
                val item = toCloudItem(client.ltxItem(target, refresh = false))
                return detailFromItem(item, cloudSource = true)
            }
        }
        if (!gateCookie.isNullOrBlank()) {
            runCatching {
                val ltxClient = LtxClient(gateCookie)
                val remote = ltxClient.fetchItem(target)
                if (remote != null) updateRemoteItem(remote)
            }
        }
        val item = items().firstOrNull { it.code.equals(target, ignoreCase = true) }
            ?: throw DiscoverException("LTX 目录中找不到番号：$target")
        return detailFromItem(item, cloudSource = false)
    }

    private fun detailFromItem(item: FlashLtxSearchItem, cloudSource: Boolean): DiscoverDetail {
        val resources = ArrayList<DiscoverResource>()
        for (resource in item.resources) {
            val kind = when {
                resource.link.startsWith("magnet:", true) -> "magnet"
                resource.link.startsWith("ed2k:", true) -> "ed2k"
                else -> "link"
            }
            val label = when (kind) {
                "magnet" -> "磁力链接"
                "ed2k" -> "ed2k 链接"
                else -> "资源链接"
            }
            resources.add(DiscoverResource(label = label, url = resource.link, kind = kind))
        }
        if (resources.isEmpty() && item.pageUrl.isNotBlank()) {
            resources.add(DiscoverResource(label = "打开 LTX 原站页面（需过门）", url = item.pageUrl, kind = "web"))
        }
        val meta = buildList {
            add("番号 ${item.code}")
            if (item.score > 0) add("评分 ${"%.1f".format(Locale.ROOT, item.score)}")
            if (item.date.isNotBlank()) add(item.date)
            if (item.maker.isNotBlank()) add(item.maker)
            if (item.actors.isNotEmpty()) add("演员 ${item.actors.take(4).joinToString(" / ")}")
            if (item.genres.isNotEmpty()) add("类型 ${item.genres.take(4).joinToString(" / ")}")
        }.joinToString(" · ")
        val synopsis = buildString {
            if (item.titleZh.isNotBlank()) append(item.titleZh)
            if (item.title.isNotBlank() && item.title != item.titleZh) {
                if (isNotEmpty()) append("\n")
                append(item.title)
            }
            if (resources.isEmpty() || resources.all { it.kind == "web" }) {
                if (isNotEmpty()) append("\n\n")
                if (cloudSource) {
                    append("MOM-Cloud 暂未返回该条目的磁力 / ed2k 链接，可在详情页刷新或稍后重试。")
                } else {
                    append("磁力 / ed2k 由 LTX 加密接口返回：请先在发现页完成过门，再在详情页刷新资源链接。")
                }
            }
        }
        return DiscoverDetail(
            id = item.code,
            moduleId = "ltx",
            title = item.titleZh.ifBlank { item.title }.ifBlank { item.code },
            subtitle = meta,
            coverUrl = item.coverUrl,
            meta = meta,
            synopsis = synopsis,
            pageUrl = item.pageUrl,
            resources = resources,
        )
    }

    fun lastSummary(): String = lastSummary

    /**
     * 目录同步入口（IO 线程执行）：
     * 1. gateCookie 非空：先走加密 `/api/items` 权威分页对账；
     * 2. 加密失败或未过门：回退公开 sitemap + 首页 SSR + 新增番号详情 SSR；
     * 3. 同步失败保留上次持久目录并返回明确摘要。
     */
    fun sync(gateCookie: String?, force: Boolean = false, onProgress: (String) -> Unit = {}): LtxSyncResult {
        synchronized(lock) {
            if (syncInFlight) {
                val total = cached?.size ?: 0
                return LtxSyncResult(
                    success = false, added = 0, updated = 0, removed = 0, total = total,
                    summary = "正在同步目录…", usedEncryptedApi = false, error = "sync_in_flight",
                )
            }
            syncInFlight = true
        }
        try {
            val client = cloud
            if (client != null && cloudOn()) {
                onProgress("正在连接 MOM-Cloud 实时目录…")
                val root = client.ltxItems(query = "", limit = 1, offset = 0)
                val total = root.optInt("catalog_live_total", 0).takeIf { it > 0 }
                    ?: root.optInt("catalog_total", root.optInt("total", 0))
                lastSummary = "MOM-Cloud 实时目录 · 共 $total 条"
                return LtxSyncResult(
                    success = true, added = 0, updated = 0, removed = 0, total = total,
                    summary = lastSummary, usedEncryptedApi = false, error = "",
                )
            }
            val starting = items()
            val existing = LinkedHashMap<String, FlashLtxSearchItem>()
            for (item in starting) existing[item.code] = item
            val previousTotal = existing.size
            val previousSummary = lastSummary
            onProgress("正在检查更新…")
            var apiFailure: String? = null
            if (!gateCookie.isNullOrBlank()) {
                try {
                    val result = syncViaEncryptedApi(gateCookie, existing, onProgress)
                    lastSummary = result.summary
                    return result
                } catch (e: Exception) {
                    apiFailure = e.message ?: "加密 API 同步失败"
                }
            }
            return try {
                val result = syncViaPublicChannel(existing, onProgress)
                val note = if (apiFailure != null) "加密接口失败已回退公开通道 · " else ""
                val final = result.copy(summary = if (result.summary.isNotEmpty()) note + result.summary else result.summary)
                lastSummary = final.summary
                final
            } catch (e: Exception) {
                val detail = listOfNotNull(e.message, apiFailure).joinToString("；")
                lastSummary = if (previousTotal > 0) "同步失败，显示上次缓存（共 $previousTotal 条）" else previousSummary
                LtxSyncResult(false, 0, 0, 0, previousTotal, lastSummary, false, detail)
            }
        } finally {
            synchronized(lock) { syncInFlight = false }
        }
    }

    private fun syncViaEncryptedApi(
        gateCookie: String,
        existing: LinkedHashMap<String, FlashLtxSearchItem>,
        onProgress: (String) -> Unit,
    ): LtxSyncResult {
        val client = LtxClient(gateCookie)
        val pageSize = 200
        val first = client.fetchPage(0, pageSize)
        if (first.total <= 0 || first.items.isEmpty()) throw IllegalStateException("LTX /api/items 首页为空")
        val total = first.total
        val collected = LinkedHashMap<String, FlashLtxSearchItem>()
        fun absorb(items: List<FlashLtxSearchItem>) {
            for (item in items) {
                if (item.code.isBlank()) continue
                collected[item.code] = mergeItem(collected[item.code], item)
            }
        }
        absorb(parseJsonItems(first.items))
        var offset = first.offset + first.items.size
        var pages = 1
        val maxPages = maxOf(16, total / pageSize + 12)
        while (offset < total) {
            if (pages >= maxPages) throw IllegalStateException("LTX 分页超过上限 total=$total offset=$offset")
            val page = client.fetchPage(offset, pageSize)
            if (page.items.isEmpty()) throw IllegalStateException("LTX 分页提前为空 offset=$offset")
            absorb(parseJsonItems(page.items))
            val next = page.offset + page.items.size
            if (next <= offset) throw IllegalStateException("LTX 分页无进展 offset=$offset")
            offset = next
            pages += 1
            onProgress("正在同步云端目录 ${minOf(offset, total)}/$total…")
            // 实测经代理访问 /api/items 会在连续分页后触发 429（retry_after=60）；
            // 主动按约 1.1 秒/页节流，遇到 429 时 LtxClient 会按 retry_after 退避重试。
            runCatching { Thread.sleep(1100L) }
        }
        if (collected.size < (total * 0.95).toInt()) {
            throw IllegalStateException("LTX 云端目录不完整 ${collected.size}/$total")
        }
        val authoritative = collected.keys
        val merged = LinkedHashMap<String, FlashLtxSearchItem>()
        for ((code, old) in existing) {
            if (code in authoritative) merged[code] = old
        }
        var added = 0
        var updated = 0
        var removed = 0
        for ((code, incoming) in collected) {
            val old = existing[code]
            if (old == null) {
                merged[code] = incoming
                added += 1
            } else {
                val next = mergeItem(old, incoming)
                if (next != old) updated += 1
                merged[code] = next
            }
        }
        removed = existing.keys.count { it !in authoritative }
        applyAndPersist(merged.values.toList())
        val parts = ArrayList<String>()
        if (added > 0) parts.add("新增 $added 条")
        if (updated > 0) parts.add("更新 $updated 条")
        if (removed > 0) parts.add("下架 $removed 条")
        val summary = if (parts.isEmpty()) "已是最新 · 共 ${merged.size} 条" else parts.joinToString(" · ") + " · 共 ${merged.size} 条"
        return LtxSyncResult(true, added, updated, removed, merged.size, summary, true, "")
    }

    private fun syncViaPublicChannel(
        existing: LinkedHashMap<String, FlashLtxSearchItem>,
        onProgress: (String) -> Unit,
    ): LtxSyncResult {
        val client = LtxClient("")
        val sitemapText = runCatching { client.fetchPublicText("/sitemap.xml", 15000) }.getOrDefault("")
        val homeHtml = runCatching { client.fetchPublicText("/", 15000) }.getOrDefault("")
        val sitemapCodes = parseSitemapCodes(sitemapText)
        val firstPage = parseFirstPage(homeHtml)
        val homeItems = firstPage?.let { parseInitItems(it) }.orEmpty()
        val homeCodes = homeItems.map { it.code }.filter { it.isNotBlank() }
        if (sitemapCodes.isEmpty() && homeCodes.isEmpty()) {
            throw IllegalStateException("sitemap 与首页均未取到有效目录")
        }
        val discovered = LinkedHashSet<String>()
        discovered.addAll(homeCodes)
        discovered.addAll(sitemapCodes)
        val known = existing.keys
        val newCodes = discovered.filter { it !in known }
        val incoming = LinkedHashMap<String, FlashLtxSearchItem>()
        for (item in homeItems) incoming[item.code] = mergeItem(incoming[item.code], item)
        var failedNew = 0
        if (newCodes.isNotEmpty()) {
            onProgress("正在获取新增资源（${newCodes.size} 条待补）…")
            val fetchList = newCodes.take(MAX_NEW_DETAIL_FETCH)
            for ((index, code) in fetchList.withIndex()) {
                val detail = runCatching {
                    val html = client.fetchPublicText("/movie/${URLEncoder.encode(code, "UTF-8")}", 12000)
                    parseFirstPage(html)?.let { page -> parseInitItems(page).firstOrNull { it.code.equals(code, true) } }
                }.getOrNull()
                if (detail != null) {
                    incoming[detail.code] = mergeItem(incoming[detail.code], detail)
                } else {
                    failedNew += 1
                }
                if (index % 6 == 5) onProgress("正在获取新增资源 ${index + 1}/${fetchList.size}…")
            }
            failedNew += (newCodes.size - fetchList.size).coerceAtLeast(0)
        }

        // 下架对账安全阈值：sitemap 数量达到本地活性目录 50% 且 >= 500 条才清理远端消失条目。
        var authoritative: Set<String>? = null
        if (sitemapCodes.isNotEmpty()) {
            val sitemapSet = sitemapCodes.toSet()
            val unionSet = (sitemapCodes + homeCodes).toSet()
            val minSafe = maxOf(500, (existing.size * 0.50).toInt())
            if (sitemapSet.size >= minSafe) authoritative = unionSet
        }
        val merged = LinkedHashMap(existing)
        var added = 0
        var updated = 0
        for ((code, incomingItem) in incoming) {
            if (authoritative != null && code !in authoritative) continue
            val old = merged[code]
            if (old == null) {
                merged[code] = incomingItem
                added += 1
            } else {
                val next = mergeItem(old, incomingItem)
                if (next != old) updated += 1
                merged[code] = next
            }
        }
        var removed = 0
        if (authoritative != null) {
            val removeCodes = merged.keys.filter { it !in authoritative }
            for (code in removeCodes) merged.remove(code)
            removed = removeCodes.size
        }
        applyAndPersist(merged.values.toList())
        val parts = ArrayList<String>()
        if (added > 0) parts.add("新增 $added 条")
        if (updated > 0) parts.add("更新 $updated 条")
        if (removed > 0) parts.add("下架 $removed 条")
        if (failedNew > 0) parts.add("$failedNew 条暂未取到")
        val summary = if (parts.isEmpty()) "已是最新 · 共 ${merged.size} 条" else parts.joinToString(" · ") + " · 共 ${merged.size} 条"
        return LtxSyncResult(true, added, updated, removed, merged.size, summary, false, "")
    }

    private fun applyAndPersist(list: List<FlashLtxSearchItem>) {
        synchronized(lock) {
            val current = cached
            val merged = if (current == null || current.isEmpty()) {
                list
            } else {
                val currentByCode = HashMap<String, FlashLtxSearchItem>(current.size * 2)
                for (item in current) currentByCode[item.code] = item
                list.map { item -> mergeItem(currentByCode[item.code], item) }
            }
            cached = merged
            persist(merged)
        }
    }

    private fun updateRemoteItem(remote: JSONObject) {
        synchronized(lock) {
            val parsed = parseJsonItems(listOf(remote))
            val incoming = parsed.firstOrNull() ?: return
            val current = LinkedHashMap<String, FlashLtxSearchItem>()
            for (item in items()) current[item.code] = item
            val old = current[incoming.code]
            val next = mergeItem(old, incoming)
            if (old != null && next == old) return
            current[incoming.code] = next
            applyAndPersist(current.values.toList())
        }
    }

    private fun parseJsonItems(objects: List<JSONObject>): List<FlashLtxSearchItem> {
        if (objects.isEmpty()) return emptyList()
        val array = JSONArray()
        objects.forEach(array::put)
        val page = JSONObject().put("items", array)
        return runCatching { LtxCatalog.parse(page.toString()) }.getOrDefault(emptyList())
            .map { normalizeCover(it) }
    }

    private fun parseFirstPage(html: String): JSONObject? {
        val marker = "id=\"__LTX_INIT__\""
        val markerIndex = html.indexOf(marker)
        if (markerIndex < 0) return null
        val openEnd = html.indexOf('>', markerIndex + marker.length)
        if (openEnd < 0) return null
        val closeStart = html.indexOf("</script>", openEnd + 1)
        if (closeStart < 0) return null
        val jsonText = html.substring(openEnd + 1, closeStart).trim()
        return runCatching { JSONObject(jsonText).optJSONObject("firstPage") }.getOrNull()
    }

    private fun parseInitItems(firstPage: JSONObject): List<FlashLtxSearchItem> {
        val rawItems = firstPage.optJSONArray("items") ?: return emptyList()
        val genreMap = HashMap<String, String>()
        firstPage.optJSONObject("genres")?.let { genres ->
            for (key in genres.keys()) {
                if (!key.startsWith("c")) continue
                val value = genres.opt(key)
                val label = when (value) {
                    is JSONArray -> (0 until value.length()).map { value.optString(it) }.firstOrNull { it.isNotBlank() }
                    is String -> value.takeIf { it.isNotBlank() }
                    else -> null
                }
                if (!label.isNullOrBlank()) genreMap[key] = label.trim()
            }
        }
        val normalized = JSONArray()
        val seen = HashSet<String>()
        for (i in 0 until rawItems.length()) {
            val raw = rawItems.optJSONObject(i) ?: continue
            val copy = JSONObject(raw.toString())
            val code = copy.optString("code").trim()
            if (code.isEmpty() || !seen.add(code)) continue
            val rawGenres = copy.optJSONArray("genres")
            if (rawGenres != null) {
                val labels = JSONArray()
                val seenLabels = HashSet<String>()
                for (g in 0 until rawGenres.length()) {
                    val key = rawGenres.optString(g).trim()
                    val label = genreMap[key] ?: key
                    if (label.isNotBlank() && seenLabels.add(label)) labels.put(label)
                }
                copy.put("genres", labels)
            }
            normalized.put(copy)
        }
        val page = JSONObject().put("items", normalized)
        return runCatching { LtxCatalog.parse(page.toString()) }.getOrDefault(emptyList())
            .map { normalizeCover(it) }
    }

    private fun parseSitemapCodes(xml: String): List<String> {
        if (xml.isBlank()) return emptyList()
        val regex = Regex("""<loc>\s*https?://ltxlib\.dpdns\.org/movie/([^<\s]+)\s*</loc>""", RegexOption.IGNORE_CASE)
        val seen = LinkedHashSet<String>()
        for (match in regex.findAll(xml)) {
            val raw = match.groupValues[1].replace("&amp;", "&")
            val decoded = runCatching { URLDecoder.decode(raw.replace("+", "%2B"), "UTF-8") }.getOrDefault(raw).trim()
            if (decoded.isNotEmpty()) seen.add(decoded)
        }
        return seen.toList()
    }

    private fun normalizeCover(item: FlashLtxSearchItem): FlashLtxSearchItem {
        val resolved = LtxCatalog.resolvedCover(item.coverUrl, item.code)
        return if (resolved == item.coverUrl) item else item.copy(coverUrl = resolved)
    }

    private fun mergeItem(existing: FlashLtxSearchItem?, incoming: FlashLtxSearchItem): FlashLtxSearchItem {
        if (existing == null) return normalizeCover(incoming)
        val incomingResources = incoming.resources.filter { it.isPlayable }
        val mergedResources = LinkedHashMap<String, FlashLtxResource>()
        for (resource in incomingResources) mergedResources[resource.link] = resource
        for (resource in existing.resources) if (resource.isPlayable && !mergedResources.containsKey(resource.link)) {
            mergedResources[resource.link] = resource
        }
        val resources = if (mergedResources.isEmpty()) existing.resources else mergedResources.values.toList()
        val cover = incoming.coverUrl.ifBlank { LtxCatalog.resolvedCover(existing.coverUrl, incoming.code) }
        return incoming.copy(
            title = incoming.title.ifBlank { existing.title },
            titleZh = incoming.titleZh.ifBlank { existing.titleZh },
            actors = incoming.actors.ifEmpty { existing.actors },
            date = incoming.date.ifBlank { existing.date },
            maker = incoming.maker.ifBlank { existing.maker },
            coverUrl = cover,
            pageUrl = incoming.pageUrl.ifBlank { existing.pageUrl },
            score = if (incoming.score > 0.0) incoming.score else existing.score,
            sizeBytes = if (incoming.sizeBytes > 0L) incoming.sizeBytes else existing.sizeBytes,
            genres = incoming.genres.ifEmpty { existing.genres },
            resources = resources,
        ).let(::normalizeCover)
    }

    /**
     * 对齐 LTXSection.swift 卡片字段：
     *  - 4K 徽标：`item.size >= 4_900_000_000` 显示在封面右上角，不是独立筛选分类；
     *  - 标签：番号、链接类型（magnet / ed2k / 未过门）、文件大小；
     *  - 标题下方：演员、日期。
     */
    private fun toItem(item: FlashLtxSearchItem): DiscoverItem {
        val title = item.titleZh.ifBlank { item.title }.ifBlank { item.code }
        val tags = ArrayList<String>()
        if (item.code.isNotBlank()) tags.add(item.code)
        val playable = item.resources.firstOrNull { it.link.isNotBlank() }
        val linkType = when {
            playable == null -> "未过门"
            playable.link.startsWith("magnet:", true) -> "magnet"
            playable.link.startsWith("ed2k:", true) -> "ed2k"
            playable.type.isNotBlank() -> playable.type
            else -> "链接"
        }
        tags.add(linkType)
        val bytes = maxOf(item.sizeBytes, item.resources.maxOfOrNull { it.sizeBytes } ?: 0L)
        val sizeText = formatBytes(bytes)
        if (sizeText.isNotBlank()) tags.add(sizeText)
        val bottom = ArrayList<String>()
        if (item.actors.isNotEmpty()) bottom.add(item.actors.take(2).joinToString(" / "))
        if (item.date.isNotBlank()) bottom.add(item.date)
        return DiscoverItem(
            id = item.code,
            title = title,
            subtitle = bottom.joinToString(" · "),
            coverUrl = item.coverUrl,
            tags = tags,
            badge = if (item.sizeBytes >= LTX_4K_THRESHOLD_BYTES) "4K" else "",
            url = item.pageUrl,
            description = item.title,
        )
    }

    private fun cloudFeed(client: MOMCloudClient, page: Int, query: String): DiscoverFeed {
        val pageNumber = page.coerceAtLeast(1)
        val offset = (pageNumber - 1) * PAGE_SIZE
        val root = client.ltxItems(query = query, limit = PAGE_SIZE, offset = offset)
        val array = root.optJSONArray("items") ?: JSONArray()
        val mapped = ArrayList<FlashLtxSearchItem>(array.length())
        for (i in 0 until array.length()) {
            val obj = array.optJSONObject(i) ?: continue
            runCatching { toCloudItem(obj) }.getOrNull()?.let(mapped::add)
        }
        val total = if (query.isBlank()) {
            root.optInt("catalog_live_total", 0).takeIf { it > 0 }
                ?: root.optInt("catalog_total", root.optInt("total", mapped.size))
        } else {
            root.optInt("total", mapped.size)
        }
        val hasMore = offset + mapped.size < total && mapped.isNotEmpty()
        return DiscoverFeed(
            items = mapped.map(::toItem),
            page = pageNumber,
            hasMore = hasMore,
            totalLabel = if (query.isBlank()) "MOM-Cloud · 共 $total 条" else "MOM-Cloud · 命中 $total 条",
        )
    }

    private fun toCloudItem(obj: JSONObject): FlashLtxSearchItem {
        val payload = obj.optJSONObject("payload")
        val code = obj.optString("code").ifBlank { obj.optString("item_id") }.trim()
        if (code.isEmpty()) throw DiscoverException("MOM-Cloud LTX 条目缺少番号")
        fun strings(vararg keys: String): List<String> {
            for (key in keys) {
                val array = payload?.optJSONArray(key) ?: obj.optJSONArray(key)
                if (array != null) {
                    val out = ArrayList<String>()
                    for (i in 0 until array.length()) {
                        val text = array.optString(i).trim()
                        if (text.isNotEmpty() && text !in out) out.add(text)
                    }
                    if (out.isNotEmpty()) return out
                }
            }
            return emptyList()
        }
        val resources = ArrayList<FlashLtxResource>()
        val seen = HashSet<String>()
        fun addResource(link: String, type: String, size: Long) {
            val text = link.trim()
            if (text.isEmpty() || !seen.add(text)) return
            resources.add(FlashLtxResource(text, type, size))
        }
        listOf(obj.optString("magnet"), payload?.optString("magnet").orEmpty()).forEach {
            if (it.startsWith("magnet:", true)) addResource(it, "magnet", payload?.optLong("size", 0L) ?: 0L)
        }
        listOf(obj.optString("ed2k"), payload?.optString("ed2k").orEmpty()).forEach {
            if (it.startsWith("ed2k:", true)) addResource(it, "ed2k", payload?.optLong("size", 0L) ?: 0L)
        }
        payload?.optJSONArray("resources")?.let { array ->
            for (i in 0 until array.length()) {
                val entry = array.optJSONObject(i) ?: continue
                val link = listOf("link", "url", "magnet", "ed2k").map { entry.optString(it).trim() }.firstOrNull { it.isNotEmpty() }.orEmpty()
                val type = entry.optString("type").ifBlank {
                    if (link.startsWith("magnet:", true)) "magnet" else if (link.startsWith("ed2k:", true)) "ed2k" else "link"
                }
                if (link.isNotEmpty()) addResource(link, type, entry.optLong("size", 0L))
            }
        }
        val rawTitle = obj.optString("title").trim()
        val titleZh = payload?.optString("title_zh").orEmpty().trim().ifBlank { rawTitle }
        val actors = strings("actresses", "actors")
        val genres = strings("genres", "tags")
        val date = payload?.optString("date").orEmpty().trim()
        val maker = payload?.optString("maker").orEmpty().trim().ifBlank { obj.optString("category").trim() }
        val cover = obj.optString("cover_url").trim().ifBlank { payload?.optString("cover").orEmpty().trim() }
        val pageUrl = obj.optString("detail_url").trim().ifBlank { payload?.optString("url").orEmpty().trim() }
        val score = payload?.optDouble("score", 0.0)?.takeIf { !it.isNaN() } ?: 0.0
        val size = resources.maxOfOrNull { it.effectiveSize } ?: payload?.optLong("size", 0L) ?: 0L
        return FlashLtxSearchItem(
            code = code,
            title = rawTitle,
            titleZh = titleZh,
            actors = actors,
            date = date,
            maker = maker,
            coverUrl = cover,
            pageUrl = pageUrl,
            score = score,
            sizeBytes = size,
            genres = genres,
            resources = resources,
        )
    }

    private fun cloudExportSnapshot(): List<FlashLtxSearchItem> {
        val client = cloud ?: return emptyList()
        val out = ArrayList<FlashLtxSearchItem>()
        var offset = 0
        var total = Int.MAX_VALUE
        while (offset < total && offset < 20_000) {
            val root = client.ltxItems(query = "", limit = 100, offset = offset)
            val array = root.optJSONArray("items") ?: break
            for (i in 0 until array.length()) {
                val obj = array.optJSONObject(i) ?: continue
                runCatching { toCloudItem(obj) }.getOrNull()?.let(out::add)
            }
            if (offset == 0) {
                total = root.optInt("catalog_live_total", 0).takeIf { it > 0 }
                    ?: root.optInt("catalog_total", root.optInt("total", out.size))
            }
            if (array.length() < 100) break
            offset += array.length()
        }
        return out
    }

    /** 导出用全量目录快照（IO 线程调用）；包含已持久化的远程加密接口回写链接。 */
    fun exportSnapshot(): List<FlashLtxSearchItem> {
        val client = cloud
        if (client != null && cloudOn()) {
            runCatching { return cloudExportSnapshot() }
        }
        return items()
    }

    data class LtxEnrichResult(
        val queriedCodes: Int,
        val fetchedItems: Int,
        val enrichedItems: Int,
        val failedCodes: Int,
        val batchCount: Int,
    )

    /**
     * 导出前补齐缺失链接：只查询本地目录中尚无 magnet/ed2k 的番号，按 50 条/批、24 worker、
     * 共享 0.8s 串行节流调用加密 `/api/items/query`，合并回写持久目录。
     */
    fun enrichMissingLinks(
        gateCookie: String,
        onProgress: (processed: Int, total: Int) -> Unit = { _, _ -> },
    ): LtxEnrichResult {
        if (gateCookie.isBlank()) {
            return LtxEnrichResult(0, 0, 0, 0, 0)
        }
        val missingCodes = items().filter { item -> item.resources.none { it.isPlayable } }.map { it.code }
        if (missingCodes.isEmpty()) {
            return LtxEnrichResult(0, 0, 0, 0, 0)
        }
        val outcome = LtxExportEnricher(gateCookie).fetch(missingCodes, onProgress)
        val incoming = parseJsonItems(outcome.fetchedItems)
        var enriched = 0
        synchronized(lock) {
            val current = LinkedHashMap<String, FlashLtxSearchItem>()
            for (item in items()) current[item.code.uppercase(Locale.ROOT)] = item
            var changed = false
            for (remote in incoming) {
                val key = remote.code.uppercase(Locale.ROOT)
                val old = current[key] ?: continue
                val hadLink = old.resources.any { it.isPlayable }
                val next = mergeItem(old, remote)
                if (!hadLink && next.resources.any { it.isPlayable }) enriched += 1
                if (next != old) {
                    current[key] = next
                    changed = true
                }
            }
            if (changed) applyAndPersist(current.values.toList())
        }
        lastSummary = "补链查询 ${outcome.queriedCodes} 条，返回 ${outcome.fetchedItems.size} 条，补齐 $enriched 条"
        return LtxEnrichResult(
            queriedCodes = outcome.queriedCodes,
            fetchedItems = outcome.fetchedItems.size,
            enrichedItems = enriched,
            failedCodes = outcome.failedCodes,
            batchCount = outcome.batchCount,
        )
    }

    private fun formatBytes(bytes: Long): String {
        if (bytes <= 0L) return ""
        val units = arrayOf("B", "KB", "MB", "GB", "TB")
        var value = bytes.toDouble()
        var unit = 0
        while (value >= 1000.0 && unit < units.lastIndex) {
            value /= 1000.0
            unit += 1
        }
        return if (unit == 0) "${bytes} B" else String.format(Locale.US, "%.1f %s", value, units[unit])
    }

    private fun items(): List<FlashLtxSearchItem> {
        cached?.let { return it }
        synchronized(lock) {
            cached?.let { return it }
            val seed = context?.let { ctx ->
                runCatching {
                    val raw = ctx.assets.open("ltx_catalog.json").bufferedReader(Charsets.UTF_8).use { it.readText() }
                    LtxCatalog.parse(raw).map(::normalizeCover)
                }.getOrDefault(emptyList())
            } ?: emptyList()
            val persisted = runCatching {
                val file = catalogFile
                if (!file.isFile || file.length() <= 0L) emptyList()
                else LtxCatalog.parse(file.readText(Charsets.UTF_8)).map(::normalizeCover)
            }.getOrElse { emptyList() }
            if (seed.isEmpty() && persisted.isEmpty()) throw DiscoverException("LTX 内置目录为空")
            val combined = LinkedHashMap<String, FlashLtxSearchItem>()
            for (item in seed) combined[item.code] = item
            for (item in persisted) combined[item.code] = mergeItem(combined[item.code], item)
            val result = combined.values.toList()
            cached = result
            return result
        }
    }

    private fun persist(list: List<FlashLtxSearchItem>) {
        runCatching {
            val root = JSONObject()
            val array = JSONArray()
            for (item in list) {
                val obj = JSONObject()
                obj.put("code", item.code)
                obj.put("title", item.title)
                obj.put("title_zh", item.titleZh)
                obj.put("actors", JSONArray().apply { item.actors.forEach { put(it) } })
                obj.put("date", item.date)
                obj.put("maker", item.maker)
                obj.put("cover", item.coverUrl)
                obj.put("url", item.pageUrl)
                obj.put("score", item.score)
                obj.put("size", item.sizeBytes)
                obj.put("genres", JSONArray().apply { item.genres.forEach { put(it) } })
                obj.put("resources", JSONArray().apply {
                    for (resource in item.resources) {
                        put(JSONObject()
                            .put("link", resource.link)
                            .put("type", resource.type)
                            .put("size", resource.sizeBytes))
                    }
                })
                array.put(obj)
            }
            root.put("items", array)
            root.put("updated_at", System.currentTimeMillis() / 1000L)
            val file = catalogFile
            file.parentFile?.let { if (!it.exists()) it.mkdirs() }
            AtomicCacheWriter.writeText(file, root.toString())
        }
    }

    data class LtxSyncResult(
        val success: Boolean,
        val added: Int,
        val updated: Int,
        val removed: Int,
        val total: Int,
        val summary: String,
        val usedEncryptedApi: Boolean,
        val error: String,
    )

    private companion object {
        /** LTXModels.swift：size >= 4_900_000_000 显示 4K 徽标。 */
        const val LTX_4K_THRESHOLD_BYTES = 4_900_000_000L
        const val PAGE_SIZE = 60
        const val MAX_NEW_DETAIL_FETCH = 36
    }
}