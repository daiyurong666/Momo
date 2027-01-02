package com.hzs.mo.data.box

import android.content.Context
import android.util.Base64
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URI
import java.net.URL
import java.net.URLEncoder
import java.nio.charset.Charset
import java.security.KeyFactory
import java.security.MessageDigest
import java.security.PrivateKey
import java.security.PublicKey
import java.security.spec.PKCS8EncodedKeySpec
import java.security.spec.X509EncodedKeySpec
import java.util.Locale
import java.util.zip.Deflater
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec
import java.security.SecureRandom

/**
 * WeBox 0.2.4 原生桥（Android 实现，逐项对齐 MOMBox/BOXRuntime.swift 的 BOXNativeBridge）：
 *  - runtime.capabilities / url.* / image.* / native.cache.* / native.cancelled / native.catalog.progress；
 *  - native.chain.*、native.store/storage.*、native.session.*、sharedCache.*；
 *  - request（同步 HTTP，含 params/headers/data/bodyBase64/timeout/maxResponseBytes/base64Data/httpsOnly）；
 *  - crypto.random/encode/hash/hmac/aes/gzip/rsa；
 *  - binary.size/read/slice/write/patch/concat；
 *  - compute/browser/dom 明确返回当前宿主未启用。
 */
class BoxNativeBridge(
    context: Context,
    private val moduleId: String,
) {
    private val prefs = context.applicationContext.getSharedPreferences("mom_box_runtime", Context.MODE_PRIVATE)
    private val storagePrefix = "mom.box.runtime.$moduleId."
    private val sharedPrefix = "mom.box.shared."
    private val chains = HashMap<String, JSONObject>()
    private val binaries = HashMap<String, ByteArray>()
    private var binaryCounter = 0
    private var cacheGeneration = 1

    fun handle(method: String, params: JSONObject): Any? {
        return when (method) {
            "runtime.capabilities" -> capabilities()
            "url.resolve" -> resolveUrl(str(params, "url"), str(params, "base"))
            "url.origin" -> originOf(str(params, "url"))
            "url.validate" -> validateUrl(params)
            "image.validateIcon" -> true
            "image.validateData" -> validateImageData(str(params, "value"))
            "native.cache.generation" -> cacheGeneration
            "native.cache.seconds" -> num(params, "seconds")
            "native.cancelled" -> false
            "native.catalog.progress" -> true
            "native.chain.clear" -> { chains.clear(); true }
            "native.chain.get" -> chains[str(params, "key")] ?: JSONObject()
            "native.chain.put" -> chainPut(params)
            "native.store.get", "storage.getItem", "native.session.get" -> {
                val key = storageKey(method, params)
                if (prefs.contains(key)) prefs.getString(key, "") ?: "" else JSONObject.NULL
            }
            "native.store.set", "storage.setItem", "native.session.set" -> {
                val key = storageKey(method, params)
                val value = params.opt("value")
                val text = when (value) {
                    null, JSONObject.NULL -> ""
                    is String -> value
                    is JSONObject, is JSONArray -> value.toString()
                    else -> value.toString()
                }
                prefs.edit().putString(key, text).apply()
                true
            }
            "native.store.remove", "storage.removeItem", "native.session.remove" -> {
                prefs.edit().remove(storageKey(method, params)).apply()
                true
            }
            "storage.clear" -> {
                val editor = prefs.edit()
                for (key in prefs.all.keys) {
                    if (key.startsWith(storagePrefix)) editor.remove(key)
                }
                editor.apply()
                true
            }
            "storage.keys" -> {
                val out = JSONArray()
                for (key in prefs.all.keys) {
                    if (key.startsWith(storagePrefix)) out.put(key.removePrefix(storagePrefix))
                }
                out
            }
            "sharedCache.getItem" -> {
                val key = sharedPrefix + str(params, "key")
                if (prefs.contains(key)) prefs.getString(key, "") ?: "" else JSONObject.NULL
            }
            "sharedCache.setItem" -> {
                prefs.edit().putString(sharedPrefix + str(params, "key"), str(params, "value")).apply()
                true
            }
            "sharedCache.removeItem" -> {
                prefs.edit().remove(sharedPrefix + str(params, "key")).apply()
                true
            }
            "sharedCache.keys" -> {
                val out = JSONArray()
                for (key in prefs.all.keys) {
                    if (key.startsWith(sharedPrefix)) out.put(key.removePrefix(sharedPrefix))
                }
                out
            }
            "request" -> performHttp(params)
            "crypto.random" -> cryptoRandom(params)
            "crypto.encode" -> cryptoEncode(params)
            "crypto.hash" -> cryptoHash(params)
            "crypto.hmac" -> cryptoHmac(params)
            "crypto.aes" -> cryptoAes(params)
            "crypto.gzip" -> cryptoGzip(params)
            "crypto.rsa" -> cryptoRsa(params)
            "binary.size" -> binaries[str(params, "handle")]?.size ?: 0
            "binary.read" -> {
                val data = binaries[str(params, "handle")] ?: ByteArray(0)
                val offset = maxOf(0, num(params, "offset").toInt())
                val length = maxOf(0, num(params, "length").toInt())
                val start = minOf(offset, data.size)
                val end = minOf(data.size, start + length)
                if (end <= start) "" else Base64.encodeToString(data.copyOfRange(start, end), Base64.NO_WRAP)
            }
            "binary.slice" -> {
                val source = binaries[str(params, "handle")] ?: ByteArray(0)
                val start = minOf(maxOf(0, num(params, "offset").toInt()), source.size)
                val end = if (!params.has("length")) source.size else
                    minOf(source.size, start + maxOf(0, num(params, "length").toInt()))
                storeBinary(source.copyOfRange(start, end))
            }
            "binary.write" -> {
                val handle = str(params, "handle")
                val raw = decodeBase64(str(params, "data")) ?: return false
                val data = binaries[handle] ?: ByteArray(0)
                val offset = maxOf(0, num(params, "offset").toInt())
                val merged = ByteArray(maxOf(data.size, offset + raw.size))
                System.arraycopy(data, 0, merged, 0, data.size)
                System.arraycopy(raw, 0, merged, offset, raw.size)
                binaries[handle] = merged
                true
            }
            "binary.patch" -> {
                val handle = str(params, "handle")
                val patches = params.optJSONArray("patches") ?: return false
                var data = binaries[handle] ?: ByteArray(0)
                for (i in 0 until patches.length()) {
                    val patch = patches.optJSONObject(i) ?: continue
                    val raw = decodeBase64(str(patch, "data")) ?: continue
                    val offset = maxOf(0, num(patch, "offset").toInt())
                    if (offset > data.size) data += ByteArray(offset - data.size)
                    if (offset + raw.size > data.size) data = data.copyOf(offset + raw.size)
                    System.arraycopy(raw, 0, data, offset, raw.size)
                }
                binaries[handle] = data
                true
            }
            "binary.concat" -> {
                val handles = params.optJSONArray("handles")
                val out = ByteArrayOutputStream()
                if (handles != null) {
                    for (i in 0 until handles.length()) {
                        binaries[handles.optString(i)]?.let { out.write(it) }
                    }
                }
                storeBinary(out.toByteArray())
            }
            "i18n" -> str(params, "value")
            "compute" -> JSONObject().put("error", "当前宿主未启用 compute")
            "browser", "dom", "dom.userAgent" -> JSONObject().put("error", "当前 BOX 宿主未启用网页会话/DOM")
            else -> JSONObject().put("error", "未实现的宿主方法: $method")
        }
    }

    private fun capabilities(): JSONObject = JSONObject()
        .put("protocol", "0.0.9")
        .put("memoryHls", true)
        .put("mediaProcessor", true)
        .put("livePlaylist", true)
        .put("binary", true)
        .put("compute", false)
        .put("browserSession", false)
        .put("browserInteractive", false)
        .put("browserMedia", false)
        .put("browserTap", false)
        .put("browserHeaders", false)
        .put("browserHtmlCheck", false)
        .put("browserFailureDetails", false)
        .put("dom", false)
        .put("domBlobImages", false)
        .put("cencDash", false)
        .put("cencMp4", false)
        .put("imageDecoder", true)
        .put("language", "zh-CN")

    private fun storageKey(method: String, params: JSONObject): String {
        val key = str(params, "key")
        return when (method) {
            "native.session.get", "native.session.set", "native.session.remove" -> storagePrefix + "session." + key
            else -> storagePrefix + key
        }
    }

    private fun chainPut(params: JSONObject): Boolean {
        val key = str(params, "key")
        val page = num(params, "page").toInt()
        if (bool(params, "reset")) chains[key] = JSONObject()
        val map = chains.getOrPut(key) { JSONObject() }
        val cursor = params.opt("cursor")
        if (cursor == null || cursor == JSONObject.NULL) map.put(page.toString(), JSONObject.NULL)
        else map.put(page.toString(), cursor.toString())
        chains[key] = map
        return true
    }

    private fun storeBinary(data: ByteArray): String {
        binaryCounter += 1
        val handle = "b$binaryCounter"
        binaries[handle] = data
        return handle
    }

    private fun resolveUrl(raw: String, base: String): String {
        if (base.isEmpty()) return runCatching { URI.create(raw).toASCIIString() }.getOrDefault(raw)
        return runCatching { URI.create(base).resolve(raw).toASCIIString() }.getOrDefault(raw)
    }

    private fun originOf(raw: String): String {
        return runCatching {
            val uri = URI.create(raw)
            val scheme = uri.scheme?.lowercase(Locale.ROOT) ?: return ""
            val host = uri.host ?: return ""
            val port = if (uri.port >= 0) ":${uri.port}" else ""
            "$scheme://$host$port"
        }.getOrDefault("")
    }

    private fun validateUrl(params: JSONObject): Any {
        val raw = str(params, "url").trim()
        if (raw.isEmpty() || raw.length > 8192 || raw.any { it.code < 0x20 || it.code == 0x7f } || raw.contains("\\")) {
            return JSONObject().put("error", "URL 无效")
        }
        val uri = runCatching { URI.create(raw) }.getOrNull() ?: return JSONObject().put("error", "URL 无效")
        val scheme = uri.scheme?.lowercase(Locale.ROOT).orEmpty()
        val host = uri.host.orEmpty()
        if ((scheme != "http" && scheme != "https") || host.isEmpty()) {
            return JSONObject().put("error", "URL 无效")
        }
        if (uri.userInfo != null) return JSONObject().put("error", "URL 不能内嵌账号密码")
        val allowHttp = if (!params.has("allowHttp")) true else bool(params, "allowHttp")
        if (!allowHttp && scheme != "https") return JSONObject().put("error", "该插件只允许 HTTPS")
        return uri.toASCIIString()
    }

    private fun validateImageData(value: String): Any {
        if (!value.lowercase(Locale.ROOT).startsWith("data:image/") || value.toByteArray(Charsets.UTF_8).size > 4 * 1024 * 1024 + 128) {
            return JSONObject().put("error", "内嵌图片格式无效或超过 4 MB")
        }
        return true
    }

    // ── HTTP ─────────────────────────────────────────────────────────────────────────────────────
    private fun performHttp(request: JSONObject): JSONObject {
        var urlString = appendQuery(str(request, "url"), request.opt("params"))
        val uri = runCatching { URI.create(urlString) }.getOrNull()
        val scheme = uri?.scheme?.lowercase(Locale.ROOT).orEmpty()
        if (uri == null || (scheme != "http" && scheme != "https")) {
            return httpError(urlString, "URL 无效")
        }
        if (bool(request, "httpsOnly") && scheme != "https") return httpError(urlString, "该插件只允许 HTTPS")
        val timeoutSeconds = (if (!request.has("timeout")) 18.0 else num(request, "timeout")).coerceIn(1.0, 60.0)
        val timeoutMs = (timeoutSeconds * 1000).toInt()
        var connection: HttpURLConnection? = null
        return runCatching {
            connection = (URL(urlString).openConnection() as HttpURLConnection).apply {
                requestMethod = str(request, "method").ifEmpty { "GET" }.uppercase(Locale.ROOT)
                connectTimeout = timeoutMs
                readTimeout = maxOf(timeoutMs, 1000)
                instanceFollowRedirects = true
                setRequestProperty("User-Agent", DEFAULT_UA)
            }
            val headers = request.optJSONObject("headers")
            if (headers != null) {
                for (key in headers.keys()) {
                    val value = headers.opt(key)
                    if (value is String) connection?.setRequestProperty(key, value)
                }
            }
            val cookie = runCatching { android.webkit.CookieManager.getInstance().getCookie(urlString) }.getOrNull()
            if (!cookie.isNullOrBlank()) connection?.setRequestProperty("Cookie", cookie)
            val body: ByteArray? = when {
                request.has("data") && !request.isNull("data") -> str(request, "data").toByteArray(Charsets.UTF_8)
                request.has("bodyBase64") && !request.isNull("bodyBase64") -> decodeBase64(str(request, "bodyBase64"))
                else -> null
            }
            if (body != null) {
                connection?.doOutput = true
                connection?.setFixedLengthStreamingMode(body.size)
                connection?.outputStream?.use { it.write(body) }
            }
            val status = connection?.responseCode ?: 0
            val stream: InputStream? = if (status in 200..299) connection?.inputStream else connection?.errorStream
            val maxBytes = (if (!request.has("maxResponseBytes")) 4 * 1024 * 1024 else num(request, "maxResponseBytes").toInt())
                .coerceIn(65536, 16 * 1024 * 1024)
            val responseBody = stream?.use { input ->
                val out = ByteArrayOutputStream()
                val buffer = ByteArray(16 * 1024)
                var total = 0
                while (true) {
                    val read = input.read(buffer)
                    if (read < 0) break
                    total += read
                    if (total > maxBytes) break
                    out.write(buffer, 0, read)
                }
                if (total > maxBytes) null else out.toByteArray()
            } ?: ByteArray(0)
            if (responseBody.size > maxBytes) {
                return httpError(urlString, "响应超过大小上限 $maxBytes 字节", 413)
            }
            val headerMap = JSONObject()
            for ((key, values) in connection?.headerFields.orEmpty()) {
                if (key == null) continue
                val joined = values?.joinToString(", ").orEmpty()
                if (key.equals("Set-Cookie", ignoreCase = true)) {
                    for (value in values.orEmpty()) {
                        runCatching { android.webkit.CookieManager.getInstance().setCookie(urlString, value) }
                    }
                    continue
                }
                headerMap.put(key, joined)
            }
            val contentType = headerMap.optString("Content-Type").lowercase(Locale.ROOT)
            val data = if (bool(request, "base64Data")) Base64.encodeToString(responseBody, Base64.NO_WRAP)
            else decodeText(responseBody, contentType)
            JSONObject()
                .put("statusCode", status)
                .put("url", connection?.url?.toString() ?: urlString)
                .put("headers", headerMap)
                .put("data", data)
                .put("size", responseBody.size)
        }.getOrElse { error ->
            httpError(urlString, error.message ?: "HTTP 请求失败")
        }.also { runCatching { connection?.disconnect() } }
    }

    private fun httpError(url: String, message: String, status: Int = 0): JSONObject = JSONObject()
        .put("statusCode", status)
        .put("url", url)
        .put("headers", JSONObject())
        .put("data", "")
        .put("error", message)

    private fun appendQuery(url: String, query: Any?): String {
        val obj = query as? JSONObject ?: return url
        val pairs = ArrayList<String>()
        for (key in obj.keys()) {
            val value = obj.opt(key)
            if (value == null || value == JSONObject.NULL) continue
            val items: List<Any> = when (value) {
                is JSONArray -> (0 until value.length()).map { value.opt(it) }
                else -> listOf(value)
            }
            for (item in items) {
                if (item == JSONObject.NULL) continue
                pairs.add("${percentEncode(key)}=${percentEncode(item.toString())}")
            }
        }
        if (pairs.isEmpty()) return url
        return url + (if (url.contains("?")) "&" else "?") + pairs.joinToString("&")
    }

    private fun percentEncode(value: String): String = URLEncoder.encode(value, "UTF-8").replace("+", "%20")

    private fun decodeText(data: ByteArray, contentType: String): String {
        if (data.isEmpty()) return ""
        if (contentType.contains("gbk") || contentType.contains("gb2312") || contentType.contains("gb18030")) {
            runCatching { return String(data, Charset.forName("GB18030")) }
        }
        return String(data, Charsets.UTF_8)
    }

    // ── crypto ───────────────────────────────────────────────────────────────────────────────────
    private fun cryptoRandom(params: JSONObject): JSONArray {
        val count = num(params, "size").toInt().coerceIn(1, 65536)
        val out = JSONArray()
        val random = SecureRandom()
        for (i in 0 until count) out.put(random.nextInt(256))
        return out
    }

    private fun cryptoEncode(params: JSONObject): String {
        val text = str(params, "text")
        val from = str(params, "from").ifEmpty { "utf8" }.lowercase(Locale.ROOT)
        val to = str(params, "to").ifEmpty { "base64" }.lowercase(Locale.ROOT)
        val data = decodeCryptoData(text, from) ?: return ""
        return encodeCryptoData(data, to)
    }

    private fun decodeCryptoData(text: String, encoding: String): ByteArray? {
        return when (encoding.lowercase(Locale.ROOT)) {
            "base64" -> decodeBase64(text)
            "hex" -> hexToData(text)
            "latin1", "binary" -> text.toByteArray(Charsets.ISO_8859_1)
            else -> text.toByteArray(Charsets.UTF_8)
        }
    }

    private fun encodeCryptoData(data: ByteArray, encoding: String): String {
        return when (encoding.lowercase(Locale.ROOT)) {
            "base64" -> Base64.encodeToString(data, Base64.NO_WRAP)
            "hex" -> data.joinToString("") { "%02x".format(Locale.US, it) }
            "latin1", "binary" -> String(data, Charsets.ISO_8859_1)
            else -> String(data, Charsets.UTF_8)
        }
    }

    private fun cryptoHash(params: JSONObject): String {
        val algorithm = str(params, "algorithm").ifEmpty { "MD5" }.uppercase(Locale.ROOT)
        val jca = when (algorithm) {
            "MD5" -> "MD5"
            "SHA1", "SHA-1" -> "SHA-1"
            "SHA256", "SHA-256" -> "SHA-256"
            "SHA384", "SHA-384" -> "SHA-384"
            "SHA512", "SHA-512" -> "SHA-512"
            else -> return ""
        }
        val digest = MessageDigest.getInstance(jca).digest(str(params, "text").toByteArray(Charsets.UTF_8))
        return digest.joinToString("") { "%02x".format(Locale.US, it) }
    }

    private fun cryptoHmac(params: JSONObject): String {
        val algorithm = str(params, "algorithm").ifEmpty { "SHA256" }.uppercase(Locale.ROOT)
        val jca = when (algorithm) {
            "MD5" -> "HmacMD5"
            "SHA1", "SHA-1" -> "HmacSHA1"
            "SHA384", "SHA-384" -> "HmacSHA384"
            "SHA512", "SHA-512" -> "HmacSHA512"
            else -> "HmacSHA256"
        }
        return runCatching {
            val mac = Mac.getInstance(jca)
            mac.init(SecretKeySpec(str(params, "key").toByteArray(Charsets.UTF_8), jca))
            mac.doFinal(str(params, "text").toByteArray(Charsets.UTF_8)).joinToString("") { "%02x".format(Locale.US, it) }
        }.getOrDefault("")
    }

    private fun cryptoAes(params: JSONObject): String {
        val text = str(params, "text")
        val keyText = str(params, "key")
        val ivText = str(params, "iv")
        val decrypt = bool(params, "decrypt")
        val inputEncoding = str(params, "inputEncoding").ifEmpty { "hex" }
        val keyEncoding = str(params, "keyEncoding").ifEmpty { inputEncoding }
        val ivEncoding = str(params, "ivEncoding").ifEmpty { inputEncoding }
        val outputEncoding = str(params, "outputEncoding").ifEmpty { "utf8" }
        val mode = str(params, "mode").ifEmpty { "CBC" }.uppercase(Locale.ROOT)
        val input = decodeCryptoData(text, inputEncoding) ?: return ""
        val key = decodeCryptoData(keyText, keyEncoding) ?: return ""
        val iv = decodeCryptoData(ivText, ivEncoding) ?: return ""
        if (iv.size < 16) return ""
        val finalKey = if (key.size == 16 || key.size == 24 || key.size == 32) key else keyText.toByteArray(Charsets.UTF_8)
        if (finalKey.size != 16 && finalKey.size != 24 && finalKey.size != 32) return ""
        return runCatching {
            val transformation = if (mode == "ECB") "AES/ECB/PKCS5Padding" else "AES/CBC/PKCS5Padding"
            val cipher = Cipher.getInstance(transformation)
            val keySpec = SecretKeySpec(finalKey, "AES")
            val op = if (decrypt) Cipher.DECRYPT_MODE else Cipher.ENCRYPT_MODE
            if (mode == "ECB") cipher.init(op, keySpec)
            else cipher.init(op, keySpec, IvParameterSpec(iv.copyOfRange(0, 16)))
            encodeCryptoData(cipher.doFinal(input), outputEncoding)
        }.getOrDefault("")
    }

    private fun cryptoGzip(params: JSONObject): Any {
        val raw = str(params, "text").toByteArray(Charsets.UTF_8)
        if (raw.isEmpty() || raw.size > 4 * 1024 * 1024) return JSONObject().put("error", "压缩内容为空或超过 4 MB")
        return runCatching {
            val deflater = Deflater()
            deflater.setInput(raw)
            deflater.finish()
            val out = ByteArrayOutputStream()
            val buffer = ByteArray(16 * 1024)
            while (!deflater.finished()) {
                val count = deflater.deflate(buffer)
                if (count <= 0) break
                out.write(buffer, 0, count)
            }
            deflater.end()
            Base64.encodeToString(out.toByteArray(), Base64.NO_WRAP)
        }.getOrElse { JSONObject().put("error", "gzip 压缩失败") }
    }

    private fun cryptoRsa(params: JSONObject): Any {
        val keyString = str(params, "key")
        val text = str(params, "text")
        val decrypt = bool(params, "decrypt")
        if (keyString.isEmpty() || text.isEmpty()) return JSONObject().put("error", "RSA 参数无效")
        val input = decodeBase64(text) ?: text.toByteArray(Charsets.UTF_8)
        val isPrivate = keyString.contains("PRIVATE KEY")
        val pem = keyString
            .replace("-----BEGIN PUBLIC KEY-----", "")
            .replace("-----END PUBLIC KEY-----", "")
            .replace("-----BEGIN PRIVATE KEY-----", "")
            .replace("-----END PRIVATE KEY-----", "")
            .replace("-----BEGIN RSA PUBLIC KEY-----", "")
            .replace("-----END RSA PUBLIC KEY-----", "")
            .replace("-----BEGIN RSA PRIVATE KEY-----", "")
            .replace("-----END RSA PRIVATE KEY-----", "")
            .replace("\r", "")
            .replace("\n", "")
            .trim()
        val der = decodeBase64(pem) ?: return JSONObject().put("error", "RSA 密钥不是有效 PEM")
        return runCatching {
            val cipher = Cipher.getInstance("RSA/ECB/PKCS1Padding")
            val op = if (decrypt) Cipher.DECRYPT_MODE else Cipher.ENCRYPT_MODE
            if (isPrivate) {
                val key: PrivateKey = KeyFactory.getInstance("RSA").generatePrivate(PKCS8EncodedKeySpec(der))
                cipher.init(op, key)
            } else {
                val key: PublicKey = KeyFactory.getInstance("RSA").generatePublic(X509EncodedKeySpec(der))
                cipher.init(op, key)
            }
            Base64.encodeToString(cipher.doFinal(input), Base64.NO_WRAP)
        }.getOrElse { JSONObject().put("error", if (decrypt) "RSA 解密失败" else "RSA 加密失败") }
    }

    private fun hexToData(text: String): ByteArray? {
        val clean = text.trim()
        if (clean.length % 2 != 0) return null
        val out = ByteArray(clean.length / 2)
        for (i in out.indices) {
            val hi = Character.digit(clean[i * 2], 16)
            val lo = Character.digit(clean[i * 2 + 1], 16)
            if (hi < 0 || lo < 0) return null
            out[i] = ((hi shl 4) or lo).toByte()
        }
        return out
    }

    private fun decodeBase64(text: String): ByteArray? = runCatching {
        Base64.decode(text, Base64.DEFAULT)
    }.getOrNull()

    private fun str(obj: JSONObject, key: String): String {
        val value = obj.opt(key) ?: return ""
        if (value == JSONObject.NULL) return ""
        return if (value is String) value else value.toString()
    }

    private fun num(obj: JSONObject, key: String): Double {
        val value = obj.opt(key) ?: return 0.0
        return when (value) {
            is Number -> value.toDouble()
            is String -> value.toDoubleOrNull() ?: 0.0
            else -> 0.0
        }
    }

    private fun bool(obj: JSONObject, key: String): Boolean {
        val value = obj.opt(key) ?: return false
        return when (value) {
            is Boolean -> value
            is Number -> value.toInt() != 0
            is String -> value == "true" || value == "1"
            else -> false
        }
    }

    companion object {
        const val DEFAULT_UA =
            "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 Mobile/15E148 Safari/604.1"

        /** 将 bridge.handle 的返回序列化为 JS `JSON.parse` 可接受的 JSON 字符串。 */
        fun toJson(value: Any?): String {
            return when (value) {
                null -> "null"
                JSONObject.NULL -> "null"
                is String -> JSONObject.quote(value)
                is Boolean -> value.toString()
                is Number -> value.toString()
                is JSONObject, is JSONArray -> value.toString()
                else -> JSONObject.quote(value.toString())
            }
        }
    }
}