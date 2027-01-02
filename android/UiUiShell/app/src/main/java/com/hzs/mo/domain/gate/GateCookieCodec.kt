package com.hzs.mo.domain.gate

import java.net.URI
import java.text.SimpleDateFormat
import java.util.Locale
import java.util.TimeZone

/** 站点 Cookie（仅保留过门请求需要的属性）。expiresAtMs=0 表示会话 Cookie，<0 表示已过期待删除。 */
data class GateCookie(
    val name: String,
    val value: String,
    val domain: String,
    val path: String = "/",
    val expiresAtMs: Long = 0L,
    val secure: Boolean = true,
    val httpOnly: Boolean = false,
) {
    fun isExpired(nowMs: Long): Boolean =
        expiresAtMs < 0L || (expiresAtMs > 0L && expiresAtMs <= nowMs)

    fun matches(host: String, requestPath: String, https: Boolean, nowMs: Long): Boolean {
        if (isExpired(nowMs)) return false
        if (secure && !https) return false
        val h = GateRuleRegistry.normalizeHost(host)
        val d = GateRuleRegistry.normalizeHost(domain).removePrefix(".")
        if (h.isEmpty() || d.isEmpty()) return false
        if (h != d && !h.endsWith(".$d")) return false
        val p = requestPath.ifEmpty { "/" }
        val cp = path.ifEmpty { "/" }
        if (p == cp) return true
        if (!p.startsWith(cp)) return false
        return cp.endsWith("/") || p.getOrNull(cp.length) == '/'
    }
}

/**
 * Cookie 编解码纯逻辑：
 *  - Set-Cookie 解析（Domain/Path/Expires/Max-Age/Secure/HttpOnly，拒绝跨站 Domain）；
 *  - 请求头合并（显式请求头优先，避免 Hub 等已有 Cookie 被覆盖）；
 *  - 按 host/path/secure/过期时间筛选 Cookie；
 *  - 按 Cookie 名精确校验（替代旧版“任意 Cookie 即通过”）。
 */
object GateCookieCodec {

    fun parseSetCookie(originUrl: String, rawValue: String, nowMs: Long): GateCookie? {
        val raw = rawValue.trim().removePrefix("Set-Cookie:").removePrefix("set-cookie:").trim()
        if (raw.isEmpty()) return null
        val origin = runCatching { URI(originUrl) }.getOrNull() ?: return null
        val originHost = origin.host?.lowercase(Locale.ROOT)?.trimEnd('.') ?: return null
        if (originHost.isEmpty()) return null
        val parts = raw.split(';')
        val first = parts.firstOrNull()?.trim().orEmpty()
        val eq = first.indexOf('=')
        if (eq <= 0) return null
        val name = first.substring(0, eq).trim()
        if (name.isEmpty() || name.any { it.isWhitespace() || it.code < 0x20 }) return null
        val value = first.substring(eq + 1).trim()
        var domain = originHost
        var path = defaultPath(origin.path)
        var expiresAtMs = 0L
        var secure = false
        var httpOnly = false
        for (attr in parts.drop(1)) {
            val trimmed = attr.trim()
            if (trimmed.isEmpty()) continue
            val idx = trimmed.indexOf('=')
            val key = (if (idx >= 0) trimmed.substring(0, idx) else trimmed).trim().lowercase(Locale.ROOT)
            val v = if (idx >= 0) trimmed.substring(idx + 1).trim() else ""
            when (key) {
                "domain" -> {
                    val candidate = v.lowercase(Locale.ROOT).trimEnd('.').removePrefix(".")
                    // 拒绝公共后缀/单标签域（如 Domain=com），避免把 Cookie 投递到顶层域。
                    if (candidate.isEmpty() || !candidate.contains('.')) return null
                    if (originHost != candidate && !originHost.endsWith(".$candidate")) return null
                    domain = candidate
                }
                "path" -> if (v.startsWith("/")) path = v
                "max-age" -> v.toLongOrNull()?.let { seconds ->
                    expiresAtMs = if (seconds <= 0L) -1L else nowMs + seconds.coerceAtMost(315_360_000L) * 1000L
                }
                "expires" -> if (expiresAtMs == 0L) parseHttpDate(v)?.let { expiresAtMs = it }
                "secure" -> secure = true
                "httponly" -> httpOnly = true
            }
        }
        return GateCookie(name, value, domain, path.ifEmpty { "/" }, expiresAtMs, secure, httpOnly)
    }

    /** 把 `name=value; name2=value2`（WebView/原生 Cookie 响应头）解析为当前 host 的会话/持久 Cookie。 */
    fun parseHeader(originUrl: String, header: String, nowMs: Long): List<GateCookie> {
        val origin = runCatching { URI(originUrl) }.getOrNull() ?: return emptyList()
        val host = origin.host?.lowercase(Locale.ROOT)?.trimEnd('.') ?: return emptyList()
        if (host.isEmpty()) return emptyList()
        val out = ArrayList<GateCookie>()
        for (part in header.split(';')) {
            val item = part.trim().removePrefix("Cookie:").trim()
            val eq = item.indexOf('=')
            if (eq <= 0) continue
            val name = item.substring(0, eq).trim()
            if (name.isEmpty()) continue
            val value = item.substring(eq + 1).trim()
            out.add(GateCookie(name, value, host, "/", 0L, true))
        }
        return out
    }

    fun cookieHeaderFor(url: String, cookies: Collection<GateCookie>, nowMs: Long): String {
        val uri = runCatching { URI(url) }.getOrNull() ?: return ""
        val host = uri.host?.lowercase(Locale.ROOT) ?: return ""
        val https = uri.scheme.equals("https", ignoreCase = true)
        val path = uri.path?.ifEmpty { "/" } ?: "/"
        return cookies.filter { it.matches(host, path, https, nowMs) }
            .sortedWith(compareByDescending<GateCookie> { it.path.length }.thenBy { it.name })
            .joinToString("; ") { "${it.name}=${it.value}" }
    }

    fun hasCookie(cookieHeader: String, name: String): Boolean {
        if (name.isBlank()) return false
        return cookieHeader.split(';').any { part ->
            part.substringBefore('=').trim() == name.trim()
        }
    }

    fun hasAllCookies(cookieHeader: String, names: Collection<String>): Boolean =
        names.all { hasCookie(cookieHeader, it) }

    /** 合并存储 Cookie 与调用方显式 Cookie；同名 Cookie 以重写/显式值为准。 */
    fun mergeCookieHeaders(base: String, override: String): String {
        if (base.isBlank()) return override.trim()
        if (override.isBlank()) return base.trim()
        val merged = LinkedHashMap<String, String>()
        fun absorb(header: String) {
            for (part in header.split(';')) {
                val item = part.trim()
                val eq = item.indexOf('=')
                if (eq <= 0) continue
                merged[item.substring(0, eq).trim()] = item.substring(eq + 1).trim()
            }
        }
        absorb(base)
        absorb(override)
        return merged.entries.joinToString("; ") { "${it.key}=${it.value}" }
    }

    private fun defaultPath(uriPath: String?): String {
        val p = uriPath.orEmpty()
        if (p.isEmpty() || !p.startsWith("/")) return "/"
        if (p == "/") return "/"
        val idx = p.lastIndexOf('/')
        return if (idx <= 0) "/" else p.substring(0, idx)
    }

    private fun parseHttpDate(value: String): Long? {
        val patterns = listOf(
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "EEEE, dd-MMM-yy HH:mm:ss zzz",
            "EEE MMM d HH:mm:ss yyyy",
        )
        for (pattern in patterns) {
            val parsed = runCatching {
                val format = SimpleDateFormat(pattern, Locale.US)
                format.timeZone = TimeZone.getTimeZone("GMT")
                format.parse(value)?.time
            }.getOrNull()
            if (parsed != null) return parsed
        }
        return null
    }
}