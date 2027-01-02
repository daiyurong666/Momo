package com.hzs.mo.domain.gate

import java.net.URI

/**
 * Hentai-Park 过门能力的纯逻辑部分（可在 JVM 单测直接验证）：
 *  - 验证文档地址归一化（去掉 Cloudflare __cf_chl_* query，保留其余 query）；
 *  - Turnstile iframe 仅信任 https://challenges.cloudflare.com（无端口、无 userinfo）；
 *  - 合成触摸前校验 view/page 尺寸比例、坐标范围与时间预算。
 *
 * 策略来源：https://github.com/twobirdsfly/Hentai-Park （AGPL-3.0）Android
 * BrowserChallengeInput.kt / BrowserConfirmation.kt，详见 THIRD_PARTY_NOTICES.md。
 */
object GateChallengePolicy {

    private const val TURNSTILE_HOST = "challenges.cloudflare.com"

    /** 归一化过门文档地址；非法地址（非 https / 带 userinfo / 非 443）返回 null。 */
    fun normalizedChallengeAddress(value: String?): String? {
        if (value.isNullOrBlank()) return null
        return try {
            val uri = URI(value)
            if (!uri.scheme.equals("https", ignoreCase = true)) return null
            if (uri.host.isNullOrBlank() || uri.rawUserInfo != null) return null
            if (uri.port != -1 && uri.port != 443) return null
            val kept = uri.rawQuery?.split('&')?.filterNot { part ->
                val rawName = part.substringBefore('=')
                val decoded = runCatching { java.net.URLDecoder.decode(rawName, "UTF-8") }.getOrDefault(rawName)
                decoded.startsWith("__cf_chl_")
            }?.joinToString("&")?.takeIf { it.isNotEmpty() }
            URI(
                uri.scheme.lowercase(),
                null,
                uri.host.lowercase(),
                if (uri.port == 443) -1 else uri.port,
                uri.rawPath?.ifEmpty { "/" } ?: "/",
                kept,
                null,
            ).toString()
        } catch (_: Exception) {
            null
        }
    }

    fun isTrustedTurnstileFrame(frameUrl: String?): Boolean {
        if (frameUrl.isNullOrBlank()) return false
        return try {
            val uri = URI(frameUrl)
            uri.scheme.equals("https", ignoreCase = true) &&
                uri.host?.lowercase() == TURNSTILE_HOST &&
                uri.rawUserInfo == null && (uri.port == -1 || uri.port == 443)
        } catch (_: Exception) {
            false
        }
    }

    /** 校验合成点击前的快照数据（token / 当前文档 / iframe / 坐标 / 缩放比例 / 耗时预算）。 */
    fun canDispatchSyntheticTouch(
        token: String,
        expectedToken: String,
        snapshotUrl: String,
        currentUrl: String,
        frameUrl: String,
        viewWidth: Int,
        viewHeight: Int,
        expectedViewWidth: Int,
        expectedViewHeight: Int,
        x: Double,
        y: Double,
        pageWidth: Double,
        pageHeight: Double,
        elapsedMs: Long,
        attachedAndShown: Boolean,
        sameDocument: Boolean,
    ): Boolean {
        if (!attachedAndShown || !sameDocument) return false
        if (token.isEmpty() || token.length > 160 || token != expectedToken) return false
        if (snapshotUrl != currentUrl) return false
        if (!isTrustedTurnstileFrame(frameUrl)) return false
        if (viewWidth <= 0 || viewHeight <= 0 || viewWidth != expectedViewWidth || viewHeight != expectedViewHeight) return false
        if (elapsedMs < 0 || elapsedMs > 1500L) return false
        val values = listOf(x, y, pageWidth, pageHeight)
        if (values.any { !it.isFinite() }) return false
        if (pageWidth <= 0.0 || pageHeight <= 0.0) return false
        val sx = viewWidth / pageWidth
        val sy = viewHeight / pageHeight
        if (!sx.isFinite() || !sy.isFinite()) return false
        if (sx !in 0.1..10.0) return false
        if (kotlin.math.abs(sy / sx - 1.0) > 0.02) return false
        if (x <= 0.0 || x >= pageWidth || y <= 0.0 || y >= pageHeight) return false
        return true
    }

    /** 判断文档是否仍是 Cloudflare 验证页（对应 Hentai-Park challengeDocument / waitForChallengeDocument 标记）。 */
    fun looksLikeChallengeDocument(html: String, title: String): Boolean {
        val htmlHit = Regex(
            """(?:window\.)?_cf_chl_opt\s*=|\bid\s*=\s*["'](?:challenge-form|cf-challenge-running)["']""",
            RegexOption.IGNORE_CASE
        ).containsMatchIn(html)
        val titleHit = Regex(
            """^(?:Just a moment|Attention Required|Checking your browser)\b""",
            RegexOption.IGNORE_CASE
        ).containsMatchIn(title.trim())
        val markerHit = html.contains("/cdn-cgi/challenge-platform") || html.contains("cf-browser-verification")
        return htmlHit || titleHit || markerHit
    }
}
