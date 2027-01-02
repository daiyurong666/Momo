package com.hzs.mo.domain.gate

import java.net.URI
import java.util.Locale

/** 过门失败类型（对齐 Hentai-Park 错误分类，避免把“需确认/被拦截/超时”混成同一错误）。 */
enum class GateErrorKind {
    OK,
    CONFIRM_REQUIRED,
    CHALLENGE,
    BLOCKED,
    TIMEOUT,
    NETWORK,
    CANCELLED,
    INVALID_URL,
    UNAVAILABLE,
}

/** 过门结果：自动/手动过门与阻塞式浏览器回退共用。 */
data class GateOutcome(
    val ok: Boolean,
    val kind: GateErrorKind = if (ok) GateErrorKind.OK else GateErrorKind.CONFIRM_REQUIRED,
    val message: String = "",
    val finalUrl: String = "",
    val html: String = "",
    val cookieHeader: String = "",
) {
    companion object {
        fun success(message: String, finalUrl: String = "", html: String = "", cookieHeader: String = "") =
            GateOutcome(true, GateErrorKind.OK, message, finalUrl, html, cookieHeader)

        fun failure(kind: GateErrorKind, message: String, finalUrl: String = "") =
            GateOutcome(false, kind, message, finalUrl)
    }
}

/** 回退/会话失败时抛出的类型化异常；上层 catch Exception 即可，消息为用户可读中文。 */
class GateException(
    val kind: GateErrorKind,
    message: String,
    val verifyUrl: String = "",
) : IllegalStateException(message)

/**
 * 原生 HTTP → 浏览器回退的纯策略（对应 Hentai-Park `park_runtime.js` 的
 * `challengePage` / `shouldBrowserFallback` / `firewallBlocked` 与 `SOURCE_API.md` 网络声明）：
 *  - 只允许声明过门规则的来源、HTTPS、同源 GET/HEAD（无请求体）或显式只读文本 POST ≤ 2MiB；
 *  - 403/429、503+挑战页、挑战页、确认页、缺少必需 Cookie 才回退；
 *  - 普通 5xx、DNS/TLS/超时、写操作不回退；
 *  - 防火墙拦截单独判 BLOCKED，未完成确认判 CONFIRM_REQUIRED。
 */
object GateTransportPolicy {

    const val MAX_READONLY_POST_BYTES = 2 * 1024 * 1024

    fun isHttps(url: String): Boolean {
        val uri = runCatching { URI(url) }.getOrNull() ?: return false
        return uri.scheme.equals("https", ignoreCase = true) &&
            !uri.host.isNullOrBlank() &&
            uri.rawUserInfo == null &&
            (uri.port == -1 || uri.port == 443)
    }

    fun sameOrigin(first: String, second: String): Boolean {
        val a = runCatching { URI(first) }.getOrNull() ?: return false
        val b = runCatching { URI(second) }.getOrNull() ?: return false
        return a.scheme.equals(b.scheme, ignoreCase = true) &&
            a.host.equals(b.host, ignoreCase = true) &&
            effectivePort(a) == effectivePort(b)
    }

    private fun effectivePort(uri: URI): Int = if (uri.port == -1) {
        if (uri.scheme.equals("https", ignoreCase = true)) 443 else 80
    } else uri.port

    /** 是否满足浏览器回退的请求形态（不含响应判定）。 */
    fun canUseBrowserFallback(
        rule: GateSiteRule?,
        url: String,
        method: String,
        bodySize: Int,
        readOnly: Boolean,
    ): Boolean {
        if (rule == null || !rule.usesBrowser) return false
        if (!isHttps(url)) return false
        val host = runCatching { URI(url).host }.getOrNull() ?: return false
        if (!GateRuleRegistry.hostMatches(host, rule.host)) return false
        val m = method.uppercase(Locale.ROOT)
        if (m == "GET" || m == "HEAD") return bodySize == 0
        if (m == "POST") return readOnly && bodySize in 0..MAX_READONLY_POST_BYTES
        return false
    }

    fun titleOf(body: String): String {
        val match = Regex("""<title[^>]*>(.*?)</title>""", setOf(RegexOption.IGNORE_CASE, RegexOption.DOT_MATCHES_ALL))
            .find(body.take(32_768)) ?: return ""
        return match.groupValues.getOrNull(1).orEmpty().replace(Regex("\\s+"), " ").trim()
    }

    fun challengePage(status: Int, body: String, contentType: String, cfMitigated: String = ""): Boolean {
        if (cfMitigated.equals("challenge", ignoreCase = true)) return true
        val head = body.take(131_072)
        val htmlLike = contentType.contains("text/html", ignoreCase = true) ||
            head.trimStart().startsWith("<") || titleOf(head).isNotEmpty()
        if (!htmlLike) return false
        if (GateChallengePolicy.looksLikeChallengeDocument(head, titleOf(head))) return true
        val title = titleOf(head)
        val multilingual = Regex(
            """(?:请稍候|請稍候|请稍等|請稍等|しばらくお待ちください|잠시만 기다리세요|Un momento|Einen Moment|Один момент|لحظة واحدة)""",
            RegexOption.IGNORE_CASE,
        )
        return head.contains("cloudflare", ignoreCase = true) && multilingual.containsMatchIn(title)
    }

    fun firewallBlocked(status: Int, body: String): Boolean {
        if (status != 403) return false
        val head = body.take(131_072)
        if (!head.contains("cf-error-details", ignoreCase = true)) return false
        val plain = head.replace(Regex("<[^>]+>"), " ")
        val blockedText = Regex("you have been blocked|why have i been blocked", RegexOption.IGNORE_CASE).containsMatchIn(plain)
        val code = Regex("""error(?:\s+code)?[\s:]*10(?:0[69]|20)\b""", RegexOption.IGNORE_CASE).containsMatchIn(plain)
        return blockedText || code
    }

    fun confirmationPage(rule: GateSiteRule?, body: String): Boolean {
        val conf = rule?.confirmation ?: return false
        if (rule.gateHints.isEmpty()) return false
        val lower = body.take(262_144).lowercase(Locale.ROOT)
        return rule.gateHints.any { lower.contains(it.lowercase(Locale.ROOT)) }
    }

    /**
     * 判断原生响应是否需要回退浏览器。即使当前没有浏览器桥也返回 true，
     * 由调用方决定是发起回退还是直接抛出类型化错误（不把确认页当空数据解析）。
     */
    fun shouldAttemptBrowser(
        rule: GateSiteRule?,
        url: String,
        method: String,
        bodySize: Int,
        readOnly: Boolean,
        status: Int,
        body: String,
        contentType: String,
        cfMitigated: String,
        missingRequiredCookies: Boolean,
    ): Boolean {
        if (!canUseBrowserFallback(rule, url, method, bodySize, readOnly)) return false
        if (missingRequiredCookies) return true
        if (status == 403 || status == 429) return true
        if (challengePage(status, body, contentType, cfMitigated)) return true
        if (status == 503) return false
        return confirmationPage(rule, body)
    }

    fun classifyFailure(
        rule: GateSiteRule?,
        status: Int,
        body: String,
        contentType: String,
        cfMitigated: String = "",
        timedOut: Boolean = false,
        networkError: Boolean = false,
    ): GateErrorKind = when {
        timedOut -> GateErrorKind.TIMEOUT
        firewallBlocked(status, body) -> GateErrorKind.BLOCKED
        challengePage(status, body, contentType, cfMitigated) -> GateErrorKind.CHALLENGE
        confirmationPage(rule, body) || rule?.confirmation != null -> GateErrorKind.CONFIRM_REQUIRED
        networkError -> GateErrorKind.NETWORK
        status == 403 || status == 429 -> GateErrorKind.CHALLENGE
        else -> GateErrorKind.CONFIRM_REQUIRED
    }

    fun failureKindAfterRetry(
        rule: GateSiteRule?,
        status: Int,
        body: String,
        contentType: String,
        cfMitigated: String = "",
    ): GateErrorKind? {
        if (firewallBlocked(status, body)) return GateErrorKind.BLOCKED
        if (challengePage(status, body, contentType, cfMitigated)) return GateErrorKind.CHALLENGE
        if (confirmationPage(rule, body)) return GateErrorKind.CONFIRM_REQUIRED
        return null
    }

    fun failureMessage(kind: GateErrorKind, rule: GateSiteRule?, verifyUrl: String): String {
        val site = rule?.title?.takeIf { it.isNotBlank() } ?: runCatching { URI(verifyUrl).host }.getOrNull().orEmpty()
        val prefix = if (site.isBlank()) "" else "$site："
        return when (kind) {
            GateErrorKind.BLOCKED -> "${prefix}站点访问受限（防火墙拦截），请更换网络后重试"
            GateErrorKind.CHALLENGE -> "${prefix}人机验证未完成，请到「设置 → 过门能力」打开站点验证后重试"
            GateErrorKind.CONFIRM_REQUIRED -> "${prefix}需要完成站点确认，请到「设置 → 过门能力」打开站点验证后重试"
            GateErrorKind.TIMEOUT -> "${prefix}过门超时，请检查网络后重试"
            GateErrorKind.NETWORK -> "${prefix}过门网络连接失败，请检查网络后重试"
            GateErrorKind.INVALID_URL -> "${prefix}过门地址无效（仅支持 HTTPS 标准端口）"
            GateErrorKind.CANCELLED -> "${prefix}过门已取消"
            GateErrorKind.UNAVAILABLE -> "${prefix}当前无法打开站点验证页"
            GateErrorKind.OK -> ""
        }
    }
}