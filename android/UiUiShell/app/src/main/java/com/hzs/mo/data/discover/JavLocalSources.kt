package com.hzs.mo.data.discover

import com.hzs.mo.domain.discover.DiscoverException
import org.json.JSONArray
import org.json.JSONObject
import java.net.URI
import java.net.URL
import java.net.URLEncoder
import java.util.Locale

/**
 * JAV 本机独立线路：与 iOS JavService 一样，在 MOM-Cloud 关闭时仍解析 123AV / JavDay / Jable。
 * 网络统一走 DomainHttp（含项目过门与 Cookie 桥）；站点结构提取保持为可回归的纯函数。
 */
object JavLocalSources {
    private const val UA = "Mozilla/5.0 (Linux; Android 16; Pixel 9) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36"
    private const val ACCEPT_HTML = "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"

    data class Episode(val number: Int, val name: String, val url: String)
    data class Variant(val url: String, val resolution: String, val bandwidth: Int, val quality: String)

    fun resolve(code: String, sourceId: String): JavPlaybackSource.Playback = when (sourceId) {
        "javplaypro" -> JavPlaybackSource.resolveJavPlayPro(code)
        "123av" -> resolve123AV(code)
        "javday" -> resolveJavDay(code)
        "jable" -> resolveJable(code)
        else -> throw DiscoverException("不支持的 JAV 播放源：$sourceId")
    }

    private fun fetch(url: String, headers: Map<String, String> = emptyMap(), timeoutMs: Int = 18_000): String {
        val requestHeaders = LinkedHashMap<String, String>().apply {
            put("User-Agent", UA)
            put("Accept-Language", "zh-CN,zh;q=0.9,en;q=0.8")
            putAll(headers)
        }
        val response = DomainHttp.get(url, requestHeaders, timeoutMs)
        if (!response.isSuccessful) throw DiscoverException("${URI(url).host ?: "播放源"} 返回 HTTP ${response.status}")
        if (response.body.isBlank()) throw DiscoverException("${URI(url).host ?: "播放源"} 返回空内容")
        return response.body
    }

    private fun codeKey(text: String): String = text.uppercase(Locale.ROOT).replace(Regex("[^A-Z0-9]"), "")

    private fun decode(text: String): String {
        var result = text
        listOf(
            "&amp;" to "&", "&quot;" to "\"", "&#039;" to "'", "&#39;" to "'", "&#x27;" to "'",
            "&apos;" to "'", "&lt;" to "<", "&gt;" to ">", "&nbsp;" to " ", "\\/" to "/",
            "\\u0026" to "&", "\\u0022" to "\"", "\\u002F" to "/",
        ).forEach { (key, value) -> result = result.replace(key, value, ignoreCase = true) }
        return result
    }

    private fun cleanText(html: String): String = decode(html.replace(Regex("<[^>]+>"), " "))
        .split(Regex("\\s+")).filter { it.isNotBlank() }.joinToString(" ").trim()

    private fun resolveUrl(raw: String, base: String): String? {
        var value = decode(raw).trim()
        if (value.isEmpty()) return null
        if (value.startsWith("//")) value = "https:$value"
        val resolved = runCatching { URL(URL(base), value).toString() }.getOrNull() ?: return null
        val scheme = runCatching { URI(resolved).scheme?.lowercase(Locale.ROOT) }.getOrNull()
        return if (scheme == "http" || scheme == "https") resolved else null
    }

    private fun attributes(tag: String): Map<String, String> {
        val result = LinkedHashMap<String, String>()
        val regex = Regex("""([A-Za-z_:][-A-Za-z0-9_:.]*)\s*=\s*(?:\"([^\"]*)\"|'([^']*)'|([^\s>]+))""")
        for (match in regex.findAll(tag)) {
            val key = match.groupValues[1].lowercase(Locale.ROOT)
            val value = match.groupValues.drop(2).firstOrNull { it.isNotEmpty() }.orEmpty()
            result[key] = decode(value)
        }
        return result
    }

    private fun headers(url: String, referer: String): Map<String, String> {
        val uri = URI(url)
        val origin = "${uri.scheme}://${uri.host}" + if (uri.port > 0) ":${uri.port}" else ""
        return mapOf(
            "User-Agent" to UA,
            "Referer" to referer,
            "Origin" to origin,
            "Accept" to "*/*",
            "Accept-Language" to "zh-CN,zh;q=0.9,en;q=0.8",
        )
    }

    // MARK: 123AV：搜索 → 详情 episodes → /stream JSON → HLS master。

    internal fun match123SearchSlug(html: String, code: String): String? {
        val normalized = code.uppercase(Locale.ROOT)
        val key = codeKey(normalized)
        if (key.isEmpty()) return null
        val anchor = Regex("""<a\b([^>]*href\s*=\s*[\"'][^\"']*/cn/v/[^\"']+[\"'][^>]*)>([\s\S]*?)</a>""", RegexOption.IGNORE_CASE)
        var best: Pair<String, Int>? = null
        for (match in anchor.findAll(html)) {
            val href = attributes(match.groupValues[1])["href"].orEmpty()
            val slug = href.substringAfter("/cn/v/", "").substringBefore('/').substringBefore('?').substringBefore('#')
            if (slug.isBlank()) continue
            val title = cleanText(match.groupValues[2])
            val slugKey = codeKey(slug)
            val titleKey = codeKey(title)
            var score = 0
            if (slugKey == key) score += 100 else if (slugKey.startsWith(key)) score += 70
            if (titleKey.startsWith(key)) score += 60 else if (titleKey.contains(key)) score += 45
            if (slugKey.contains(key)) score += 20
            if (score > 0 && (best == null || score > best.second)) best = slug to score
            if (score >= 160) break
        }
        return best?.first
    }

    private fun unescapeJsString(raw: String): String = raw
        .replace("\\/", "/")
        .replace("\\u0026", "&")
        .replace("\\u0022", "\"")
        .replace("\\'", "'")
        .replace("\\\"", "\"")
        .replace("\\n", "\n")
        .replace("\\r", "\r")
        .replace("\\t", "\t")
        .replace("\\\\", "\\")

    internal fun parse123Episodes(html: String): List<Episode> {
        val player = Regex("""x-data\s*=\s*\"player\(JSON\.parse\('([\s\S]*?)'\)\)\"""", RegexOption.IGNORE_CASE)
        val raw = player.find(html)?.groupValues?.getOrNull(1)
        if (!raw.isNullOrBlank()) {
            val parsed = runCatching { JSONArray(unescapeJsString(raw)) }.getOrNull()
            if (parsed != null) {
                val result = ArrayList<Episode>()
                for (index in 0 until parsed.length()) {
                    val item = parsed.optJSONObject(index) ?: continue
                    val url = resolveUrl(item.optString("url"), "https://123av.com/cn/") ?: continue
                    val number = item.optInt("number", index + 1).takeIf { it > 0 } ?: (index + 1)
                    val name = item.optString("name").trim().ifBlank { number.toString() }
                    result.add(Episode(number, name, url))
                }
                if (result.isNotEmpty()) return result
            }
        }
        val result = ArrayList<Episode>()
        val seen = HashSet<String>()
        val embeds = Regex("""https?://[^\"'\s<>]+/e/[A-Za-z0-9_-]+(?:\?[^\"'\s<>]*)?""", RegexOption.IGNORE_CASE)
        for (match in embeds.findAll(html)) {
            val url = resolveUrl(match.value, "https://123av.com/cn/") ?: continue
            if (seen.add(url)) result.add(Episode(result.size + 1, (result.size + 1).toString(), url))
        }
        return result
    }

    internal fun streamEndpoint(iframeUrl: String): String? {
        val uri = runCatching { URI(iframeUrl) }.getOrNull() ?: return null
        val id = uri.path.orEmpty().trim('/').split('/').lastOrNull().orEmpty()
        if (id.isBlank() || uri.scheme.isNullOrBlank() || uri.host.isNullOrBlank()) return null
        val query = buildList {
            add("id=" + URLEncoder.encode(id, "UTF-8"))
            uri.rawQuery.orEmpty().split('&').filter { it.isNotBlank() && !it.startsWith("id=") }.forEach(::add)
        }.joinToString("&")
        val port = if (uri.port > 0) ":${uri.port}" else ""
        return "${uri.scheme}://${uri.host}$port/stream?$query"
    }

    internal fun parse123StreamResponse(text: String, baseUrl: String): String? {
        val root = runCatching { JSONObject(text) }.getOrNull() ?: return null
        if (root.optString("status").isNotBlank() && !root.optString("status").equals("ok", true)) return null
        val media = root.optJSONObject("media") ?: root
        for (key in listOf("stream", "url", "hls", "m3u8")) {
            resolveUrl(media.optString(key), baseUrl)?.let { return it }
        }
        return null
    }

    internal fun parse123MasterPlaylist(text: String, baseUrl: String): List<Variant> {
        val lines = text.lines().map { it.trim() }
        val result = ArrayList<Variant>()
        val seen = HashSet<String>()
        var index = 0
        while (index < lines.size) {
            val line = lines[index]
            if (line.startsWith("#EXT-X-STREAM-INF:", true)) {
                val attrs = attributes(line.substringAfter(':').replace(",", " "))
                val resolution = attrs["resolution"].orEmpty()
                val bandwidth = attrs["bandwidth"]?.toIntOrNull() ?: 0
                var next = index + 1
                while (next < lines.size && (lines[next].isEmpty() || lines[next].startsWith("#"))) next++
                if (next < lines.size) {
                    resolveUrl(lines[next], baseUrl)?.let { url ->
                        if (seen.add(url)) {
                            val height = resolution.substringAfter('x').toIntOrNull() ?: 0
                            result.add(Variant(url, resolution, bandwidth, JavQualityProbe.label(0, height).ifBlank { "未知" }))
                        }
                    }
                }
                index = maxOf(next, index + 1)
            } else index++
        }
        if (result.isEmpty() && ("#EXTINF" in text.uppercase(Locale.ROOT) || "#EXT-X-TARGETDURATION" in text.uppercase(Locale.ROOT))) {
            result.add(Variant(baseUrl, "", 0, qualityFromText(baseUrl)))
        }
        return result.sortedWith(compareByDescending<Variant> { it.resolution.substringAfter('x').toIntOrNull() ?: 0 }
            .thenByDescending { it.bandwidth })
    }

    private fun qualityFromText(text: String): String {
        val lower = text.lowercase(Locale.ROOT)
        return when {
            "2160" in lower || "4k" in lower -> "4K"
            "1440" in lower -> "1440P"
            "1080" in lower -> "1080P"
            "720" in lower -> "720P"
            "480" in lower -> "480P"
            "360" in lower -> "360P"
            else -> "未知"
        }
    }

    private fun resolve123AV(rawCode: String): JavPlaybackSource.Playback {
        val code = JavPlaybackSource.normalizeCode(rawCode)
        if (code.isEmpty()) throw DiscoverException("缺少番号，无法向 123AV 解析正片")
        val encoded = URLEncoder.encode(code, "UTF-8").replace("+", "%20")
        val searchUrl = "https://123av.com/cn/search?keyword=$encoded"
        val searchHtml = fetch(searchUrl, mapOf("Referer" to "https://123av.com/cn/", "Accept" to ACCEPT_HTML))
        val slug = match123SearchSlug(searchHtml, code) ?: throw DiscoverException("123AV 未检索到 $code 的番号结果")
        val detailUrl = "https://123av.com/cn/v/" + URLEncoder.encode(slug.lowercase(Locale.ROOT), "UTF-8").replace("+", "%20")
        val detailHtml = fetch(detailUrl, mapOf("Referer" to searchUrl, "Accept" to ACCEPT_HTML))
        val episodes = parse123Episodes(detailHtml)
        if (episodes.isEmpty()) throw DiscoverException("123AV 详情页未解析到 $code 的播放器地址")
        val variants = ArrayList<JavPlaybackSource.Variant>()
        val seen = HashSet<String>()
        for (episode in episodes.take(6)) {
            val endpoint = streamEndpoint(episode.url) ?: continue
            val streamText = runCatching {
                fetch(endpoint, mapOf("Referer" to detailUrl, "Accept" to "application/json, text/plain, */*"))
            }.getOrNull() ?: continue
            val mediaUrl = parse123StreamResponse(streamText, endpoint) ?: continue
            val iframe = URI(episode.url)
            val iframeOrigin = "${iframe.scheme}://${iframe.host}"
            val playlistHeaders = mapOf("User-Agent" to UA, "Referer" to "$iframeOrigin/", "Origin" to iframeOrigin, "Accept" to "*/*")
            val playlist = runCatching { fetch(mediaUrl, playlistHeaders) }.getOrNull() ?: continue
            for (variant in parse123MasterPlaylist(playlist, mediaUrl)) {
                if (!seen.add(variant.url)) continue
                val suffix = if (episodes.size > 1) "线路 ${episode.number}" else "正片"
                variants.add(JavPlaybackSource.Variant(
                    variant.url, headers(variant.url, "$iframeOrigin/"), variant.quality,
                    "123AV $suffix · ${variant.quality}", "m3u8", "",
                ))
                if (variants.size >= 16) break
            }
            if (variants.size >= 16) break
        }
        if (variants.isEmpty()) throw DiscoverException("123AV 未返回 $code 的可播放清晰度线路")
        return JavPlaybackSource.Playback(variants.map { it.url }, variants.first().headers, "123av", variants)
    }

    // MARK: JavDay：按番号检索详情，保留所有正片 m3u8 / mp4。

    internal fun matchJavDayDetail(html: String, code: String, baseUrl: String): String? {
        val key = codeKey(code)
        val anchor = Regex("""<a\b([^>]*)>([\s\S]*?)</a>""", RegexOption.IGNORE_CASE)
        var fallback: String? = null
        for (match in anchor.findAll(html)) {
            val attrs = attributes(match.groupValues[1])
            val href = attrs["href"].orEmpty()
            if (!href.contains("/videos/", true) || attrs["rel"]?.contains("sponsored", true) == true) continue
            val title = listOf(attrs["title"].orEmpty(), attrs["aria-label"].orEmpty(), cleanText(match.groupValues[2]))
                .firstOrNull { it.isNotBlank() }.orEmpty()
            val titleKey = codeKey(title)
            val url = resolveUrl(href, baseUrl) ?: continue
            if (titleKey == key || codeKey(url.substringAfterLast('/')) == key) return url
            if (fallback == null && (titleKey.contains(key) || codeKey(url).contains(key))) fallback = url
        }
        return fallback
    }

    internal fun parseJavDayStreams(html: String, baseUrl: String): List<String> {
        val result = ArrayList<String>()
        val seen = HashSet<String>()
        fun add(raw: String) {
            if (result.size >= 24) return
            val url = resolveUrl(raw, baseUrl) ?: return
            if (!JavStreamFilter.isDirectMedia(url) || URI(url).query.orEmpty().contains("line=", true)) return
            if (JavStreamFilter.isAdOrPreview(url, raw) || !seen.add(url)) return
            result.add(url)
        }
        Regex("""window\.__JD_PLAY\s*=\s*\{[^}]*?\burl\s*:\s*[\"']([^\"']+)[\"']""", setOf(RegexOption.IGNORE_CASE, RegexOption.DOT_MATCHES_ALL))
            .find(html)?.groupValues?.getOrNull(1)?.let(::add)
        if (result.isNotEmpty()) return result
        val tags = Regex("""<(?:button|a|li|span|video|source)\b[^>]*>""", RegexOption.IGNORE_CASE)
        for (match in tags.findAll(html)) {
            val attrs = attributes(match.value)
            for (key in listOf("data-url", "data-src", "data-m3u8", "data-mp4", "data-video", "src", "href")) {
                attrs[key]?.takeIf { it.isNotBlank() }?.let(::add)
            }
            if (result.size >= 24) break
        }
        if (result.isNotEmpty()) return result
        val media = Regex("""https?://[^\s\"'<>\\]+?\.(?:m3u8|mp4)(?:\?[^\s\"'<>\\]*)?""", RegexOption.IGNORE_CASE)
        for (match in media.findAll(decode(html))) {
            add(match.value)
            if (result.size >= 24) break
        }
        return result
    }

    private fun resolveJavDay(rawCode: String): JavPlaybackSource.Playback {
        val code = JavPlaybackSource.normalizeCode(rawCode)
        if (code.isEmpty()) throw DiscoverException("缺少番号，无法向 JavDay 解析正片")
        val encoded = URLEncoder.encode(code, "UTF-8").replace("+", "%20")
        var lastError: Exception? = null
        for (host in listOf("https://javday.app", "https://www.javday.one")) {
            try {
                val searchUrl = "$host/search/wd/$encoded/"
                val search = fetch(searchUrl, mapOf("Referer" to "$host/", "Accept" to ACCEPT_HTML), 20_000)
                val detailUrl = matchJavDayDetail(search, code, searchUrl)
                    ?: throw DiscoverException("JavDay 未检索到 $code 的正片资源")
                val html = fetch(detailUrl, mapOf("Referer" to searchUrl, "Accept" to ACCEPT_HTML), 20_000)
                val urls = parseJavDayStreams(html, detailUrl)
                if (urls.isEmpty()) throw DiscoverException("JavDay 详情页未解析到 $code 的正片播放地址")
                val variants = urls.map { url ->
                    val quality = qualityFromText(url)
                    JavPlaybackSource.Variant(url, headers(url, detailUrl), quality, "JavDay 正片 · $quality",
                        URI(url).path.orEmpty().substringAfterLast('.', "m3u8"), "")
                }
                return JavPlaybackSource.Playback(variants.map { it.url }, variants.first().headers, "javday", variants)
            } catch (error: Exception) {
                lastError = error
            }
        }
        throw DiscoverException(lastError?.message ?: "JavDay 播放源暂不可用")
    }

    // MARK: Jable：搜索命中番号后提取 hlsUrl / source / 裸媒体地址。

    internal fun matchJableDetail(html: String, code: String): String? {
        val key = codeKey(code)
        val cardStart = Regex("""<div\b[^>]*class\s*=\s*[\"'][^\"']*video-img-box[^\"']*[\"'][^>]*>""", RegexOption.IGNORE_CASE)
        val starts = cardStart.findAll(html).map { it.range.first }.toList()
        val segments = if (starts.isNotEmpty()) {
            starts.mapIndexed { index, start ->
                val end = minOf(html.length, starts.getOrNull(index + 1) ?: (start + 12_000), start + 12_000)
                html.substring(start, end)
            }
        } else listOf(html)
        val slug = Regex("""/videos/([A-Za-z0-9][A-Za-z0-9._-]{0,127})(?:[/?#]|$)""", RegexOption.IGNORE_CASE)
        var fallback: String? = null
        for (segment in segments) {
            for (match in slug.findAll(segment)) {
                val value = match.groupValues[1].lowercase(Locale.ROOT)
                val titleKey = codeKey(cleanText(segment))
                val slugKey = codeKey(value)
                val url = "https://jable.tv/videos/$value/"
                if (slugKey == key || titleKey == key) return url
                if (fallback == null && (slugKey.contains(key) || titleKey.contains(key))) fallback = url
            }
        }
        return fallback
    }

    internal fun extractJableMedia(html: String): String? {
        val normalized = decode(html)
        val patterns = listOf(
            """(?:var|let|const)?\s*hlsUrl\s*=\s*['"]([^'"]+\.m3u8[^'"]*)['"]""",
            """['"]hlsUrl['"]\s*:\s*['"]([^'"]+\.m3u8[^'"]*)['"]""",
            """<source[^>]+src=['"]([^'"]+\.(?:m3u8|mp4)[^'"]*)['"]""",
            """(https?://[^\"'\s<>]+\.m3u8[^\"'\s<>]*)""",
            """(https?://[^\"'\s<>]+\.mp4[^\"'\s<>]*)""",
        )
        for (pattern in patterns) {
            val raw = Regex(pattern, RegexOption.IGNORE_CASE).find(normalized)?.groupValues?.getOrNull(1) ?: continue
            resolveUrl(raw, "https://jable.tv/")?.let { return it }
        }
        return null
    }

    private fun resolveJable(rawCode: String): JavPlaybackSource.Playback {
        val code = JavPlaybackSource.normalizeCode(rawCode)
        if (code.isEmpty()) throw DiscoverException("缺少番号，无法向 Jable 解析正片")
        val term = URLEncoder.encode(code.lowercase(Locale.ROOT), "UTF-8").replace("+", "%20")
        val searchUrl = "https://jable.tv/search/$term/"
        val search = fetch(searchUrl, mapOf("Referer" to "https://jable.tv/", "Accept" to ACCEPT_HTML), 20_000)
        val detailUrl = matchJableDetail(search, code)
            ?: throw DiscoverException("Jable 未检索到 $code 的番号结果（可能未收录或搜索页结构变化）")
        val html = fetch(detailUrl, mapOf("Referer" to searchUrl, "Accept" to ACCEPT_HTML), 20_000)
        val media = extractJableMedia(html) ?: throw DiscoverException("Jable 详情页未解析到 $code 的 HLS/MP4 播放地址")
        if (JavStreamFilter.isAdOrPreview(media, media)) throw DiscoverException("Jable 解析到的地址被判定为预告或广告，已停止播放")
        val quality = qualityFromText(media)
        val kind = if (URI(media).path.orEmpty().endsWith(".mp4", true)) "mp4" else "m3u8"
        val variant = JavPlaybackSource.Variant(media, headers(media, detailUrl), quality, "Jable 正片 · $quality", kind, "")
        return JavPlaybackSource.Playback(listOf(media), variant.headers, "jable", listOf(variant))
    }
}
