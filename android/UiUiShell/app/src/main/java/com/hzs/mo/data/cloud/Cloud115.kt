package com.hzs.mo.data.cloud

import android.content.Context
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.math.BigInteger
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import java.security.SecureRandom
import java.util.Base64
import java.util.Locale

/** 115 登录凭证存储（Cookie 必须包含 UID/CID/SEID，按 Swift Peach115AccountStore 单账号简化）。 */
object Cloud115Store {
    private const val PREFS = "mom_cloud_115"
    private const val KEY_COOKIE = "cookie"
    private const val KEY_NICK = "nickname"

    fun cookie(context: Context): String =
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(KEY_COOKIE, "").orEmpty()

    fun nickname(context: Context): String =
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(KEY_NICK, "").orEmpty()

    fun save(context: Context, cookie: String, nickname: String) {
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putString(KEY_COOKIE, cookie)
            .putString(KEY_NICK, nickname)
            .apply()
    }

    fun clear(context: Context) {
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().clear().apply()
    }
}

/** 115 m115 加密容器（对齐 Swift Peach115Signer：RSA-1024 公钥 + XOR 派生 + 客户端密钥异或）。 */
object Cloud115Signer {
    private const val RSA_SIZE = 128
    private val xorKeySeed = byteArrayOf(
        0xf0.toByte(), 0xe5.toByte(), 0x69, 0xae.toByte(), 0xbf.toByte(), 0xdc.toByte(), 0xbf.toByte(), 0x8a.toByte(),
        0x1a, 0x45, 0xe8.toByte(), 0xbe.toByte(), 0x7d, 0xa6.toByte(), 0x73, 0xb8.toByte(),
        0xde.toByte(), 0x8f.toByte(), 0xe7.toByte(), 0xc4.toByte(), 0x45, 0xda.toByte(), 0x86.toByte(), 0xc4.toByte(),
        0x9b.toByte(), 0x64, 0x8b.toByte(), 0x14, 0x6a, 0xb4.toByte(), 0xf1.toByte(), 0xaa.toByte(),
        0x38, 0x01, 0x35, 0x9e.toByte(), 0x26, 0x69, 0x2c, 0x86.toByte(),
        0x00, 0x6b, 0x4f, 0xa5.toByte(), 0x36, 0x34, 0x62, 0xa6.toByte(),
        0x2a, 0x96.toByte(), 0x68, 0x18, 0xf2.toByte(), 0x4a, 0xfd.toByte(), 0xbd.toByte(),
        0x6b, 0x97.toByte(), 0x8f.toByte(), 0x4d, 0x8f.toByte(), 0x89.toByte(), 0x13, 0xb7.toByte(),
        0x6c, 0x8e.toByte(), 0x93.toByte(), 0xed.toByte(), 0x0e, 0x0d, 0x48, 0x3e,
        0xd7.toByte(), 0x2f, 0x88.toByte(), 0xd8.toByte(), 0xfe.toByte(), 0xfe.toByte(), 0x7e, 0x86.toByte(),
        0x50, 0x95.toByte(), 0x4f, 0xd1.toByte(), 0xeb.toByte(), 0x83.toByte(), 0x26, 0x34,
        0xdb.toByte(), 0x66, 0x7b, 0x9c.toByte(), 0x7e, 0x9d.toByte(), 0x7a, 0x81.toByte(),
        0x32, 0xea.toByte(), 0xb6.toByte(), 0x33, 0xde.toByte(), 0x3a, 0xa9.toByte(), 0x59,
        0x34, 0x66, 0x3b, 0xaa.toByte(), 0xba.toByte(), 0x81.toByte(), 0x60, 0x48,
        0xb9.toByte(), 0xd5.toByte(), 0x81.toByte(), 0x9c.toByte(), 0xf8.toByte(), 0x6c, 0x84.toByte(), 0x77,
        0xff.toByte(), 0x54, 0x78, 0x26, 0x5f, 0xbe.toByte(), 0xe8.toByte(), 0x1e,
        0x36, 0x9f.toByte(), 0x34, 0x80.toByte(), 0x5c, 0x45, 0x2c, 0x9b.toByte(),
        0x76, 0xd5.toByte(), 0x1b, 0x8f.toByte(), 0xcc.toByte(), 0xc3.toByte(), 0xb8.toByte(), 0xf5.toByte(),
    )
    private val xorClientKey = byteArrayOf(0x78, 0x06, 0xad.toByte(), 0x4c, 0x33, 0x86.toByte(), 0x5d, 0x18, 0x4c, 0x01, 0x3f, 0x46)
    private val modulus = BigInteger(
        "8686980c0f5a24c4b9d43020cd2c22703ff3f450756529058b1cf88f09b86021" +
            "36477198a6e2683149659bd122c33592fdb5ad47944ad1ea4d36c6b172aad633" +
            "8c3bb6ac6227502d010993ac967d1aef00f0c8e038de2e4d3bc2ec368af2e9f1" +
            "0a6f1eda4f7262f136420c07c331b871bf139f74f3010e3c4fe57df3afb71683", 16
    )
    private val exponent = BigInteger("10001", 16)

    data class Signed(val encoded: String, val sessionKey: ByteArray)

    fun normalizedCookie(input: String): String {
        var text = input.trim()
        if (text.startsWith("Cookie:", ignoreCase = true)) text = text.substring(7).trim()
        require(!text.contains('\n') && !text.contains('\r') && !text.contains('\u0000')) { "Cookie 不能包含换行，请粘贴单行 Cookie" }
        val values = LinkedHashMap<String, String>()
        for (part in text.split(';')) {
            val index = part.indexOf('=')
            if (index <= 0) continue
            val name = part.substring(0, index).trim()
            val value = part.substring(index + 1).trim()
            if (name in listOf("UID", "CID", "SEID", "KID") && value.isNotEmpty()) values[name] = value
        }
        if (values["UID"] == null || values["CID"] == null || values["SEID"] == null) {
            throw IllegalArgumentException("Cookie 必须同时包含有效的 UID、CID 和 SEID")
        }
        return listOf("UID", "CID", "SEID", "KID").mapNotNull { name -> values[name]?.let { "$name=$it" } }.joinToString("; ")
    }

    private fun xorDeriveKey(seed: ByteArray, size: Int): ByteArray {
        val key = ByteArray(size)
        for (i in 0 until size) {
            var value = (seed[i].toInt() + xorKeySeed[size * i].toInt()) and 0xff
            value = value xor xorKeySeed[size * (size - i - 1)].toInt()
            key[i] = value.toByte()
        }
        return key
    }

    private fun xorTransform(data: ByteArray, from: Int, key: ByteArray) {
        if (key.isEmpty() || from >= data.size) return
        val count = data.size - from
        val mod = count % 4
        for (i in 0 until mod) data[from + i] = (data[from + i].toInt() xor key[i % key.size].toInt()).toByte()
        if (mod < count) {
            for (i in mod until count) data[from + i] = (data[from + i].toInt() xor key[(i - mod) % key.size].toInt()).toByte()
        }
    }

    private fun rsaEncrypt(input: ByteArray): ByteArray {
        val out = ByteArrayOutputStream()
        val random = SecureRandom()
        var offset = 0
        while (offset < input.size) {
            val blockLength = minOf(117, input.size - offset)
            val block = ByteArray(RSA_SIZE)
            block[0] = 0
            block[1] = 2
            val paddingLength = RSA_SIZE - blockLength - 3
            for (i in 0 until paddingLength) {
                var b = 0
                while (b == 0) b = random.nextInt(256)
                block[2 + i] = b.toByte()
            }
            block[2 + paddingLength] = 0
            System.arraycopy(input, offset, block, paddingLength + 3, blockLength)
            val transformed = BigInteger(1, block).modPow(exponent, modulus)
            val raw = transformed.toByteArray()
            val fixed = ByteArray(RSA_SIZE)
            val copy = minOf(raw.size, RSA_SIZE)
            System.arraycopy(raw, raw.size - copy, fixed, RSA_SIZE - copy, copy)
            out.write(fixed)
            offset += blockLength
        }
        return out.toByteArray()
    }

    private fun rsaDecrypt(input: ByteArray): ByteArray? {
        if (input.isEmpty() || input.size % RSA_SIZE != 0) return null
        val out = ByteArrayOutputStream()
        var offset = 0
        while (offset < input.size) {
            val block = input.copyOfRange(offset, offset + RSA_SIZE)
            val transformed = BigInteger(1, block).modPow(exponent, modulus)
            val raw = transformed.toByteArray()
            val fixed = ByteArray(RSA_SIZE)
            val copy = minOf(raw.size, RSA_SIZE)
            System.arraycopy(raw, raw.size - copy, fixed, RSA_SIZE - copy, copy)
            var separator = -1
            for (i in 1 until RSA_SIZE) {
                if (fixed[i].toInt() == 0) {
                    separator = i
                    break
                }
            }
            if (separator < 0) return null
            out.write(fixed, separator + 1, RSA_SIZE - separator - 1)
            offset += RSA_SIZE
        }
        return out.toByteArray()
    }

    fun encodePayload(payload: ByteArray): Signed? {
        if (payload.isEmpty()) return null
        val key = ByteArray(16).also { SecureRandom().nextBytes(it) }
        val buffer = ByteArray(16 + payload.size)
        System.arraycopy(key, 0, buffer, 0, 16)
        System.arraycopy(payload, 0, buffer, 16, payload.size)
        val body = payload.copyOf()
        xorTransform(body, 0, xorDeriveKey(key.copyOfRange(0, 4), 4))
        body.reverse()
        xorTransform(body, 0, xorClientKey)
        val merged = ByteArray(16 + body.size)
        System.arraycopy(key, 0, merged, 0, 16)
        System.arraycopy(body, 0, merged, 16, body.size)
        val encrypted = runCatching { rsaEncrypt(merged) }.getOrNull() ?: return null
        return Signed(Base64.getEncoder().encodeToString(encrypted), key)
    }

    fun decodePayload(encoded: String, sessionKey: ByteArray): ByteArray? {
        if (sessionKey.size != 16) return null
        val encrypted = runCatching { Base64.getDecoder().decode(encoded) }.getOrNull() ?: return null
        val decrypted = rsaDecrypt(encrypted) ?: return null
        if (decrypted.size < 16) return null
        val body = decrypted.copyOfRange(16, decrypted.size)
        xorTransform(body, 0, xorDeriveKey(decrypted.copyOfRange(0, 12), 12))
        body.reverse()
        xorTransform(body, 0, xorDeriveKey(sessionKey, 4))
        return body
    }

    /** 合并登录 Cookie、Set-Cookie 与 downurl 响应里的 auth_cookie（CDN 鉴权权威来源）。 */
    fun playbackCookie(baseCookie: String, setCookies: List<String>, authCookies: Map<String, String>): String {
        val values = LinkedHashMap<String, String>()
        for (part in baseCookie.split(';')) {
            val index = part.indexOf('=')
            if (index <= 0) continue
            val name = part.substring(0, index).trim()
            val value = part.substring(index + 1).trim()
            if (name.isNotEmpty() && value.isNotEmpty() && !values.containsKey(name)) values[name] = value
        }
        val ignored = setOf("expires", "max-age", "path", "domain", "secure", "httponly", "samesite", "priority", "version", "comment")
        for (header in setCookies) {
            for (component in header.split(",")) {
                val first = component.substringBefore(';')
                val index = first.indexOf('=')
                if (index <= 0) continue
                val name = first.substring(0, index).trim()
                val value = first.substring(index + 1).trim()
                if (name.isNotEmpty() && name.lowercase(Locale.ROOT) !in ignored && value.isNotEmpty()) values[name] = value
            }
        }
        for ((name, value) in authCookies) if (name.isNotEmpty() && value.isNotEmpty()) values[name] = value
        return values.entries.joinToString("; ") { "${it.key}=${it.value}" }
    }
}

data class Cloud115Task(
    val infoHash: String,
    val name: String,
    val status: kotlin.Int,
    val hasStatus: Boolean,
    val percent: Double,
    val failureReason: String,
    val fileId: String,
    val pickCode: String,
    val directoryId: String,
    val size: Long,
)

data class Cloud115Source(val url: String, val label: String, val headers: Map<String, String>)

/** 115 云下载最小完整链路：Cookie 校验、任务查询/提交、任务定位、downurl 签名取链与回环播放头注入。 */
object Cloud115Client {
    private const val WEB_UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    private const val BROWSER_UA = "Mozilla/5.0 115Browser/36.0.1"
    private val sourceCache = HashMap<String, List<Cloud115Source>>()

    data class Validation(val cookie: String, val nickname: String)
    private data class HttpResult(val status: Int, val body: String, val finalUrl: String, val setCookies: List<String>)

    private fun cookieValue(cookie: String, name: String): String {
        for (part in cookie.split(';')) {
            val index = part.indexOf('=')
            if (index > 0 && part.substring(0, index).trim().equals(name, ignoreCase = true)) {
                return part.substring(index + 1).trim()
            }
        }
        return ""
    }

    private fun http(
        url: String,
        method: String = "GET",
        cookie: String = "",
        headers: Map<String, String> = emptyMap(),
        body: ByteArray? = null,
    ): HttpResult {
        val connection = (URL(url).openConnection() as HttpURLConnection).apply {
            requestMethod = method
            instanceFollowRedirects = true
            connectTimeout = 10000
            readTimeout = 20000
            useCaches = false
            setRequestProperty("User-Agent", WEB_UA)
            setRequestProperty("Accept", "Application/json, text/plain, */*")
            setRequestProperty("Referer", "https://115.com/")
            if (cookie.isNotEmpty()) setRequestProperty("Cookie", cookie)
            for ((k, v) in headers) setRequestProperty(k, v)
        }
        try {
            if (body != null) {
                connection.doOutput = true
                connection.outputStream.use { it.write(body) }
            }
            val status = connection.responseCode
            val text = (if (status in 200..299) connection.inputStream else connection.errorStream)
                ?.use { it.readBytes() }?.toString(Charsets.UTF_8).orEmpty()
            val setCookies = connection.headerFields.entries
                .filter { it.key.equals("Set-Cookie", ignoreCase = true) }
                .flatMap { it.value }.filterNotNull()
            return HttpResult(status, text, connection.url.toString(), setCookies)
        } finally {
            connection.disconnect()
        }
    }

    private fun form(fields: List<Pair<String, String>>): ByteArray =
        fields.joinToString("&") { (k, v) -> URLEncoder.encode(k, "UTF-8") + "=" + URLEncoder.encode(v, "UTF-8") }.toByteArray()

    suspend fun validateCookie(raw: String): Validation = withContext(Dispatchers.IO) {
        val cookie = Cloud115Signer.normalizedCookie(raw)
        val ts = System.currentTimeMillis()
        val result = http(
            "https://my.115.com/?ct=guide&ac=status&_=$ts",
            cookie = cookie,
            headers = mapOf("X-Requested-With" to "XMLHttpRequest"),
        )
        if (result.status == 405 || result.status == 429) throw IllegalStateException("115 状态校验触发频率限制，请稍后重试")
        val json = runCatching { JSONObject(result.body) }.getOrNull()
            ?: throw IllegalStateException(if (!result.finalUrl.contains("my.115.com") || result.body.contains("115生活") || result.body.contains("window.location.href")) "登录超时，请重新登录。" else "115 Cookie 状态响应不完整，请稍后重试")
        val errno = json.optInt("errno", json.optInt("errNo", 0))
        val serverMessage = json.optString("error").ifBlank { json.optString("message") }
        if (errno == 990001) throw IllegalStateException(serverMessage.ifBlank { "登录超时，请重新登录。" })
        val state = if (json.has("state") && !json.isNull("state")) optBool(json.opt("state"), false) else throw IllegalStateException("115 Cookie 状态响应不完整，请稍后重试")
        if (!state) throw IllegalStateException(serverMessage.ifBlank { "115 登录超时或 Cookie 已失效，请重新登录" })
        val data = json.optJSONObject("data") ?: JSONObject()
        val user = data.optJSONObject("user") ?: JSONObject()
        val nickname = listOf(data.optString("nickname"), data.optString("user_name"), data.optString("username"), user.optString("nickname"), user.optString("user_name")).firstOrNull { it.isNotBlank() } ?: "115 账号"
        Validation(cookie, nickname)
    }

    private fun parseTask(json: JSONObject): Cloud115Task {
        val hash = json.optString("info_hash").ifBlank { json.optString("infohash") }.ifBlank { json.optString("hash") }.lowercase(Locale.ROOT)
        val fileId = json.optString("file_id").ifBlank { json.optString("fileId") }
        val pick = json.optString("pick_code").ifBlank { json.optString("pickcode") }.ifBlank { json.optString("pc") }
        val dir = json.optString("wp_path_id").ifBlank { json.optString("dir_id") }
        val percentRaw = json.opt("percentDone") ?: json.opt("percent") ?: json.opt("progress")
        val percent = when (percentRaw) {
            is Number -> percentRaw.toDouble()
            is String -> percentRaw.toDoubleOrNull() ?: 0.0
            else -> 0.0
        }
        val sizeRaw = json.opt("size")
        val size = when (sizeRaw) {
            is Number -> sizeRaw.toLong()
            is String -> sizeRaw.toLongOrNull() ?: 0L
            else -> 0L
        }
        return Cloud115Task(
            infoHash = hash,
            name = json.optString("name").ifBlank { json.optString("file_name") }.ifBlank { json.optString("n") }.ifBlank { "未命名任务" },
            status = json.optInt("status", 0),
            hasStatus = json.has("status") && !json.isNull("status"),
            percent = percent.coerceIn(0.0, 100.0),
            failureReason = json.optString("fail_reason").ifBlank { json.optString("error_msg") }.ifBlank { json.optString("message") }.ifBlank { json.optString("msg") },
            fileId = fileId,
            pickCode = pick,
            directoryId = dir,
            size = size,
        )
    }

    private data class OfflinePage(val tasks: List<Cloud115Task>, val pageCount: Int)

    private fun fetchOfflineTasks(cookie: String, page: Int, pageSize: Int): OfflinePage? {
        val sizeQuery = if (pageSize > 0) "&page_size=$pageSize" else ""
        val legacy = runCatching {
            http(
                "https://lixian.115.com/lixian/?ct=lixian&ac=task_lists&page=$page$sizeQuery",
                cookie = cookie,
                headers = mapOf("User-Agent" to "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 Mobile/15E148 Momo/5.1", "Referer" to "https://115.com/?tab=offline"),
            )
        }.getOrNull()
        if (legacy != null && legacy.status == 200) {
            val json = runCatching { JSONObject(legacy.body) }.getOrNull()
            if (json != null && optBool(if (json.has("state")) json.opt("state") else true, true)) return parseOfflinePage(json, page)
        }
        val space = runCatching {
            http(
                "https://115.com/?ct=offline&ac=space&_=${System.currentTimeMillis() / 1000}",
                cookie = cookie,
                headers = mapOf("Referer" to "https://115.com/?tab=offline"),
            )
        }.getOrNull() ?: return null
        val spaceJson = runCatching { JSONObject(space.body) }.getOrNull() ?: return null
        val payload = spaceJson.optJSONObject("data") ?: spaceJson
        val sign = payload.optString("sign").ifBlank { spaceJson.optString("sign") }
        val time = payload.optString("time").ifBlank { spaceJson.optString("time") }
        val uid = cookieValue(cookie, "UID")
        if (sign.isEmpty() || time.isEmpty() || uid.isEmpty()) return null
        val body = "page=$page&uid=$uid&sign=${URLEncoder.encode(sign, "UTF-8")}&time=$time" + (if (pageSize > 0) "&page_size=$pageSize" else "")
        val list = runCatching {
            http(
                "https://115.com/web/lixian/?ct=lixian&ac=task_lists",
                method = "POST",
                cookie = cookie,
                headers = mapOf("Content-Type" to "application/x-www-form-urlencoded; charset=UTF-8", "Referer" to "https://115.com/?tab=offline"),
                body = body.toByteArray(),
            )
        }.getOrNull() ?: return null
        val json = runCatching { JSONObject(list.body) }.getOrNull() ?: return null
        if (!optBool(if (json.has("state")) json.opt("state") else true, true)) return null
        return parseOfflinePage(json, page)
    }

    private fun parseOfflinePage(json: JSONObject, requestedPage: Int): OfflinePage {
        val payload = json.optJSONObject("data") ?: json
        val rows = payload.optJSONArray("tasks") ?: payload.optJSONArray("list") ?: JSONArray()
        val tasks = ArrayList<Cloud115Task>()
        for (i in 0 until rows.length()) {
            val row = rows.optJSONObject(i) ?: continue
            tasks.add(parseTask(row))
        }
        return OfflinePage(tasks, payload.optInt("page_count", payload.optInt("pageCount", 1)).coerceAtLeast(1))
    }

    private fun findTask(cookie: String, infoHash: String, maxPages: Int, pageSize: Int): Cloud115Task? {
        val target = infoHash.lowercase(Locale.ROOT)
        val first = fetchOfflineTasks(cookie, 1, pageSize) ?: return null
        first.tasks.firstOrNull { it.infoHash == target }?.let { return it }
        val last = minOf(maxOf(1, maxPages), maxOf(1, first.pageCount))
        for (page in 2..last) {
            val next = fetchOfflineTasks(cookie, page, pageSize) ?: break
            next.tasks.firstOrNull { it.infoHash == target }?.let { return it }
        }
        return null
    }

    private class DuplicateTask(message: String) : Exception(message)

    private fun submitOffline(cookie: String, link: String, infoHash: String, displayName: String, directoryId: String): Cloud115Task {
        val fields = ArrayList<Pair<String, String>>()
        fields.add("ac" to "add_task_urls")
        fields.add("url[0]" to link)
        if (directoryId.isNotBlank()) fields.add("wp_path_id" to directoryId)
        val webResponse = runCatching {
            http(
                "https://clouddownload.115.com/web/",
                method = "POST",
                cookie = cookie,
                headers = mapOf("User-Agent" to "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 Mobile/15E148 Momo/5.1", "Referer" to "https://115.com/?tab=offline", "Content-Type" to "application/x-www-form-urlencoded; charset=UTF-8", "Accept" to "Application/json, text/plain, */*"),
                body = form(fields),
            )
        }.getOrNull()
        val webJson = webResponse?.let { runCatching { JSONObject(it.body) }.getOrNull() }
        if (webJson != null) return finishSubmission(webJson, link, infoHash, displayName, directoryId, webResponse.status)
        // Web 端点不可用（404/405/410/5xx 或非 JSON）时才走 lixianssp m115 旧链，避免重复提交。
        val legacyResponse = runCatching { submitOfflineLegacy(cookie, link, directoryId) }.getOrElse { error ->
            if (webResponse != null) throw IllegalStateException("115 云下载提交失败（HTTP ${webResponse.status}）：${error.message ?: "旧链同样不可用"}")
            throw error
        }
        val legacyJson = runCatching { JSONObject(legacyResponse.body) }.getOrNull()
            ?: throw IllegalStateException("115 云下载响应无法解析（HTTP ${legacyResponse.status}）")
        return finishSubmission(legacyJson, link, infoHash, displayName, directoryId, legacyResponse.status)
    }

    private fun submitOfflineLegacy(cookie: String, link: String, directoryId: String): HttpResult {
        val uid = cookieValue(cookie, "UID")
        if (uid.isBlank()) throw IllegalStateException("115 Cookie 缺少 UID，请重新登录后再提交云下载")
        val payload = JSONObject().put("app_ver", "36.0.1").put("uid", uid).put("ac", "add_task_urls").put("url[0]", link)
        if (directoryId.isNotBlank()) payload.put("wp_path_id", directoryId)
        val signed = Cloud115Signer.encodePayload(payload.toString().toByteArray(Charsets.UTF_8))
            ?: throw IllegalStateException("115 云下载请求编码失败，未提交")
        val body = "data=" + URLEncoder.encode(signed.encoded, "UTF-8")
        val response = http(
            "https://lixian.115.com/lixianssp/?ac=add_task_urls",
            method = "POST",
            cookie = cookie,
            headers = mapOf("User-Agent" to BROWSER_UA, "Referer" to "https://115.com/?tab=offline", "Content-Type" to "application/x-www-form-urlencoded; charset=UTF-8", "Accept" to "Application/json, text/plain, */*"),
            body = body.toByteArray(),
        )
        val outer = runCatching { JSONObject(response.body) }.getOrNull()
            ?: throw IllegalStateException("115 云下载响应无法解析（HTTP ${response.status}）")
        val dataText = outer.optString("data")
        if (dataText.isNotBlank()) {
            val decoded = Cloud115Signer.decodePayload(dataText, signed.sessionKey)
                ?: throw IllegalStateException("115 云下载响应无法解码，请在任务中心核实后再决定是否重试")
            val inner = runCatching { JSONObject(String(decoded, Charsets.UTF_8)) }.getOrNull()
                ?: throw IllegalStateException("115 云下载响应无法解析")
            return HttpResult(response.status, inner.toString(), response.finalUrl, response.setCookies)
        }
        outer.optJSONObject("data")?.let { inner ->
            return HttpResult(response.status, inner.toString(), response.finalUrl, response.setCookies)
        }
        return response
    }

    private fun finishSubmission(json: JSONObject, link: String, infoHash: String, displayName: String, directoryId: String, httpStatus: Int): Cloud115Task {
        val message = errorText(json)
        val acceptedState = if (json.has("state") && !json.isNull("state")) optBool(json.opt("state"), false) else null
        val receipt = json.optJSONArray("result")?.optJSONObject(0) ?: json.optJSONObject("result")
        val receiptCode = receipt?.optInt("errcode", receipt?.optInt("errno", 0) ?: 0) ?: 0
        val receiptState = receipt?.let { if (it.has("state") && !it.isNull("state")) optBool(it.opt("state"), false) else null }
        if (acceptedState == false || receiptState == false || receiptCode != 0) {
            val duplicate = message.contains("任务已存在") || message.contains("重复的链接") || message.contains("请勿输入重复") ||
                message.contains("duplicate", true) || receiptCode == 10008
            if (duplicate) throw DuplicateTask(message.ifBlank { "任务已存在，请勿输入重复的链接地址" })
            throw IllegalStateException(message.ifBlank { "115 拒绝了云下载任务（HTTP $httpStatus）" })
        }
        if (httpStatus !in 200..299) throw IllegalStateException("115 云下载提交失败（HTTP $httpStatus）")
        if (receipt == null) throw IllegalStateException("115 未返回这条链接的提交回执，请在任务中心核实")
        val task = parseTask(receipt)
        return task.copy(
            infoHash = task.infoHash.ifBlank { infoHash },
            name = task.name.takeIf { it != "未命名任务" } ?: displayName.ifBlank { infoHash },
            directoryId = task.directoryId.ifBlank { directoryId },
        )
    }

    private fun optBool(value: Any?, default: Boolean): Boolean = when (value) {
        is Boolean -> value
        is Number -> value.toInt() != 0
        is String -> when (value.trim().lowercase(Locale.ROOT)) {
            "1", "true", "ok", "yes" -> true
            "0", "false", "no" -> false
            else -> default
        }
        else -> default
    }

    private fun errorText(json: JSONObject): String {
        val candidates = listOf(json.optString("error"), json.optString("error_msg"), json.optString("message"), json.optString("msg"), json.optString("errmsg"))
        return candidates.firstOrNull { it.isNotBlank() }.orEmpty()
    }

    private data class DirEntry(val id: String, val fileId: String, val name: String, val isDir: Boolean, val pickCode: String, val size: Long)

    private fun browseDirectory(cookie: String, cid: String, offset: Int, limit: Int): List<DirEntry>? {
        val result = runCatching {
            http(
                "https://webapi.115.com/files?aid=1&cid=${URLEncoder.encode(cid, "UTF-8")}&o=user_ptime&asc=0&offset=$offset&limit=$limit&show_dir=1&format=json",
                cookie = cookie,
                headers = mapOf("Referer" to "https://115.com/"),
            )
        }.getOrNull() ?: return null
        if (result.status !in 200..299) return null
        val json = runCatching { JSONObject(result.body) }.getOrNull() ?: return null
        val rows = json.optJSONArray("data") ?: return null
        val out = ArrayList<DirEntry>()
        for (i in 0 until rows.length()) {
            val row = rows.optJSONObject(i) ?: continue
            val isDir = row.optString("cid").isNotBlank() && row.optString("fid").isBlank() || row.optInt("is_dir", 0) == 1
            val id = if (isDir) row.optString("cid") else row.optString("fid").ifBlank { row.optString("file_id") }.ifBlank { row.optString("pick_code") }
            out.add(DirEntry(
                id = id,
                fileId = row.optString("fid").ifBlank { row.optString("file_id") },
                name = row.optString("n").ifBlank { row.optString("name") },
                isDir = isDir,
                pickCode = row.optString("pc").ifBlank { row.optString("pick_code") }.ifBlank { row.optString("pickcode") },
                size = row.optLong("s", row.optLong("size", 0L)),
            ))
        }
        return out
    }

    private fun locateTaskEntry(cookie: String, task: Cloud115Task, displayName: String): DirEntry? {
        val root = task.directoryId.trim().ifBlank { "0" }
        val fileId = task.fileId.trim()
        val fileIdEchoesDirectory = fileId.isNotBlank() && fileId == root
        val pickCode = task.pickCode.trim()
        // 文件夹任务：file_id 是任务子文件夹，直接在该子目录内选最大视频。
        if (fileId.isNotBlank() && !fileIdEchoesDirectory) {
            val sub = browseDirectory(cookie, fileId, 0, 500)
            val hit = sub?.filter { !it.isDir && it.pickCode.isNotBlank() }?.maxByOrNull { it.size }
            if (hit != null) return hit
        }
        if (task.directoryId.isBlank()) {
            // 与 Swift 对齐：未配置 115 保存目录时不扫共享根；若任务给出专属目录 file_id，仅在该子目录内回退。
            if (fileId.isNotBlank() && !fileIdEchoesDirectory) {
                val sub = browseDirectory(cookie, fileId, 0, 500)
                return sub?.filter { !it.isDir && it.pickCode.isNotBlank() }?.maxByOrNull { it.size }
            }
            return null
        }
        val seen = ArrayList<DirEntry>()
        var offset = 0
        for (round in 0 until 4) {
            val page = browseDirectory(cookie, root, offset, 500) ?: break
            if (page.isEmpty()) break
            if (pickCode.isNotBlank()) {
                page.firstOrNull { !it.isDir && it.pickCode == pickCode }?.let { return it }
            }
            if (fileId.isNotBlank() && !fileIdEchoesDirectory) {
                page.firstOrNull { !it.isDir && (it.fileId == fileId || it.id == fileId) }?.let { return it }
                page.firstOrNull { it.isDir && it.id == fileId }?.let { folder ->
                    val inner = browseDirectory(cookie, folder.id, 0, 500)
                    inner?.filter { !it.isDir && it.pickCode.isNotBlank() }?.maxByOrNull { it.size }?.let { return it }
                }
            }
            seen.addAll(page)
            offset += page.size
            if (page.size < 500) break
        }
        val names = listOf(task.name, displayName).map { it.trim().lowercase(Locale.ROOT) }.filter { it.isNotEmpty() && it != "未命名任务" }
        fun nameMatches(candidate: String): Boolean {
            val c = candidate.trim().lowercase(Locale.ROOT)
            if (c.isEmpty()) return false
            return names.any { n -> c == n || c.substringBeforeLast('.') == n.substringBeforeLast('.') }
        }
        if (names.isNotEmpty()) {
            seen.filter { !it.isDir && it.pickCode.isNotBlank() && nameMatches(it.name) }.maxByOrNull { it.size }?.let { return it }
            seen.filter { it.isDir && nameMatches(it.name) }.take(3).forEach { folder ->
                val inner = browseDirectory(cookie, folder.id, 0, 500)
                inner?.filter { !it.isDir && it.pickCode.isNotBlank() }?.maxByOrNull { it.size }?.let { return it }
            }
        }
        // 仅当保存目录是任务专属目录（file_id 非保存目录回声）时才回退最大视频。
        if (!fileIdEchoesDirectory && fileId.isNotBlank()) {
            return seen.filter { !it.isDir && it.pickCode.isNotBlank() && it.size > 0 }.maxByOrNull { it.size }
        }
        return null
    }

    private fun collectUrls(value: Any?, urlCandidate: Boolean, width: Int, height: Int, label: String, depth: Int, out: MutableList<Cloud115Source>, seen: MutableSet<String>) {
        if (depth > 8 || out.size >= 12) return
        if (value is String) {
            if (!urlCandidate) return
            val text = value.trim()
            if (text.startsWith("https://") && seen.add(text)) out.add(Cloud115Source(text, label.ifBlank { "自动" }, emptyMap()))
            return
        }
        if (value is JSONArray) {
            for (i in 0 until value.length()) collectUrls(value.opt(i), urlCandidate, width, height, label, depth + 1, out, seen)
            return
        }
        if (value !is JSONObject) return
        val w = listOf("width", "video_width", "w").mapNotNull { key -> value.opt(key)?.toString()?.toIntOrNull()?.takeIf { it > 0 } }.firstOrNull() ?: width
        val h = listOf("height", "video_height", "h").mapNotNull { key -> value.opt(key)?.toString()?.toIntOrNull()?.takeIf { it > 0 } }.firstOrNull() ?: height
        val q = listOf("definition", "quality", "resolution").map { value.optString(it) }.firstOrNull { it.isNotBlank() && it.length <= 32 } ?: label
        val urlKeys = setOf("url", "download_url", "downloadUrl", "file_url", "fileUrl", "video_url", "videoUrl", "play_url", "playUrl", "download", "urls")
        val keys = value.keys()
        while (keys.hasNext()) {
            val key = keys.next()
            collectUrls(value.opt(key), urlCandidate || key in urlKeys, w, h, q, depth + 1, out, seen)
        }
    }

    private fun collectAuthCookies(value: Any?, depth: Int, out: MutableMap<String, String>) {
        if (depth > 8) return
        if (value is JSONArray) {
            for (i in 0 until value.length()) collectAuthCookies(value.opt(i), depth + 1, out)
            return
        }
        if (value !is JSONObject) return
        value.optJSONObject("auth_cookie")?.let { cookie ->
            val name = cookie.optString("name")
            val v = cookie.optString("value")
            if (name.isNotBlank() && v.isNotBlank()) out[name] = v
        }
        val keys = value.keys()
        while (keys.hasNext()) {
            val key = keys.next()
            if (key != "auth_cookie") collectAuthCookies(value.opt(key), depth + 1, out)
        }
    }

    private fun resolvePlaybackByPickCode(cookie: String, pickCode: String): List<Cloud115Source> {
        val payload = JSONObject().put("pickcode", pickCode).toString().toByteArray()
        val signed = Cloud115Signer.encodePayload(payload) ?: throw IllegalStateException("115 播放请求编码失败")
        val body = "data=" + URLEncoder.encode(signed.encoded, "UTF-8")
        val response = http(
            "https://proapi.115.com/app/chrome/downurl?t=${System.currentTimeMillis() / 1000}",
            method = "POST",
            cookie = cookie,
            headers = mapOf(
                "User-Agent" to BROWSER_UA,
                "Accept" to "application/json;charset=UTF-8",
                "Content-Type" to "application/x-www-form-urlencoded; charset=utf-8",
                "Referer" to "https://115.com/",
            ),
            body = body.toByteArray(),
        )
        if (response.status == 405 || response.status == 429) throw IllegalStateException("115 取链触发频率限制（405/429），请稍后重试")
        val json = runCatching { JSONObject(response.body) }.getOrNull() ?: throw IllegalStateException("115 播放响应无法解析")
        if (json.has("state") && !optBool(json.opt("state"), false)) {
            throw IllegalStateException(errorText(json).ifBlank { "115 取链失败（HTTP ${response.status}）" })
        }
        if (response.status !in 200..299) throw IllegalStateException("115 取链失败（HTTP ${response.status}）")
        val dataText = json.optString("data")
        if (dataText.isBlank()) throw IllegalStateException("115 返回的播放响应无法解码，请重新登录后重试")
        val decoded = Cloud115Signer.decodePayload(dataText, signed.sessionKey) ?: throw IllegalStateException("115 返回的播放响应无法解码，请重新登录后重试")
        val root = runCatching { JSONObject(String(decoded, Charsets.UTF_8)) }.getOrNull() ?: throw IllegalStateException("115 播放响应无法解析")
        val target = root.optJSONObject(pickCode) ?: root
        val out = ArrayList<Cloud115Source>()
        val seen = HashSet<String>()
        collectUrls(target, false, 0, 0, "", 0, out, seen)
        val auth = LinkedHashMap<String, String>()
        collectAuthCookies(target, 0, auth)
        val playbackCookie = Cloud115Signer.playbackCookie(cookie, response.setCookies, auth)
        val headers = mapOf("User-Agent" to BROWSER_UA, "Referer" to "https://115.com/", "Cookie" to playbackCookie)
        val tagged = out.map { it.copy(headers = headers, label = it.label.ifBlank { "自动" }) }
        if (tagged.isEmpty()) throw IllegalStateException("115 未返回可播放地址，请检查账号下载权限或资源是否已失效")
        return tagged
    }

    private fun collectLinks(links: List<String>): List<String> {
        val out = ArrayList<String>()
        for (raw in links) {
            val text = raw.trim()
            if (text.startsWith("magnet:", true) || text.startsWith("ed2k://", true)) out.add(text)
        }
        return out
    }

    private fun normalizeHash(link: String): Pair<String, String> {
        if (link.startsWith("ed2k://", true)) {
            val parts = link.split('|')
            val name = parts.getOrNull(2).orEmpty()
            val hash = parts.getOrNull(4).orEmpty().lowercase(Locale.ROOT)
            return hash to name
        }
        val xt = Regex("""xt=urn:btih:([A-Za-z0-9]+)""").find(link)?.groupValues?.getOrNull(1).orEmpty()
        val hash = if (xt.length == 32) base32ToHex(xt) else xt.lowercase(Locale.ROOT)
        val dn = Regex("""[?&]dn=([^&]+)""").find(link)?.groupValues?.getOrNull(1).orEmpty()
        val name = runCatching { java.net.URLDecoder.decode(dn, "UTF-8") }.getOrDefault("")
        return hash to name
    }

    private fun base32ToHex(raw: String): String {
        val alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"
        var buffer = 0
        var bits = 0
        val out = StringBuilder()
        for (ch in raw.uppercase(Locale.ROOT)) {
            val value = alphabet.indexOf(ch)
            if (value < 0) return raw.lowercase(Locale.ROOT)
            buffer = (buffer shl 5) or value
            bits += 5
            while (bits >= 8) {
                bits -= 8
                out.append(String.format(Locale.ROOT, "%02x", (buffer shr bits) and 0xff))
            }
        }
        return out.toString().take(40)
    }

    fun cacheSize(): Int = synchronized(sourceCache) { sourceCache.size }

    /**
     * 115 云播主入口：选链 → 查/提交云下载 → 轮询/边下边播探测 → 定位视频 → downurl 取链。
     * progress 回调在 IO 线程触发，调用方负责切主线程更新状态。
     */
    suspend fun resolveCloudPlayback(
        cookie: String,
        links: List<String>,
        displayName: String,
        directoryId: String = "",
        progress: (String, Int) -> Unit,
    ): List<Cloud115Source> = withContext(Dispatchers.IO) {
        if (cookie.isBlank()) throw IllegalStateException("尚未登录 115 网盘，请先登录后使用 115 云播")
        val candidates = collectLinks(links)
        if (candidates.isEmpty()) throw IllegalStateException("当前资源未解析到磁力或 ed2k 链接，无法使用 115 云播")
        val chosen = candidates.maxByOrNull { link ->
            var score = if (link.startsWith("ed2k://", true)) 10 else 0
            if (link.contains("4k", true) || link.contains("2160", true)) score += 20
            if (link.contains("1080", true)) score += 12
            if (link.startsWith("magnet:", true)) score += 30
            score
        } ?: candidates.first()
        val (hash, linkName) = normalizeHash(chosen)
        if (hash.isBlank()) throw IllegalStateException("链接缺少有效的哈希标识")
        progress("正在准备 115 云播…", 2)
        synchronized(sourceCache) { sourceCache[hash] }?.let { cached ->
            progress("命中 115 云播缓存，正在起播…", 100)
            return@withContext cached
        }
        val taskName = displayName.ifBlank { linkName.ifBlank { hash } }.take(300)
        var task = findTask(cookie, hash, 1, 200)
        if (task == null) {
            progress(if (chosen.startsWith("ed2k://", true)) "正在提交 ed2k 到 115 云下载…" else "正在提交磁力到 115 云下载…", 5)
            try {
                task = submitOffline(cookie, chosen, hash, taskName, directoryId)
            } catch (duplicate: DuplicateTask) {
                progress("115 提示任务已存在，正在接管已有任务…", 15)
                task = findTask(cookie, hash, 64, 500)
                    ?: throw IllegalStateException("115 提示任务已存在，但未在任务列表找到对应文件；请在 115 任务中心查看后再试")
            }
            progress("115 已接受任务，等待云端生成文件…", 20)
        } else {
            progress("接管已有 115 云下载任务…", task.percent.toInt().coerceIn(0, 99))
        }
        val started = System.currentTimeMillis()
        var attempt = 0
        var resolved: List<Cloud115Source>? = null
        while (resolved == null) {
            attempt++
            val current = task ?: throw IllegalStateException("115 云下载任务为空")
            if (current.hasStatus) {
                when (current.status) {
                    -1 -> throw IllegalStateException("115 云下载失败：${current.failureReason.ifBlank { "115 未提供失败原因" }}")
                    2 -> {
                        progress("云端已完成，正在取播放地址…", 100)
                        resolved = resolveReady(cookie, current, taskName, progress)
                    }
                    1 -> {
                        progress("115 云端下载中 ${String.format(Locale.ROOT, "%.1f", current.percent)}%", current.percent.toInt().coerceIn(0, 99))
                        if (attempt <= 4 || attempt % 3 == 0) {
                            resolved = runCatching { resolveReady(cookie, current, taskName, progress, allowBrowseFallback = false) }.getOrNull()
                        }
                    }
                    else -> {
                        progress("115 已接受，等待云端进度…", 20)
                        if (attempt % 3 == 0) resolved = runCatching { resolveReady(cookie, current, taskName, progress, allowBrowseFallback = false) }.getOrNull()
                    }
                }
            } else {
                progress("115 已接受，等待云端进度…", 20)
                if (attempt % 3 == 0) resolved = runCatching { resolveReady(cookie, current, taskName, progress, allowBrowseFallback = false) }.getOrNull()
            }
            val ready = resolved
            if (!ready.isNullOrEmpty()) break
            if (System.currentTimeMillis() - started > 10 * 60 * 1000L) {
                throw IllegalStateException("等待 115 云下载超过 10 分钟仍未完成；任务仍在远端，可稍后在 115 云下载页继续查看")
            }
            val waitMs = when (attempt) {
                1 -> 250L; 2 -> 350L; 3 -> 500L; 4 -> 700L
                in 5..12 -> 1000L
                in 13..30 -> 2000L
                else -> 4000L
            }
            delay(waitMs)
            findTask(cookie, hash, 1, 60)?.let { fresh ->
                task = fresh.copy(
                    pickCode = fresh.pickCode.ifBlank { current.pickCode },
                    fileId = fresh.fileId.ifBlank { current.fileId },
                    directoryId = fresh.directoryId.ifBlank { current.directoryId },
                    name = fresh.name.takeIf { it != "未命名任务" } ?: current.name,
                )
            }
        }
        progress("115 云播解析完成，正在起播…", 100)
        val ready = resolved ?: throw IllegalStateException("115 云播解析完成但未返回可用文件")
        synchronized(sourceCache) { sourceCache[hash] = ready }
        ready
    }

    private fun resolveReady(cookie: String, task: Cloud115Task, displayName: String, progress: (String, Int) -> Unit, allowBrowseFallback: Boolean = true): List<Cloud115Source> {
        progress("正在定位 115 云端视频文件…", 92)
        val root = task.directoryId.trim().ifBlank { "0" }
        val fileId = task.fileId.trim()
        // 单文件任务快速路径：file_id 为空或回显保存目录时 pick_code 就是文件本身；文件夹任务仍走目录定位。
        val singleFile = task.pickCode.isNotBlank() && (fileId.isEmpty() || fileId == root || (fileId == task.directoryId && fileId.isNotBlank()))
        if (singleFile) {
            val fast = runCatching { resolvePlaybackByPickCode(cookie, task.pickCode) }.getOrNull()
            if (!fast.isNullOrEmpty()) return fast
            if (!allowBrowseFallback) return emptyList()
        }
        if (!allowBrowseFallback && task.fileId.isBlank() && task.pickCode.isBlank()) return emptyList()
        val entry = locateTaskEntry(cookie, task, displayName) ?: return emptyList()
        if (entry.pickCode.isBlank()) return emptyList()
        return resolvePlaybackByPickCode(cookie, entry.pickCode)
    }

    fun clearCache() {
        synchronized(sourceCache) { sourceCache.clear() }
    }
}
