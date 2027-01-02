package com.hzs.mo.data.box

import android.content.Context
import android.graphics.BitmapFactory
import android.util.Base64
import org.json.JSONArray
import com.hzs.mo.data.AtomicCacheWriter
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.OutputStream
import java.net.HttpURLConnection
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.URI
import java.net.URL
import java.net.URLDecoder
import java.net.URLEncoder
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger
import javax.crypto.Cipher
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * BOX 图片桥（对齐 MOM 0.12.1 MOMBox/BOXData.swift 的 BOXImageRef / BOXImageLoader）：
 *  - 支持 `webox:image:` 封装：url、headers、decode{algorithm,key,iv,padding}、fallbacks；
 *  - 下载带请求头，AES-CBC 解密（key/iv 支持 hex、Base64、UTF-8）；
 *  - 直接写入 CoverCache 的磁盘目标文件，native 侧按本地路径渲染。
 */
object BoxImageSupport {
    private const val MAX_IMAGE_BYTES = 8 * 1024 * 1024

    fun isBoxImage(raw: String): Boolean = raw.trim().startsWith("webox:image:")

    fun urlOf(raw: String): String {
        val value = raw.trim()
        if (!value.startsWith("webox:image:")) return value
        val json = value.removePrefix("webox:image:")
        return runCatching { JSONObject(json).optString("url") }.getOrDefault("")
    }

    fun load(context: Context, raw: String, targetFile: File): Boolean {
        if (targetFile.isFile && targetFile.length() > 32L) return true
        val value = raw.trim()
        if (value.isEmpty()) return false
        val chain = ArrayList<String>()
        if (value.startsWith("webox:image:")) {
            val ref = runCatching { JSONObject(value.removePrefix("webox:image:")) }.getOrNull() ?: return false
            val direct = ref.optString("url").trim()
            if (direct.isNotEmpty()) chain.add(direct)
            val fallbacks = ref.optJSONArray("fallbacks")
            if (fallbacks != null) {
                for (i in 0 until fallbacks.length()) {
                    val entry = fallbacks.opt(i)
                    when (entry) {
                        is String -> if (entry.isNotBlank()) chain.add(entry)
                        is JSONObject -> if (entry.optString("url").isNotBlank()) chain.add("webox:image:" + entry.toString()) else Unit
                    }
                }
            }
            val headers = headerMap(ref.optJSONObject("headers"))
            val decode = ref.optJSONObject("decode")
            for (candidate in chain) {
                if (candidate.startsWith("data:image/")) {
                    if (writeDataUrl(candidate, targetFile)) return true
                    continue
                }
                if (candidate.startsWith("webox:image:")) {
                    if (load(context, candidate, targetFile)) return true
                    continue
                }
                val bytes = download(candidate, headers) ?: continue
                val plain = if (decode != null) decrypt(bytes, decode) else bytes
                if (plain != null && writeImage(plain, targetFile)) return true
            }
            return false
        }
        val bytes = download(value, emptyMap()) ?: return false
        return writeImage(bytes, targetFile)
    }

    private fun headerMap(obj: JSONObject?): Map<String, String> {
        if (obj == null) return emptyMap()
        val out = LinkedHashMap<String, String>()
        for (key in obj.keys()) out[key] = obj.optString(key)
        return out
    }

    private fun writeDataUrl(dataUrl: String, targetFile: File): Boolean {
        val comma = dataUrl.indexOf(',')
        if (comma <= 0) return false
        val meta = dataUrl.substring(0, comma)
        val body = dataUrl.substring(comma + 1)
        val bytes = if (meta.contains(";base64", ignoreCase = true)) {
            runCatching { Base64.decode(body, Base64.DEFAULT) }.getOrNull()
        } else {
            runCatching { URLDecoder.decode(body, "UTF-8").toByteArray(Charsets.UTF_8) }.getOrNull()
        } ?: return false
        return writeImage(bytes, targetFile)
    }

    private fun download(url: String, headers: Map<String, String>): ByteArray? = runCatching {
        val connection = (URL(url).openConnection() as HttpURLConnection).apply {
            connectTimeout = 8000
            readTimeout = 12000
            instanceFollowRedirects = true
            setRequestProperty("User-Agent", "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 Mobile/15E148 Safari/604.1")
            setRequestProperty("Accept", "image/avif,image/webp,image/apng,image/*,*/*;q=0.8")
            for ((key, value) in headers) setRequestProperty(key, value)
        }
        try {
            if (connection.responseCode !in 200..299) return null
            val length = connection.contentLength.toLong()
            if (length > MAX_IMAGE_BYTES) return null
            val out = ByteArrayOutputStream()
            connection.inputStream.use { input ->
                val buffer = ByteArray(8192)
                while (true) {
                    val read = input.read(buffer)
                    if (read < 0) break
                    out.write(buffer, 0, read)
                    if (out.size() > MAX_IMAGE_BYTES) return null
                }
            }
            out.toByteArray().takeIf { it.isNotEmpty() }
        } finally {
            connection.disconnect()
        }
    }.getOrNull()

    private fun decrypt(data: ByteArray, decode: JSONObject): ByteArray? = runCatching {
        if (!decode.optString("algorithm").equals("aes-cbc", ignoreCase = true)) return null
        val key = keyBytes(decode.optString("key")) ?: return null
        val iv = keyBytes(decode.optString("iv")) ?: return null
        if (iv.size != 16) return null
        val transformation = "AES/CBC/PKCS5Padding"
        val cipher = Cipher.getInstance(transformation)
        cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), IvParameterSpec(iv))
        cipher.doFinal(data)
    }.getOrNull()

    private fun keyBytes(raw: String): ByteArray? {
        var clean = raw.trim()
        if (clean.lowercase(Locale.ROOT).startsWith("0x")) clean = clean.substring(2)
        if (clean.isEmpty()) return null
        if (clean.length % 2 == 0 && clean.all { it.code in 48..57 || it.code in 65..70 || it.code in 97..102 }) {
            return clean.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
        }
        val decoded = runCatching { Base64.decode(clean, Base64.DEFAULT) }.getOrNull()
        if (decoded != null && (decoded.size == 16 || decoded.size == 24 || decoded.size == 32)) return decoded
        return clean.toByteArray(Charsets.UTF_8)
    }

    private fun writeImage(bytes: ByteArray, targetFile: File): Boolean {
        if (bytes.size < 32 || bytes.size > MAX_IMAGE_BYTES) return false
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return false
        AtomicCacheWriter.writeBytes(targetFile, bytes)
        return true
    }
}

/**
 * BOX / Hub 内存 HLS 与带头请求本地回环网关（第六十四轮重写，对齐 iOS HubHLSGateway 核心链路）：
 *  - 主播放列表、嵌套子播放列表、`#EXT-X-KEY` / `#EXT-X-MAP` / `#EXT-X-MEDIA` URI、分片全部经 127.0.0.1 递归重写；
 *  - 子播放列表与伪装成 octet-stream 的 m3u8 通过内容嗅探识别，避免只看扩展名时切换码率/多级列表失败；
 *  - 跨域/跨协议 3xx 手动跟随并保留最终重定向地址作为相对路径基准；
 *  - 分片透传 Range / 206 / Content-Range / Accept-Ranges，支持 HEAD 探测；上游错误原样回传，不再静默断开；
 *  - 只绑定 127.0.0.1，随机端口；会话按 token 隔离，进程结束即失效；短时缓存重写后的播放列表减少重复探测。
 */
object BoxLoopbackGateway {
    private data class Session(
        val url: String,
        val manifest: String,
        val baseUrl: String,
        val headers: Map<String, String>,
    )

    private data class CachedPlaylist(val text: String, val createdAtMs: Long)

    private const val MAX_PLAYLIST_BYTES = 2 * 1024 * 1024
    private const val PLAYLIST_CACHE_TTL_MS = 15_000L
    private val tokenSequence = AtomicInteger(0)

    @Volatile private var started = false
    private var server: ServerSocket? = null
    private val sessions = ConcurrentHashMap<String, Session>()
    private val playlistCache = ConcurrentHashMap<String, CachedPlaylist>()
    private val executor: ExecutorService = Executors.newCachedThreadPool { runnable ->
        Thread(runnable, "box-loopback").apply { isDaemon = true }
    }

    fun register(url: String, manifest: String, baseUrl: String, headers: Map<String, String>): String {
        ensureStarted()
        val cleanUrl = url.trim()
        val cleanManifest = manifest.trim()
        if (cleanUrl.isEmpty() && cleanManifest.isEmpty()) return ""
        val port = server?.localPort ?: return cleanUrl
        val token = "b" + System.nanoTime().toString(36) +
            Integer.toHexString((cleanUrl + cleanManifest + tokenSequence.incrementAndGet()).hashCode())
        sessions[token] = Session(
            url = cleanUrl,
            manifest = cleanManifest,
            baseUrl = normalizeBase(baseUrl.ifBlank { cleanUrl }),
            headers = sanitizeHeaders(headers),
        )
        if (sessions.size > 96) {
            val overflow = sessions.keys.take(sessions.size - 64)
            for (key in overflow) sessions.remove(key)
        }
        return if (cleanManifest.isNotBlank()) {
            "http://127.0.0.1:$port/box/$token/index.m3u8"
        } else {
            "http://127.0.0.1:$port/box/$token/stream"
        }
    }

    private fun ensureStarted() {
        if (started) return
        synchronized(this) {
            if (started) return
            try {
                val socket = ServerSocket(0, 64, InetAddress.getByName("127.0.0.1"))
                server = socket
                started = true
                Thread({
                    while (!socket.isClosed) {
                        val client = runCatching { socket.accept() }.getOrNull() ?: break
                        executor.execute { handle(client) }
                    }
                }, "box-loopback-accept").apply { isDaemon = true }.start()
            } catch (_: Exception) {
                started = false
            }
        }
    }

    private fun handle(client: Socket) {
        client.use { socket ->
            var output: OutputStream? = null
            try {
                socket.soTimeout = 20000
                val input = BufferedInputStream(socket.getInputStream())
                val requestLine = readLine(input) ?: return
                val parts = requestLine.split(' ')
                val method = parts.getOrNull(0).orEmpty().uppercase(Locale.ROOT)
                val path = parts.getOrNull(1).orEmpty()
                val requestHeaders = LinkedHashMap<String, String>()
                while (true) {
                    val line = readLine(input) ?: break
                    if (line.isEmpty()) break
                    val colon = line.indexOf(':')
                    if (colon > 0) requestHeaders[line.substring(0, colon).trim().lowercase(Locale.ROOT)] =
                        line.substring(colon + 1).trim()
                }
                output = socket.getOutputStream()
                val headOnly = method == "HEAD"
                // 第六十四轮修正：只按 URL 路径段精确匹配路由，不能对整条带查询的 path 做 contains，
                // 否则 /res?u=https://host/stream/seg.ts 会被误判成 /stream 路由。
                val routePath = path.substringBefore('?')
                val segments = routePath.split('/')
                val route = if (segments.size == 4 && segments[0].isEmpty() && segments[1] == "box" && segments[2].isNotEmpty()) {
                    segments[3]
                } else {
                    ""
                }
                when (route) {
                    "index.m3u8" -> serveInlineManifest(path, output, headOnly)
                    "stream" -> serveStream(path, requestHeaders, output, headOnly)
                    "playlist" -> servePlaylist(path, requestHeaders, output, headOnly)
                    "seg", "res" -> serveResource(path, requestHeaders, output, headOnly)
                    else -> writeResponse(output, 404, "Not Found", "text/plain", "not found".toByteArray(), emptyMap(), headOnly)
                }
            } catch (_: Exception) {
                val out = output ?: return
                runCatching {
                    writeResponse(out, 502, "Bad Gateway", "text/plain", "gateway error".toByteArray(), emptyMap(), false)
                }
            }
        }
    }

    private fun serveInlineManifest(path: String, output: OutputStream, headOnly: Boolean) {
        val token = path.removePrefix("/box/").substringBefore('/')
        val session = sessions[token]
        if (session == null) {
            writeResponse(output, 404, "Not Found", "text/plain", "no session".toByteArray(), emptyMap(), headOnly)
            return
        }
        val port = server?.localPort ?: return
        val body = rewritePlaylist(session.manifest, session.baseUrl.ifBlank { session.url }, port, token)
            .toByteArray(Charsets.UTF_8)
        writeResponse(output, 200, "OK", "application/vnd.apple.mpegurl", body, emptyMap(), headOnly)
    }

    private fun serveStream(path: String, requestHeaders: Map<String, String>, output: OutputStream, headOnly: Boolean) {
        val token = path.removePrefix("/box/").substringBefore('/')
        val session = sessions[token]
        if (session == null) {
            writeResponse(output, 404, "Not Found", "text/plain", "no session".toByteArray(), emptyMap(), headOnly)
            return
        }
        proxy(session.url, token, session, requestHeaders, output, headOnly, rewritePlaylists = true)
    }

    private fun servePlaylist(path: String, requestHeaders: Map<String, String>, output: OutputStream, headOnly: Boolean) {
        val token = path.removePrefix("/box/").substringBefore('/')
        val session = sessions[token]
        if (session == null) {
            writeResponse(output, 404, "Not Found", "text/plain", "no session".toByteArray(), emptyMap(), headOnly)
            return
        }
        val url = queryParameter(path, "u")
        if (url.isBlank()) return writeResponse(output, 400, "Bad Request", "text/plain", "missing url".toByteArray(), emptyMap(), headOnly)
        val cached = playlistCache[url]
        if (cached != null && System.currentTimeMillis() - cached.createdAtMs <= PLAYLIST_CACHE_TTL_MS) {
            return writeResponse(output, 200, "OK", "application/vnd.apple.mpegurl", cached.text.toByteArray(Charsets.UTF_8), emptyMap(), headOnly)
        }
        val port = server?.localPort ?: return
        val fetched = fetchPlaylist(url, session, requestHeaders)
        if (fetched == null) {
            writeResponse(output, 502, "Bad Gateway", "text/plain", "playlist fetch failed".toByteArray(), emptyMap(), headOnly)
            return
        }
        val rewritten = rewritePlaylist(fetched.first, fetched.second, port, token)
        rememberPlaylist(url, rewritten)
        writeResponse(output, 200, "OK", "application/vnd.apple.mpegurl", rewritten.toByteArray(Charsets.UTF_8), emptyMap(), headOnly)
    }

    private fun serveResource(path: String, requestHeaders: Map<String, String>, output: OutputStream, headOnly: Boolean) {
        val token = path.removePrefix("/box/").substringBefore('/')
        val session = sessions[token] ?: return writeResponse(output, 404, "Not Found", "text/plain", "no session".toByteArray(), emptyMap(), headOnly)
        val url = queryParameter(path, "u")
        if (url.isBlank()) return writeResponse(output, 400, "Bad Request", "text/plain", "missing url".toByteArray(), emptyMap(), headOnly)
        proxy(url, token, session, requestHeaders, output, headOnly, rewritePlaylists = true)
    }

    private fun proxy(
        url: String,
        token: String,
        session: Session,
        requestHeaders: Map<String, String>,
        output: OutputStream,
        headOnly: Boolean,
        rewritePlaylists: Boolean,
    ) {
        try {
            val opened = openWithRedirects(url, session.headers, requestHeaders, headOnly = false) ?: run {
                writeResponse(output, 502, "Bad Gateway", "text/plain", "connect failed".toByteArray(), emptyMap(), headOnly)
                return
            }
            val connection = opened.first
            val finalUrl = opened.second
            val status = connection.responseCode
            if (status !in 200..299) {
                val body = runCatching { connection.errorStream?.use { it.readBytes().take(4096).toByteArray() } }.getOrNull()
                    ?: "upstream $status".toByteArray()
                val headers = LinkedHashMap<String, String>()
                connection.getHeaderField("Content-Range")?.let { headers["Content-Range"] = it }
                connection.getHeaderField("Retry-After")?.let { headers["Retry-After"] = it }
                writeResponse(output, status, reasonFor(status), connection.contentType ?: "text/plain", body, headers, headOnly)
                connection.disconnect()
                return
            }
            val contentType = connection.getHeaderField("Content-Type") ?: "application/octet-stream"
            val rawInput = connection.inputStream
            val input = BufferedInputStream(rawInput, 32 * 1024)
            input.mark(16)
            val prefix = ByteArray(7)
            val prefixRead = runCatching { input.read(prefix) }.getOrDefault(-1)
            val prefixText = if (prefixRead > 0) String(prefix, 0, prefixRead, Charsets.ISO_8859_1) else ""
            val looksPlaylist = rewritePlaylists && (
                looksLikePlaylistUrl(finalUrl) ||
                    contentType.contains("mpegurl", ignoreCase = true) ||
                    contentType.contains("x-mpeg", ignoreCase = true) ||
                    prefixText.startsWith("#EXTM3U") ||
                    prefixText.startsWith("\uFEFF#EXT")
                )
            if (looksPlaylist && !headOnly) {
                input.reset()
                val limit = ByteArrayOutputStream()
                val chunk = ByteArray(16 * 1024)
                var total = 0
                while (true) {
                    val read = input.read(chunk)
                    if (read < 0) break
                    total += read
                    if (total > MAX_PLAYLIST_BYTES) break
                    limit.write(chunk, 0, read)
                }
                val text = limit.toString(Charsets.UTF_8.name()).trimStart('\uFEFF')
                val port = server?.localPort
                if (text.trimStart().startsWith("#EXTM3U") && port != null) {
                    val rewritten = rewritePlaylist(text, finalUrl, port, token)
                    rememberPlaylist(url, rewritten)
                    writeResponse(output, 200, "OK", "application/vnd.apple.mpegurl", rewritten.toByteArray(Charsets.UTF_8), emptyMap(), headOnly)
                    connection.disconnect()
                    return
                }
                // 不是真正的 m3u8：按普通资源透传已读取的字节。
                val headers = LinkedHashMap<String, String>()
                connection.getHeaderField("Content-Range")?.let { headers["Content-Range"] = it }
                connection.getHeaderField("Accept-Ranges")?.let { headers["Accept-Ranges"] = it }
                val body = limit.toByteArray()
                writeResponse(output, status, reasonFor(status), contentType, body, headers, headOnly)
                connection.disconnect()
                return
            }
            val headers = LinkedHashMap<String, String>()
            connection.getHeaderField("Content-Range")?.let { headers["Content-Range"] = it }
            connection.getHeaderField("Accept-Ranges")?.let { headers["Accept-Ranges"] = it } ?: headers.put("Accept-Ranges", "bytes")
            val contentLength = connection.getHeaderField("Content-Length")?.toLongOrNull()
            writeStreamingHeaders(output, status, reasonFor(status), contentType, contentLength, headers)
            if (!headOnly) {
                if (prefixRead > 0) output.write(prefix, 0, prefixRead)
                val chunk = ByteArray(32 * 1024)
                while (true) {
                    val read = input.read(chunk)
                    if (read < 0) break
                    output.write(chunk, 0, read)
                }
                output.flush()
            }
            runCatching { input.close() }
            connection.disconnect()
        } catch (_: Exception) {
            runCatching {
                writeResponse(output, 502, "Bad Gateway", "text/plain", "upstream error".toByteArray(), emptyMap(), headOnly)
            }
        }
    }

    private fun fetchPlaylist(url: String, session: Session, requestHeaders: Map<String, String>): Pair<String, String>? {
        return runCatching {
            val opened = openWithRedirects(url, session.headers, requestHeaders, headOnly = false, forceNoRange = true) ?: return null
            val connection = opened.first
            try {
                if (connection.responseCode !in 200..299) return null
                val input = connection.inputStream
                val out = ByteArrayOutputStream()
                val chunk = ByteArray(16 * 1024)
                var total = 0
                while (true) {
                    val read = input.read(chunk)
                    if (read < 0) break
                    total += read
                    if (total > MAX_PLAYLIST_BYTES) return null
                    out.write(chunk, 0, read)
                }
                out.toString(Charsets.UTF_8.name()).trimStart('\uFEFF') to opened.second
            } finally {
                connection.disconnect()
            }
        }.getOrNull()
    }

    private fun openWithRedirects(
        url: String,
        headers: Map<String, String>,
        requestHeaders: Map<String, String>,
        headOnly: Boolean,
        forceNoRange: Boolean = false,
    ): Pair<HttpURLConnection, String>? {
        var current = url
        for (attempt in 0..4) {
            val connection = runCatching { URL(current).openConnection() as HttpURLConnection }.getOrNull() ?: return null
            connection.instanceFollowRedirects = false
            connection.connectTimeout = 10000
            connection.readTimeout = 20000
            connection.requestMethod = if (headOnly) "HEAD" else "GET"
            connection.setRequestProperty("User-Agent", "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/131.0.0.0 Mobile Safari/537.36")
            connection.setRequestProperty("Accept", "*/*")
            connection.setRequestProperty("Accept-Encoding", "identity")
            for ((key, value) in headers) {
                if (key.equals("range", ignoreCase = true) || key.equals("accept-encoding", ignoreCase = true)) continue
                runCatching { connection.setRequestProperty(key, value) }
            }
            if (!forceNoRange) {
                requestHeaders["range"]?.let { runCatching { connection.setRequestProperty("Range", it) } }
            }
            val status = runCatching { connection.responseCode }.getOrNull() ?: run {
                connection.disconnect()
                return null
            }
            if (status in listOf(301, 302, 303, 307, 308)) {
                val location = connection.getHeaderField("Location")
                connection.disconnect()
                if (location.isNullOrBlank()) return null
                current = resolve(current, location.trim())
                continue
            }
            return connection to current
        }
        return null
    }

    private fun rewritePlaylist(text: String, baseUrl: String, port: Int, token: String): String {
        val out = StringBuilder(text.length + 256)
        val base = normalizeBase(baseUrl)
        for (rawLine in text.lines()) {
            val line = rawLine.trim()
            if (line.isEmpty()) continue
            if (line.startsWith("#")) {
                // 对齐 iOS HubHLSGateway：Content Steering 与广告 DATERANGE 走客户端直连会绕过回环鉴权，
                // 这里剔除 CONTENT-STEERING，并移除 DATERANGE 的 URI 属性（保留时间轴元数据）。
                if (line.startsWith("#EXT-X-CONTENT-STEERING")) continue
                if (line.startsWith("#EXT-X-DATERANGE")) {
                    var cleaned = line.replace(Regex(""",\s*URI="[^"]*""""), "")
                    cleaned = cleaned.replace(Regex("""URI="[^"]*",?"""), "")
                    out.append(cleaned).append('\n')
                    continue
                }
                if (line.startsWith("#EXT-X-KEY") && line.contains("METHOD=NONE", ignoreCase = true)) {
                    out.append(line).append('\n')
                    continue
                }
                out.append(rewriteUriAttributes(line, base, port, token)).append('\n')
            } else {
                val resolved = resolve(base, line)
                val route = if (looksLikePlaylistUrl(resolved)) "playlist" else "seg"
                out.append("http://127.0.0.1:$port/box/$token/$route?u=").append(enc(resolved)).append('\n')
            }
        }
        return out.toString()
    }

    private fun rewriteUriAttributes(line: String, base: String, port: Int, token: String): String {
        val regex = Regex("""URI="([^"]*)"""")
        return regex.replace(line) { match ->
            val uri = match.groupValues[1].trim()
            if (uri.startsWith("data:", ignoreCase = true)) return@replace match.value
            val resolved = resolve(base, uri)
            // 扩展名不是 .m3u8 的变体/子列表也先走 /res：proxy 会按 #EXTM3U 内容嗅探递归改写。
            val route = if (looksLikePlaylistUrl(resolved)) "playlist" else "res"
            "URI=\"http://127.0.0.1:$port/box/$token/$route?u=${enc(resolved)}\""
        }
    }

    private fun looksLikePlaylistUrl(url: String): Boolean {
        val noQuery = url.substringBefore('?').substringBefore('#').lowercase(Locale.ROOT)
        return noQuery.endsWith(".m3u8") || noQuery.endsWith(".m3u") || url.contains(".m3u8?", ignoreCase = true)
    }

    private fun rememberPlaylist(url: String, text: String) {
        if (playlistCache.size > 64) playlistCache.clear()
        playlistCache[url] = CachedPlaylist(text, System.currentTimeMillis())
    }

    private fun queryParameter(path: String, name: String): String {
        val query = path.substringAfter('?', "")
        if (query.isEmpty()) return ""
        val raw = query.split('&').firstOrNull { it.startsWith("$name=") }?.substringAfter('=').orEmpty()
        return dec(raw)
    }

    private fun sanitizeHeaders(headers: Map<String, String>): Map<String, String> {
        val out = LinkedHashMap<String, String>()
        for ((key, value) in headers) {
            if (key.isBlank() || value.isBlank()) continue
            val lower = key.lowercase(Locale.ROOT)
            if (lower in setOf("host", "content-length", "connection", "accept-encoding", "range")) continue
            out[key] = value
        }
        return out
    }

    private fun normalizeBase(baseUrl: String): String {
        val value = baseUrl.trim()
        return if (value.isNotBlank() && !value.contains("://") && !value.startsWith("/")) {
            runCatching { "https://$value" }.getOrDefault(value)
        } else value
    }

    private fun writeStreamingHeaders(
        output: OutputStream,
        status: Int,
        reason: String,
        contentType: String,
        contentLength: Long?,
        headers: Map<String, String>,
    ) {
        val headerText = buildString {
            append("HTTP/1.1 ").append(status).append(' ').append(reason).append("\r\n")
            append("Content-Type: ").append(contentType).append("\r\n")
            if (contentLength != null && contentLength >= 0) append("Content-Length: ").append(contentLength).append("\r\n")
            append("Cache-Control: no-store\r\n")
            append("Access-Control-Allow-Origin: *\r\n")
            for ((key, value) in headers) {
                if (key.equals("Content-Type", ignoreCase = true) || key.equals("Content-Length", ignoreCase = true)) continue
                append(key).append(": ").append(value).append("\r\n")
            }
            append("Connection: close\r\n\r\n")
        }
        output.write(headerText.toByteArray(Charsets.ISO_8859_1))
        output.flush()
    }

    private fun writeResponse(
        output: OutputStream,
        status: Int,
        reason: String,
        contentType: String,
        body: ByteArray,
        headers: Map<String, String>,
        headOnly: Boolean,
    ) {
        val headerText = buildString {
            append("HTTP/1.1 ").append(status).append(' ').append(reason).append("\r\n")
            append("Content-Type: ").append(contentType).append("\r\n")
            append("Content-Length: ").append(body.size).append("\r\n")
            append("Cache-Control: no-store\r\n")
            append("Access-Control-Allow-Origin: *\r\n")
            for ((key, value) in headers) append(key).append(": ").append(value).append("\r\n")
            append("Connection: close\r\n\r\n")
        }
        output.write(headerText.toByteArray(Charsets.ISO_8859_1))
        if (!headOnly) output.write(body)
        output.flush()
    }

    private fun reasonFor(status: Int): String = when (status) {
        200 -> "OK"
        206 -> "Partial Content"
        301 -> "Moved Permanently"
        302 -> "Found"
        304 -> "Not Modified"
        400 -> "Bad Request"
        401 -> "Unauthorized"
        403 -> "Forbidden"
        404 -> "Not Found"
        416 -> "Range Not Satisfiable"
        else -> "Upstream"
    }

    private fun resolve(base: String, relative: String): String {
        val value = relative.trim().replace(" ", "%20")
        if (value.startsWith("http://", ignoreCase = true) || value.startsWith("https://", ignoreCase = true)) return value
        val cleanBase = normalizeBase(base)
        if (cleanBase.isBlank()) return value
        // 部分源播放列表直接写未转义空格，URI.resolve 会抛 URISyntaxException；先转义再解析，
        // 失败时也返回绝对化所需的转义相对值，保证最终 enc() 出来的 u 是完整可回源的地址。
        return runCatching { URI(cleanBase).resolve(value).toString() }.getOrDefault(value)
    }

    private fun enc(value: String): String = URLEncoder.encode(value, "UTF-8")
    private fun dec(value: String): String = runCatching { URLDecoder.decode(value, "UTF-8") }.getOrDefault(value)

    private fun readLine(input: BufferedInputStream): String? {
        val out = ByteArrayOutputStream()
        while (true) {
            val byte = input.read()
            if (byte < 0) return if (out.size() == 0) null else out.toString("ISO-8859-1")
            if (byte == '\n'.code) break
            if (byte != '\r'.code) out.write(byte)
            if (out.size() > 16384) break
        }
        return out.toString("ISO-8859-1")
    }
}
