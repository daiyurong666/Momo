package com.hzs.mo.data.discover

import android.util.Base64
import com.hzs.mo.data.GateRuntimeBridge
import com.hzs.mo.domain.gate.GateErrorKind
import com.hzs.mo.domain.gate.GateException
import com.hzs.mo.domain.gate.GateTransportPolicy
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.math.BigInteger
import java.net.HttpURLConnection
import java.net.URL
import java.security.KeyFactory
import java.security.KeyPairGenerator
import java.security.PrivateKey
import java.security.spec.ECGenParameterSpec
import java.security.spec.ECPoint
import java.security.spec.ECPublicKeySpec
import java.util.Locale
import java.util.zip.GZIPInputStream
import javax.crypto.Cipher
import javax.crypto.KeyAgreement
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * LTX（ltxlib.dpdns.org）加密 API 客户端，按 MOM 0.12.1 `MOMLTX/LTXCrypto.swift` 逐段移植：
 *  - `/api/crypto/session` 使用 NIST P-256 ECDH（X9.63 未压缩公钥）交换共享密钥；
 *  - HKDF-SHA256：salt = 服务端 salt，info = "ltx-api-response-v1:<sid>"，输出 32 字节 AES-256 key；
 *  - 请求头 `X-LTX-Session` / `X-LTX-Request`；
 *  - 加密响应 `application/vnd.ltx.encrypted+json`：envelope {sid,rid,encoding,iv,body}，
 *    body = base64url(ciphertext || 16B GCM tag)，AAD 为固定 JSON 数组：
 *    ["ltx-api-response-v1",sid,rid,"GET"|"POST",pathWithQuery,status,encoding]；
 *  - `encoding == "gzip"` 需要 GZIP 解压；428 自动重建会话重试一次；
 *  - 手动 Cookie Jar：保留 ltx_pass / cf_clearance 等根路径 Cookie，并吸收 /api/crypto/session
 *    下发的 `ltx_crypto`（Path=/api）；初始化时丢弃旧 ltx_crypto，避免重复路径导致 428。
 */
class LtxClient(
    initialCookieHeader: String = "",
    private val userAgent: String = DEFAULT_USER_AGENT,
    private val onRateLimit: ((Int) -> Unit)? = null,
) {

    data class Page(val items: List<JSONObject>, val total: Int, val offset: Int, val limit: Int, val snapshot: String, val updatedAt: Long)

    data class HttpException(val status: Int, val messageText: String) : Exception("HTTP $status${if (messageText.isBlank()) "" else "：$messageText"}")

    private data class CryptoContext(val sid: String, val key: ByteArray, val expiresAtSeconds: Double)

    private data class RawResponse(
        val status: Int,
        val data: ByteArray,
        val contentType: String,
        val setCookies: List<String>,
    )

    private val jar = CookieJar(mergeCookieHeaders(GateRuntimeBridge.cookieHeaderFor("$ORIGIN/"), initialCookieHeader))
    private var cryptoContext: CryptoContext? = null

    fun activeCookieNames(): List<String> = jar.cookieNames

    fun fetchPage(offset: Int = 0, limit: Int = 60): Page {
        val safeLimit = limit.coerceIn(1, 200)
        val safeOffset = offset.coerceAtLeast(0)
        val query = "limit=$safeLimit&offset=$safeOffset"
        val json = authorizedJson("GET", "/api/items", query, null)
        val rawItems = json.optJSONArray("items") ?: throw IllegalStateException("LTX /api/items 缺少 items")
        val items = ArrayList<JSONObject>()
        for (i in 0 until rawItems.length()) rawItems.optJSONObject(i)?.let(items::add)
        val total = json.optInt("total", items.size)
        val outOffset = json.optInt("offset", safeOffset)
        val outLimit = json.optInt("limit", items.size)
        return Page(
            items = items,
            total = total,
            offset = outOffset,
            limit = outLimit,
            snapshot = json.optString("snapshot", ""),
            updatedAt = longOf(json, "updated_at"),
        )
    }

    fun fetchItem(code: String): JSONObject? {
        val normalized = code.trim().uppercase(Locale.ROOT)
        if (normalized.isEmpty()) return null
        val body = JSONObject()
            .put("wantCodes", JSONArray().put(normalized))
            .put("status", "all")
            .put("metadata", true)
            .put("limit", 1)
        val json = authorizedJson("POST", "/api/items/query", "", body)
        val items = json.optJSONArray("items") ?: return null
        var first: JSONObject? = null
        for (i in 0 until items.length()) {
            val item = items.optJSONObject(i) ?: continue
            if (first == null) first = item
            if (item.optString("code").uppercase(Locale.ROOT) == normalized) return item
        }
        return first
    }

    /** 批量查询番号（每批最多 50 条，对齐 Swift LTXClient.fetchItems(codes:)）。 */
    fun fetchItems(codes: List<String>): List<JSONObject> {
        val wanted = codes.map { it.trim().uppercase(Locale.ROOT) }.filter { it.isNotEmpty() }
        if (wanted.isEmpty()) return emptyList()
        val output = ArrayList<JSONObject>()
        var index = 0
        while (index < wanted.size) {
            val chunk = wanted.subList(index, minOf(index + 50, wanted.size))
            val body = JSONObject()
                .put("wantCodes", JSONArray(chunk))
                .put("status", "all")
                .put("metadata", true)
                .put("limit", chunk.size)
            val json = authorizedJson("POST", "/api/items/query", "", body)
            val items = json.optJSONArray("items") ?: JSONArray()
            for (i in 0 until items.length()) items.optJSONObject(i)?.let(output::add)
            index += chunk.size
        }
        return output
    }

    /** 公开页面/接口请求（sitemap.xml、首页 SSR、/movie/<code>）：带 Cookie、不要求加密 envelope。 */
    fun fetchPublicText(pathWithQuery: String, timeoutMs: Int = 15000): String {
        val response = rawRequest("GET", pathWithQuery, emptyMap(), null, timeoutMs, timeoutMs * 2)
        if (response.status !in 200..299) {
            throw HttpException(response.status, String(response.data, Charsets.UTF_8).take(160))
        }
        return String(response.data, Charsets.UTF_8)
    }

    // ---------------------------------------------------------------------------------------------
    // 加密会话 + 请求
    // ---------------------------------------------------------------------------------------------

    private fun authorizedJson(method: String, path: String, query: String, body: JSONObject?): JSONObject {
        var lastError: Exception? = null
        for (attempt in 0 until 2) {
            try {
                val context = cryptoContext?.takeIf { it.expiresAtSeconds > System.currentTimeMillis() / 1000.0 + 5.0 }
                    ?: establishCryptoSession()
                val pathWithQuery = path + if (query.isEmpty()) "" else "?$query"
                val rid = base64UrlEncode(randomBytes(16))
                val headers = linkedMapOf(
                    "X-LTX-Session" to context.sid,
                    "X-LTX-Request" to rid,
                    "Accept" to "application/json, application/vnd.ltx.encrypted+json",
                )
                val payload = body?.toString()?.toByteArray(Charsets.UTF_8)
                if (payload != null) headers["Content-Type"] = "application/json"
                var response = rawRequest(method, pathWithQuery, headers, payload, 30000, 60000)
                var throttleRetries = 0
                while (response.status == 429 && throttleRetries < 3) {
                    val waitSeconds = retryAfterSeconds(response.data)
                    throttleRetries += 1
                    runCatching { onRateLimit?.invoke(waitSeconds) }
                    runCatching { Thread.sleep(waitSeconds * 1000L) }
                    // 等待限流窗口后复用同一会话重试；若会话过期由 428 分支重建。
                    response = rawRequest(method, pathWithQuery, headers, payload, 30000, 60000)
                }
                if (response.status == 428) {
                    cryptoContext = null
                    if (attempt == 0) continue
                    throw HttpException(428, "cryptoSession")
                }
                if (response.status == 401 || response.status == 403) {
                    val text = String(response.data, Charsets.UTF_8).take(200)
                    throw HttpException(response.status, text)
                }
                val ct = response.contentType.lowercase(Locale.ROOT)
                if (ct.contains("application/vnd.ltx.encrypted+json")) {
                    val plain = decryptEnvelope(response.data, context, method, pathWithQuery, response.status)
                    return runCatching { JSONObject(String(plain, Charsets.UTF_8)) }.getOrElse {
                        throw IllegalStateException("解密后的 LTX 响应不是 JSON 对象")
                    }
                }
                if (response.status in 200..299) {
                    return runCatching { JSONObject(String(response.data, Charsets.UTF_8)) }.getOrElse {
                        val text = String(response.data, Charsets.UTF_8).take(140)
                        throw IllegalStateException("LTX 期望 JSON / 加密响应，实际：$text")
                    }
                }
                throw HttpException(response.status, String(response.data, Charsets.UTF_8).take(180))
            } catch (e: HttpException) {
                lastError = e
                if (e.status == 428 && attempt == 0) continue
                throw e
            } catch (e: Exception) {
                lastError = e
                if (e.message?.contains("cryptoSession") == true && attempt == 0) {
                    cryptoContext = null
                    continue
                }
                throw e
            }
        }
        throw lastError ?: IllegalStateException("LTX 请求失败")
    }

    /** 解析 LTX 429 JSON `{"reason":"rate","retry_after":60}`，缺省按 62 秒退避。 */
    private fun retryAfterSeconds(body: ByteArray): Int {
        val parsed = runCatching { JSONObject(String(body, Charsets.UTF_8)).optInt("retry_after", 0) }.getOrDefault(0)
        return if (parsed in 1..90) parsed + 1 else 62
    }

    private fun establishCryptoSession(): CryptoContext {
        val keyPair = KeyPairGenerator.getInstance("EC").apply {
            initialize(ECGenParameterSpec("secp256r1"))
        }.generateKeyPair()
        val ecPublic = keyPair.public as java.security.interfaces.ECPublicKey
        val publicRaw = byteArrayOf(0x04) + fixed32(ecPublic.w.affineX) + fixed32(ecPublic.w.affineY)
        val payload = JSONObject()
            .put("v", 1)
            .put("publicKey", base64UrlEncode(publicRaw))
            .toString()
            .toByteArray(Charsets.UTF_8)
        val headers = mapOf(
            "Content-Type" to "application/json",
            "Accept" to "application/json, application/vnd.ltx.encrypted+json",
        )
        val response = rawRequest("POST", "/api/crypto/session", headers, payload, 30000, 60000)
        if (response.status !in 200..299) {
            throw HttpException(response.status, String(response.data, Charsets.UTF_8).take(180))
        }
        val dict = runCatching { JSONObject(String(response.data, Charsets.UTF_8)) }.getOrElse {
            throw IllegalStateException("LTX /api/crypto/session 返回非 JSON")
        }
        val sid = dict.optString("sid").trim()
        val serverPublicRaw = base64UrlDecode(dict.optString("publicKey"))
        val salt = base64UrlDecode(dict.optString("salt"))
            ?: throw IllegalStateException("LTX /api/crypto/session 缺少 sid / publicKey / salt")
        if (sid.isEmpty() || serverPublicRaw == null || serverPublicRaw.size != 65 || serverPublicRaw[0] != 0x04.toByte()) {
            throw IllegalStateException("LTX /api/crypto/session 缺少 sid / publicKey / salt")
        }
        val params = ecPublic.params
        val peerPoint = ECPoint(
            BigInteger(1, serverPublicRaw.copyOfRange(1, 33)),
            BigInteger(1, serverPublicRaw.copyOfRange(33, 65)),
        )
        val peerKey = try {
            KeyFactory.getInstance("EC").generatePublic(ECPublicKeySpec(peerPoint, params))
        } catch (e: Exception) {
            throw IllegalStateException("LTX 服务器公钥无效：${e.message}")
        }
        val shared = try {
            KeyAgreement.getInstance("ECDH").run {
                init(keyPair.private as PrivateKey)
                doPhase(peerKey, true)
                generateSecret()
            }
        } catch (e: Exception) {
            throw IllegalStateException("LTX ECDH 失败：${e.message}")
        }
        val key = hkdfSha256(shared, salt, "ltx-api-response-v1:$sid".toByteArray(Charsets.UTF_8), 32)
        val rawExpires = dict.optDouble("expiresAt", 0.0)
        val now = System.currentTimeMillis() / 1000.0
        val expiresAt = when {
            rawExpires > 10_000_000_000.0 -> rawExpires / 1000.0
            rawExpires > 0.0 -> rawExpires
            else -> now + 1800.0
        }
        val context = CryptoContext(sid, key, expiresAt)
        cryptoContext = context
        return context
    }

    private fun decryptEnvelope(data: ByteArray, context: CryptoContext, method: String, pathWithQuery: String, status: Int): ByteArray {
        val envelope = runCatching { JSONObject(String(data, Charsets.UTF_8)) }.getOrElse {
            throw IllegalStateException("LTX 加密响应不是 JSON 对象")
        }
        val sid = envelope.optString("sid")
        val rid = envelope.optString("rid")
        val encoding = envelope.optString("encoding")
        val iv = base64UrlDecode(envelope.optString("iv")) ?: throw IllegalStateException("LTX 加密响应缺少 iv")
        val combined = base64UrlDecode(envelope.optString("body")) ?: throw IllegalStateException("LTX 加密响应缺少 body")
        if (combined.size <= 16) throw IllegalStateException("LTX 加密响应 body 长度不足")
        val aadString = JSONArray()
            .put(CRYPTO_INFO_PREFIX)
            .put(sid)
            .put(rid)
            .put(method.uppercase(Locale.ROOT))
            .put(pathWithQuery)
            .put(status)
            .put(encoding)
            .toString()
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(
            Cipher.DECRYPT_MODE,
            SecretKeySpec(context.key, "AES"),
            GCMParameterSpec(128, iv),
        )
        cipher.updateAAD(aadString.toByteArray(Charsets.UTF_8))
        val plain = try {
            cipher.doFinal(combined)
        } catch (e: Exception) {
            throw IllegalStateException("LTX AES-GCM 解密失败：${e.message}")
        }
        if (encoding == "gzip") {
            if (plain.size < 18 || plain[0] != 0x1f.toByte() || plain[1] != 0x8b.toByte()) {
                throw IllegalStateException("LTX 响应声明 gzip 但数据头无效")
            }
            return GZIPInputStream(ByteArrayInputStream(plain)).use { input ->
                val out = ByteArrayOutputStream()
                val buffer = ByteArray(8192)
                while (true) {
                    val read = input.read(buffer)
                    if (read < 0) break
                    out.write(buffer, 0, read)
                }
                out.toByteArray()
            }
        }
        return plain
    }

    private fun rawRequest(
        method: String,
        pathWithQuery: String,
        headers: Map<String, String>,
        body: ByteArray?,
        connectTimeoutMs: Int,
        readTimeoutMs: Int,
    ): RawResponse {
        var currentPath = pathWithQuery
        var currentMethod = method
        var currentBody = body
        var redirects = 0
        var gateAttempted = false
        while (true) {
            val url = URL(BASE_URL + currentPath)
            val connection = (url.openConnection() as HttpURLConnection).apply {
                requestMethod = currentMethod
                connectTimeout = connectTimeoutMs
                readTimeout = readTimeoutMs
                instanceFollowRedirects = false
                useCaches = false
                setRequestProperty("User-Agent", effectiveUserAgent())
                setRequestProperty("Origin", ORIGIN)
                setRequestProperty("Referer", "$ORIGIN/")
                setRequestProperty("Accept-Language", "zh-CN,zh;q=0.9,en;q=0.8")
                val cookie = mergeCookieHeaders(GateRuntimeBridge.cookieHeaderFor("$ORIGIN/"), jar.headerFor(url.path.ifEmpty { "/" }))
                if (cookie.isNotEmpty()) setRequestProperty("Cookie", cookie)
                for ((k, v) in headers) setRequestProperty(k, v)
                if (currentBody != null) {
                    doOutput = true
                    setFixedLengthStreamingMode(currentBody.size)
                    outputStream.use { it.write(currentBody) }
                }
            }
            val status: Int
            val raw: ByteArray
            try {
                status = connection.responseCode
                val stream = if (status in 200..399) connection.inputStream else connection.errorStream
                raw = stream?.use { input ->
                    val out = ByteArrayOutputStream()
                    val buffer = ByteArray(16 * 1024)
                    var total = 0
                    while (true) {
                        val read = input.read(buffer)
                        if (read < 0) break
                        total += read
                        if (total > MAX_RESPONSE_BYTES) throw IllegalStateException("LTX 响应超过大小上限")
                        out.write(buffer, 0, read)
                    }
                    out.toByteArray()
                } ?: ByteArray(0)
            } finally {
                // Cookie 吸收依赖 headerFields，必须在 disconnect 前读取；由下方统一处理。
            }
            val headerFields = connection.headerFields ?: emptyMap()
            val setCookies = ArrayList<String>()
            var contentType = ""
            var location: String? = null
            for ((headerName, values) in headerFields) {
                if (headerName == null) continue
                when (headerName.lowercase(Locale.ROOT)) {
                    "content-type" -> contentType = values?.firstOrNull().orEmpty()
                    "set-cookie" -> values?.forEach { value ->
                        // 某些平台把多条 Set-Cookie 用逗号拼接；按 "name=value" 起点拆分，避免破坏 Expires 里的逗号。
                        value.split(Regex(",(?=\\s*[A-Za-z0-9_\\-]+=)")).forEach { setCookies.add(it) }
                    }
                    "location" -> location = values?.firstOrNull()
                }
            }
            connection.disconnect()
            setCookies.forEach { jar.absorbSetCookie(it, url.path.ifEmpty { "/" }) }
            if (setCookies.isNotEmpty()) GateRuntimeBridge.absorbSetCookies("$BASE_URL/", setCookies)
            if (status in setOf(301, 302, 303, 307, 308) && location != null && redirects < 4) {
                val resolved = runCatching { url.toURI().resolve(location).toURL() }.getOrNull()
                if (resolved != null && resolved.host.equals(url.host, ignoreCase = true)) {
                    currentPath = resolved.path + if (resolved.query != null) "?${resolved.query}" else ""
                    if (status == 303 || ((status == 301 || status == 302) && currentMethod == "POST")) {
                        currentMethod = "GET"
                        currentBody = null
                    }
                    redirects += 1
                    continue
                }
            }
            if (needsBrowserGate(status, raw, contentType)) {
                if (gateAttempted) {
                    val text = String(raw, Charsets.UTF_8)
                    val kind = if (GateTransportPolicy.challengePage(status, text, contentType)) {
                        GateErrorKind.CHALLENGE
                    } else {
                        GateErrorKind.CONFIRM_REQUIRED
                    }
                    throw GateException(kind, GateTransportPolicy.failureMessage(kind, null, ORIGIN + "/"), ORIGIN + "/")
                }
                gateAttempted = true
                runBrowserGate()
                continue
            }
            return RawResponse(status, raw, contentType, setCookies)
        }
    }

    private fun effectiveUserAgent(): String {
        if (userAgent != DEFAULT_USER_AGENT) return userAgent
        return GateRuntimeBridge.realUserAgent?.takeIf { it.isNotBlank() && it.contains("Chrome/") } ?: userAgent
    }

    private fun needsBrowserGate(status: Int, data: ByteArray, contentType: String): Boolean {
        val text = runCatching { String(data, Charsets.UTF_8) }.getOrDefault("")
        val ct = contentType.lowercase(Locale.ROOT)
        if (GateTransportPolicy.challengePage(status, text, contentType)) return true
        val htmlLike = ct.contains("html") || text.trimStart().startsWith("<")
        return when (status) {
            403 -> htmlLike || runCatching { JSONObject(text) }.isFailure
            429 -> htmlLike
            503 -> htmlLike && text.contains("cloudflare", ignoreCase = true)
            else -> false
        }
    }

    private fun runBrowserGate() {
        if (!GateRuntimeBridge.hasAnyBrowser()) {
            throw GateException(
                GateErrorKind.UNAVAILABLE,
                GateTransportPolicy.failureMessage(GateErrorKind.UNAVAILABLE, null, ORIGIN + "/"),
                ORIGIN + "/",
            )
        }
        val outcome = GateRuntimeBridge.ensureGateBlocking(ORIGIN + "/", 55_000L)
        if (outcome == null) {
            throw GateException(
                GateErrorKind.UNAVAILABLE,
                GateTransportPolicy.failureMessage(GateErrorKind.UNAVAILABLE, null, ORIGIN + "/"),
                ORIGIN + "/",
            )
        }
        if (!outcome.ok) {
            val kind = if (outcome.kind == GateErrorKind.OK) GateErrorKind.CONFIRM_REQUIRED else outcome.kind
            val message = outcome.message.ifBlank { GateTransportPolicy.failureMessage(kind, null, ORIGIN + "/") }
            throw GateException(kind, message, ORIGIN + "/")
        }
        val header = mergeCookieHeaders(GateRuntimeBridge.cookieHeaderFor("$ORIGIN/"), outcome.cookieHeader)
        if (header.isNotBlank()) jar.absorbHeader(header)
    }

    // ---------------------------------------------------------------------------------------------
    // Cookie Jar
    // ---------------------------------------------------------------------------------------------

    private class CookieJar(initialHeader: String) {
        private data class Entry(val value: String, val path: String)
        private val entries = sortedMapOf<String, Entry>()

        init {
            for (part in initialHeader.split(';')) {
                val index = part.indexOf('=')
                if (index <= 0) continue
                val name = part.substring(0, index).trim()
                val value = part.substring(index + 1).trim()
                // 不预设 ltx_crypto：必须让 /api/crypto/session 自己下发 Path=/api，避免重复路径导致 428。
                if (name.isEmpty() || name == "ltx_crypto") continue
                entries[name] = Entry(value, "/")
            }
        }

        val cookieNames: List<String> get() = entries.keys.toList()

        fun absorbSetCookie(raw: String, requestPath: String) {
            val segments = raw.split(';').map { it.trim() }
            val first = segments.firstOrNull() ?: return
            val eq = first.indexOf('=')
            if (eq <= 0) return
            val name = first.substring(0, eq).trim()
            val value = first.substring(eq + 1).trim()
            if (name.isEmpty() || name.any { it.isWhitespace() }) return
            var path = defaultPath(requestPath)
            for (segment in segments.drop(1)) {
                if (segment.startsWith("Path=", ignoreCase = true)) {
                    path = segment.substring(5).trim().ifEmpty { "/" }
                }
            }
            entries[name] = Entry(value, path.ifEmpty { "/" })
        }

        fun absorbHeader(header: String) {
            for (part in header.split(';')) {
                val index = part.indexOf('=')
                if (index <= 0) continue
                val name = part.substring(0, index).trim()
                val value = part.substring(index + 1).trim()
                if (name.isEmpty() || name == "ltx_crypto") continue
                entries[name] = Entry(value, "/")
            }
        }

        fun headerFor(targetPath: String): String {
            val target = targetPath.ifEmpty { "/" }
            return entries.entries.joinToString("; ") { (name, entry) ->
                val entryPath = entry.path
                val matches = entryPath == "/" || target == entryPath || target.startsWith("$entryPath/") ||
                    (entryPath == "/" && target.startsWith("/"))
                if (matches) "$name=${entry.value}" else ""
            }.split("; ").filter { it.isNotEmpty() }.joinToString("; ")
        }

        private fun defaultPath(requestPath: String): String {
            val full = requestPath.ifEmpty { "/" }
            if (full == "/") return "/"
            val slash = full.lastIndexOf('/')
            if (slash <= 0) return "/"
            return full.substring(0, slash)
        }
    }

    companion object {
        const val BASE_URL = "https://ltxlib.dpdns.org"
        const val ORIGIN = "https://ltxlib.dpdns.org"
        const val CRYPTO_INFO_PREFIX = "ltx-api-response-v1"
        const val DEFAULT_USER_AGENT =
            "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) " +
                "Chrome/131.0.0.0 Mobile Safari/537.36"
        private const val MAX_RESPONSE_BYTES = 24 * 1024 * 1024

        fun mergeCookieHeaders(base: String, override: String): String {
            val merged = LinkedHashMap<String, String>()
            fun putAll(raw: String) {
                raw.split(';').forEach { part ->
                    val index = part.indexOf('=')
                    if (index <= 0) return@forEach
                    val name = part.substring(0, index).trim()
                    val value = part.substring(index + 1).trim()
                    if (name.isNotEmpty()) merged[name] = value
                }
            }
            putAll(base)
            putAll(override)
            return merged.entries.joinToString("; ") { "${it.key}=${it.value}" }
        }

        fun base64UrlEncode(data: ByteArray): String =
            Base64.encodeToString(data, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING)

        fun base64UrlDecode(text: String): ByteArray? {
            val clean = text.trim()
            if (clean.isEmpty()) return null
            val padded = clean.replace('-', '+').replace('_', '/').let {
                it + "=".repeat((4 - it.length % 4) % 4)
            }
            return runCatching { Base64.decode(padded, Base64.NO_WRAP) }.getOrNull()
        }

        fun randomBytes(count: Int): ByteArray {
            val out = ByteArray(count)
            java.security.SecureRandom().nextBytes(out)
            return out
        }

        private fun fixed32(value: BigInteger): ByteArray {
            val raw = value.toByteArray()
            val out = ByteArray(32)
            if (raw.size == 32) return raw
            if (raw.size == 33 && raw[0] == 0.toByte()) return raw.copyOfRange(1, 33)
            val copy = minOf(raw.size, 32)
            System.arraycopy(raw, raw.size - copy, out, 32 - copy, copy)
            return out
        }

        private fun hmacSha256(key: ByteArray, data: ByteArray): ByteArray {
            val mac = Mac.getInstance("HmacSHA256")
            mac.init(SecretKeySpec(key, "HmacSHA256"))
            return mac.doFinal(data)
        }

        internal fun hkdfSha256(ikm: ByteArray, salt: ByteArray, info: ByteArray, length: Int): ByteArray {
            val actualSalt = if (salt.isEmpty()) ByteArray(32) else salt
            val prk = hmacSha256(actualSalt, ikm)
            val result = ByteArrayOutputStream()
            var previous = ByteArray(0)
            var counter = 1
            while (result.size() < length) {
                val mac = Mac.getInstance("HmacSHA256")
                mac.init(SecretKeySpec(prk, "HmacSHA256"))
                mac.update(previous)
                mac.update(info)
                mac.update(counter.toByte())
                previous = mac.doFinal()
                result.write(previous)
                counter += 1
            }
            return result.toByteArray().copyOf(length)
        }

        private fun longOf(obj: JSONObject, key: String): Long = when (val value = obj.opt(key)) {
            is Number -> value.toLong()
            is String -> value.toLongOrNull() ?: 0L
            else -> 0L
        }
    }
}