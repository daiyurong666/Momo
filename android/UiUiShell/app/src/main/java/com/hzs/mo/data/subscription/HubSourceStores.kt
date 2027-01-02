package com.hzs.mo.data.subscription

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.net.URI
import java.util.Locale

/**
 * Hub 站点验证 Cookie 隔离仓（对齐 MOM 0.12.1 MOMHub/HubCookieJar.swift）：
 *  - 按订阅源 ID 隔离存储，域名始终小写、去掉前导点；
 *  - 只保存 / 发送属于该订阅 manifest.network.origins 授权域名的 Cookie；
 *  - 支持 `key=value; key2=value2`、Cookie JSON、Netscape cookies.txt 三种导入格式；
 *  - 运行时每次 fetch 之前通过 [cookieHeader] 注入授权域名 Cookie。
 */
object HubCookieJar {
    private const val PREFS = "mom_hub_cookie_jar"
    private const val PREFIX = "hub.cookies."

    data class StoredCookie(
        val name: String,
        val value: String,
        val domain: String,
        val path: String = "/",
        val expiresAt: Double = 0.0,
        val secure: Boolean = false,
        val httpOnly: Boolean = false,
    )

    private fun prefs(context: Context) = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun all(context: Context, sourceId: String): List<StoredCookie> {
        val raw = prefs(context).getString(PREFIX + key(sourceId), "").orEmpty()
        if (raw.isBlank()) return emptyList()
        return runCatching {
            val array = JSONArray(raw)
            val out = ArrayList<StoredCookie>()
            for (i in 0 until array.length()) {
                val obj = array.optJSONObject(i) ?: continue
                val name = obj.optString("name").trim()
                val value = obj.optString("value")
                val domain = normalizeDomain(obj.optString("domain"))
                if (name.isEmpty() || domain.isEmpty()) continue
                out.add(
                    StoredCookie(
                        name = name,
                        value = value,
                        domain = domain,
                        path = obj.optString("path", "/").ifBlank { "/" },
                        expiresAt = obj.optDouble("expiresAt", 0.0),
                        secure = obj.optBoolean("secure", false),
                        httpOnly = obj.optBoolean("httpOnly", false),
                    )
                )
            }
            out
        }.getOrDefault(emptyList())
    }

    fun count(context: Context, sourceId: String): Int = all(context, sourceId).size

    fun domains(context: Context, sourceId: String): List<String> =
        all(context, sourceId).map { it.domain }.distinct().sorted()

    fun clear(context: Context, sourceId: String) {
        prefs(context).edit().remove(PREFIX + key(sourceId)).apply()
    }

    fun allowedHosts(origins: List<String>): List<String> {
        val out = ArrayList<String>()
        for (origin in origins) {
            val host = runCatching { URI(origin).host }.getOrNull().orEmpty().lowercase(Locale.ROOT)
            if (host.isNotEmpty()) out.add(host)
        }
        return out.distinct()
    }

    fun isAuthorized(cookieDomain: String, origins: List<String>): Boolean {
        val hosts = allowedHosts(origins)
        if (hosts.isEmpty()) return false
        val domain = normalizeDomain(cookieDomain)
        if (domain.isEmpty()) return false
        return hosts.any { host ->
            host == domain || host.endsWith(".$domain") || domain.endsWith(".$host")
        }
    }

    fun cookieHeader(context: Context, sourceId: String, url: String, origins: List<String>): String {
        val host = runCatching { URI(url).host }.getOrNull().orEmpty().lowercase(Locale.ROOT)
        if (host.isEmpty()) return ""
        val now = System.currentTimeMillis() / 1000.0
        return all(context, sourceId)
            .filter { it.expiresAt <= 0.0 || it.expiresAt > now }
            .filter { isAuthorized(it.domain, origins) }
            .filter { cookie ->
                val domain = cookie.domain
                host == domain || host.endsWith(".$domain") || domain.endsWith(".$host")
            }
            .sortedByDescending { it.domain.length }
            .joinToString("; ") { "${it.name}=${it.value}" }
    }

    fun importText(context: Context, sourceId: String, text: String, origins: List<String>): Int {
        val trimmed = text.trim()
        if (trimmed.isEmpty()) throw IllegalArgumentException("Cookie 内容为空")
        val hosts = allowedHosts(origins)
        val defaultDomain = hosts.firstOrNull() ?: throw IllegalArgumentException("该源未声明 network.origins，无法确定 Cookie 授权域名")
        val parsed = ArrayList<StoredCookie>()
        when {
            trimmed.startsWith("[") || trimmed.startsWith("{") -> parsed.addAll(parseJson(trimmed, defaultDomain))
            trimmed.startsWith("# Netscape") || trimmed.contains("\tTRUE\t") || trimmed.contains("\tFALSE\t") -> parsed.addAll(parseNetscape(trimmed, defaultDomain))
            else -> parsed.addAll(parseHeader(trimmed, defaultDomain))
        }
        val accepted = parsed.filter { isAuthorized(it.domain, origins) && it.name.isNotBlank() }
        if (accepted.isEmpty()) {
            throw IllegalArgumentException("没有解析到属于授权域名（${hosts.joinToString("、")}）的 Cookie")
        }
        val merged = LinkedHashMap<String, StoredCookie>()
        for (cookie in all(context, sourceId)) merged["${cookie.domain}|${cookie.path}|${cookie.name}"] = cookie
        for (cookie in accepted) merged["${cookie.domain}|${cookie.path}|${cookie.name}"] = cookie
        save(context, sourceId, merged.values.toList())
        return accepted.size
    }

    fun importHeader(context: Context, sourceId: String, header: String, origins: List<String>): Int =
        importText(context, sourceId, header, origins)

    fun saveFromWebView(context: Context, sourceId: String, url: String, cookieHeader: String, origins: List<String>): Int {
        if (cookieHeader.trim().isEmpty()) return 0
        val host = runCatching { URI(url).host }.getOrNull().orEmpty().lowercase(Locale.ROOT)
        val domain = host.takeIf { it.isNotEmpty() } ?: allowedHosts(origins).firstOrNull().orEmpty()
        if (domain.isEmpty()) return 0
        val parsed = parseHeader(cookieHeader, domain)
        val accepted = parsed.filter { isAuthorized(it.domain, origins) && it.name.isNotBlank() }
        if (accepted.isEmpty()) return 0
        val merged = LinkedHashMap<String, StoredCookie>()
        for (cookie in all(context, sourceId)) merged["${cookie.domain}|${cookie.path}|${cookie.name}"] = cookie
        for (cookie in accepted) merged["${cookie.domain}|${cookie.path}|${cookie.name}"] = cookie
        save(context, sourceId, merged.values.toList())
        return accepted.size
    }

    private fun save(context: Context, sourceId: String, cookies: List<StoredCookie>) {
        val array = JSONArray()
        for (cookie in cookies) {
            array.put(
                JSONObject()
                    .put("name", cookie.name)
                    .put("value", cookie.value)
                    .put("domain", cookie.domain)
                    .put("path", cookie.path)
                    .put("expiresAt", cookie.expiresAt)
                    .put("secure", cookie.secure)
                    .put("httpOnly", cookie.httpOnly)
            )
        }
        prefs(context).edit().putString(PREFIX + key(sourceId), array.toString()).apply()
    }

    private fun parseHeader(text: String, defaultDomain: String): List<StoredCookie> {
        val out = ArrayList<StoredCookie>()
        for (part in text.split(';', '\n')) {
            val entry = part.trim().removePrefix("Cookie:").trim()
            val eq = entry.indexOf('=')
            if (eq <= 0) continue
            val name = entry.substring(0, eq).trim()
            val value = entry.substring(eq + 1).trim()
            if (name.isEmpty()) continue
            out.add(StoredCookie(name, value, defaultDomain))
        }
        return out
    }

    private fun parseNetscape(text: String, defaultDomain: String): List<StoredCookie> {
        val out = ArrayList<StoredCookie>()
        for (line in text.lines()) {
            val raw = line.trim()
            if (raw.isEmpty() || raw.startsWith("#")) continue
            val cols = raw.split('\t')
            if (cols.size < 7) continue
            val domain = normalizeDomain(cols[0])
            val name = cols[5].trim()
            val value = cols[6].trim()
            if (name.isEmpty() || domain.isEmpty()) continue
            val expires = cols[4].toDoubleOrNull() ?: 0.0
            out.add(StoredCookie(name, value, domain.ifEmpty { defaultDomain }, cols[2].ifBlank { "/" }, expires, cols[3].equals("TRUE", true), cols[1].equals("TRUE", true)))
        }
        return out
    }

    private fun parseJson(text: String, defaultDomain: String): List<StoredCookie> {
        val parsed = runCatching { org.json.JSONTokener(text).nextValue() }.getOrNull() ?: return emptyList()
        val out = ArrayList<StoredCookie>()
        fun addObj(obj: JSONObject) {
            val name = obj.optString("name").trim()
            val value = obj.optString("value")
            if (name.isEmpty()) return
            val domain = normalizeDomain(obj.optString("domain").ifBlank { defaultDomain })
            out.add(
                StoredCookie(
                    name = name,
                    value = value,
                    domain = domain,
                    path = obj.optString("path", "/").ifBlank { "/" },
                    expiresAt = obj.optDouble("expiresAt", obj.optDouble("expirationDate", 0.0)),
                    secure = obj.optBoolean("secure", false),
                    httpOnly = obj.optBoolean("httpOnly", false),
                )
            )
        }
        when (parsed) {
            is JSONArray -> for (i in 0 until parsed.length()) parsed.optJSONObject(i)?.let(::addObj)
            is JSONObject -> {
                if (parsed.has("cookies")) {
                    val array = parsed.optJSONArray("cookies")
                    if (array != null) for (i in 0 until array.length()) array.optJSONObject(i)?.let(::addObj)
                } else {
                    for (key in parsed.keys()) {
                        val value = parsed.opt(key)
                        if (value is JSONObject) addObj(value) else if (value != null) out.add(StoredCookie(key, value.toString(), defaultDomain))
                    }
                }
            }
        }
        return out
    }

    private fun normalizeDomain(raw: String): String =
        raw.trim().lowercase(Locale.ROOT).removePrefix(".").removePrefix("http://").removePrefix("https://").substringBefore('/')

    private fun key(sourceId: String): String = sourceId.replace(Regex("[^A-Za-z0-9._-]"), "_").take(100)
}

/**
 * Hub 观看进度（对齐 MOM 0.12.1 MOMHub/HubWatchStore.swift）：
 *  - 按「源 + 系列/条目 + 季」持久化最近一集与进度；
 *  - 无 seriesId 时退化为按条目独立保存；
 *  - 记录 finished 与 updatedAt，支持继续第 N 集。
 */
object HubWatchStore {
    private const val PREFS = "mom_hub_watch"
    private const val PREFIX = "hub.watch."

    data class Record(
        val key: String,
        val sourceId: String,
        val itemId: String,
        val seriesId: String,
        val season: Int,
        val episode: Int,
        val position: Double,
        val finished: Boolean,
        val updatedAt: Long,
    )

    private fun prefs(context: Context) = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    private fun storageKey(sourceId: String, seriesId: String, itemId: String, season: Int): String {
        val scope = seriesId.ifBlank { "item:$itemId" }
        val raw = "$sourceId|$scope|s$season"
        return PREFIX + raw.replace(Regex("[^A-Za-z0-9._|:-]"), "_").take(160)
    }

    fun record(context: Context, sourceId: String, itemId: String, seriesId: String = "", season: Int = 0): Record? {
        val key = storageKey(sourceId, seriesId, itemId, season)
        val raw = prefs(context).getString(key, "") ?: return null
        return runCatching {
            val obj = JSONObject(raw)
            Record(
                key = key,
                sourceId = sourceId,
                itemId = itemId,
                seriesId = seriesId,
                season = season,
                episode = obj.optInt("episode", 1),
                position = obj.optDouble("position", 0.0),
                finished = obj.optBoolean("finished", false),
                updatedAt = obj.optLong("updatedAt", 0L),
            )
        }.getOrNull()
    }

    fun save(context: Context, sourceId: String, itemId: String, seriesId: String = "", season: Int = 0, episode: Int, position: Double = 0.0, finished: Boolean = false): Record {
        val key = storageKey(sourceId, seriesId, itemId, season)
        val now = System.currentTimeMillis()
        val record = Record(key, sourceId, itemId, seriesId, season, episode, position, finished, now)
        prefs(context).edit().putString(
            key,
            JSONObject()
                .put("episode", episode)
                .put("position", position)
                .put("finished", finished)
                .put("updatedAt", now)
                .toString()
        ).apply()
        return record
    }

    fun totalCount(context: Context): Int =
        prefs(context).all.keys.count { it.startsWith(PREFIX) }
}