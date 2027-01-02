package com.hzs.mo.data.box

import org.json.JSONArray
import org.json.JSONObject
import java.util.Locale

/** BOX 模块清单（由官方 WeBox `__wbMetadata()` 返回并归一化，等价 MOMBox/BOXModels.swift）。 */
data class BoxModuleManifest(
    val id: String,
    val title: String,
    val version: String,
    val apiVersion: String = "1.0",
    val requires: List<String> = emptyList(),
    val category: String = "js",
    val icon: String = "",
    val allowHttp: Boolean = true,
    val supportsLogin: Boolean = false,
    val hasSearch: Boolean = false,
) {
    companion object {
        fun fromMetadata(raw: JSONObject, fallbackId: String): BoxModuleManifest {
            val id = raw.optString("id").ifBlank { fallbackId }
            val requires = ArrayList<String>()
            raw.optJSONArray("requires")?.let { array ->
                for (i in 0 until array.length()) array.optString(i).takeIf { it.isNotBlank() }?.let(requires::add)
            }
            return BoxModuleManifest(
                id = id,
                title = raw.optString("title").ifBlank { raw.optString("name").ifBlank { id } },
                version = raw.optString("version").ifBlank { "0" },
                apiVersion = raw.optString("nativeApi").ifBlank { raw.optString("api").ifBlank { "1.0" } },
                requires = requires,
                category = raw.optString("sourceCategory").ifBlank { raw.optString("category").ifBlank { "js" } },
                icon = raw.optString("icon"),
                allowHttp = if (raw.has("allowHttp")) raw.optBoolean("allowHttp", true) else true,
                supportsLogin = raw.optBoolean("supportsLogin", false),
                hasSearch = raw.has("search") && !raw.isNull("search"),
            )
        }
    }
}

data class BoxCatalogItem(
    val id: String,
    val title: String,
    val poster: String = "",
    val subtitle: String = "",
    val summary: String = "",
    val kind: String = "unknown",
    val ratingText: String = "",
    val externalUrl: String = "",
)

data class BoxCatalogPage(
    val items: List<BoxCatalogItem>,
    val nextCursor: String? = null,
)

data class BoxEpisode(
    val id: String,
    val name: String,
    val subtitle: String = "",
    val poster: String = "",
    val groupId: String = "",
    val groupName: String = "",
)

data class BoxDetail(
    val item: BoxCatalogItem,
    val summary: String,
    val episodes: List<BoxEpisode>,
)

data class BoxPlaybackSource(
    val id: String,
    val name: String,
    val urlString: String = "",
    val manifest: String = "",
    val baseUrl: String = "",
    val mime: String = "",
    val headers: Map<String, String> = emptyMap(),
    val downloadable: Boolean = true,
    val hasProcessor: Boolean = false,
    val summary: String = "",
) {
    val isHls: Boolean
        get() = manifest.isNotEmpty() ||
            urlString.lowercase(Locale.ROOT).let { it.contains(".m3u8") || it.contains(".m3u") } ||
            mime.lowercase(Locale.ROOT).contains("mpegurl")
}

/**
 * 对齐 MOMBox/BOXData.swift 的 BOXValueParser：
 *  - page：支持直接数组或 `{items|list|data|data.items}`，游标 `nextCursor|cursor|next`；
 *  - detail：`groups[].episodes[]`，缺 groups 时回退顶层 `episodes|videos`；
 *  - playbackSources：`{sources:[...]}` 或直接数组，字段 `id,name,url,manifest,baseUrl,mime,headers,downloadable,processor,summary`。
 */
object BoxValueParser {
    fun page(raw: JSONObject): BoxCatalogPage {
        val entries = ArrayList<JSONObject>()
        fun collect(array: JSONArray?) {
            if (array == null) return
            for (i in 0 until array.length()) array.optJSONObject(i)?.let(entries::add)
        }
        if (entries.isEmpty()) collect(raw.optJSONArray("items"))
        if (entries.isEmpty()) collect(raw.optJSONArray("list"))
        if (entries.isEmpty()) {
            val data = raw.optJSONArray("data")
            if (data != null) collect(data) else collect(raw.optJSONObject("data")?.optJSONArray("items"))
        }
        val items = entries.mapNotNull(::itemFromDict)
        val cursor = firstString(raw, "nextCursor", "cursor", "next")?.takeIf { it.isNotBlank() }
        return BoxCatalogPage(items = items, nextCursor = cursor)
    }

    fun pageFromJsonArray(array: JSONArray): BoxCatalogPage {
        val items = ArrayList<BoxCatalogItem>()
        for (i in 0 until array.length()) array.optJSONObject(i)?.let(::itemFromDict)?.let(items::add)
        return BoxCatalogPage(items)
    }

    fun filters(raw: JSONObject?): List<JSONObject> {
        if (raw == null) return emptyList()
        val list = raw.optJSONArray("filters")
        val out = ArrayList<JSONObject>()
        if (list != null) {
            for (i in 0 until list.length()) list.optJSONObject(i)?.let(out::add)
        }
        return out
    }

    fun detail(raw: JSONObject, fallback: BoxCatalogItem): BoxDetail {
        val item = itemFromDict(raw) ?: fallback.copy(
            poster = posterOf(raw).ifBlank { fallback.poster },
            title = firstString(raw, "title", "name", "vod_name") ?: fallback.title,
            subtitle = firstString(raw, "subtitle", "vod_remarks") ?: fallback.subtitle,
            summary = firstString(raw, "summary", "description", "content") ?: fallback.summary,
        )
        val summary = firstString(raw, "summary", "description", "content") ?: item.summary
        val episodes = ArrayList<BoxEpisode>()
        fun appendEpisodes(group: JSONObject, groupId: String, groupName: String) {
            val groupPoster = posterOf(group)
            val array = group.optJSONArray("episodes") ?: return
            for (i in 0 until array.length()) {
                val episode = array.optJSONObject(i) ?: continue
                val id = firstString(episode, "id", "episodeId", "link", "url")?.trim().orEmpty()
                if (id.isEmpty()) continue
                episodes.add(
                    BoxEpisode(
                        id = id,
                        name = firstString(episode, "name", "title") ?: "第 ${episodes.size + 1} 集",
                        subtitle = firstString(episode, "subtitle", "description").orEmpty(),
                        poster = posterOf(episode).ifBlank { groupPoster },
                        groupId = groupId,
                        groupName = groupName,
                    )
                )
            }
        }
        val groups = raw.optJSONArray("groups")
        if (groups != null) {
            for (i in 0 until groups.length()) {
                val group = groups.optJSONObject(i) ?: continue
                appendEpisodes(
                    group,
                    firstString(group, "id", "groupId").orEmpty(),
                    firstString(group, "name", "title").orEmpty(),
                )
            }
        }
        if (groups == null || groups.length() == 0) {
            val top = raw.optJSONArray("episodes")?.takeIf { it.length() > 0 } ?: raw.optJSONArray("videos")
            if (top != null) {
                val synthetic = JSONObject().put("episodes", top)
                appendEpisodes(synthetic, "default", "默认")
            }
        }
        return BoxDetail(item = item, summary = summary, episodes = episodes)
    }

    fun playbackSources(raw: JSONObject): List<BoxPlaybackSource> {
        val list = raw.optJSONArray("sources") ?: return emptyList()
        return playbackSourcesFromArray(list)
    }

    fun playbackSourcesFromArray(array: JSONArray): List<BoxPlaybackSource> {
        val result = ArrayList<BoxPlaybackSource>()
        for (index in 0 until array.length()) {
            val source = array.optJSONObject(index) ?: continue
            val headers = LinkedHashMap<String, String>()
            source.optJSONObject("headers")?.let { obj ->
                for (key in obj.keys()) {
                    val value = obj.opt(key)
                    if (value != null && value != JSONObject.NULL) headers[key] = value.toString()
                }
            }
            result.add(
                BoxPlaybackSource(
                    id = firstString(source, "id", "sourceId") ?: "source-$index",
                    name = firstString(source, "name", "title") ?: "线路 ${index + 1}",
                    urlString = firstString(source, "url", "urlString").orEmpty(),
                    manifest = firstString(source, "manifest").orEmpty(),
                    baseUrl = firstString(source, "baseUrl").orEmpty(),
                    mime = firstString(source, "mime", "mimeType").orEmpty(),
                    headers = headers,
                    downloadable = if (source.has("downloadable")) source.optBoolean("downloadable", true) else true,
                    hasProcessor = source.optJSONObject("processor") != null,
                    summary = firstString(source, "summary").orEmpty(),
                )
            )
        }
        return result
    }

    private fun itemFromDict(dict: JSONObject): BoxCatalogItem? {
        val id = firstString(dict, "id", "contentId", "vod_id", "vid")?.trim().orEmpty()
        if (id.isEmpty()) return null
        var ratingText = ""
        val rating = dict.optJSONObject("rating")
        if (rating != null) {
            val value = rating.opt("value")?.toString()?.takeIf { it != "null" }.orEmpty()
            val label = firstString(rating, "label").orEmpty()
            ratingText = listOf(value, label).filter { it.isNotBlank() }.joinToString(" ")
        }
        return BoxCatalogItem(
            id = id,
            title = firstString(dict, "title", "name", "vod_name") ?: "未命名",
            poster = posterOf(dict),
            subtitle = firstString(dict, "subtitle", "description", "vod_remarks").orEmpty(),
            summary = firstString(dict, "summary", "description", "content").orEmpty(),
            kind = firstString(dict, "kind", "type") ?: "unknown",
            ratingText = ratingText,
            externalUrl = firstString(dict, "externalUrl", "externalURL").orEmpty(),
        )
    }

    private fun posterOf(dict: JSONObject): String {
        for (key in listOf("poster", "posterPath", "cover", "pic", "image", "thumb")) {
            val value = dict.opt(key) ?: continue
            if (value == JSONObject.NULL) continue
            if (value is String && value.isNotBlank()) return value
            if (value is JSONObject) {
                val url = firstString(value, "url")
                if (!url.isNullOrBlank()) return url
            }
        }
        return ""
    }

    private fun firstString(dict: JSONObject, vararg keys: String): String? {
        for (key in keys) {
            val value = dict.opt(key) ?: continue
            if (value == JSONObject.NULL) continue
            if (value is String) return value
            if (value is Number || value is Boolean) return value.toString()
        }
        return null
    }
}