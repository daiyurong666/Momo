package com.hzs.mo.data.discover

import com.hzs.mo.data.cloud.MOMCloudClient
import com.hzs.mo.domain.discover.DiscoverCategory
import com.hzs.mo.domain.discover.DiscoverContentBlock
import com.hzs.mo.domain.discover.DiscoverDetail
import com.hzs.mo.domain.discover.DiscoverException
import com.hzs.mo.domain.discover.DiscoverFeed
import com.hzs.mo.domain.discover.DiscoverItem
import com.hzs.mo.domain.discover.DiscoverResource
import org.json.JSONObject
import java.net.URI

/**
 * 买瓜 / 51吃瓜（对齐 MOM 0.12.1 MOMBuyGua/BuyGuaService + BuyGuaHTMLParser.swift）：
 *  - 第六十七轮：MOM-Cloud `/api/buygua/page` 为主（云端维护当前可用镜像并过门），
 *    Cloud 关闭/失败时遍历本机候选线路（51cg5.com / crodbjgy / jqxjdqms / 51cg1 / 51cg2 / 51cg9），
 *    每条线路都校验「列表有卡片 / 详情有 articleBody 正文」，避免把镜像 302 到活动页误当正常详情；
 *  - 列表解析 article 内 /archives/<id>/、标题、懒加载封面；
 *  - 详情按 itemprop="articleBody" 同名标签深度配对截取正文，再顺序走查生成
 *    text / image / link / video 正文块（跳过广告、标签、评论与页脚）；
 *  - 点播地址从 data-video_id 附近的 data-config JSON 现解析，返回 HLS / MP4。
 *
 * 抓取层通过构造参数注入（云抓取 / 直接 HTTP），便于单测覆盖云优先、镜像回退与活动页提示。
 */
class BuyGuaSource internal constructor(
    private val cloudEnabled: () -> Boolean,
    private val cloudPage: ((String) -> JSONObject)?,
    private val directFetch: (String, Map<String, String>, Int) -> DomainHttp.Response,
) {
    constructor() : this({ false }, null, { url, headers, timeout -> DomainHttp.get(url, headers, timeout) })

    constructor(cloud: MOMCloudClient) : this(
        { cloud.enabled },
        { path -> cloud.buyGuaPage(path) },
        { url, headers, timeout -> DomainHttp.get(url, headers, timeout) },
    )

    @Volatile
    private var origin: String = DEFAULT_ORIGIN

    private data class FetchedPage(
        val html: String,
        val home: String,
        val finalUrl: String,
    )

    fun categories(): List<DiscoverCategory> = listOf(
        DiscoverCategory("home", "最新"),
        DiscoverCategory("mrds", "每日大赛"),
        DiscoverCategory("rdsj", "热门大瓜"),
    )

    fun feed(categoryId: String, page: Int, query: String): DiscoverFeed {
        val pageNumber = page.coerceAtLeast(1)
        val path = when {
            query.isNotBlank() -> "/search/${encodePath(query)}/" + if (pageNumber > 1) "$pageNumber/" else ""
            categoryId == "home" || categoryId.isBlank() -> "/" + if (pageNumber > 1) "page/$pageNumber/" else ""
            else -> "/category/$categoryId/" + if (pageNumber > 1) "page/$pageNumber/" else ""
        }
        val fetched = try {
            fetchPage(
                path = path,
                validate = { html, home -> parseCards(html, home).isNotEmpty() },
                failureMessage = { _, lastError ->
                    if (pageNumber > 1 && query.isBlank() && categoryId != "home" && categoryId.isNotBlank()) {
                        PAGE_FALLBACK
                    } else {
                        "买瓜暂无内容（线路可能已切换）" + if (lastError.isNotBlank()) "：$lastError" else ""
                    }
                },
            )
        } catch (error: DiscoverException) {
            if (error.message == PAGE_FALLBACK && pageNumber > 1 && query.isBlank() && categoryId != "home" && categoryId.isNotBlank()) {
                return feed(categoryId, 1, query)
            }
            throw error
        }
        val items = parseCards(fetched.html, fetched.home)
        if (items.isEmpty() && pageNumber == 1) throw DiscoverException("买瓜暂无内容（线路可能已切换）")
        val hasMore = items.size >= 12 && Regex("""class=["'][^"']*\bnext\b""").containsMatchIn(fetched.html)
        val host = fetched.home.removePrefix("https://").removePrefix("http://")
        return DiscoverFeed(
            items = items,
            page = pageNumber,
            hasMore = hasMore,
            totalLabel = "买瓜 · $host · ${items.size} 条",
        )
    }

    fun detail(id: String, fallbackUrl: String = ""): DiscoverDetail {
        val path = when {
            id.matches(Regex("[0-9]+")) -> "/archives/$id/"
            fallbackUrl.isNotBlank() -> pathOf(fallbackUrl)
            else -> ""
        }
        if (path.isBlank()) throw DiscoverException("缺少买瓜文章地址")
        val fetched = fetchPage(
            path = path,
            validate = { html, home -> isArticlePage(html) && parseBlocks(html, home).isNotEmpty() },
            failureMessage = { sawInvalid, lastError ->
                when {
                    sawInvalid -> "文章已下架或站点已跳转到活动页，请刷新列表后重试"
                    lastError.isNotBlank() -> "正文加载失败，请稍后重试（$lastError）"
                    else -> "正文加载失败，请稍后重试"
                }
            },
        )
        val html = fetched.html
        val home = fetched.home
        val title = HtmlText.plain(
            HtmlText.firstGroup(html, """<h1[^>]*>([\s\S]*?)</h1>""")
                .ifBlank { HtmlText.firstGroup(html, """<meta[^>]+property=["']og:title["'][^>]+content=["']([^"']+)["']""") }
        ).ifBlank { "买瓜文章" }
        val cover = HtmlText.firstGroup(html, """<meta[^>]+property=["']og:image["'][^>]+content=["']([^"']+)["']""")
            .ifBlank { HtmlText.firstGroup(html, """itemprop=["']articleBody["'][\s\S]{0,3000}?<img[^>]+(?:data-src|src)=["']([^"']+)["']""") }
        val rawDate = rawPublishedValue(html)
        val dateText = dateText(rawDate)
        val blocks = parseBlocks(html, home)
        val videoBlock = blocks.firstOrNull { it.kind == "video" }
        val videoId = videoBlock?.value.orEmpty()
        var playbackUrl = if (videoId.isNotBlank()) resolveVideoUrl(html, videoId, home) else ""
        if (playbackUrl.isBlank()) playbackUrl = fallbackPlaybackUrl(html, home)
        val resources = ArrayList<DiscoverResource>()
        if (videoId.isNotBlank()) {
            // 对齐 BuyGuaDetailView：只要正文含 data-video_id 就展示播放/下载按钮，点按时再现解析地址。
            resources.add(DiscoverResource("播放视频", if (playbackUrl.isBlank()) "" else HtmlText.absolute(home, playbackUrl), "video"))
        } else if (playbackUrl.isNotBlank()) {
            resources.add(DiscoverResource("播放视频", HtmlText.absolute(home, playbackUrl), "video"))
        }
        val imageBlocks = blocks.filter { it.kind == "image" }
        val textBlocks = blocks.filter { it.kind == "text" }.map { it.value }
        val synopsisFallback = textBlocks.joinToString("\n\n").take(1800)
        val meta = if (dateText.isNotBlank()) "买瓜 · $dateText" else "买瓜"
        val coverUrl = HtmlText.absolute(home, cover)
            .ifBlank { imageBlocks.firstOrNull()?.value.orEmpty() }
        if (resources.isEmpty() && blocks.none { it.kind != "video" }) {
            throw DiscoverException("正文加载失败，请稍后重试")
        }
        return DiscoverDetail(
            id = id,
            moduleId = "buygua",
            title = title,
            subtitle = meta,
            coverUrl = coverUrl,
            meta = meta,
            synopsis = synopsisFallback,
            pageUrl = fetched.finalUrl,
            resources = resources,
            blocks = blocks,
            dateText = dateText,
        )
    }

    fun parseCards(html: String): List<DiscoverItem> = parseCards(html, origin)

    internal fun parseCards(html: String, home: String): List<DiscoverItem> {
        val result = ArrayList<DiscoverItem>()
        val articles = Regex("<article[\\s\\S]*?</article>", RegexOption.IGNORE_CASE).findAll(html)
        for (match in articles) {
            val block = match.value
            if (block.contains("ad-item") || block.contains("post-card-ads")) continue
            if (!block.contains("post-card")) continue
            val id = HtmlText.firstGroup(block, "/archives/([1-9][0-9]{0,14})")
            if (id.isBlank()) continue
            val title = HtmlText.plain(
                HtmlText.firstGroup(block, """post-card-bottom-title[^>]*>([\s\S]*?)<""")
                    .ifBlank { HtmlText.firstGroup(block, """<h[12][^>]*post-card-title[^>]*>([\s\S]*?)</h[12]>""") }
                    .ifBlank { HtmlText.firstGroup(block, """<h[12][^>]*>([\s\S]*?)</h[12]>""") }
            ).ifBlank { "买瓜视频 #$id" }
            val cover = listOf("x-bg-loader-url", "z-bg-loader-url", "z-image-loader-url", "data-src", "data-original")
                .map { HtmlText.attr(HtmlText.firstGroup(block, """(<[^>]+$it=[^>]+>)"""), it) }
                .firstOrNull { it.startsWith("http") || it.startsWith("//") || it.startsWith("/") }
                .orEmpty()
                .ifBlank { HtmlText.attr(HtmlText.firstGroup(block, """(<img[^>]+(?:data-src|src)=[^>]+>)"""), "data-src") }
                .ifBlank { HtmlText.attr(HtmlText.firstGroup(block, """(<img[^>]+(?:data-src|src)=[^>]+>)"""), "src") }
            val date = dateText(rawPublishedValue(block)).ifBlank { HtmlText.firstGroup(block, """<time[^>]+datetime=["']([^"']+)["']""").take(10) }
            result.add(
                DiscoverItem(
                    id = id,
                    title = title,
                    subtitle = listOf("第 $id 号", date).filter { it.isNotBlank() }.joinToString(" · "),
                    coverUrl = HtmlText.absolute(home, cover),
                    tags = emptyList(),
                    badge = "图文",
                    url = "$home/archives/$id/",
                )
            )
            if (result.size >= 60) break
        }
        return result
    }

    /** 对齐 BuyGuaPlaybackResolver：点播/下载时重新抓取详情页，从 data-video_id 附近 data-config 现解析 m3u8/mp4。 */
    fun resolvePlayback(pageUrl: String, videoId: String): String {
        val target = pageUrl.trim()
        if (target.isEmpty() || videoId.isBlank()) throw DiscoverException("缺少有效的买瓜视频编号")
        val path = pathOf(target)
        if (path.isBlank()) throw DiscoverException("缺少有效的买瓜视频编号")
        val fetched = fetchPage(
            path = path,
            validate = { html, home -> playbackUrlFrom(html, videoId, home).isNotBlank() },
            failureMessage = { _, lastError ->
                if (lastError.isNotBlank()) "买瓜播放地址解析失败（$lastError）" else "该视频暂时无法解析出播放地址"
            },
        )
        val absolute = playbackUrlFrom(fetched.html, videoId, fetched.home)
        if (!absolute.startsWith("http", true)) throw DiscoverException("该视频暂时无法解析出播放地址")
        return absolute
    }

    // MARK: - 云优先 + 候选线路回退（第六十七轮修复 51吃瓜详情加载失败）

    /**
     * 按站内路径抓取并校验页面：
     *  1. Cloud 模式开启时先请求 MOM-Cloud `/api/buygua/page`（服务端维护镜像 / 过门），校验通过即返回；
     *  2. Cloud 不可用或返回的是活动页/非文章页时，依次尝试当前 origin 与候选镜像，任一校验通过即返回；
     *  3. 全部失败时由 failureMessage 根据「是否遇到重定向活动页/无正文」给出明确错误，不再一律报「正文加载失败」。
     */
    private fun fetchPage(
        path: String,
        validate: (html: String, home: String) -> Boolean,
        failureMessage: (sawInvalidPage: Boolean, lastError: String) -> String,
    ): FetchedPage {
        val normalizedPath = if (path.startsWith("/")) path else "/$path"
        var sawInvalidPage = false
        var lastError = ""
        val fetcher = cloudPage
        if (cloudEnabled() && fetcher != null) {
            val cloud = runCatching { fetcher.invoke(normalizedPath) }.getOrNull()
            if (cloud != null && (!cloud.has("ok") || cloud.optBoolean("ok", true))) {
                val html = cloud.optString("html")
                val finalUrl = cloud.optString("final_url").ifBlank { cloud.optString("url") }
                val home = normalizeOrigin(cloud.optString("home"))
                    .ifBlank { normalizeOrigin(originOf(finalUrl)) }
                    .ifBlank { origin }
                if (html.length >= 256) {
                    if (validate(html, home)) {
                        origin = home
                        return FetchedPage(html, home, finalUrl.ifBlank { home + normalizedPath })
                    }
                    sawInvalidPage = true
                }
            }
        }
        val ordered = ArrayList<String>()
        val currentOrigin = normalizeOrigin(origin)
        if (currentOrigin.isNotBlank()) ordered.add(currentOrigin)
        for (candidate in CANDIDATE_ORIGINS) {
            if (ordered.none { it.equals(candidate, ignoreCase = true) }) ordered.add(candidate)
        }
        val deadline = System.currentTimeMillis() + DIRECT_DEADLINE_MS
        for (home in ordered) {
            val remaining = deadline - System.currentTimeMillis()
            if (remaining < 1200L) break
            val url = home.trimEnd('/') + normalizedPath
            val timeoutMs = remaining.coerceAtMost(7000L).toInt().coerceAtLeast(1200)
            try {
                val response = directFetch(
                    url,
                    mapOf(
                        "Accept" to "text/html,application/xhtml+xml",
                        "User-Agent" to UA,
                        "Referer" to "$home/",
                    ),
                    timeoutMs,
                )
                if (!response.isSuccessful) {
                    lastError = "HTTP ${response.status}"
                    continue
                }
                val finalUrl = response.finalUrl.ifBlank { url }
                val finalHome = normalizeOrigin(originOf(finalUrl)).ifBlank { home }
                if (validate(response.body, finalHome)) {
                    origin = finalHome
                    return FetchedPage(response.body, finalHome, finalUrl)
                }
                sawInvalidPage = true
            } catch (error: Exception) {
                lastError = error.message.orEmpty().take(80)
            }
        }
        throw DiscoverException(failureMessage(sawInvalidPage, lastError))
    }

    private fun isArticlePage(html: String): Boolean =
        html.contains("itemprop=\"articleBody\"") || html.contains("itemprop='articleBody'")

    private fun playbackUrlFrom(html: String, videoId: String, home: String): String {
        val resolved = resolveVideoUrl(html, videoId, home)
        if (resolved.isNotBlank()) return HtmlText.absolute(home, resolved)
        return fallbackPlaybackUrl(html, home)
    }

    private fun fallbackPlaybackUrl(html: String, home: String): String {
        val raw = HtmlText.firstGroup(html, """"url"\s*:\s*"([^"]+\.(?:m3u8|mp4)[^"]*)"""")
            .ifBlank { HtmlText.firstGroup(html, """<source[^>]+src=["']([^"']+)["']""") }
        return if (raw.isBlank()) "" else HtmlText.absolute(home, raw)
    }

    private fun pathOf(target: String): String {
        val trimmed = target.trim()
        if (trimmed.isEmpty()) return ""
        if (!trimmed.startsWith("http://") && !trimmed.startsWith("https://")) {
            return if (trimmed.startsWith("/")) trimmed else "/$trimmed"
        }
        return runCatching {
            val uri = URI(trimmed)
            val path = uri.rawPath?.ifBlank { "/" } ?: "/"
            val query = uri.rawQuery
            if (query.isNullOrBlank()) path else "$path?$query"
        }.getOrDefault("")
    }

    private fun originOf(url: String): String =
        Regex("^(https?://[^/]+)").find(url.trim())?.groupValues?.getOrNull(1).orEmpty()

    private fun normalizeOrigin(value: String): String {
        val trimmed = value.trim().trimEnd('/')
        return if (trimmed.startsWith("http://") || trimmed.startsWith("https://")) trimmed else ""
    }

    private fun encodePath(value: String): String =
        java.net.URLEncoder.encode(value, "UTF-8").replace("+", "%20")

    // MARK: - 正文块解析（BuyGuaHTMLParser.detail / walkBlocks 等价移植）

    internal fun parseBlocks(html: String, home: String = origin): List<DiscoverContentBlock> {
        if (html.isEmpty()) return emptyList()
        var scope = articleScope(html) ?: return emptyList()
        val end = scope.indexOf("data-reading-content-end")
        if (end >= 0) scope = scope.substring(0, end)
        return walkBlocks(scope, home)
    }

    private fun articleScope(html: String): String? {
        var attr = html.indexOf("itemprop=\"articleBody\"")
        if (attr < 0) attr = html.indexOf("itemprop='articleBody'")
        if (attr < 0) return null
        val open = html.lastIndexOf('<', attr)
        if (open < 0) return null
        val close = html.indexOf('>', open)
        if (close < 0) return null
        val tagText = html.substring(open + 1, close)
        val name = tagName(tagText)
        if (name.isEmpty()) return null
        val contentStart = close + 1
        if (tagText.endsWith("/") || name in VOID_TAGS) return null
        var depth = 1
        var cursor = contentStart
        while (cursor < html.length) {
            val nextOpen = html.indexOf('<', cursor)
            if (nextOpen < 0) break
            val nextClose = html.indexOf('>', nextOpen)
            if (nextClose < 0) break
            val inner = html.substring(nextOpen + 1, nextClose)
            val innerName = tagName(inner)
            if (innerName == name) {
                if (inner.startsWith("/")) depth -= 1
                else if (!inner.endsWith("/") && name !in VOID_TAGS) depth += 1
            }
            if (depth == 0) return html.substring(contentStart, nextOpen)
            cursor = nextClose + 1
        }
        var limit = html.length
        for (marker in TAIL_MARKERS) {
            val found = html.indexOf(marker, contentStart)
            if (found >= 0 && found < limit) limit = found
        }
        return html.substring(contentStart, limit)
    }

    private fun walkBlocks(scope: String, home: String): List<DiscoverContentBlock> {
        val blocks = ArrayList<DiscoverContentBlock>()
        val pending = StringBuilder()
        val stack = ArrayList<String>()
        val ignored = ArrayList<String>()
        var i = 0
        var activeLinkHref = ""
        var activeLinkDepth = -1
        fun inParagraph(): Boolean = stack.any { it in PARAGRAPH_TAGS }
        fun appendBlock(kind: String, value: String, alt: String = "", url: String = "") {
            blocks.add(DiscoverContentBlock(kind, value, alt, url))
        }
        fun isNoise(text: String): Boolean {
            if (text.contains("51吃瓜最新地址") || text.contains("创作者入驻") ||
                text.contains("chigua.com@") || text.contains("平台内容创作者")) return true
            if (text.startsWith("Copyright ©") || text.contains("Powered by") ||
                text.startsWith("备用主页") || text == "回家的路") return true
            if (text.contains("点击下载视频") && text.length <= 16) return true
            return false
        }
        fun flush() {
            val text = HtmlText.plain(pending.toString())
            pending.setLength(0)
            if (text.isEmpty() || isNoise(text)) return
            appendBlock("text", text)
        }
        fun flushLink(href: String) {
            val text = HtmlText.plain(pending.toString())
            pending.setLength(0)
            if (text.isEmpty() || isNoise(text)) return
            appendBlock("link", text, "", href)
        }
        while (i < scope.length) {
            if (scope[i] != '<') {
                val nextTag = scope.indexOf('<', i)
                val end = if (nextTag < 0) scope.length else nextTag
                if (ignored.isEmpty() && inParagraph()) pending.append(scope, i, end)
                i = end
                continue
            }
            if (scope.startsWith("<!--", i)) {
                val commentEnd = scope.indexOf("-->", i)
                i = if (commentEnd < 0) scope.length else commentEnd + 3
                continue
            }
            val closing = scope.indexOf('>', i)
            if (closing < 0) break
            val raw = scope.substring(i + 1, closing)
            i = closing + 1
            val isClose = raw.startsWith("/")
            val body = if (isClose) raw.drop(1) else raw
            val name = tagName(body)
            if (name.isEmpty()) continue
            val selfClosing = body.trimEnd().endsWith("/")
            val voidTag = name in VOID_TAGS
            if (isClose) {
                if (ignored.isNotEmpty()) {
                    if (ignored.last() == name) ignored.removeAt(ignored.size - 1)
                    continue
                }
                if (name == "a" && activeLinkHref.isNotEmpty() && activeLinkDepth == stack.size &&
                    stack.lastOrNull() == "a") {
                    flushLink(activeLinkHref)
                    activeLinkHref = ""
                    activeLinkDepth = -1
                    stack.removeAt(stack.size - 1)
                    continue
                }
                val last = stack.lastOrNull()
                if (last == name) {
                    stack.removeAt(stack.size - 1)
                    if (name in PARAGRAPH_TAGS) flush()
                } else {
                    val idx = stack.lastIndexOf(name)
                    if (idx >= 0) while (stack.size > idx) stack.removeAt(stack.size - 1)
                }
                continue
            }
            if (ignored.isNotEmpty()) {
                if (!voidTag && !selfClosing) ignored.add(name)
                continue
            }
            val classTokens = HtmlText.attr(body, "class").split(Regex("\\s+")).filter { it.isNotEmpty() }.toSet()
            if (name in IGNORED_TAGS || classTokens.any { it in IGNORED_CLASSES }) {
                if (!voidTag && !selfClosing) ignored.add(name)
                continue
            }
            if (name == "a" && activeLinkHref.isEmpty() && inParagraph() && !voidTag && !selfClosing) {
                val rawHref = HtmlText.attr(body, "href").trim()
                val scheme = Regex("^([A-Za-z][A-Za-z0-9+.-]*):").find(rawHref)?.groupValues?.getOrNull(1)?.lowercase()
                // 非 http(s) 协议（javascript:/mailto:/tel: 等）必须在补全相对地址前拦下，
                // 否则会被 HtmlText.absolute 拼成 https://origin/javascript:... 误判为可跳转链接。
                if (scheme == null || scheme == "http" || scheme == "https") {
                    val href = HtmlText.absolute(home, rawHref).trim()
                    if (href.startsWith("http://", true) || href.startsWith("https://", true)) {
                        flush()
                        stack.add(name)
                        activeLinkHref = href
                        activeLinkDepth = stack.size
                        continue
                    }
                }
            }
            if (name == "div" && (HtmlText.attr(body, "data-video_id").isNotEmpty() || HtmlText.attr(body, "data-config").isNotEmpty())) {
                flush()
                val videoId = HtmlText.attr(body, "data-video_id")
                if (videoId.isNotEmpty()) {
                    val title = HtmlText.attr(body, "data-video_title").ifBlank { "原站视频" }
                    appendBlock("video", videoId, title)
                }
                if (!selfClosing) ignored.add(name)
                continue
            }
            if (name == "img") {
                if (inParagraph() || stack.isEmpty() || stack.contains("figure")) {
                    val url = contentImageUrl(body, home)
                    if (url.isNotEmpty()) appendBlock("image", url, HtmlText.attr(body, "alt"))
                }
                continue
            }
            if (name == "br" && inParagraph()) {
                pending.append(' ')
                continue
            }
            if (name in PARAGRAPH_TAGS) flush()
            if (!voidTag && !selfClosing) stack.add(name)
        }
        flush()
        return blocks
    }

    private fun contentImageUrl(tagBody: String, home: String): String {
        for (attr in listOf("x-bg-loader-url", "z-bg-loader-url", "z-image-loader-url", "data-src", "data-original", "src")) {
            val candidate = HtmlText.absolute(home, HtmlText.attr(tagBody, attr))
            if (!candidate.startsWith("http")) continue
            if (candidate.contains("/usr/themes/") || candidate.contains("/usr/plugins/")) continue
            return candidate
        }
        return ""
    }

    private fun resolveVideoUrl(html: String, videoId: String, home: String): String {
        val anchor = html.indexOf("data-video_id=\"$videoId\"")
        if (anchor < 0 || videoId.isEmpty()) return ""
        val from = (anchor - 4000).coerceAtLeast(0)
        val window = html.substring(from, minOf(html.length, from + 24000))
        var config = HtmlText.firstGroup(window, """data-config='(\{[\s\S]*?\})'""")
        if (config.isEmpty()) config = HtmlText.firstGroup(window, "data-config=\"(\\{[\\s\\S]*?\\})\"")
        if (config.isEmpty()) return ""
        val url = runCatching { JSONObject(config).optJSONObject("video")?.optString("url").orEmpty() }.getOrDefault("")
        if (url.isBlank()) return ""
        return HtmlText.absolute(home, HtmlText.decode(url))
    }

    private fun rawPublishedValue(chunk: String): String {
        for (entry in listOf(
            """itemprop=["']?datePublished["']?[^>]*content=["']([^"']+)["']""",
            """content=["']([^"']+)["'][^>]*itemprop=["']?datePublished["']?""",
            """<time[^>]*datetime=["']([^"']+)["']""",
            """datetime=["']([^"']+)["'][^>]*itemprop=["']?datePublished["']?""",
        )) {
            val value = HtmlText.firstGroup(chunk, entry)
            if (value.isNotBlank()) return value
        }
        return ""
    }

    private fun dateText(raw: String): String {
        val parts = raw.split("-")
        if (parts.size < 3) return ""
        val year = parts[0].toIntOrNull() ?: return ""
        val month = parts[1].toIntOrNull() ?: return ""
        val day = parts[2].take(2).toIntOrNull() ?: return ""
        if (year < 1900 || month !in 1..12 || day !in 1..31) return ""
        return "${year}年${month}月${day}日"
    }

    private fun tagName(tagText: String): String {
        if (tagText.isEmpty()) return ""
        val builder = StringBuilder()
        for (ch in tagText) {
            if (ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r' || ch == '/') break
            builder.append(ch)
        }
        return builder.toString().lowercase()
    }

    companion object {
        const val UA = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15"
        private const val DEFAULT_ORIGIN = "https://51cg5.com"
        private const val PAGE_FALLBACK = "__BUYGUA_PAGE_FALLBACK__"
        private const val DIRECT_DEADLINE_MS = 18000L
        private val CANDIDATE_ORIGINS = listOf(
            "https://51cg5.com",
            "https://51cg5.crodbjgy.cc",
            "https://51cg5.jqxjdqms.cc",
            "https://51cg1.com",
            "https://51cg2.com",
            "https://51cg9.com",
        )
        private val IGNORED_TAGS = setOf("script", "style", "iframe", "nav", "form", "template", "noscript", "svg")
        private val IGNORED_CLASSES = setOf("post-actions", "post-near", "hot-news-section", "content-tabs", "tags", "article-download", "article-ads-btn", "txt-apps")
        private val PARAGRAPH_TAGS = setOf("p", "blockquote", "h1", "h2", "h3", "h4", "h5", "h6", "li", "figcaption")
        private val VOID_TAGS = setOf("img", "br", "hr", "meta", "input", "link", "source", "area", "base", "col", "embed", "param", "track", "wbr")
        private val TAIL_MARKERS = listOf("class=\"post-actions", "class=\"post-near", "class=\"hot-news-section", "class=\"content-tabs", "class=\"tags", "id=\"comments")
    }
}
