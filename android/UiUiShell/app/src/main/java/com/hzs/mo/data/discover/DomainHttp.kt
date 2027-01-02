package com.hzs.mo.data.discover

import com.hzs.mo.data.GateRuntimeBridge
import com.hzs.mo.domain.discover.DiscoverException
import com.hzs.mo.domain.gate.GateCookieCodec
import com.hzs.mo.domain.gate.GateErrorKind
import com.hzs.mo.domain.gate.GateException
import com.hzs.mo.domain.gate.GateRuleRegistry
import com.hzs.mo.domain.gate.GateSiteRule
import com.hzs.mo.domain.gate.GateTransportPolicy
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.SocketTimeoutException
import java.net.URI
import java.net.URL
import java.net.URLEncoder
import java.util.Locale
import java.util.zip.GZIPInputStream
import java.util.zip.InflaterInputStream

/**
 * 发现 / 订阅模块共享的轻量 HTTP（HttpURLConnection，无第三方依赖；全部在 IO 线程调用）。
 *
 * 过门集成（对齐 Hentai-Park `park_runtime.js`）：
 *  - 发起请求前按来源桶读取过门 Cookie（调用方显式 Cookie 优先），响应 Set-Cookie 吸收回桶；
 *  - 已声明过门规则的来源遇到缺失必需 Cookie / 403 / 429 / 503+挑战页 / 挑战页 / 确认页时，
 *    通过 GateRuntimeBridge 回退隐藏浏览器过门一次，随后用新 Cookie 重放原生请求一次；
 *  - 仍失败时抛出带中文消息的类型化 GateException，不把确认页当正常数据返回；
 *  - `postReadOnly` 支持策略允许的只读文本 POST（≤2 MiB），普通写 POST 不回退。
 */
object DomainHttp {
    data class Response(
        val status: Int,
        val body: String,
        val finalUrl: String,
        val headers: Map<String, List<String>> = emptyMap(),
    ) {
        val isSuccessful: Boolean get() = status in 200..299
    }

    init {
        // 封面并发下载依赖 HttpURLConnection 的持久连接池；默认每主机仅 5 条连接，
        // 提升到 16 并保持 keep-alive，避免 12 路封面每次重新握手 TLS。
        runCatching {
            System.setProperty("http.keepAlive", "true")
            System.setProperty("http.maxConnections", "16")
        }
    }

    private const val MAX_BYTES = 3 * 1024 * 1024 + 512 * 1024
    private const val LEGACY_UA =
        "Mozilla/5.0 (Linux; Android 16; Pixel 9) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36"

    /** 默认使用设备 WebView 的真实 UA（若过门引擎已初始化），否则退回内置 Chrome UA。 */
    fun defaultUserAgent(): String =
        GateRuntimeBridge.realUserAgent?.takeIf { it.isNotBlank() && it.contains("Chrome/") } ?: LEGACY_UA

    fun get(
        url: String,
        headers: Map<String, String> = emptyMap(),
        timeoutMs: Int = 12000,
    ): Response = request("GET", url, null, headers, timeoutMs, readOnly = false)

    fun post(
        url: String,
        body: ByteArray,
        headers: Map<String, String> = emptyMap(),
        timeoutMs: Int = 12000,
    ): Response = request("POST", url, body, headers, timeoutMs, readOnly = false)

    /** 策略允许的只读文本 POST（无表单写操作）；仅对声明了过门规则的 HTTPS 来源允许浏览器回退，≤2 MiB。 */
    fun postReadOnly(
        url: String,
        body: ByteArray,
        headers: Map<String, String> = emptyMap(),
        timeoutMs: Int = 12000,
    ): Response = request("POST", url, body, headers, timeoutMs, readOnly = true)

    fun postJson(
        url: String,
        json: String,
        headers: Map<String, String> = emptyMap(),
        timeoutMs: Int = 12000,
    ): Response = postReadOnly(
        url,
        json.toByteArray(Charsets.UTF_8),
        mapOf("Content-Type" to "application/json", "Accept" to "application/json") + headers,
        timeoutMs,
    )

    /** 二进制下载（封面等），不经过字符串解码；同样附带过门 Cookie 与真实 UA。 */
    fun getBytes(
        url: String,
        headers: Map<String, String> = emptyMap(),
        timeoutMs: Int = 9000,
        limit: Int = 2 * 1024 * 1024,
    ): ByteArray {
        var connection: HttpURLConnection? = null
        var reusable = false
        try {
            val explicitCookie = headerValue(headers, "Cookie")
            val cookie = explicitCookie.ifBlank { GateRuntimeBridge.cookieHeaderFor(url) }
            val explicitUa = headerValue(headers, "User-Agent")
            val ua = if (isGateHost(url)) defaultUserAgent() else explicitUa.ifBlank { defaultUserAgent() }
            connection = (URL(url).openConnection() as HttpURLConnection).apply {
                requestMethod = "GET"
                connectTimeout = timeoutMs
                readTimeout = timeoutMs
                instanceFollowRedirects = true
                useCaches = false
                setRequestProperty("User-Agent", ua)
                for ((key, value) in headers) {
                    if (key.equals("Cookie", true) || key.equals("User-Agent", true)) continue
                    setRequestProperty(key, value)
                }
                if (cookie.isNotBlank()) setRequestProperty("Cookie", cookie)
            }
            if (connection.responseCode !in 200..299) return ByteArray(0)
            val rawBytes = connection.inputStream.use { input ->
                val out = ByteArrayOutputStream()
                val buffer = ByteArray(16 * 1024)
                while (true) {
                    val read = input.read(buffer)
                    if (read < 0) break
                    out.write(buffer, 0, read)
                    if (out.size() > limit) return@use ByteArray(0)
                }
                out.toByteArray()
            }
            absorbSetCookies(connection.url?.toString() ?: url, readHeaderMap(connection))
            reusable = true
            return runCatching { decodeContentEncoding(rawBytes, connection.contentEncoding) }.getOrDefault(rawBytes)
        } catch (_: Exception) {
            return ByteArray(0)
        } finally {
            // 成功读完响应体后不调用 disconnect：让 HttpURLConnection 把这条 TCP/TLS 连接归还连接池，
            // 同主机后续封面直接复用连接，避免 12 路并发每次都重新握手（云主机/真机日志中封面首屏慢的主因）。
            if (!reusable) connection?.disconnect()
        }
    }

    fun form(fields: Map<String, String>): ByteArray {
        val encoded = fields.keys.sorted().joinToString("&") { key ->
            URLEncoder.encode(key, "UTF-8") + "=" + URLEncoder.encode(fields[key].orEmpty(), "UTF-8")
        }
        return encoded.toByteArray(Charsets.UTF_8)
    }

    private fun request(
        method: String,
        url: String,
        body: ByteArray?,
        headers: Map<String, String>,
        timeoutMs: Int,
        readOnly: Boolean,
        gateAttempted: Boolean = false,
    ): Response {
        val rule = ruleForUrl(url)
        var connection: HttpURLConnection? = null
        try {
            val explicitCookie = headerValue(headers, "Cookie")
            val storedCookie = GateRuntimeBridge.cookieHeaderFor(url)
            val requestCookie = explicitCookie.ifBlank { storedCookie }
            val explicitUa = headerValue(headers, "User-Agent")
            val ua = if (rule?.usesBrowser == true) defaultUserAgent() else explicitUa.ifBlank { defaultUserAgent() }
            connection = (URL(url).openConnection() as HttpURLConnection).apply {
                requestMethod = method
                connectTimeout = timeoutMs
                readTimeout = timeoutMs
                instanceFollowRedirects = true
                useCaches = false
                setRequestProperty("User-Agent", ua)
                setRequestProperty("Accept-Language", "zh-CN,zh;q=0.9,en;q=0.6")
                for ((key, value) in headers) {
                    if (key.equals("Cookie", true) || key.equals("User-Agent", true)) continue
                    setRequestProperty(key, value)
                }
                if (requestCookie.isNotBlank()) setRequestProperty("Cookie", requestCookie)
                if (body != null) {
                    doOutput = true
                    setFixedLengthStreamingMode(body.size)
                    outputStream.use { it.write(body) }
                }
            }
            val status = connection.responseCode
            val stream = if (status in 200..299) connection.inputStream else connection.errorStream
            val rawBytes = stream?.use { input ->
                val out = ByteArrayOutputStream()
                val buffer = ByteArray(16 * 1024)
                while (true) {
                    val read = input.read(buffer)
                    if (read < 0) break
                    out.write(buffer, 0, read)
                    if (out.size() >= MAX_BYTES) break
                }
                out.toByteArray()
            } ?: ByteArray(0)
            val bytes = runCatching { decodeContentEncoding(rawBytes, connection.contentEncoding) }.getOrDefault(rawBytes)
            val charset = charsetFrom(connection.contentType)
            val text = runCatching { String(bytes, charset) }.getOrElse { String(bytes, Charsets.ISO_8859_1) }
            val headerMap = readHeaderMap(connection)
            val finalUrl = connection.url?.toString() ?: url
            val setCookies = headerFields(headerMap, "set-cookie")
            if (setCookies.isNotEmpty()) GateRuntimeBridge.absorbSetCookies(finalUrl, setCookies)
            val response = Response(status, text, finalUrl, headerMap)
            if (rule == null || !rule.usesBrowser) return response

            val contentType = headerFields(headerMap, "content-type").firstOrNull().orEmpty()
            val cfMitigated = headerFields(headerMap, "cf-mitigated").firstOrNull().orEmpty()
            val cookieAfter = GateRuntimeBridge.cookieHeaderFor(url).ifBlank { requestCookie }
            val requiredMissing = missingRequiredCookies(rule, cookieAfter)
            val bodySize = body?.size ?: 0
            val shouldFallback = GateTransportPolicy.shouldAttemptBrowser(
                rule = rule,
                url = finalUrl,
                method = method,
                bodySize = bodySize,
                readOnly = readOnly,
                status = status,
                body = text,
                contentType = contentType,
                cfMitigated = cfMitigated,
                missingRequiredCookies = requiredMissing,
            ) || (rule.usesBrowser && requiredMissing)
            if (!shouldFallback) return response

            if (gateAttempted) {
                // 已经回退并重放过一次：仍失败则返回类型化错误，不把挑战/确认页当数据。
                val firewalled = GateTransportPolicy.firewallBlocked(status, text)
                val kind = when {
                    firewalled -> GateErrorKind.BLOCKED
                    GateTransportPolicy.challengePage(status, text, contentType, cfMitigated) -> GateErrorKind.CHALLENGE
                    requiredMissing || GateTransportPolicy.confirmationPage(rule, text) -> GateErrorKind.CONFIRM_REQUIRED
                    status == 403 || status == 429 -> GateErrorKind.CHALLENGE
                    else -> GateErrorKind.CONFIRM_REQUIRED
                }
                throw GateException(kind, GateTransportPolicy.failureMessage(kind, rule, url), url)
            }
            if (!GateTransportPolicy.canUseBrowserFallback(rule, url, method, bodySize, readOnly)) {
                val kind = if (requiredMissing) GateErrorKind.CONFIRM_REQUIRED else GateTransportPolicy.classifyFailure(
                    rule = rule,
                    status = status,
                    body = text,
                    contentType = contentType,
                    cfMitigated = cfMitigated,
                )
                throw GateException(kind, GateTransportPolicy.failureMessage(kind, rule, url), url)
            }
            val outcome = try {
                GateRuntimeBridge.fetchDocumentBlocking(url, rule.timeoutMs)
            } catch (error: Exception) {
                null
            }
            if (outcome == null) {
                throw GateException(
                    GateErrorKind.UNAVAILABLE,
                    GateTransportPolicy.failureMessage(GateErrorKind.UNAVAILABLE, rule, url),
                    url,
                )
            }
            if (!outcome.ok) {
                val kind = if (outcome.kind == GateErrorKind.OK) GateErrorKind.CONFIRM_REQUIRED else outcome.kind
                val message = outcome.message.ifBlank { GateTransportPolicy.failureMessage(kind, rule, url) }
                throw GateException(kind, message, url)
            }
            return try {
                request(method, url, body, headers, timeoutMs, readOnly, gateAttempted = true)
            } catch (error: GateException) {
                // 浏览器已就绪并拿到最终文档时，若原生重放仍被风控拦截，直接使用浏览器文档作为回退结果。
                if (outcome.html.isNotBlank()) {
                    Response(200, outcome.html, outcome.finalUrl.ifBlank { url }, headerMap)
                } else {
                    throw error
                }
            }
        } catch (error: GateException) {
            throw error
        } catch (error: Exception) {
            if (rule != null) {
                val kind = if (error is SocketTimeoutException) GateErrorKind.TIMEOUT else GateErrorKind.NETWORK
                throw GateException(kind, GateTransportPolicy.failureMessage(kind, rule, url), url)
            }
            throw DiscoverException("网络请求失败：${error.message ?: error.javaClass.simpleName}")
        } finally {
            connection?.disconnect()
        }
    }

    private fun ruleForUrl(url: String): GateSiteRule? {
        val host = runCatching { URI(url).host }.getOrNull()?.lowercase(Locale.ROOT) ?: return null
        return GateRuleRegistry.ruleFor(host)
    }

    private fun isGateHost(url: String): Boolean = ruleForUrl(url)?.usesBrowser == true

    private fun missingRequiredCookies(rule: GateSiteRule, cookieHeader: String): Boolean {
        val required = rule.confirmation?.requiredCookies.orEmpty()
        if (required.isEmpty()) return false
        return !GateCookieCodec.hasAllCookies(cookieHeader, required)
    }

    private fun headerValue(headers: Map<String, String>, name: String): String {
        for ((key, value) in headers) {
            if (key.equals(name, true)) return value
        }
        return ""
    }

    private fun readHeaderMap(connection: HttpURLConnection): Map<String, List<String>> {
        val headerMap = LinkedHashMap<String, List<String>>()
        for ((key, values) in connection.headerFields) {
            if (key != null && values != null) headerMap[key.lowercase(Locale.ROOT)] = values.toList()
        }
        return headerMap
    }

    private fun headerFields(headers: Map<String, List<String>>, name: String): List<String> {
        val out = ArrayList<String>()
        for ((key, values) in headers) {
            if (key.equals(name, true)) out.addAll(values)
        }
        return out
    }

    private fun absorbSetCookies(url: String, headers: Map<String, List<String>>) {
        val setCookies = headerFields(headers, "set-cookie")
        if (setCookies.isNotEmpty()) GateRuntimeBridge.absorbSetCookies(url, setCookies)
    }

    /**
     * 对齐 OkHttp 透明解压语义：R2/S3 订阅包固定带 `Content-Encoding: gzip`，Java/部分 Android
     * HttpURLConnection 不会自动解压，读到的原始 gzip 字节会变成乱码导致“订阅包不是有效 JSON”。
     * 仅当响应头仍保留 gzip/deflate 时解压（已被系统透明解压的响应不会保留编码头）。
     */
    internal fun decodeContentEncoding(raw: ByteArray, encoding: String?): ByteArray {
        if (raw.isEmpty()) return raw
        val lower = encoding.orEmpty().lowercase(Locale.ROOT)
        val stream: InputStream = when {
            lower.contains("gzip") -> GZIPInputStream(ByteArrayInputStream(raw))
            lower.contains("deflate") -> InflaterInputStream(ByteArrayInputStream(raw))
            else -> return raw
        }
        return stream.use { input ->
            val out = ByteArrayOutputStream()
            val buffer = ByteArray(16 * 1024)
            while (true) {
                val read = input.read(buffer)
                if (read < 0) break
                out.write(buffer, 0, read)
                if (out.size() >= MAX_BYTES) break
            }
            out.toByteArray()
        }
    }

    private fun charsetFrom(contentType: String?): java.nio.charset.Charset {
        val match = Regex("charset=([A-Za-z0-9._-]+)", RegexOption.IGNORE_CASE)
            .find(contentType.orEmpty())
        val name = match?.groupValues?.getOrNull(1) ?: "UTF-8"
        return runCatching { java.nio.charset.Charset.forName(name) }.getOrDefault(Charsets.UTF_8)
    }
}