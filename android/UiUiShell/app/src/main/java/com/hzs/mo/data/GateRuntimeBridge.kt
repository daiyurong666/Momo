package com.hzs.mo.data

import com.hzs.mo.domain.gate.GateOutcome

/** 按来源分桶的过门 Cookie 访问接口（Native HTTP 与 WebView 会话共用）。 */
interface GateCookieAccess {
    fun cookieHeaderFor(url: String): String
    fun absorbSetCookies(url: String, setCookies: List<String>)
    fun harvestHeader(url: String, header: String)
    fun seedCookiesFor(url: String): List<Pair<String, String>>
    fun hasRequiredCookies(url: String, names: List<String>): Boolean
    fun clearHost(host: String)
    fun clearAll()
}

/** 浏览器过门执行器接口（实现类必须在主线程驱动 WebView，并从 IO 线程阻塞等待）。 */
interface GateBrowserAccess {
    fun fetchDocumentBlocking(url: String, budgetMs: Long): GateOutcome
    fun ensureGateBlocking(url: String, budgetMs: Long): GateOutcome
    fun lastCookieHeader(url: String): String
}

/**
 * 过门运行时桥：DomainHttp / LtxClient 等纯数据层通过它访问 Activity 持有的
 * GateWebSession 与按来源分桶的 Cookie 仓；JVM 单测或未挂载 Activity 时安全返回空，
 * 不影响原有原生请求行为。
 */
object GateRuntimeBridge {
    @Volatile
    var cookies: GateCookieAccess? = null

    @Volatile
    var browser: GateBrowserAccess? = null

    /** 设备 WebView 的真实默认 UA，供原生 HTTP 与浏览器过门保持同一网络指纹。 */
    @Volatile
    var realUserAgent: String? = null

    fun cookieHeaderFor(url: String): String =
        runCatching { cookies?.cookieHeaderFor(url).orEmpty() }.getOrDefault("")

    fun absorbSetCookies(url: String, setCookies: List<String>) {
        if (setCookies.isEmpty()) return
        runCatching { cookies?.absorbSetCookies(url, setCookies) }
    }

    fun hasAnyBrowser(): Boolean = browser != null

    fun fetchDocumentBlocking(url: String, budgetMs: Long): GateOutcome? =
        browser?.fetchDocumentBlocking(url, budgetMs)

    fun ensureGateBlocking(url: String, budgetMs: Long): GateOutcome? =
        browser?.ensureGateBlocking(url, budgetMs)

    fun lastCookieHeader(url: String): String =
        runCatching { browser?.lastCookieHeader(url).orEmpty() }.getOrDefault("")

    internal fun attachCookies(access: GateCookieAccess) {
        cookies = access
    }

    internal fun attachBrowser(access: GateBrowserAccess) {
        browser = access
    }

    internal fun detachBrowser(access: GateBrowserAccess) {
        if (browser === access) browser = null
    }

    internal fun detachCookiesIfSame(access: GateCookieAccess) {
        if (cookies === access) cookies = null
    }

    internal fun clearForTest() {
        cookies = null
        browser = null
        realUserAgent = null
    }
}