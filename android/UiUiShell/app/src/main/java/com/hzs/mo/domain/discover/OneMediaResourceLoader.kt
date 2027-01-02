package com.hzs.mo.domain.discover

import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.URI
import java.net.URL
import java.net.URLDecoder
import java.net.URLEncoder
import java.security.SecureRandom
import java.security.cert.X509Certificate
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import javax.crypto.Cipher
import javax.crypto.spec.SecretKeySpec
import javax.net.ssl.HostnameVerifier
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.SSLContext
import javax.net.ssl.TrustManager
import javax.net.ssl.X509TrustManager

/**
 * ONE 媒体资源加载器（对齐 iOS 0.13.0 OneHLSProxy / AVURLAssetResourceLoader 能力）：
 *  - 本机 127.0.0.1 回环代理，把 ONE 的直链/HLS 交给播放器；
 *  - 注入 UA/Accept/Referer，透传 Range 实现断点与拖动；
 *  - 代理侧接受自签证书（仅本代理连接使用），播放器只需连本机明文回环；
 *  - HLS 清单内相对/绝对分片、EXT-X-KEY / EXT-X-MAP URI 全部改写到回环代理；
 *  - 对齐 iOS OneHLSDecryptor：清单/分片为默认 AES-128-ECB 密文时在回环侧解密为明文，
 *    已明文的 #EXTM3U / 0x47 TS / ftyp·moof MP4 直接透传，不二次解密；
 *  - 解密后的清单/分片写入 64MB LRU 缓存，重复请求与拖动直接命中。
 */
class OneMediaResourceLoader : AutoCloseable {
    private val running = AtomicBoolean(true)
    private val server = ServerSocket(0, 32, InetAddress.getByName("127.0.0.1"))
    private val executor: ExecutorService = Executors.newCachedThreadPool { runnable ->
        Thread(runnable, "one-media-loader").apply { isDaemon = true }
    }
    val port: Int = server.localPort
    private val headerTable = ConcurrentHashMap<String, Map<String, String>>()
    private val tokenSeq = AtomicLong(0)
    private val cacheLock = Any()
    private val cache = object : LinkedHashMap<String, ByteArray>(64, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, ByteArray>?): Boolean = false
    }
    private var cacheBytes = 0L

    init {
        executor.execute {
            while (running.get()) {
                try {
                    val client = server.accept()
                    executor.execute { handleClient(client) }
                } catch (_: Throwable) {
                    if (!running.get()) break
                }
            }
        }
    }

    fun proxyUrl(original: String): String {
        val encoded = URLEncoder.encode(original, "UTF-8")
        return "http://127.0.0.1:$port/one?u=$encoded"
    }

    /** 带上游请求头的回环地址：115/PikPak 的 Cookie、UA、Referer 在代理侧统一注入，避免 MediaPlayer 丢头。 */
    fun proxyUrl(original: String, upstreamHeaders: Map<String, String>): String {
        if (upstreamHeaders.isEmpty()) return proxyUrl(original)
        val encoded = URLEncoder.encode(original, "UTF-8")
        val token = "h" + tokenSeq.incrementAndGet()
        headerTable[token] = upstreamHeaders.toMap()
        return "http://127.0.0.1:$port/one?u=$encoded&h=$token"
    }

    private fun handleClient(client: Socket) {
        client.use { socket ->
            socket.soTimeout = 15000
            val input = BufferedInputStream(socket.getInputStream())
            val requestLine = readLine(input) ?: return
            val parts = requestLine.split(' ')
            if (parts.size < 2) return
            val method = parts[0].uppercase()
            val path = parts[1]
            val headers = LinkedHashMap<String, String>()
            while (true) {
                val line = readLine(input) ?: break
                if (line.isEmpty()) break
                val colon = line.indexOf(':')
                if (colon > 0) headers[line.substring(0, colon).trim()] = line.substring(colon + 1).trim()
            }
            val output = BufferedOutputStream(socket.getOutputStream())
            if (!path.startsWith("/one?u=")) {
                writeStatus(output, 404, "Not Found", emptyMap(), null)
                return
            }
            val encoded = path.substringAfter("u=").substringBefore('&')
            val target = URLDecoder.decode(encoded, "UTF-8")
            val token = path.substringAfter("&h=", "").substringBefore('&')
            val upstream = if (token.isNotBlank()) headerTable[token].orEmpty() else emptyMap()
            proxyTarget(method, target, headers, output, upstream)
            output.flush()
        }
    }

    private fun proxyTarget(
        method: String,
        target: String,
        requestHeaders: Map<String, String>,
        output: BufferedOutputStream,
        upstreamHeaders: Map<String, String> = emptyMap(),
    ) {
        var connection: HttpURLConnection? = null
        var reusable = false
        val pathNoQuery = target.substringBefore('?').lowercase()
        try {
            connection = openTrusting(target)
            connection.instanceFollowRedirects = true
            connection.connectTimeout = 8000
            connection.readTimeout = 15000
            connection.requestMethod = if (method == "HEAD") "HEAD" else "GET"
            connection.setRequestProperty("User-Agent", OneMediaPlayback.DEFAULT_MEDIA_UA)
            connection.setRequestProperty("Accept", "*/*")
            connection.setRequestProperty("Accept-Encoding", "identity")
            for ((key, value) in upstreamHeaders) {
                if (key.equals("Host", true) || key.equals("Content-Length", true) || key.equals("Range", true)) continue
                connection.setRequestProperty(key, value)
            }
            val range = requestHeaders["Range"]
            // .ts 分片需要完整密文做 AES 解密，Range 由代理在解密/缓存后本地切片；
            // .m3u8 清单永不带 Range。
            val forwardRange = range?.takeIf { !pathNoQuery.endsWith(".ts") && !pathNoQuery.endsWith(".m3u8") }
            forwardRange?.let { connection.setRequestProperty("Range", it) }
            val status = connection.responseCode
            val contentType = connection.contentType ?: ""
            val isHls = pathNoQuery.endsWith(".m3u8") || contentType.contains("mpegurl", ignoreCase = true)
            if (isHls && method != "HEAD") {
                if (status !in 200..299) {
                    writeStatus(output, 502, "Bad Gateway", emptyMap(), null)
                    return
                }
                val raw = readAll(connection.inputStream, HLS_LIMIT)
                reusable = true
                val plain = OneHlsCrypto.plainOrDecrypted(raw, isManifest = true)
                if (plain == null) {
                    writeStatus(output, 502, "Bad Gateway", emptyMap(), null)
                    return
                }
                synchronized(cacheLock) { cachePutLocked("manifest\n$target", plain) }
                val text = String(plain, Charsets.UTF_8)
                val rewritten = rewriteManifest(text, target, upstreamHeaders).toByteArray(Charsets.UTF_8)
                writeStatus(output, 200, "OK", mapOf(
                    "Content-Type" to "application/vnd.apple.mpegurl",
                    "Content-Length" to rewritten.size.toString(),
                    "Accept-Ranges" to "bytes",
                    "Cache-Control" to "no-store",
                ), rewritten)
                return
            }
            val segmentLike = pathNoQuery.endsWith(".ts") ||
                (pathNoQuery.endsWith(".m4s") && range == null) ||
                contentType.contains("video/mp2t", ignoreCase = true)
            if (segmentLike && method != "HEAD" && status in 200..299) {
                val cached = synchronized(cacheLock) { cache[target] }
                val raw = cached ?: readAll(connection.inputStream, SEGMENT_LIMIT).also { reusable = true }
                val plain = OneHlsCrypto.plainOrDecrypted(raw, isManifest = false) ?: raw
                if (cached == null) synchronized(cacheLock) { cachePutLocked(target, plain) }
                val type = if (contentType.isBlank() || contentType.contains("octet-stream")) "video/mp2t" else contentType
                val selected = sliceForRange(plain, range)
                if (range != null && selected == null) {
                    writeStatus(output, 416, "Range Not Satisfiable", mapOf(
                        "Content-Range" to "bytes */${plain.size}",
                    ), null)
                    return
                }
                val headersOut = linkedMapOf(
                    "Content-Type" to type,
                    "Accept-Ranges" to "bytes",
                    "Cache-Control" to "public, max-age=3600",
                )
                if (selected != null) {
                    headersOut["Content-Range"] = "bytes ${selected.first.first}-${selected.first.last}/${plain.size}"
                    headersOut["Content-Length"] = selected.second.size.toString()
                    writeStatus(output, 206, "Partial Content", headersOut, selected.second)
                } else {
                    headersOut["Content-Length"] = plain.size.toString()
                    writeStatus(output, 200, "OK", headersOut, plain)
                }
                return
            }
            val statusText = when (status) {
                200 -> "OK"
                206 -> "Partial Content"
                301, 302, 303, 307, 308 -> "Redirect"
                416 -> "Range Not Satisfiable"
                else -> "Error"
            }
            val responseHeaders = LinkedHashMap<String, String>()
            responseHeaders["Content-Type"] = contentType.ifEmpty { "application/octet-stream" }
            responseHeaders["Accept-Ranges"] = "bytes"
            connection.getHeaderField("Content-Length")?.let { responseHeaders["Content-Length"] = it }
            connection.getHeaderField("Content-Range")?.let { responseHeaders["Content-Range"] = it }
            connection.getHeaderField("Last-Modified")?.let { responseHeaders["Last-Modified"] = it }
            writeStatus(output, status, statusText, responseHeaders, null)
            if (method == "HEAD") return
            val stream: InputStream? = if (status in 200..299) connection.inputStream else connection.errorStream
            if (stream != null) {
                stream.use { copy(it, output) }
            }
        } catch (_: Throwable) {
            runCatching { writeStatus(output, 502, "Bad Gateway", emptyMap(), null) }
        } finally {
            if (!reusable) connection?.disconnect()
        }
    }

    private fun cachePutLocked(key: String, data: ByteArray) {
        if (data.isEmpty() || data.size > 24 * 1024 * 1024) return
        cache[key]?.let { cacheBytes -= it.size }
        cache[key] = data
        cacheBytes += data.size
        val it = cache.entries.iterator()
        while (cacheBytes > 64L * 1024L * 1024L && it.hasNext()) {
            val entry = it.next()
            if (entry.key == key) continue
            cacheBytes -= entry.value.size
            it.remove()
        }
    }

    private fun readAll(input: InputStream, limit: Int): ByteArray {
        input.use { stream ->
            val out = ByteArrayOutputStream()
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val read = stream.read(buffer)
                if (read < 0) break
                if (out.size() + read > limit) throw java.io.IOException("response too large")
                out.write(buffer, 0, read)
            }
            return out.toByteArray()
        }
    }

    private fun sliceForRange(data: ByteArray, range: String?): Pair<IntRange, ByteArray>? {
        if (range.isNullOrBlank()) return null
        val spec = range.trim().lowercase().removePrefix("bytes=").substringBefore(',')
        val parts = spec.split('-', limit = 2)
        if (parts.size != 2 || data.isEmpty()) return null
        val start: Int
        val end: Int
        if (parts[0].isBlank()) {
            val suffix = parts[1].trim().toIntOrNull() ?: return null
            if (suffix <= 0) return null
            start = maxOf(0, data.size - suffix)
            end = data.size - 1
        } else {
            start = (parts[0].trim().toIntOrNull() ?: return null).coerceAtLeast(0)
            end = if (parts[1].isBlank()) data.size - 1 else (parts[1].trim().toIntOrNull() ?: return null).coerceIn(start, data.size - 1)
        }
        if (start >= data.size || end < start) return null
        return (start..end) to data.copyOfRange(start, end + 1)
    }

    /** HLS 清单改写：所有 URI（分片/子清单/密钥/MAP）都回到本机代理，避免相对路径直连源站。 */
    private fun proxyFor(url: String, headers: Map<String, String>): String =
        if (headers.isEmpty()) proxyUrl(url) else proxyUrl(url, headers)

    fun rewriteManifest(text: String, baseUrl: String, upstreamHeaders: Map<String, String> = emptyMap()): String {
        val out = StringBuilder()
        val lines = text.split('\n')
        for (line in lines) {
            val trimmed = line.trim()
            if (trimmed.isEmpty()) {
                out.append(line).append('\n')
                continue
            }
            if (trimmed.startsWith("#")) {
                out.append(rewriteTagUri(line, baseUrl, upstreamHeaders)).append('\n')
            } else {
                out.append(proxyFor(resolveUrl(baseUrl, trimmed), upstreamHeaders)).append('\n')
            }
        }
        return out.toString()
    }

    private fun rewriteTagUri(line: String, baseUrl: String, upstreamHeaders: Map<String, String>): String {
        val regex = Regex("""URI="([^"]+)"""")
        return regex.replace(line) { match ->
            val raw = match.groupValues[1]
            "URI=\"" + proxyFor(resolveUrl(baseUrl, raw), upstreamHeaders) + "\""
        }
    }

    private fun resolveUrl(base: String, reference: String): String {
        return runCatching { URI(base).resolve(reference).toString() }.getOrDefault(reference)
    }

    private fun openTrusting(target: String): HttpURLConnection {
        val url = URL(target)
        val connection = url.openConnection() as HttpURLConnection
        if (connection is HttpsURLConnection) {
            val trustAll = object : X509TrustManager {
                override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) {}
                override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) {}
                override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
            }
            val context = SSLContext.getInstance("TLS")
            context.init(null, arrayOf<TrustManager>(trustAll), SecureRandom())
            connection.sslSocketFactory = context.socketFactory
            connection.hostnameVerifier = HostnameVerifier { _, _ -> true }
        }
        return connection
    }

    private fun writeStatus(
        output: BufferedOutputStream,
        code: Int,
        reason: String,
        headers: Map<String, String>,
        body: ByteArray?,
    ) {
        val builder = StringBuilder("HTTP/1.1 ").append(code).append(' ').append(reason).append("\r\n")
        builder.append("Connection: close\r\n")
        for ((key, value) in headers) builder.append(key).append(": ").append(value).append("\r\n")
        if (body != null && !headers.containsKey("Content-Length")) {
            builder.append("Content-Length: ").append(body.size).append("\r\n")
        }
        builder.append("\r\n")
        output.write(builder.toString().toByteArray(Charsets.ISO_8859_1))
        if (body != null) output.write(body)
    }

    private fun copy(input: InputStream, output: BufferedOutputStream) {
        val buffer = ByteArray(64 * 1024)
        while (true) {
            val read = input.read(buffer)
            if (read <= 0) break
            output.write(buffer, 0, read)
        }
    }

    private fun readLine(input: InputStream): String? {
        val bytes = ByteArrayOutputStream()
        while (true) {
            val b = input.read()
            if (b < 0) return if (bytes.size() == 0) null else bytes.toString("ISO-8859-1")
            if (b == '\n'.code) break
            if (b != '\r'.code) bytes.write(b)
            if (bytes.size() > 16 * 1024) return null
        }
        return bytes.toString("ISO-8859-1")
    }

    override fun close() {
        if (!running.compareAndSet(true, false)) return
        runCatching { server.close() }
        executor.shutdownNow()
    }

    companion object {
        private const val HLS_LIMIT = 8 * 1024 * 1024
        private const val SEGMENT_LIMIT = 24 * 1024 * 1024
    }
}

/**
 * 对齐 iOS OneHLSProxy.swift 的 OneHLSDecryptor：
 *  - 默认密钥 `saIZXc4yMvq0Iz56`（16 字节）做 AES-128-ECB/PKCS5；
 *  - 明文清单 #EXTM3U / 明文 TS 0x47 / 明文 MP4 ftyp·moof·mdat·styp·sidx 直接透传；
 *  - 非 16 倍数的分片视为明文；解密失败返回 null 由代理回 502。
 */
object OneHlsCrypto {
    private const val BUILTIN_KEY = "saIZXc4yMvq0Iz56"

    fun decrypt(data: ByteArray, keyText: String = BUILTIN_KEY): ByteArray? {
        if (data.isEmpty() || data.size % 16 != 0) return null
        return runCatching {
            val cipher = Cipher.getInstance("AES/ECB/PKCS5Padding")
            val keyBytes = keyText.toByteArray(Charsets.UTF_8)
            val normalized = if (keyBytes.size == 16) keyBytes else BUILTIN_KEY.toByteArray(Charsets.UTF_8)
            cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(normalized, "AES"))
            cipher.doFinal(data)
        }.getOrNull()
    }

    fun plainOrDecrypted(data: ByteArray, isManifest: Boolean): ByteArray? {
        if (data.isEmpty()) return null
        if (isManifest) {
            val text = String(data, Charsets.UTF_8).trim()
            if (text.startsWith("#EXTM3U")) return data
            val decrypted = decrypt(data) ?: return null
            val plainText = String(decrypted, Charsets.UTF_8).trim()
            return if (plainText.startsWith("#EXTM3U") || plainText.contains("#EXTINF") || plainText.contains("#EXT-X-")) decrypted else null
        }
        if (isPlainMedia(data)) return data
        val decrypted = decrypt(data) ?: return null
        return if (isPlainMedia(decrypted)) decrypted else data
    }

    private fun isPlainMedia(data: ByteArray): Boolean {
        if (data.isEmpty()) return false
        if ((data[0].toInt() and 0xFF) == 0x47) return true
        if (data.size >= 8) {
            val sig = String(data, 4, 4, Charsets.US_ASCII)
            if (sig in listOf("ftyp", "styp", "moof", "moov", "mdat", "sidx")) return true
        }
        return false
    }
}
