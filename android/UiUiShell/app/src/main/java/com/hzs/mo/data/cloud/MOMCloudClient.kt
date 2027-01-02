package com.hzs.mo.data.cloud

import android.content.Context
import com.hzs.mo.data.discover.DomainHttp
import com.hzs.mo.domain.discover.DiscoverException
import org.json.JSONObject
import java.net.URI
import java.net.URLEncoder

/**
 * MOM-Cloud（Cloudflare Worker 单端点）客户端。
 * 仅负责云端聚合接口，不代理视频流；115 扫描/云播/下载仍留在本机。
 */
class MOMCloudClient(context: Context) {
    private val appContext = context.applicationContext
    val baseUrl: String = CloudModePrefs.BASE_URL

    val enabled: Boolean
        get() = CloudModePrefs.isEnabled(appContext)

    fun health(): JSONObject = getJson("/api/health", timeoutMs = 6000)

    /**
     * MOM-Cloud 快闪随机池（0.12.4 云端聚合）：
     *  - [client] 为匿名安装级 ID，云端据此维护已看集合；
     *  - [seenIds] 作为无状态兜底一并上报，避免换设备/清 KV 后立刻重复；
     *  - 返回体字段：items / total / seen / exhausted / source_blocked。
     */
    fun flashRandom(
        client: String,
        seenIds: Collection<Int> = emptyList(),
        limit: Int = 40,
        timeoutMs: Int = 18000,
    ): JSONObject {
        val params = ArrayList<String>()
        params.add("limit=${limit.coerceIn(1, 60)}")
        if (client.isNotBlank()) params.add("client=${encode(client)}")
        val seen = seenIds.filter { it > 0 }.takeLast(120).joinToString(",")
        if (seen.isNotEmpty()) params.add("seen=${encode(seen)}")
        return getJson("/api/flash/random?${params.joinToString("&")}", timeoutMs)
    }

    fun javRelay(pathAndQuery: String): String {
        val path = normalizeJavPath(pathAndQuery)
        val url = "$baseUrl/api/jav/relay?path=${encode(path)}"
        val response = DomainHttp.get(
            url,
            mapOf(
                "Accept" to "text/html,application/json,*/*",
                "User-Agent" to "MOM-Android/0.4.4",
            ),
            timeoutMs = 12000,
        )
        if (!response.isSuccessful) throw DiscoverException("MOM-Cloud 中转返回 HTTP ${response.status}")
        return response.body
    }

    fun javResolveItem(code: String, source: String? = null, timeoutMs: Int = 16000): JSONObject {
        val normalized = encode(code.trim().uppercase())
        // 先读云端 D1 缓存（15 秒内重复 refresh 也会合并），不强制每次回源，避免详情/起播被上游抓取拖慢。
        val suffix = if (source.isNullOrBlank()) "" else "?source=${encode(source)}"
        val root = getJson("/api/jav/resolve/$normalized$suffix", timeoutMs = timeoutMs)
        val item = root.optJSONObject("item") ?: throw DiscoverException("MOM-Cloud 未返回该番号资料")
        return item
    }

    /**
     * MOM-Cloud 买瓜 / 51吃瓜聚合抓取（对齐 iOS BuyGuaService：Cloud 为主，镜像由服务端维护）。
     * path 为站内路径（如 "/"、"/category/mrds/"、"/archives/291091/"）。
     */
    fun buyGuaPage(path: String, timeoutMs: Int = 12000): JSONObject {
        val normalized = path.trim().ifBlank { "/" }
        return getJson("/api/buygua/page?path=${encode(normalized)}", timeoutMs)
    }

    fun ltxItems(query: String = "", limit: Int = 60, offset: Int = 0, actress: String = ""): JSONObject {
        val params = ArrayList<String>()
        params.add("limit=${limit.coerceIn(1, 100)}")
        params.add("offset=${offset.coerceAtLeast(0)}")
        if (query.isNotBlank()) params.add("q=${encode(query.trim())}")
        if (actress.isNotBlank()) params.add("actress=${encode(actress.trim())}")
        return getJson("/api/ltx/items?${params.joinToString("&")}", timeoutMs = 12000)
    }

    fun ltxItem(code: String, refresh: Boolean = true): JSONObject {
        val itemId = encode(code.trim().uppercase())
        val suffix = if (refresh) "?refresh=1" else ""
        val root = getJson("/api/ltx/items/$itemId$suffix", timeoutMs = 15000)
        return root.optJSONObject("item") ?: throw DiscoverException("MOM-Cloud 未返回该 LTX 条目")
    }

    fun ltxSpotlight(category: String, limit: Int = 120, timeoutMs: Int = 25000): JSONObject {
        val safeCategory = when (category) {
            "weekly", "sales" -> category
            else -> "daily"
        }
        return getJson("/api/ltx/spotlight?category=$safeCategory&limit=${limit.coerceIn(1, 120)}", timeoutMs)
    }

    /** MOM-Cloud 浏览器通道抓取任意公开 HTML（自动过门，不在本机打开 WebView / GateWebSession）。 */
    fun peachFetchHtml(url: String, timeoutMs: Int = 30000): String {
        val trimmed = url.trim()
        if (!trimmed.startsWith("http://") && !trimmed.startsWith("https://")) {
            throw DiscoverException("Cloud 抓取地址无效")
        }
        val root = getJson("/api/peach/fetch?url=${encode(trimmed)}&accept=${encode("text/html")}", timeoutMs)
        val text = root.optString("text")
        if (text.isBlank()) throw DiscoverException("MOM-Cloud 未返回网页正文")
        return text
    }

    /** Cloud 图片代理（缩放 + 格式转换），用于 LTX精选 榜单封面。 */
    fun imageUrl(raw: String, width: Int = 640): String {
        val trimmed = raw.trim()
        if (trimmed.isBlank()) return ""
        if (!trimmed.startsWith("http://") && !trimmed.startsWith("https://")) return trimmed
        if (trimmed.startsWith("$baseUrl/api/image")) return trimmed
        return "$baseUrl/api/image?url=${encode(trimmed)}&w=${width.coerceIn(64, 1920)}"
    }

    fun coverUrl(raw: String): String {
        val trimmed = raw.trim()
        if (trimmed.isBlank()) return ""
        if (!trimmed.startsWith("http://") && !trimmed.startsWith("https://")) return trimmed
        if (trimmed.startsWith("$baseUrl/api/cover")) return trimmed
        return "$baseUrl/api/cover?url=${encode(trimmed)}"
    }

    private fun getJson(path: String, timeoutMs: Int): JSONObject {
        val response = DomainHttp.get(
            "$baseUrl$path",
            mapOf("Accept" to "application/json", "User-Agent" to "MOM-Android/0.4.4"),
            timeoutMs = timeoutMs,
        )
        if (!response.isSuccessful) throw DiscoverException("MOM-Cloud 返回 HTTP ${response.status}")
        val root = runCatching { JSONObject(response.body) }.getOrElse {
            throw DiscoverException("MOM-Cloud 未返回有效 JSON")
        }
        if (root.has("ok") && !root.optBoolean("ok", true)) {
            throw DiscoverException(root.optString("error").ifBlank { "MOM-Cloud 请求失败" })
        }
        return root
    }

    private fun normalizeJavPath(pathAndQuery: String): String {
        val trimmed = pathAndQuery.trim()
        if (!trimmed.startsWith("http")) return trimmed.ifBlank { "/zh-hans/" }
        return runCatching {
            val uri = URI(trimmed)
            val path = uri.rawPath?.ifBlank { "/" } ?: "/"
            val query = uri.rawQuery
            if (query.isNullOrBlank()) path else "$path?$query"
        }.getOrDefault("/zh-hans/")
    }

    private fun encode(value: String): String = URLEncoder.encode(value, "UTF-8").replace("+", "%20")
}