package com.hzs.mo.data.discover

import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.URI
import java.net.URL
import java.util.Base64
import java.util.Locale
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * JAV 原生线路专用回环网关（Android 对齐 iOS MOMJav/JavPlaybackGateway.swift）：
 *  - 127.0.0.1 临时端口，向播放器注入 Referer/Origin/UA/Cookie 等请求头；
 *  - 嵌套 m3u8 / 密钥 / 分片全部改写为短路由 `/token/s/<index>.<ext>`；
 *  - 解包 JavPlayPro PNG 尾包（JPLP=HLS、JPVR=直出媒体）；
 *  - JavDay 播放列表广告分片过滤（JavPlaylistFilter）；
 *  - 详情页可调用 prewarm 预拉主列表 / variant / 首 3 个正片分片并缓存，点击播放直接命中；
 *  - 与 115 云播严格隔离，遇到 115.com / 115cdn 主机直接拒绝。
 */
object JavPlaybackGateway {
    data class Lease(val token: String, val url: String)

    private data class Session(val token: String, val remote: URL, val headers: Map<String, String>)
    private data class CacheEntry(val data: ByteArray, val contentType: String)
    private data class BufferedResponse(
        val data: ByteArray,
        val contentType: String,
        val status: Int,
        val contentRange: String?,
    )
    private data class Request(val method: String, val target: String, val headers: Map<String, String>)

    private class LeaseRoutes {
        val map = LinkedHashMap<String, URL>()
        val reverse = HashMap<String, String>()
        var nextIndex = 1
    }

    private val lock = Any()
    private val started = AtomicBoolean(false)
    private var server: ServerSocket? = null
    @Volatile private var port: Int = 0
    private val executor: ExecutorService = Executors.newCachedThreadPool { runnable ->
        Thread(runnable, "jav-playback-gateway").apply { isDaemon = true }
    }
    private val prewarmExecutor: ExecutorService = Executors.newFixedThreadPool(3) { runnable ->
        Thread(runnable, "jav-gateway-prewarm").apply { isDaemon = true }
    }
    private val sessions = LinkedHashMap<String, Session>()
    private val sessionOrder = ArrayList<String>()
    private val sessionRoutes = HashMap<String, LeaseRoutes>()
    private val prewarmKeys = HashSet<String>()
    private val cache = object : LinkedHashMap<String, CacheEntry>(96, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, CacheEntry>?): Boolean = false
    }
    private val inFlightPrewarm = ConcurrentHashMap<String, Boolean>()

    private fun ensureServer(): Boolean {
        if (port > 0) return true
        synchronized(lock) {
            if (port > 0) return true
            if (!started.compareAndSet(false, true)) {
                // 另一个线程正在启动，短暂等待端口就绪。
                repeat(50) {
                    if (port > 0) return true
                    runCatching { Thread.sleep(20) }
                }
                return port > 0
            }
            return try {
                val socket = ServerSocket(0, 64, InetAddress.getByName("127.0.0.1"))
                server = socket
                port = socket.localPort
                Thread({
                    while (!socket.isClosed) {
                        val client = runCatching { socket.accept() }.getOrNull() ?: break
                        executor.execute { handleClient(client) }
                    }
                }, "jav-gateway-accept").apply { isDaemon = true }.start()
                true
            } catch (_: Throwable) {
                port = 0
                true
            }
        }
    }

    /** 为远端媒体地址创建回环租约；播放器只需访问返回的 127.0.0.1 地址。 */
    fun lease(remoteUrl: String, headers: Map<String, String>): Lease? {
        val remote = runCatching { URL(remoteUrl) }.getOrNull() ?: return null
        val scheme = remote.protocol.lowercase(Locale.ROOT)
        if (scheme != "http" && scheme != "https") return null
        if (is115Host(remote.host.orEmpty())) return null
        if (!ensureServer() || port <= 0) return null
        val token = UUID.randomUUID().toString().replace("-", "").lowercase(Locale.ROOT)
        val clean = sanitizedHeaders(headers)
        val tokenRoutes = LeaseRoutes()
        synchronized(lock) {
            sessions[token] = Session(token, remote, clean)
            sessionRoutes[token] = tokenRoutes
            sessionOrder.remove(token)
            sessionOrder.add(token)
            while (sessionOrder.size > 48) {
                val oldest = sessionOrder.removeAt(0)
                sessions.remove(oldest)
                sessionRoutes.remove(oldest)
            }
        }
        val component = Base64.getUrlEncoder().withoutPadding().encodeToString(remote.toString().toByteArray(Charsets.UTF_8))
        return Lease(token, "http://127.0.0.1:$port/$token/$component")
    }

    /** 预热主列表 → variant → 首 3 个正片分片（含容器解包），写入与正式播放共用的缓存。 */
    fun prewarm(remoteUrl: String, headers: Map<String, String>, depth: Int = 0) {
        if (depth > 2) return
        val remote = runCatching { URL(remoteUrl) }.getOrNull() ?: return
        if (is115Host(remote.host.orEmpty())) return
        if (!ensureServer() || port <= 0) return
        val key = remote.toString()
        synchronized(lock) {
            if (key in prewarmKeys) return
            prewarmKeys.add(key)
        }
        if (inFlightPrewarm.putIfAbsent(key, true) != null) return
        prewarmExecutor.execute {
            try {
                val clean = sanitizedHeaders(headers)
                val result = fetchBuffered(remote, clean, null, "prewarm", retry = 1)
                if (result == null) return@execute
                // fetchBuffered 返回的是已改写为回环地址的清单；预热必须用缓存里的原始清单解析远端分片。
                val rawPlaylist = synchronized(lock) { cache[key] }
                    ?.takeIf { it.contentType.contains("mpegurl") }
                    ?.let { String(it.data, Charsets.UTF_8) }
                val text = rawPlaylist ?: playlistText(result.data)
                if (text != null && looksLikePlaylist(text)) {
                    if (text.contains("#EXT-X-STREAM-INF") && !text.contains("#EXTINF")) {
                        playlistUrls(text, remote).take(2).forEach { prewarm(it.toString(), headers, depth + 1) }
                    } else {
                        val filtered = JavPlaylistFilter.filterAdSegments(normalizeLineEndings(text), remote.toString())
                        playlistUrls(filtered.text, remote).take(3).forEach { segment ->
                            prewarmExecutor.execute {
                                runCatching { fetchBuffered(segment, clean, null, "prewarm", retry = 1) }
                            }
                        }
                    }
                }
            } finally {
                inFlightPrewarm.remove(key)
                synchronized(lock) { prewarmKeys.remove(key) }
            }
        }
    }

    private fun sanitizedHeaders(headers: Map<String, String>): Map<String, String> {
        val clean = LinkedHashMap<String, String>()
        val canonical = mapOf(
            "user-agent" to "User-Agent",
            "referer" to "Referer",
            "cookie" to "Cookie",
            "origin" to "Origin",
            "accept" to "Accept",
            "accept-encoding" to "Accept-Encoding",
            "accept-language" to "Accept-Language",
            "range" to "Range",
        )
        for ((key, value) in headers) {
            if (value.isEmpty()) continue
            clean[canonical[key.lowercase(Locale.ROOT)] ?: key] = value
        }
        if (clean["Accept"] == null) clean["Accept"] = "*/*"
        clean["Accept-Encoding"] = "identity"
        clean.remove("Host")
        clean.remove("Content-Length")
        return clean
    }

    private fun is115Host(host: String): Boolean {
        val lower = host.lowercase(Locale.ROOT)
        return lower == "115.com" || lower.endsWith(".115.com") ||
            lower == "115cdn.com" || lower.endsWith(".115cdn.com") ||
            lower == "115cdn.net" || lower.endsWith(".115cdn.net")
    }

    private fun openUpstream(remote: URL, headers: Map<String, String>, method: String, range: String?): HttpURLConnection {
        var current = remote
        var last: HttpURLConnection? = null
        for (hop in 0..5) {
            val connection = current.openConnection() as HttpURLConnection
            connection.requestMethod = method
            connection.connectTimeout = 12_000
            connection.readTimeout = 25_000
            connection.instanceFollowRedirects = false
            connection.useCaches = false
            for ((key, value) in headers) {
                if (key.equals("Range", true)) continue
                connection.setRequestProperty(key, value)
            }
            if (!range.isNullOrBlank()) connection.setRequestProperty("Range", range)
            last = connection
            val status = runCatching { connection.responseCode }.getOrDefault(0)
            if (status in listOf(301, 302, 303, 307, 308)) {
                val location = connection.getHeaderField("Location")
                if (!location.isNullOrBlank()) {
                    current = runCatching { URL(current, location) }.getOrNull() ?: break
                    connection.disconnect()
                    continue
                }
            }
            return connection
        }
        return last ?: throw java.io.IOException("上游重定向过多")
    }

    private fun fetchBuffered(
        remote: URL,
        headers: Map<String, String>,
        range: String?,
        token: String,
        retry: Int,
    ): BufferedResponse? {
        val ext = remote.pathExtension().lowercase(Locale.ROOT)
        val predictablePlaylist = ext == "m3u8" || ext == "m3u"
        val mayBeContainer = isContainerUrl(remote)

        synchronized(lock) { cache[remote.toString()] }?.let { cached ->
            if (cached.contentType.contains("mpegurl")) {
                val text = String(cached.data, Charsets.UTF_8)
                val rewritten = rewritePlaylist(text, remote, token)
                return BufferedResponse(rewritten.toByteArray(Charsets.UTF_8), "application/vnd.apple.mpegurl", 200, null)
            }
            return BufferedResponse(cached.data, cached.contentType, 200, null)
        }

        val connection = try {
            openUpstream(remote, headers, "GET", if (!predictablePlaylist && !mayBeContainer) range else null)
        } catch (_: Throwable) {
            return null
        }
        val status = runCatching { connection.responseCode }.getOrDefault(0)
        if (status !in 200..299) {
            connection.disconnect()
            val transient = status == 408 || status == 429 || status >= 500
            if (retry > 0 && transient) {
                runCatching { Thread.sleep(350) }
                return fetchBuffered(remote, headers, range, token, retry - 1)
            }
            return null
        }
        val headerType = connection.contentType.orEmpty().lowercase(Locale.ROOT)
        val contentRange = connection.getHeaderField("Content-Range")
        val raw = try {
            connection.inputStream.use { input ->
                val out = ByteArrayOutputStream()
                val buffer = ByteArray(64 * 1024)
                var total = 0
                while (true) {
                    val read = input.read(buffer)
                    if (read < 0) break
                    if (total + read > 24 * 1024 * 1024) return null
                    out.write(buffer, 0, read)
                    total += read
                }
                out.toByteArray()
            }
        } catch (_: Throwable) {
            connection.disconnect()
            if (retry > 0) {
                runCatching { Thread.sleep(350) }
                return fetchBuffered(remote, headers, range, token, retry - 1)
            }
            return null
        }
        // 读完响应后不主动 disconnect，保持连接池可复用（与封面下载修复同一原则）。
        val cacheKey = remote.toString()

        if (mayBeContainer || headerType.contains("image/png") || headerType.contains("octet-stream")) {
            val extracted = extractContainerPayload(raw, "JPLP") ?: extractContainerPayload(raw, "JPVR")
            if (extracted != null && extracted.isNotEmpty()) {
                val text = playlistText(extracted)
                if (text != null && looksLikePlaylist(text)) {
                    storeCache(cacheKey, extracted, "application/vnd.apple.mpegurl")
                    val rewritten = rewritePlaylist(text, remote, token)
                    return BufferedResponse(rewritten.toByteArray(Charsets.UTF_8), "application/vnd.apple.mpegurl", 200, null)
                }
                val type = sniffMediaType(extracted, remote)
                storeCache(cacheKey, extracted, type)
                return BufferedResponse(extracted, type, 200, null)
            }
        }

        val text = playlistText(raw)
        if (predictablePlaylist || headerType.contains("mpegurl") || headerType.contains("m3u8") ||
            (text != null && looksLikePlaylist(text))
        ) {
            val decoded = String(raw, Charsets.UTF_8)
            storeCache(cacheKey, raw, "application/vnd.apple.mpegurl")
            val rewritten = rewritePlaylist(decoded, remote, token)
            return BufferedResponse(rewritten.toByteArray(Charsets.UTF_8), "application/vnd.apple.mpegurl", 200, null)
        }

        val type = headerType.ifEmpty { sniffMediaType(raw, remote) }
        storeCache(cacheKey, raw, type)
        return BufferedResponse(raw, type, status, contentRange)
    }

    private fun storeCache(key: String, data: ByteArray, contentType: String) {
        if (data.isEmpty() || data.size > 16 * 1024 * 1024) return
        synchronized(lock) {
            cache[key] = CacheEntry(data, contentType)
            var total = cache.values.sumOf { it.data.size.toLong() }
            val iterator = cache.entries.iterator()
            while (total > 64L * 1024L * 1024L && iterator.hasNext()) {
                val entry = iterator.next()
                total -= entry.value.data.size
                iterator.remove()
            }
        }
    }

    private fun handleClient(client: Socket) {
        client.use { socket ->
            runCatching {
                socket.soTimeout = 20_000
                val input = BufferedInputStream(socket.getInputStream())
                val output = BufferedOutputStream(socket.getOutputStream())
                val requestLine = readLine(input) ?: return
                val parts = requestLine.split(' ')
                if (parts.size < 2) return
                val method = parts[0].uppercase(Locale.ROOT)
                var target = parts[1]
                val headers = LinkedHashMap<String, String>()
                while (true) {
                    val line = readLine(input) ?: break
                    if (line.isEmpty()) break
                    val colon = line.indexOf(':')
                    if (colon > 0) headers[line.substring(0, colon).trim().lowercase(Locale.ROOT)] = line.substring(colon + 1).trim()
                }
                val queryIndex = target.indexOf('?')
                if (queryIndex >= 0) target = target.substring(0, queryIndex)
                route(Request(method, target, headers), output)
                output.flush()
            }
        }
    }

    private fun route(request: Request, output: BufferedOutputStream) {
        if (request.method != "GET" && request.method != "HEAD") {
            respond(output, 405, "Method Not Allowed", emptyMap(), ByteArray(0), false)
            return
        }
        if (request.target == "/health") {
            respond(output, 200, "OK", mapOf("Content-Type" to "text/plain; charset=utf-8"), "ok".toByteArray(), request.method == "HEAD")
            return
        }
        val pieces = request.target.split('/').filter { it.isNotEmpty() }
        if (pieces.size < 2) {
            respond(output, 404, "Not Found", emptyMap(), ByteArray(0), false)
            return
        }
        val token = pieces[0]
        var remote: URL? = null
        var session: Session? = null
        synchronized(lock) {
            session = sessions[token]
            if (pieces.size == 3 && pieces[1] == "s") {
                remote = sessionRoutes[token]?.map?.get(pieces[2])
            } else if (pieces.size == 2) {
                val decoded = runCatching {
                    String(Base64.getUrlDecoder().decode(pieces[1]), Charsets.UTF_8)
                }.getOrNull()
                remote = runCatching { URL(decoded.orEmpty()) }.getOrNull()
            }
        }
        val current = session
        val remoteUrl = remote
        if (current == null) {
            respond(output, 410, "Gone", emptyMap(), ByteArray(0), false)
            return
        }
        if (remoteUrl == null) {
            respond(output, 404, "Not Found", emptyMap(), ByteArray(0), false)
            return
        }
        if (is115Host(remoteUrl.host.orEmpty())) {
            respond(output, 421, "Misdirected Request", emptyMap(), ByteArray(0), request.method == "HEAD")
            return
        }
        val range = request.headers["range"]
        val ext = remoteUrl.pathExtension().lowercase(Locale.ROOT)
        val isPlaylistUrl = ext == "m3u8" || ext == "m3u"
        val mayBeContainer = isContainerUrl(remoteUrl)
        // javcosmos 的 `/api/video/media/stream?ticket=...` 无扩展名，但返回的就是 #EXTM3U 播放列表；
        // 这类地址必须走缓冲嗅探，不能直接流式透传，否则内部分片也不会被改写到回环。
        val query = remoteUrl.query.orEmpty()
        val playlistLikeEndpoint = isPlaylistUrl || (ext.isEmpty() &&
            (remoteUrl.path.orEmpty().endsWith("/stream", ignoreCase = true) || query.contains("ticket=")))

        // 缓存命中：播放列表按当前 token 重新改写；媒体直接回环响应（支持 Range）。
        val cached = synchronized(lock) { cache[remoteUrl.toString()] }
        if (cached != null) {
            if (cached.contentType.contains("mpegurl")) {
                val rewritten = rewritePlaylist(String(cached.data, Charsets.UTF_8), remoteUrl, token)
                respond(
                    output, 200, "OK",
                    mapOf("Content-Type" to "application/vnd.apple.mpegurl", "Accept-Ranges" to "bytes", "Cache-Control" to "no-store"),
                    rewritten.toByteArray(Charsets.UTF_8),
                    request.method == "HEAD",
                )
                return
            }
            var payload = cached.data
            var status = 200
            var contentRange: String? = null
            if (!range.isNullOrEmpty()) {
                val slice = slice(payload, range)
                if (slice != null) {
                    payload = slice.data
                    status = 206
                    contentRange = "bytes ${slice.start}-${slice.end}/${slice.total}"
                }
            }
            val outHeaders = linkedMapOf(
                "Content-Type" to cached.contentType,
                "Accept-Ranges" to "bytes",
                "Cache-Control" to "no-store",
            )
            if (contentRange != null) outHeaders["Content-Range"] = contentRange
            respond(output, status, reason(status), outHeaders, payload, request.method == "HEAD")
            return
        }

        // 普通分片：流式透传，边下边喂给播放器。
        if (request.method == "GET" && !playlistLikeEndpoint && !mayBeContainer) {
            streamPassthrough(remoteUrl, current.headers, range, output)
            return
        }

        val result = fetchBuffered(remoteUrl, current.headers, if (mayBeContainer) null else range, token, retry = 2)
        if (result == null) {
            respond(output, 502, "Bad Gateway", emptyMap(), ByteArray(0), request.method == "HEAD")
            return
        }
        var payload = result.data
        var status = result.status
        var contentRange = result.contentRange
        if (!range.isNullOrEmpty() && !isPlaylistUrl && status == 200) {
            val slice = slice(payload, range)
            if (slice != null) {
                payload = slice.data
                status = 206
                contentRange = "bytes ${slice.start}-${slice.end}/${slice.total}"
            }
        }
        val responseHeaders = linkedMapOf(
            "Content-Type" to result.contentType,
            "Accept-Ranges" to "bytes",
            "Cache-Control" to "no-store",
        )
        if (!contentRange.isNullOrEmpty()) responseHeaders["Content-Range"] = contentRange
        respond(output, status, reason(status), responseHeaders, payload, request.method == "HEAD")
    }

    private fun streamPassthrough(
        remote: URL,
        headers: Map<String, String>,
        range: String?,
        output: BufferedOutputStream,
    ) {
        val connection = try {
            openUpstream(remote, headers, "GET", range)
        } catch (_: Throwable) {
            respond(output, 502, "Bad Gateway", emptyMap(), ByteArray(0), false)
            return
        }
        val status = runCatching { connection.responseCode }.getOrDefault(0)
        if (status != 200 && status != 206) {
            connection.disconnect()
            respond(output, 502, "Bad Gateway", emptyMap(), ByteArray(0), false)
            return
        }
        val responseHeaders = linkedMapOf(
            "Content-Type" to connection.contentType.orEmpty().lowercase(Locale.ROOT).ifEmpty { contentType(remote) },
            "Accept-Ranges" to "bytes",
            "Cache-Control" to "no-store",
            "Connection" to "close",
        )
        connection.getHeaderField("Content-Range")?.takeIf { it.isNotBlank() }?.let { responseHeaders["Content-Range"] = it }
        connection.getHeaderField("Content-Length")?.takeIf { it.isNotBlank() }?.let { responseHeaders["Content-Length"] = it }
        val head = StringBuilder("HTTP/1.1 $status ${reason(status)}\r\n")
        for ((key, value) in responseHeaders) head.append(key).append(": ").append(value).append("\r\n")
        head.append("\r\n")
        output.write(head.toString().toByteArray(Charsets.ISO_8859_1))
        output.flush()
        runCatching {
            connection.inputStream.use { input ->
                val buffer = ByteArray(64 * 1024)
                while (true) {
                    val read = input.read(buffer)
                    if (read < 0) break
                    output.write(buffer, 0, read)
                }
                output.flush()
            }
        }
    }

    private fun rewritePlaylist(text: String, base: URL, token: String): String {
        val normalized = normalizeLineEndings(text)
        val filtered = JavPlaylistFilter.filterAdSegments(normalized, base.toString())
        val lines = filtered.text.split('\n')
        val output = ArrayList<String>(lines.size + 8)
        for (rawLine in lines) {
            val line = rawLine.trim()
            if (line.isEmpty()) {
                output.add("")
                continue
            }
            if (line.startsWith("#")) {
                if (line.startsWith("#EXT-X-CONTENT-STEERING:")) continue
                if (line.startsWith("#EXT-X-TOKEN=") || line.startsWith("#EXT-X-TOKEN:")) continue
                if (line.startsWith("#EXT-X-DATERANGE:")) {
                    output.add(stripDaterangeUrls(line))
                    continue
                }
                if (line.contains("URI=\"")) {
                    output.add(rewriteUriAttributes(line, base, token))
                } else {
                    output.add(line)
                }
                continue
            }
            val absolute = runCatching { URI(base.toString()).resolve(line).toString() }.getOrNull()
            output.add(absolute?.let { proxyUrlFor(token, it) } ?: line)
        }
        return output.joinToString("\n")
    }

    private fun rewriteUriAttributes(line: String, base: URL, token: String): String {
        val regex = Regex("URI=\"([^\"]*)\"")
        return regex.replace(line) { match ->
            val raw = match.groupValues[1]
            val absolute = runCatching { URI(base.toString()).resolve(raw).toString() }.getOrNull()
            if (absolute == null) match.value else "URI=\"${proxyUrlFor(token, absolute)}\""
        }
    }

    private fun stripDaterangeUrls(line: String): String {
        val colon = line.indexOf(':')
        if (colon < 0) return line
        val tag = line.substring(0, colon)
        val body = line.substring(colon + 1)
        val kept = body.split(',').filter { attribute ->
            val key = attribute.substringBefore('=').trim().uppercase(Locale.ROOT)
            !key.contains("URI") && key != "X-ASSET-LIST"
        }
        return "$tag:${kept.joinToString(",")}"
    }

    private fun proxyUrlFor(token: String, absolute: String): String {
        val remote = runCatching { URL(absolute) }.getOrNull() ?: return absolute
        var shortKey = ""
        synchronized(lock) {
            val routes = sessionRoutes[token]
            if (routes != null) {
                shortKey = routes.reverse[remote.toString()] ?: run {
                    val ext = remote.pathExtension().lowercase(Locale.ROOT).ifEmpty { "bin" }
                    val key = "${routes.nextIndex}.$ext"
                    routes.nextIndex += 1
                    routes.map[key] = remote
                    routes.reverse[remote.toString()] = key
                    key
                }
            }
        }
        return if (shortKey.isNotEmpty()) {
            "http://127.0.0.1:$port/$token/s/$shortKey"
        } else {
            val component = Base64.getUrlEncoder().withoutPadding().encodeToString(absolute.toByteArray(Charsets.UTF_8))
            "http://127.0.0.1:$port/$token/$component"
        }
    }

    private fun respond(
        output: BufferedOutputStream,
        status: Int,
        reason: String,
        headers: Map<String, String>,
        body: ByteArray,
        headOnly: Boolean,
    ) {
        val all = linkedMapOf(
            "Content-Length" to body.size.toString(),
            "Connection" to "close",
            "Access-Control-Allow-Origin" to "*",
        )
        all.putAll(headers)
        val head = StringBuilder("HTTP/1.1 ").append(status).append(' ').append(reason).append("\r\n")
        for ((key, value) in all) head.append(key).append(": ").append(value).append("\r\n")
        head.append("\r\n")
        output.write(head.toString().toByteArray(Charsets.ISO_8859_1))
        if (!headOnly && body.isNotEmpty()) output.write(body)
        output.flush()
    }

    private fun reason(status: Int): String = when (status) {
        200 -> "OK"
        206 -> "Partial Content"
        400 -> "Bad Request"
        403 -> "Forbidden"
        404 -> "Not Found"
        405 -> "Method Not Allowed"
        410 -> "Gone"
        416 -> "Range Not Satisfiable"
        421 -> "Misdirected Request"
        502 -> "Bad Gateway"
        503 -> "Service Unavailable"
        else -> "OK"
    }

    private fun readLine(input: BufferedInputStream): String? {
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

    private fun normalizeLineEndings(text: String): String =
        text.replace("\r\n", "\n").replace('\r', '\n')

    private fun playlistText(data: ByteArray): String? {
        if (data.size <= 7) return null
        val head = String(data, 0, minOf(16, data.size), Charsets.UTF_8).trim()
        if (!head.startsWith("#EXT")) return null
        return String(data, Charsets.UTF_8)
    }

    private fun looksLikePlaylist(text: String): Boolean {
        val normalized = normalizeLineEndings(text)
        val trimmed = normalized.trim()
        return trimmed.startsWith("#EXTM3U") || trimmed.contains("\n#EXTINF:") || trimmed.contains("\n#EXT-X-")
    }

    private fun playlistUrls(text: String, base: URL): List<URL> {
        val result = ArrayList<URL>()
        for (rawLine in text.split('\n')) {
            val line = rawLine.trim()
            if (line.isEmpty() || line.startsWith("#")) continue
            runCatching { URL(base, line) }.getOrNull()?.let { result.add(it) }
        }
        return result
    }

    private fun isContainerUrl(url: URL): Boolean {
        val ext = url.pathExtension().lowercase(Locale.ROOT)
        return ext == "png" || ext == "jplp" || ext == "jpvr"
    }

    private fun URL.pathExtension(): String {
        val path = runCatching { URI(toString()).path }.getOrNull().orEmpty()
        val name = path.substringAfterLast('/')
        return if (name.contains('.')) name.substringAfterLast('.') else ""
    }

    private fun extractContainerPayload(data: ByteArray, magic: String): ByteArray? {
        val marker = magic.toByteArray(Charsets.US_ASCII)
        var location = -1
        outer@ for (i in 0..(data.size - marker.size)) {
            var matched = true
            for (j in marker.indices) {
                if (data[i + j] != marker[j]) {
                    matched = false
                    break
                }
            }
            if (matched) {
                location = i
                break@outer
            }
        }
        if (location < 0 || location + 16 > data.size) return null
        val b0 = data[location + 8].toLong() and 0xFF
        val b1 = (data[location + 9].toLong() and 0xFF) shl 8
        val b2 = (data[location + 10].toLong() and 0xFF) shl 16
        val b3 = (data[location + 11].toLong() and 0xFF) shl 24
        val declared = (b0 or b1 or b2 or b3).toInt()
        val offset = location + 16
        val available = data.size - offset
        val length = if (declared > 0) minOf(declared, available) else available
        if (length <= 0) return null
        return data.copyOfRange(offset, offset + length)
    }

    private fun sniffMediaType(data: ByteArray, fallbackURL: URL): String {
        if (data.isNotEmpty() && (data[0].toInt() and 0xFF) == 0x47) return "video/mp2t"
        if (data.size >= 8) {
            val signature = String(data, 4, 4, Charsets.US_ASCII)
            if (signature in listOf("ftyp", "styp", "moof", "moov", "mdat", "sidx")) return "video/mp4"
        }
        return contentType(fallbackURL, data)
    }

    private fun contentType(url: URL, data: ByteArray = ByteArray(0)): String = when (url.pathExtension().lowercase(Locale.ROOT)) {
        "m3u8", "m3u" -> "application/vnd.apple.mpegurl"
        "ts" -> "video/mp2t"
        "m4s", "mp4", "m4v", "jpvr" -> "video/mp4"
        "key" -> "application/octet-stream"
        "jpg", "jpeg" -> "image/jpeg"
        "png", "jplp" -> "image/png"
        "webp" -> "image/webp"
        else -> if (data.isNotEmpty() && (data[0].toInt() and 0xFF) == 0x47) "video/mp2t" else "application/octet-stream"
    }

    private data class Slice(val data: ByteArray, val start: Int, val end: Int, val total: Int)

    private fun slice(data: ByteArray, range: String): Slice? {
        val trimmed = range.trim().lowercase(Locale.ROOT)
        if (!trimmed.startsWith("bytes=") || data.isEmpty()) return null
        val spec = trimmed.removePrefix("bytes=").split(',').firstOrNull().orEmpty()
        val parts = spec.split('-', limit = 2)
        if (parts.size != 2) return null
        val total = data.size
        val start: Int
        val end: Int
        if (parts[0].isBlank()) {
            val suffix = parts[1].trim().toIntOrNull() ?: return null
            if (suffix <= 0) return null
            start = maxOf(total - suffix, 0)
            end = total - 1
        } else {
            start = (parts[0].trim().toIntOrNull() ?: return null).coerceAtLeast(0)
            end = if (parts[1].isBlank()) total - 1 else (parts[1].trim().toIntOrNull() ?: return null).coerceIn(start, total - 1)
        }
        if (start > end || start >= total) return null
        return Slice(data.copyOfRange(start, end + 1), start, end, total)
    }
}
