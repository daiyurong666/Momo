package com.hzs.mo.domain.subscription

import com.hzs.mo.domain.flash.MiniJson
import kotlin.math.ceil

/**
 * Hub 返回结果归一化（等价 MOMHub/HubModels.swift 的 HubValueParser）：
 * 兼容 `{items|list|posts|videos|results}`、`[{items:[...]}]` 分区数组、`pagination`、字段别名，
 * 并用 kind/uid 区分视频与图文，避免同 id 混排冲突。
 */
object HubValueParser {

    fun page(rawJson: String, requestedPage: Int = 1, size: Int = 24, defaultKind: String? = null): HubPage {
        val parsed = MiniJson.parseOrNull(rawJson)
        if (parsed is List<*>) {
            val flat = ArrayList<Map<*, *>>()
            for (section in parsed) {
                val map = section as? Map<*, *> ?: continue
                val nested = map["items"] as? List<*>
                val sectionKind = nonEmpty(map["kind"] ?: map["type"]) ?: defaultKind
                if (nested != null) {
                    for (entry in nested) {
                        val child = (entry as? Map<*, *>)?.toMutableMap() ?: continue
                        if (child["kind"] == null && child["type"] == null && sectionKind != null) child["kind"] = sectionKind
                        flat.add(child)
                    }
                } else {
                    val child = map.toMutableMap()
                    if (child["kind"] == null && child["type"] == null && sectionKind != null) child["kind"] = sectionKind
                    flat.add(child)
                }
            }
            val mapped = dedupe(flat.mapNotNull(::item))
            return HubPage(mapped, requestedPage, 1, mapped.size, false)
        }
        val root = rawJsonObj(parsed)
        val listKey = when {
            root["items"] != null -> "items"
            root["list"] != null -> "list"
            root["posts"] != null -> "posts"
            root["videos"] != null -> "videos"
            else -> "results"
        }
        val inheritedKind = nonEmpty(root["kind"] ?: root["type"]) ?: defaultKind
        val rawItems = root[listKey] as? List<*> ?: emptyList<Any>()
        val items = dedupe(rawItems.mapNotNull { entry ->
            val child = (entry as? Map<*, *>)?.toMutableMap() ?: return@mapNotNull null
            if (child["kind"] == null && child["type"] == null && inheritedKind != null) child["kind"] = inheritedKind
            item(child)
        })
        val pagination = root["pagination"] as? Map<*, *> ?: emptyMap<Any?, Any?>()
        val page = maxOf(int(pagination["page"] ?: root["page"], requestedPage), 1)
        val total = int(pagination["total"] ?: root["total"], items.size)
        var pages = int(pagination["pages"] ?: root["pages"] ?: root["total_pages"], 0)
        val hasMoreFlag = bool(root["has_more"] ?: root["hasMore"] ?: pagination["has_more"] ?: pagination["hasMore"])
        if (pages == 0) {
            pages = when {
                hasMoreFlag != null -> if (hasMoreFlag) page + 1 else page
                total > 0 && size > 0 -> ceil(total.toDouble() / size.toDouble()).toInt()
                else -> if (items.size >= size) page + 1 else page
            }
        }
        val hasMore = hasMoreFlag ?: (page < pages)
        return HubPage(items, page, pages, total, hasMore && items.isNotEmpty())
    }

    fun detail(rawJson: String, fallback: HubItem): HubDetail {
        val root = rawJsonObj(MiniJson.parseOrNull(rawJson))
        val nested = (root["detail"] ?: root["data"]) as? Map<*, *>
        val merged: Map<*, *> = if (nested.isNullOrEmpty()) root else nested
        val itemRaw = merged["item"] as? Map<*, *> ?: emptyMap<Any?, Any?>()
        val parsed = item(merged) ?: item(itemRaw) ?: fallback
        var finalItem = parsed
        val base = fallback
        if (finalItem.id == fallback.id) {
            finalItem = finalItem.copy(
                seriesId = finalItem.seriesId.ifEmpty { base.seriesId },
                season = if (finalItem.season > 0) finalItem.season else base.season,
                kind = if (finalItem.kind == "video" && base.kind == "post") base.kind else finalItem.kind,
            )
        }
        val rawDescription = listOf("description", "intro", "summary", "content")
            .map { string(merged[it]) }.firstOrNull { it.isNotEmpty() }.orEmpty()
        val description = plainText(rawDescription)
        val episodesRaw = (merged["episodes"] ?: merged["episode_list"] ?: merged["playlist"]) as? List<*>
        val episodes = ArrayList<Pair<Int, String>>()
        if (episodesRaw != null) {
            episodesRaw.forEachIndexed { offset, entry ->
                when (entry) {
                    is Map<*, *> -> {
                        val number = int(entry["ep_num"] ?: entry["episode"] ?: entry["ep"] ?: entry["index"], offset + 1)
                        val title = listOf("title", "name").map { string(entry[it]) }.firstOrNull { it.isNotEmpty() }.orEmpty()
                        episodes.add(maxOf(number, 1) to title)
                    }
                    is String -> episodes.add((offset + 1) to entry.trim())
                }
            }
        }
        if (episodes.isEmpty() && finalItem.kind != "post") {
            for (number in 1..minOf(maxOf(finalItem.episodeCount, 1), 300)) episodes.add(number to "")
        }
        val sorted = episodes.distinctBy { it.first }.sortedBy { it.first }.take(300)
        val seasonRaw = (merged["seasons"] ?: merged["season_list"] ?: merged["series"] ?: merged["entries"]) as? List<*>
        val seasonItems = ArrayList<HubItem>()
        if (seasonRaw != null) {
            for (entry in seasonRaw) {
                val map = (entry as? Map<*, *>)?.toMutableMap() ?: continue
                if (map["kind"] == null && map["type"] == null) map["kind"] = "video"
                item(map)?.let { seasonItems.add(it) }
            }
        }
        val dedupedSeasons = dedupe(seasonItems)
        val created = listOf("created_at", "publish_time", "date").map { string(merged[it]) }.firstOrNull { it.isNotEmpty() }.orEmpty()
        val rating = string(merged["score"] ?: merged["rating"])
        return HubDetail(finalItem, description, sorted, created, rating, finalItem.kind, seasons = dedupedSeasons)
    }

    /** `post` 返回（对齐 Swift HubValueParser.post）：正文纯文本 + images/image_urls/media/HTML `<img src>` 去重图片列表。 */
    fun post(rawJson: String, fallback: HubItem): HubDetail {
        val root = rawJsonObj(MiniJson.parseOrNull(rawJson))
        val nested = (root["post"] ?: root["detail"] ?: root["data"]) as? Map<*, *>
        val merged: Map<*, *> = if (nested.isNullOrEmpty()) root else nested
        val parsed = item(merged) ?: item(merged["item"] as? Map<*, *> ?: emptyMap<Any?, Any?>()) ?: run {
            val title = listOf("title", "name").map { string(merged[it]) }.firstOrNull { it.isNotEmpty() } ?: fallback.title
            val cover = listOf("cover", "poster", "pic", "thumbnail", "image").map { string(merged[it]) }.firstOrNull { it.isNotEmpty() }
            fallback.copy(title = title, cover = cover ?: fallback.cover)
        }
        val item = parsed.copy(kind = "post")
        val rawContent = listOf("content", "body", "html", "text", "description")
            .map { string(merged[it]) }.firstOrNull { it.isNotEmpty() }.orEmpty()
        val imageUrls = ArrayList<String>()
        val videoUrls = ArrayList<String>()
        fun appendImage(value: Any?) {
            when (value) {
                is String -> value.trim().takeIf { it.startsWith("http://") || it.startsWith("https://") || it.startsWith("//") }?.let { imageUrls.add(it) }
                is Map<*, *> -> {
                    val url = listOf("url", "src", "image", "image_url", "cover", "thumb")
                        .map { string(value[it]) }.firstOrNull { it.isNotEmpty() }.orEmpty()
                    if (url.isNotEmpty()) imageUrls.add(url)
                }
            }
        }
        for (key in listOf("images", "image_urls", "pics", "photos", "gallery")) {
            val entries = merged[key] as? List<*> ?: continue
            for (entry in entries) appendImage(entry)
        }
        for (key in listOf("media", "attachments")) {
            val entries = merged[key] as? List<*> ?: continue
            for (entry in entries) {
                if (entry is Map<*, *>) {
                    val kind = string(entry["kind"] ?: entry["type"]).lowercase()
                    if (kind.contains("video")) {
                        val videoUrl = listOf("url", "src", "video", "video_url", "play_url")
                            .map { string(entry[it]) }.firstOrNull { it.isNotEmpty() }.orEmpty()
                        if (videoUrl.startsWith("http://") || videoUrl.startsWith("https://") || videoUrl.startsWith("//")) {
                            videoUrls.add(if (videoUrl.startsWith("//")) "https:$videoUrl" else videoUrl)
                        }
                        continue
                    }
                    appendImage(entry)
                } else {
                    appendImage(entry)
                }
            }
        }
        for (key in listOf("videos", "video_urls")) {
            val entries = merged[key] as? List<*> ?: continue
            for (entry in entries) {
                val url = when (entry) {
                    is String -> entry.trim()
                    is Map<*, *> -> listOf("url", "src", "video", "video_url", "play_url").map { string(entry[it]) }.firstOrNull { it.isNotEmpty() }.orEmpty()
                    else -> ""
                }
                if (url.startsWith("http://") || url.startsWith("https://") || url.startsWith("//")) {
                    videoUrls.add(if (url.startsWith("//")) "https:$url" else url)
                }
            }
        }
        val videosField = string(merged["video"] ?: merged["video_url"])
        if (videosField.startsWith("http")) videoUrls.add(videosField)
        // 正文中的 <img src> 作为补充图片，不重复加入。
        val imgRegex = Regex("""<img[^>]+src\s*=\s*["']([^"']+)["']""", RegexOption.IGNORE_CASE)
        for (match in imgRegex.findAll(rawContent)) {
            val url = match.groupValues.getOrNull(1)?.trim().orEmpty()
            if (url.isNotEmpty()) imageUrls.add(url)
        }
        val normalizedImages = imageUrls.map { url ->
            when {
                url.startsWith("//") -> "https:$url"
                else -> url
            }
        }.distinct()
        return HubDetail(item, plainText(rawContent), emptyList(), kind = "post", images = normalizedImages, videos = videoUrls.distinct())
    }

    /** 播放解析：从 playback / play / video 返回值里抽取视频 URL、headers 和 referer。 */
    /** 相关推荐列表解析：兼容 `{related:[...]}`、`{items:[...]}` 与直接数组。 */
    fun related(rawJson: String): List<HubItem> {
        val parsed = MiniJson.parseOrNull(rawJson) ?: return emptyList()
        val list: List<*> = when (parsed) {
            is List<*> -> parsed
            is Map<*, *> -> (parsed["related"] ?: parsed["items"] ?: parsed["list"] ?: parsed["videos"]) as? List<*> ?: emptyList<Any>()
            else -> emptyList<Any>()
        }
        return dedupe(list.mapNotNull { entry ->
            val map = (entry as? Map<*, *>)?.takeIf { it.isNotEmpty() } ?: return@mapNotNull null
            item(map)
        })
    }

    /**
     * 播放解析（对齐 iOS HubValueParser.playback）：
     * 支持字符串直链、`#EXTM3U` 内联播放列表、`streams` 多码率字典、`lines` 线路数组、
     * `playlist/playlistHevc` 内联列表及 `playlistBaseUrl` 基准地址，并保留 headers/title/episode/poster。
     * 严格规则找不到时回退旧的通用嵌套 URL 抽取，兼容 `sources[].url` 等源私有结构。
     */
    fun playback(rawJson: String, fallbackTitle: String, episode: Int, baseUrl: String = ""): HubPlayback? {
        val parsed = MiniJson.parseOrNull(rawJson)
        if (parsed is String) {
            val text = parsed.trim()
            if (text.isEmpty()) return null
            if (text.contains("#EXTM3U")) {
                return HubPlayback(
                    videoUrl = "",
                    title = fallbackTitle,
                    episode = episode,
                    inlinePlaylist = text,
                    inlineBaseUrl = baseUrl.trim(),
                )
            }
            return HubPlayback(videoUrl = text, title = fallbackTitle, episode = episode)
        }
        val root = parsed as? Map<*, *> ?: return legacyPlayback(rawJson, fallbackTitle, episode, baseUrl)
        val nested = (root["playback"] as? Map<*, *>)?.takeIf { it.isNotEmpty() }
            ?: (root["data"] as? Map<*, *>)?.takeIf { it.isNotEmpty() }
        val merged: Map<*, *> = nested ?: root
        val streams = LinkedHashMap<String, String>()
        (merged["streams"] as? Map<*, *>)?.forEach { (key, value) ->
            val name = key?.toString().orEmpty()
            val text = string(value).trim()
            if (name.isNotEmpty() && text.isNotEmpty()) streams[name] = text
        }
        var video = listOf("video_url", "url", "play_url", "mp4")
            .map { string(merged[it]).trim() }
            .firstOrNull { it.isNotEmpty() }
            ?: streams["main"]?.takeIf { it.isNotEmpty() }
            ?: streams.values.firstOrNull { it.isNotEmpty() }.orEmpty()
        if (video.isEmpty()) {
            val lines = merged["lines"] as? List<*>
            if (lines != null) {
                for (entry in lines) {
                    val line = entry as? Map<*, *> ?: continue
                    val candidate = listOf("url", "video_url").map { string(line[it]).trim() }
                        .firstOrNull { it.isNotEmpty() }
                        .orEmpty()
                    if (candidate.isNotEmpty()) {
                        video = candidate
                        break
                    }
                }
            }
        }
        val headers = LinkedHashMap<String, String>()
        (merged["headers"] as? Map<*, *>)?.forEach { (key, value) ->
            val name = key?.toString().orEmpty()
            if (name.isNotEmpty()) headers[name] = string(value)
        }
        val title = string(merged["title"]).trim().ifEmpty { fallbackTitle }
        val resolvedEpisode = maxOf(int(merged["ep"], episode), 1)
        val poster = listOf("poster", "cover").map { string(merged[it]).trim() }
            .firstOrNull { it.isNotEmpty() }.orEmpty()
        val inline = listOf("playlist", "playlistHevc")
            .map { string(merged[it]) }
            .firstOrNull { it.contains("#EXTM3U") }.orEmpty()
        if (video.isEmpty() && inline.isNotEmpty()) {
            val inlineBase = listOf("playlistBaseUrl", "playlist_base_url")
                .map { string(merged[it]).trim() }
                .firstOrNull { it.isNotEmpty() }
                ?: baseUrl.trim()
            return HubPlayback(
                videoUrl = "",
                streams = streams,
                headers = headers,
                title = title,
                episode = resolvedEpisode,
                poster = poster,
                inlinePlaylist = inline,
                inlineBaseUrl = inlineBase,
            )
        }
        if (video.isNotEmpty()) {
            return HubPlayback(
                videoUrl = video,
                streams = streams,
                headers = headers,
                title = title,
                episode = resolvedEpisode,
                poster = poster,
            )
        }
        val legacy = legacyPlayback(rawJson, fallbackTitle, episode, baseUrl) ?: return null
        return legacy.copy(streams = streams, headers = if (legacy.headers.isNotEmpty()) legacy.headers else headers, title = title, episode = resolvedEpisode, poster = poster)
    }

    private fun legacyPlayback(rawJson: String, fallbackTitle: String, episode: Int, baseUrl: String): HubPlayback? {
        val legacy = playbackUrl(rawJson, baseUrl) ?: return null
        return HubPlayback(
            videoUrl = legacy.first,
            headers = legacy.second,
            title = fallbackTitle,
            episode = episode,
        )
    }

    fun playbackUrl(rawJson: String, fallbackReferer: String): Pair<String, Map<String, String>>? {
        val parsed = MiniJson.parseOrNull(rawJson)
        if (parsed is String) return parsed.trim().takeIf { it.startsWith("http") }?.let { it to mapOf("Referer" to fallbackReferer) }
        val queue = ArrayDeque<Any?>()
        queue.add(parsed)
        val visitedMaps = ArrayList<Map<*, *>>()
        var found = ""
        var fallbackUrl = ""
        var steps = 0
        while (queue.isNotEmpty() && steps < 240 && found.isEmpty()) {
            val candidate = queue.removeFirst()
            steps++
            when (candidate) {
                is String -> {
                    val text = candidate.trim()
                    if (text.startsWith("http")) {
                        if (looksVideo(text)) found = text else if (fallbackUrl.isEmpty()) fallbackUrl = text
                    }
                }
                is List<*> -> for (entry in candidate) queue.add(entry)
                is Map<*, *> -> {
                    visitedMaps.add(candidate)
                    val direct = listOf("url", "video_url", "videoUrl", "play_url", "playUrl", "src", "file", "m3u8", "hls")
                        .map { string(candidate[it]) }.firstOrNull { it.startsWith("http") }.orEmpty()
                    if (direct.isNotEmpty()) {
                        if (looksVideo(direct)) found = direct else if (fallbackUrl.isEmpty()) fallbackUrl = direct
                    }
                    for (key in listOf("data", "playback", "play", "result", "video", "item", "sources", "urls", "source", "list", "streams")) {
                        val child = candidate[key]
                        if (child is Map<*, *> || child is List<*> || child is String) queue.add(child)
                    }
                }
            }
        }
        if (found.isEmpty()) found = fallbackUrl
        if (found.isEmpty()) return null
        val headers = LinkedHashMap<String, String>()
        for (map in visitedMaps) {
            val rawHeaders = map["headers"] as? Map<*, *> ?: continue
            for ((key, value) in rawHeaders) {
                val name = key?.toString() ?: continue
                if (!headers.containsKey(name)) headers[name] = value?.toString().orEmpty()
            }
        }
        if (headers.keys.none { it.equals("Referer", ignoreCase = true) } && fallbackReferer.isNotBlank()) {
            headers["Referer"] = fallbackReferer
        }
        return found to headers
    }

    fun item(raw: Map<*, *>): HubItem? {
        val rawId = listOf("id", "video_id", "slug", "vodId", "post_id").map { string(raw[it]) }.firstOrNull { it.isNotEmpty() } ?: return null
        val title = listOf("title", "name", "vodName").map { string(raw[it]) }.firstOrNull { it.isNotEmpty() } ?: "未命名内容"
        val cover = listOf("cover", "poster", "pic", "thumbnail", "image", "vodPic").map { string(raw[it]) }.firstOrNull { it.isNotEmpty() }.orEmpty()
        val tagList = tags(raw["tags"] ?: raw["labels"] ?: raw["vodClass"])
        val score = double(raw["score"] ?: raw["rating"])
        val episodes = raw["episodes"] as? List<*> ?: emptyList<Any>()
        val episodeCount = maxOf(int(raw["episode_count"] ?: raw["episodeCount"] ?: raw["total_episodes"], if (episodes.isEmpty()) 1 else episodes.size), if (episodes.isEmpty()) 1 else episodes.size)
        val cate = listOf("cate_name", "cateName", "category").map { string(raw[it]) }.firstOrNull { it.isNotEmpty() }.orEmpty()
        val subtitle = listOf("subtitle", "created_at", "date").map { string(raw[it]) }.firstOrNull { it.isNotEmpty() }.orEmpty()
        val itemKind = if (string(raw["kind"] ?: raw["type"]).lowercase() == "post") "post" else "video"
        val author = authorName(raw["author"] ?: raw["uploader"]).orEmpty()
        return HubItem(
            id = rawId,
            title = title,
            cover = cover,
            tags = tagList,
            score = score,
            episodeCount = if (itemKind == "post") 0 else episodeCount,
            cateName = cate,
            subtitle = subtitle,
            metricLabel = string(raw["metric_label"]),
            metricValue = string(raw["metric_value"]),
            kind = itemKind,
            seriesId = nonEmpty(raw["series_id"] ?: raw["seriesId"]).orEmpty(),
            season = int(raw["season"] ?: raw["season_number"] ?: raw["seasonNumber"], 0),
            author = author,
        )
    }

    private fun dedupe(items: List<HubItem>): List<HubItem> {
        val seen = HashSet<String>()
        return items.filter { seen.add(it.uid) }
    }

    private fun tags(value: Any?): List<String> {
        val out = ArrayList<String>()
        when (value) {
            is List<*> -> for (entry in value) {
                when (entry) {
                    is String -> out.add(entry.trim())
                    is Map<*, *> -> {
                        val label = listOf("name", "label", "title").map { string(entry[it]) }.firstOrNull { it.isNotEmpty() }.orEmpty()
                        if (label.isNotEmpty()) out.add(label)
                    }
                }
            }
            is String -> out.addAll(value.split(Regex("[,，#/|]")).map { it.trim() })
        }
        return out.filter { it.isNotEmpty() }.distinct()
    }

    private fun authorName(value: Any?): String? {
        nonEmpty(value)?.let { return it }
        if (value is Map<*, *>) {
            return listOf("name", "nickname", "title", "username").map { string(value[it]) }.firstOrNull { it.isNotEmpty() }
        }
        return null
    }

    private fun rawJsonObj(parsed: Any?): Map<*, *> = parsed as? Map<*, *> ?: emptyMap<Any?, Any?>()

    private fun nonEmpty(value: Any?): String? = string(value).takeIf { it.isNotEmpty() }

    private fun string(value: Any?): String = when (value) {
        null -> ""
        is String -> value.trim()
        is Double -> if (value == Math.floor(value) && !value.isInfinite()) value.toLong().toString() else value.toString()
        is Number -> value.toString()
        else -> ""
    }

    private fun int(value: Any?, fallback: Int): Int = when (value) {
        is Number -> value.toInt()
        is String -> value.trim().toIntOrNull() ?: fallback
        else -> fallback
    }

    private fun double(value: Any?): Double = when (value) {
        is Number -> value.toDouble()
        is String -> value.trim().toDoubleOrNull() ?: 0.0
        else -> 0.0
    }

    private fun bool(value: Any?): Boolean? = when (value) {
        is Boolean -> value
        is String -> when (value.lowercase()) {
            "true", "1", "yes" -> true
            "false", "0", "no" -> false
            else -> null
        }
        is Number -> value.toInt() != 0
        else -> null
    }

    private fun plainText(fragment: String): String {
        val withoutTags = fragment.replace(Regex("<[^>]+>"), " ")
        val decoded = withoutTags
            .replace("&nbsp;", " ")
            .replace("&amp;", "&")
            .replace("&lt;", "<")
            .replace("&gt;", ">")
            .replace("&quot;", "\"")
            .replace("&#39;", "'")
        return decoded.replace(Regex("\\s+"), " ").trim()
    }

    private fun looksVideo(url: String): Boolean {
        val lower = url.lowercase()
        return lower.contains(".m3u8") || lower.contains(".mp4") || lower.contains(".flv") || lower.contains("/play") ||
            lower.contains("/video") || lower.contains("/stream") || lower.contains(".ts?")
    }
}