package com.hzs.mo.data

import android.content.Context
import com.hzs.mo.domain.gate.GateCookie
import com.hzs.mo.domain.gate.GateCookieCodec
import com.hzs.mo.domain.gate.GateRuleRegistry
import org.json.JSONArray
import org.json.JSONObject
import java.net.URI
import java.util.Locale

/**
 * 按来源分桶的过门 Cookie 持久仓：
 *  - 桶键使用 GateRuleRegistry.bucketFor(host)：声明站点按注册域共享子域 Cookie，未声明站点按精确 host；
 *  - 每条 Cookie 保留 domain/path/expires/secure/httpOnly（来自 Set-Cookie）或按 host 根路径保存（WebView 收割）；
 *  - 不读写全局 CookieManager，避免来源之间串 Cookie；清理单站只删该桶。
 */
class GateCookieStore(context: Context) : GateCookieAccess {

    private val appContext = context.applicationContext
    private val prefs by lazy {
        appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    }

    private fun nowMs(): Long = System.currentTimeMillis()

    private fun bucketForUrl(url: String): String? {
        val host = runCatching { URI(url).host }.getOrNull()?.lowercase(Locale.ROOT) ?: return null
        return GateRuleRegistry.bucketFor(host).takeIf { it.isNotBlank() }
    }

    private fun load(bucket: String, now: Long = nowMs()): MutableList<GateCookie> {
        val raw = prefs.getString(KEY_PREFIX + bucket, null) ?: return ArrayList()
        val array = runCatching { JSONArray(raw) }.getOrNull() ?: return ArrayList()
        val out = ArrayList<GateCookie>()
        for (i in 0 until array.length()) {
            val obj = array.optJSONObject(i) ?: continue
            val name = obj.optString("name")
            val domain = obj.optString("domain")
            if (name.isBlank() || domain.isBlank()) continue
            val cookie = GateCookie(
                name = name,
                value = obj.optString("value"),
                domain = domain,
                path = obj.optString("path", "/").ifBlank { "/" },
                expiresAtMs = obj.optLong("expires", 0L),
                secure = obj.optBoolean("secure", true),
                httpOnly = obj.optBoolean("httpOnly", false),
            )
            if (!cookie.isExpired(now)) out.add(cookie)
        }
        return out
    }

    private fun save(bucket: String, cookies: List<GateCookie>) {
        val now = nowMs()
        val array = JSONArray()
        for (cookie in cookies) {
            if (cookie.isExpired(now)) continue
            array.put(
                JSONObject()
                    .put("name", cookie.name)
                    .put("value", cookie.value)
                    .put("domain", cookie.domain)
                    .put("path", cookie.path)
                    .put("expires", cookie.expiresAtMs)
                    .put("secure", cookie.secure)
                    .put("httpOnly", cookie.httpOnly)
            )
        }
        if (array.length() == 0) {
            prefs.edit().remove(KEY_PREFIX + bucket).apply()
        } else {
            prefs.edit().putString(KEY_PREFIX + bucket, array.toString()).apply()
        }
    }

    override fun cookieHeaderFor(url: String): String {
        val bucket = bucketForUrl(url) ?: return ""
        return synchronized(lock) {
            GateCookieCodec.cookieHeaderFor(url, load(bucket), nowMs())
        }
    }

    override fun absorbSetCookies(url: String, setCookies: List<String>) {
        val bucket = bucketForUrl(url) ?: return
        val now = nowMs()
        synchronized(lock) {
            val cookies = load(bucket, now)
            var changed = false
            for (raw in setCookies) {
                val parsed = GateCookieCodec.parseSetCookie(url, raw, now) ?: continue
                if (parsed.isExpired(now)) {
                    val removed = cookies.removeAll { it.name == parsed.name && it.domain == parsed.domain && it.path == parsed.path }
                    changed = changed || removed
                } else {
                    cookies.removeAll { it.name == parsed.name && it.domain == parsed.domain && it.path == parsed.path }
                    cookies.add(parsed)
                    changed = true
                }
            }
            if (changed) save(bucket, cookies)
        }
    }

    override fun harvestHeader(url: String, header: String) {
        val trimmed = header.trim()
        if (trimmed.isEmpty()) return
        val bucket = bucketForUrl(url) ?: return
        val host = runCatching { URI(url).host }.getOrNull()?.lowercase(Locale.ROOT) ?: return
        val parsed = GateCookieCodec.parseHeader(url, trimmed, nowMs())
        if (parsed.isEmpty()) return
        synchronized(lock) {
            val cookies = load(bucket)
            val names = parsed.map { it.name }.toSet()
            cookies.removeAll { it.name in names && (it.domain == host || host.endsWith("." + it.domain.removePrefix("."))) }
            cookies.addAll(parsed)
            save(bucket, cookies)
        }
    }

    override fun seedCookiesFor(url: String): List<Pair<String, String>> {
        val bucket = bucketForUrl(url) ?: return emptyList()
        val host = runCatching { URI(url).host }.getOrNull()?.lowercase(Locale.ROOT) ?: return emptyList()
        val rule = GateRuleRegistry.ruleFor(host)
        val now = nowMs()
        return synchronized(lock) {
            load(bucket, now).filter { cookie ->
                val domain = cookie.domain.lowercase(Locale.ROOT).removePrefix(".")
                val sameSite = host == domain || host.endsWith(".$domain") ||
                    (rule != null && GateRuleRegistry.hostMatches(domain, rule.host))
                sameSite && !cookie.isExpired(now)
            }.map { cookie ->
                val target = "https://${cookie.domain.lowercase(Locale.ROOT)}/"
                val attrs = buildString {
                    append("${cookie.name}=${cookie.value}; Path=${cookie.path}; Domain=${cookie.domain}")
                    if (cookie.secure) append("; Secure")
                    if (cookie.httpOnly) append("; HttpOnly")
                }
                target to attrs
            }
        }
    }

    override fun hasRequiredCookies(url: String, names: List<String>): Boolean {
        if (names.isEmpty()) return true
        return GateCookieCodec.hasAllCookies(cookieHeaderFor(url), names)
    }

    fun clearBucket(bucket: String) {
        val normalized = GateRuleRegistry.normalizeHost(bucket)
        if (normalized.isEmpty()) return
        prefs.edit().remove(KEY_PREFIX + normalized).apply()
    }

    override fun clearHost(host: String) {
        clearBucket(GateRuleRegistry.bucketFor(host))
    }

    override fun clearAll() {
        val editor = prefs.edit()
        for (key in prefs.all.keys) {
            if (key.startsWith(KEY_PREFIX)) editor.remove(key)
        }
        editor.apply()
    }

    fun knownBuckets(): List<String> = prefs.all.keys
        .filter { it.startsWith(KEY_PREFIX) }
        .map { it.removePrefix(KEY_PREFIX) }

    private companion object {
        const val PREFS_NAME = "mom_gate_cookies_v2"
        const val KEY_PREFIX = "bucket."
        val lock = Any()
    }
}