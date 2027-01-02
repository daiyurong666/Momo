package com.hzs.mo.data.discover

import com.hzs.mo.domain.discover.DiscoverException
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.URI
import java.net.URL
import java.net.URLEncoder
import java.util.UUID

/**
 * javcosmos 源站客户端（对齐 iOS MOMJav/JavJavcosmosSource.swift）：
 *  - 浏览门 `/_browse/gate` + 账号登录 Cookie 会话；
 *  - 作品详情 HTML、磁力 / ed2k JSON、源站 HLS（prepare → sessions → master m3u8）。
 * 榜单列表由 LtxSelectSource 直接调用本对象读取源站页面（对齐 iOS 0.13.0 本机独立实现，不经 MOM-Cloud）。
 */
object JavcosmosSource {
    const val ORIGIN = "https://javcosmos.com"
    const val USER_AGENT =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    private const val ACCOUNT_USERNAME = "huzhongsha"
    private const val ACCOUNT_PASSWORD = "syea0109@d"
    private const val TIMEOUT_MS = 25_000

    data class Link(
        val link: String,
        val kind: String,
        val title: String,
        val sizeText: String = "",
        val provider: String = "",
        val quality: String = "",
        val isLtx: Boolean = false,
        val published: String = "",
        val tags: List<String> = emptyList(),
    )

    data class Detail(
        val workId: String,
        val code: String,
        val title: String,
        val titleJa: String = "",
        val score: Double = 0.0,
        val releaseDate: String = "",
        val durationMinutes: Int = 0,
        val maker: String = "",
        val series: String = "",
        val actresses: List<String> = emptyList(),
        val genres: List<String> = emptyList(),
        val coverUrl: String = "",
        val stills: List<String> = emptyList(),
        val detailUrl: String = "",
    )

    data class Magnets(
        val resources: List<Link> = emptyList(),
        val ownerPublicAt: String = "",
        val state: String = "",
        val total: Int = 0,
    )

    data class LoadedWork(
        val detail: Detail,
        val magnets: Magnets,
        val linkError: String = "",
    )

    data class Playback(
        val url: String,
        val headers: Map<String, String>,
        val variantLabel: String,
    )

    private data class HttpResult(
        val status: Int,
        val bytes: ByteArray,
        val headerValues: Map<String, List<String>>,
    ) {
        val text: String get() = String(bytes, Charsets.UTF_8)
        fun header(name: String): String {
            val target = name.lowercase()
            for ((key, values) in headerValues) {
                if (key.lowercase() == target && values.isNotEmpty()) return values.first()
            }
            return ""
        }
    }

    private val cookies = java.util.concurrent.ConcurrentHashMap<String, String>()
    @Volatile private var gateReady = false
    @Volatile private var loginReady = false

    /** 本机兜底读取榜单页面（MOM-Cloud 不可用时保持完整五榜功能）。 */
    @Synchronized
    fun fetchPageHtml(path: String, refererPath: String = "/rankings"): String {
        ensureLogin()
        val url = if (path.startsWith("http")) path else "$ORIGIN$path"
        val referer = if (refererPath.startsWith("http")) refererPath else "$ORIGIN$refererPath"
        var result = getText(url, referer)
        if (result.status == 401 || result.status == 403) {
            ensureLogin(force = true)
            result = getText(url, referer)
        }
        if (result.status != 200) throw DiscoverException("javcosmos 榜单请求失败（HTTP ${result.status}）")
        return result.text
    }

    private val ioPool = java.util.concurrent.Executors.newFixedThreadPool(3) { runnable ->
        Thread(runnable, "javcosmos-io").apply { isDaemon = true }
    }

    @Synchronized
    fun loadWork(rawWorkId: String, codeHint: String = "", fallbackTitle: String = ""): LoadedWork {
        val workId = normalizeWorkId(rawWorkId)
        if (workId.isEmpty()) throw DiscoverException("LTX精选 缺少作品 ID")
        val workUrl = "$ORIGIN/work/$workId"
        ensureLogin()
        // 对齐 iOS JavJavcosmosSession.loadWork：详情页与磁力/ed2k 并行请求，详情打开时间由两段之和降为最大值。
        val apiUrl = "$ORIGIN/api/works/$workId/magnets?v=2"
        val magnetFuture = ioPool.submit(java.util.concurrent.Callable {
            getText(apiUrl, workUrl, "application/json, text/plain, */*")
        })
        var page = getText(workUrl, "$ORIGIN/zones/ltx")
        if (page.status == 401 || page.status == 403) {
            ensureLogin(force = true)
            page = getText(workUrl, "$ORIGIN/zones/ltx")
        }
        if (page.status != 200) {
            runCatching { magnetFuture.cancel(true) }
            throw DiscoverException("javcosmos 作品详情请求失败（HTTP ${page.status}）")
        }
        var detail = parseWorkDetail(page.text, workId)
        if (detail.title.isBlank() && fallbackTitle.isNotBlank()) detail = detail.copy(title = fallbackTitle)
        if (detail.code.isBlank() && codeHint.isNotBlank()) detail = detail.copy(code = codeHint)
        var magnets = Magnets()
        var linkError = ""
        try {
            var result = runCatching { magnetFuture.get(12000, java.util.concurrent.TimeUnit.MILLISECONDS) }.getOrNull()
            if (result == null) throw DiscoverException("磁力 / ed2k 读取超时")
            if (result.status == 401 || result.status == 403 || isLoginFailure(result.bytes)) {
                ensureLogin(force = true)
                result = getText(apiUrl, workUrl, "application/json, text/plain, */*")
            }
            if (result.status != 200) throw DiscoverException("磁力 / ed2k 读取失败（HTTP ${result.status}）")
            magnets = parseMagnets(result.bytes, workId, detail.code)
        } catch (error: Exception) {
            linkError = error.message ?: "磁力 / ed2k 读取失败"
        }
        return LoadedWork(detail, magnets, linkError)
    }

    @Synchronized
    fun fetchPlayback(rawWorkId: String, rawCode: String): Playback {
        val workId = normalizeWorkId(rawWorkId)
        if (workId.isEmpty()) throw DiscoverException("缺少作品 ID，无法解析 javcosmos 源站线路")
        val numericId = workId.toLongOrNull() ?: throw DiscoverException("作品 ID 无效")
        val code = rawCode.trim()
        if (code.isEmpty()) throw DiscoverException("缺少番号，无法解析 javcosmos 源站线路")
        val workUrl = "$ORIGIN/work/$workId"
        ensureLogin()

        val preparePayload = JSONObject().put("workId", numericId).put("code", code)
        var prepareResult = postJsonWithLogin("/api/video/prepare", preparePayload, workUrl)
        if (prepareResult.status != 200) {
            ensureLogin(force = true)
            prepareResult = postJsonWithLogin("/api/video/prepare", preparePayload, workUrl)
        }
        if (prepareResult.status != 200) throw DiscoverException("javcosmos 源站播放准备失败（HTTP ${prepareResult.status}）")
        val prepare = runCatching { JSONObject(prepareResult.text) }.getOrElse {
            throw DiscoverException("javcosmos 播放准备响应无法解析")
        }
        if (!prepare.optBoolean("available", true)) {
            val reason = prepare.optString("status").ifBlank { "unavailable" }
            throw DiscoverException("javcosmos 源站当前没有可播放线路（$reason）")
        }
        val variants = orderedVariants(parseStringArray(prepare.optJSONArray("variants")))
        if (variants.isEmpty()) throw DiscoverException("javcosmos 源站未返回可播放版本")

        var lastError = ""
        for (variant in variants) {
            val payload = JSONObject().put("workId", numericId).put("code", code).put("variant", variant)
            val sessionResult = postJsonWithLogin("/api/video/sessions", payload, workUrl)
            if (sessionResult.status != 200) {
                lastError = "HTTP ${sessionResult.status}"
                continue
            }
            val decoded = runCatching { JSONObject(sessionResult.text) }.getOrNull()
            if (decoded == null) {
                lastError = "会话响应无法解析"
                continue
            }
            val playlistRaw = decoded.optString("playlistUrl")
            if (decoded.optBoolean("success", true) == false || playlistRaw.isBlank()) {
                lastError = decoded.optString("error").ifBlank { "会话未返回 playlistUrl" }
                continue
            }
            val playlistUrl = runCatching { URI("$ORIGIN/").resolve(playlistRaw).toString() }.getOrNull()
            if (playlistUrl.isNullOrBlank()) {
                lastError = "播放列表地址无效"
                continue
            }
            var master = getText(playlistUrl, workUrl, "application/vnd.apple.mpegurl,*/*")
            if (master.status == 401 || master.status == 403 || isLoginFailure(master.bytes)) {
                ensureLogin(force = true)
                master = getText(playlistUrl, workUrl, "application/vnd.apple.mpegurl,*/*")
            }
            if (master.status != 200 || !master.text.uppercase().contains("#EXTM3U")) {
                lastError = "源站播放列表 HTTP ${master.status}"
                continue
            }
            val selected = selectBestPlaylist(master.text, playlistUrl)
            val headers = LinkedHashMap<String, String>()
            headers["User-Agent"] = USER_AGENT
            headers["Referer"] = workUrl
            headers["Origin"] = ORIGIN
            headers["Accept"] = "*/*"
            val cookie = cookieHeader()
            if (cookie.isNotBlank()) headers["Cookie"] = cookie
            return Playback(selected, headers, variantLabel(variant))
        }
        throw DiscoverException("javcosmos 源站线路解析失败：${lastError.ifBlank { "未知错误" }}")
    }

    private fun fetchMagnets(workId: String, code: String, workUrl: String): Magnets {
        ensureLogin()
        val apiUrl = "$ORIGIN/api/works/$workId/magnets?v=2"
        var result = getText(apiUrl, workUrl, "application/json, text/plain, */*")
        if (result.status == 401 || result.status == 403 || isLoginFailure(result.bytes)) {
            ensureLogin(force = true)
            result = getText(apiUrl, workUrl, "application/json, text/plain, */*")
        }
        if (result.status != 200) throw DiscoverException("磁力 / ed2k 读取失败（HTTP ${result.status}）")
        return parseMagnets(result.bytes, workId, code)
    }

    private fun postJsonWithLogin(path: String, payload: JSONObject, referer: String): HttpResult {
        val url = ORIGIN + path
        val body = payload.toString().toByteArray(Charsets.UTF_8)
        var result = postJson(url, body, referer)
        if (result.status == 401 || result.status == 403 || isLoginFailure(result.bytes)) {
            ensureLogin(force = true)
            result = postJson(url, body, referer)
        }
        return result
    }

    @Synchronized
    private fun ensureGate(force: Boolean = false) {
        if (gateReady && !force) return
        val headers = mapOf(
            "User-Agent" to USER_AGENT,
            "Accept-Language" to "zh-CN,zh;q=0.9,ja;q=0.6,en;q=0.5",
            "Accept" to "*/*",
            "x-site-gate" to "1",
            "Origin" to ORIGIN,
            "Referer" to "$ORIGIN/zones/ltx",
        )
        val result = request("$ORIGIN/_browse/gate", "POST", headers, ByteArray(0))
        absorbCookies(result)
        if (result.status !in 200..299) throw DiscoverException("javcosmos 过门失败（HTTP ${result.status}）")
        gateReady = true
    }

    @Synchronized
    private fun ensureLogin(force: Boolean = false) {
        if (loginReady && !force) return
        if (force) loginReady = false
        performLogin()
    }

    private fun performLogin() {
        ensureGate(force = !gateReady)
        val visit = UUID.randomUUID().toString().lowercase()
        val checkHeaders = LinkedHashMap<String, String>().apply {
            put("X-Check-Visit", visit)
            put("X-Check-Flow", "login")
            put("X-Check-Event", "check_delayed")
            put("X-Check-Engaged", "1")
        }
        val check = postRaw(
            "$ORIGIN/api/account/signup-check",
            ByteArray(0),
            "$ORIGIN/en/auth/login",
            "*/*",
            checkHeaders,
            null,
        )
        absorbCookies(check)
        if (check.status !in 200..299) throw DiscoverException("javcosmos 登录准备失败（HTTP ${check.status}）")
        val offer = check.header("x-login-offer")
        if (offer.isBlank()) throw DiscoverException("javcosmos 未返回登录凭据，请稍后重试")
        val payload = JSONObject()
            .put("operation", "login")
            .put("username", ACCOUNT_USERNAME)
            .put("password", ACCOUNT_PASSWORD)
            .put("loginOffer", offer)
            .toString().toByteArray(Charsets.UTF_8)
        val credentialUrl = "$ORIGIN/api/account/credentials"
        val result = postRaw(
            credentialUrl,
            payload,
            "$ORIGIN/en/auth/login",
            "application/json, text/plain, */*",
            checkHeaders,
            "application/json",
        )
        absorbCookies(result)
        if (result.status != 200) throw DiscoverException("javcosmos 登录失败（HTTP ${result.status}）")
        val success = runCatching { JSONObject(result.text).optBoolean("ok", false) }.getOrDefault(false) ||
            result.text.contains("\"ok\":true")
        if (!success || !hasAuthCookie()) throw DiscoverException("javcosmos 登录未成功，账号或密码校验失败")
        loginReady = true
    }

    private fun hasAuthCookie(): Boolean = cookies.keys.any { key ->
        val lower = key.lowercase()
        lower.contains("auth-token") || (lower.startsWith("sb-") && !lower.contains("site"))
    }

    private fun cookieHeader(): String = cookies.keys.sorted().joinToString("; ") { "$it=${cookies[it].orEmpty()}" }

    private fun absorbCookies(result: HttpResult) {
        val fields = ArrayList<String>()
        for ((key, values) in result.headerValues) {
            if (key.lowercase() == "set-cookie") fields.addAll(values)
        }
        for (value in fields) {
            val split = Regex(",(?=\\s*[A-Za-z0-9_.-]+=)").split(value)
            for (line in split) {
                val first = line.substringBefore(';').trim()
                val eq = first.indexOf('=')
                if (eq <= 0) continue
                val name = first.substring(0, eq).trim()
                val rawValue = first.substring(eq + 1).trim()
                if (name.isEmpty()) continue
                if (rawValue.isEmpty() || rawValue == "deleted") cookies.remove(name) else cookies[name] = rawValue
            }
        }
    }

    private fun getText(url: String, referer: String, accept: String = "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"): HttpResult {
        // 已过门时不要再次进入 @Synchronized ensureGate：loadWork 持锁并并行抓磁力时会被这把锁串行化。
        if (!gateReady) ensureGate()
        val headers = LinkedHashMap<String, String>()
        headers["User-Agent"] = USER_AGENT
        headers["Accept-Language"] = "zh-CN,zh;q=0.9,ja;q=0.6,en;q=0.5"
        headers["Accept"] = accept
        headers["Referer"] = referer
        val cookie = cookieHeader()
        if (cookie.isNotBlank()) headers["Cookie"] = cookie
        val result = request(url, "GET", headers, null)
        absorbCookies(result)
        return result
    }

    private fun postJson(url: String, body: ByteArray, referer: String): HttpResult {
        if (!gateReady) ensureGate()
        val result = postRaw(url, body, referer, "application/json, text/plain, */*", emptyMap(), "application/json")
        absorbCookies(result)
        return result
    }

    private fun postRaw(
        url: String,
        body: ByteArray,
        referer: String,
        accept: String,
        extraHeaders: Map<String, String>,
        contentType: String?,
    ): HttpResult {
        val headers = LinkedHashMap<String, String>()
        headers["User-Agent"] = USER_AGENT
        headers["Accept-Language"] = "zh-CN,zh;q=0.9,ja;q=0.6,en;q=0.5"
        headers["Accept"] = accept
        headers["Origin"] = ORIGIN
        headers["Referer"] = referer
        if (contentType != null) headers["Content-Type"] = contentType
        headers.putAll(extraHeaders)
        val cookie = cookieHeader()
        if (cookie.isNotBlank()) headers["Cookie"] = cookie
        return request(url, "POST", headers, body)
    }

    private fun request(url: String, method: String, headers: Map<String, String>, body: ByteArray?): HttpResult {
        val conn = (URL(url).openConnection() as HttpURLConnection).apply {
            requestMethod = method
            connectTimeout = 15_000
            readTimeout = TIMEOUT_MS
            instanceFollowRedirects = true
            useCaches = false
        }
        for ((key, value) in headers) conn.setRequestProperty(key, value)
        if (method == "POST") {
            conn.doOutput = true
            val payload = body ?: ByteArray(0)
            conn.setFixedLengthStreamingMode(payload.size)
            conn.outputStream.use { it.write(payload) }
        }
        val status: Int
        val bytes: ByteArray
        try {
            status = conn.responseCode
            val stream = if (status in 200..299) conn.inputStream else conn.errorStream
            bytes = stream?.use { input ->
                val out = ByteArrayOutputStream()
                input.copyTo(out)
                out.toByteArray()
            } ?: ByteArray(0)
        } catch (error: Exception) {
            conn.disconnect()
            throw DiscoverException("javcosmos 网络请求失败：${error.message ?: "网络不可达"}")
        }
        val headerValues = LinkedHashMap<String, List<String>>()
        for ((key, value) in conn.headerFields) {
            if (key == null) continue
            headerValues[key] = value ?: emptyList()
        }
        conn.disconnect()
        return HttpResult(status, bytes, headerValues)
    }

    private fun isLoginFailure(data: ByteArray): Boolean = runCatching {
        val obj = JSONObject(String(data, Charsets.UTF_8))
        obj.optString("code").lowercase() == "login" || obj.optString("error").lowercase().contains("login")
    }.getOrDefault(false)

    private fun normalizeWorkId(raw: String): String = raw.filter(Char::isDigit)

    private fun orderedVariants(raw: List<String>): List<String> {
        val preferred = listOf("uncensored-leak", "standard")
        val result = ArrayList<String>()
        for (item in preferred) if (raw.contains(item)) result.add(item)
        for (item in raw) if (item.isNotBlank() && !result.contains(item)) result.add(item)
        return result
    }

    private fun variantLabel(variant: String): String = when (variant.lowercase()) {
        "uncensored-leak" -> "无码流出版"
        "standard" -> "普通版"
        else -> variant
    }

    private fun selectBestPlaylist(text: String, playlistUrl: String): String {
        var bestHeight = 0
        var bestUrl: String? = null
        var pendingHeight = 0
        for (line in text.lines().map { it.trim() }) {
            if (line.uppercase().startsWith("#EXT-X-STREAM-INF")) {
                pendingHeight = firstMatch(line, "RESOLUTION=\\d+x(\\d+)").toIntOrNull() ?: 0
                continue
            }
            if (line.isEmpty() || line.startsWith("#")) continue
            if (pendingHeight > 0) {
                val resolved = runCatching { URI(playlistUrl).resolve(line).toString() }.getOrNull()
                if (resolved != null && pendingHeight > bestHeight) {
                    bestHeight = pendingHeight
                    bestUrl = resolved
                }
            }
            pendingHeight = 0
        }
        return bestUrl ?: playlistUrl
    }

    private fun parseStringArray(array: JSONArray?): List<String> {
        if (array == null) return emptyList()
        val out = ArrayList<String>()
        for (i in 0 until array.length()) out.add(array.optString(i))
        return out
    }

    // ---- HTML 解析（详情 / 磁力 JSON） ----

    fun parseWorkDetail(html: String, workId: String): Detail {
        val headerHtml = firstMatch(html, "<header[^>]*class=\"[^\"]*catalogue-heading[^\"]*\"[^>]*>[\\s\\S]*?<h1\\b[^>]*>([\\s\\S]*?)</h1>")
        val codeRaw = stripTags(firstMatch(headerHtml, "<strong\\b[^>]*>([\\s\\S]*?)</strong>")).replace("\\s+".toRegex(), "")
        val title = stripTags(firstMatch(headerHtml, "<span\\b[^>]*>([\\s\\S]*?)</span>"))
        val factsHtml = firstMatch(html, "<section[^>]*class=\"[^\"]*detail-facts[^\"]*\"[^>]*>([\\s\\S]*?)</section>")
        val facts = parseFacts(factsHtml)
        val codeFromFacts = (facts["番号"] ?: "").replace("复制", "").replace("\\s+".toRegex(), "")
        var finalCode = codeRaw.ifBlank { codeFromFacts }
        if (finalCode.isBlank()) finalCode = "LTX-$workId"

        val stillsSection = firstMatch(html, "<section[^>]*class=\"[^\"]*work-stills[^\"]*\"[^>]*>([\\s\\S]*?)</section>")
        var stillCandidates: MutableList<String> = ArrayList()
        if (stillsSection.isNotBlank()) {
            stillCandidates.addAll(allMatches(stillsSection, "(?:href|src)=\"(https://[^\"]+?\\.(?:jpe?g|webp)(?:\\?[^\"]*)?)\"").flatten().map { decodeEntities(it) })
        }
        if (stillCandidates.isEmpty()) {
            val rows = allMatches(html, "(https://awsimgsrc\\.dmm\\.co\\.jp/pics_dig/digital/video/[a-z0-9]+/[a-z0-9]+jp-(\\d+)\\.jpg)")
            stillCandidates = rows.mapNotNull { row ->
                if (row.size > 2) (row[2].toIntOrNull() ?: 999) to decodeEntities(row[1]) else null
            }.sortedBy { it.first }.map { it.second }.toMutableList()
        }
        val stills = ArrayList<String>()
        val seenStills = HashSet<String>()
        for (url in stillCandidates.sortedBy { firstMatch(it, "jp-(\\d+)\\.").toIntOrNull() ?: 999 }) {
            if (url.isNotBlank() && seenStills.add(url)) {
                stills.add(url)
                if (stills.size >= 24) break
            }
        }
        val titleJaRaw = stripTags(firstMatch(html, "<p[^>]*class=\"[^\"]*work-title-original[^\"]*\"[^>]*>([\\s\\S]*?)</p>"))
        val titleJa = titleJaRaw.replace(Regex("^日文原名\\s*"), "").trim()
        val coverFromDetail = decodeEntities(firstMatch(html, "<div[^>]*class=\"[^\"]*detail-cover[^\"]*\"[^>]*>[\\s\\S]*?<img\\b[^>]*src=\"([^\"]+)\""))
        val coverFromOg = decodeEntities(firstMatch(html, "<meta[^>]*property=\"og:image\"[^>]*content=\"([^\"]+)\""))
        val cover = coverFromDetail.ifBlank { coverFromOg }
        val score = firstMatch(html, "class=\"rating-value\"[^>]*>\\s*([0-9]+(?:\\.[0-9]+)?)\\s*<").toDoubleOrNull() ?: 0.0
        val actresses = parseActresses(facts["出演者"].orEmpty())
        val genres = unique(facts["类别"].orEmpty().split(Regex("\\s+")).filter { it.isNotBlank() })
        return Detail(
            workId = workId,
            code = finalCode,
            title = title,
            titleJa = titleJa,
            score = score,
            releaseDate = facts["发售日期"].orEmpty(),
            durationMinutes = firstMatch(facts["时长"].orEmpty(), "(\\d+)").toIntOrNull() ?: 0,
            maker = facts["制作片商"].orEmpty(),
            series = facts["系列"].orEmpty(),
            actresses = actresses,
            genres = genres,
            coverUrl = cover,
            stills = stills,
            detailUrl = "$ORIGIN/work/$workId",
        )
    }

    private fun parseFacts(html: String): Map<String, String> {
        val result = LinkedHashMap<String, String>()
        for (row in allMatches(html, "<dt\\b[^>]*>([\\s\\S]*?)</dt>\\s*<dd\\b[^>]*>([\\s\\S]*?)</dd>")) {
            if (row.size <= 2) continue
            val key = stripTags(row[1]).replace("\\s+".toRegex(), "")
            val value = stripTags(row[2])
            if (key.isNotBlank() && !result.containsKey(key)) result[key] = value
        }
        return result
    }

    private fun parseActresses(raw: String): List<String> {
        if (raw.isBlank()) return emptyList()
        val femalePart = raw.substringBefore("♂")
        val cleaned = femalePart.replace(Regex("[♀︎\\u2640\\uFE0E]"), " ").replace("写真集", " ")
        return unique(cleaned.split(Regex("\\s+")).map { it.trim() }.filter { it.isNotBlank() && it.length <= 32 })
    }

    private fun unique(values: List<String>): List<String> {
        val out = ArrayList<String>()
        val seen = HashSet<String>()
        for (value in values) {
            val trimmed = value.trim()
            if (trimmed.isNotBlank() && seen.add(trimmed)) out.add(trimmed)
        }
        return out
    }

    fun parseMagnets(data: ByteArray, workId: String, code: String): Magnets {
        val envelope = runCatching { JSONObject(String(data, Charsets.UTF_8)) }.getOrNull()
            ?: return Magnets(state = "parse_error")
        if (envelope.optString("code").lowercase() == "login") {
            return Magnets(state = "login_required")
        }
        val displayCode = code.trim().ifBlank { "LTX-$workId" }
        val combined = ArrayList<Pair<Int, Link>>()
        var order = 0
        envelope.optJSONObject("owner")?.let { owner ->
            val ownerSize = owner.optString("size").trim()
            val ownerDate = owner.optString("date")
            for ((field, raw) in listOf("magnet" to owner.optString("magnet"), "ed2k" to owner.optString("ed2k"))) {
                val link = raw.trim()
                if (link.isEmpty()) continue
                combined.add(order to Link(
                    link = link,
                    kind = linkKind(link, field),
                    title = "$displayCode · LTX 无码（推荐）",
                    sizeText = ownerSize,
                    provider = "ltx",
                    quality = "LTX",
                    isLtx = true,
                    published = ownerDate,
                    tags = listOf("LTX 推荐"),
                ))
                order++
            }
        }
        val items = envelope.optJSONArray("items")
        if (items != null) {
            for (i in 0 until items.length()) {
                val item = items.optJSONObject(i) ?: continue
                val magnet = item.optString("magnet").trim()
                val ed2k = item.optString("ed2k").trim()
                val link = magnet.ifBlank { ed2k }
                if (link.isEmpty()) continue
                val kind = linkKind(link, if (magnet.isBlank()) "ed2k" else "magnet")
                val provider = item.optString("provider").ifBlank { "sukebei" }.trim()
                val text = "$provider ${item.optString("source")} ${item.optString("title")}".lowercase()
                val isLtx = item.optBoolean("isLtx", false) || item.optBoolean("is_ltx", false) || text.contains("ltx")
                val tags = ArrayList<String>()
                if (isLtx) tags.add("LTX")
                val quality = item.optString("quality").trim()
                if (quality.isNotEmpty()) tags.add(quality)
                if (item.optBoolean("subtitle", false)) tags.add("中文字幕")
                if (item.optBoolean("uncensored", false)) tags.add("无码")
                combined.add(order to Link(
                    link = link,
                    kind = kind,
                    title = item.optString("title").trim(),
                    sizeText = item.optString("size").trim(),
                    provider = provider,
                    quality = quality,
                    isLtx = isLtx,
                    published = item.optString("published"),
                    tags = unique(tags),
                ))
                order++
            }
        }
        // JSON 布尔键兼容：isLtx / is_ltx 两种字段都可能出现。
        val sorted = combined.sortedWith(compareBy<Pair<Int, Link>>({ resourcePriority(it.second) }, { it.first }))
        val seen = HashSet<String>()
        val resources = ArrayList<Link>()
        for ((_, link) in sorted) {
            if (link.link.isNotBlank() && seen.add(link.link)) resources.add(link)
        }
        return Magnets(
            resources = resources,
            ownerPublicAt = envelope.optString("ownerPublicAt"),
            state = envelope.optString("state"),
            total = envelope.optInt("total", resources.size),
        )
    }

    private fun linkKind(link: String, fallback: String): String {
        val lower = link.lowercase()
        if (lower.startsWith("magnet:")) return "magnet"
        if (lower.startsWith("ed2k:")) return "ed2k"
        return if (fallback.lowercase() == "ed2k") "ed2k" else "magnet"
    }

    private fun resourcePriority(link: Link): Int {
        if (link.isLtx && link.kind == "magnet") return 0
        if (link.isLtx && link.kind == "ed2k") return 1
        if (link.kind == "magnet") return 2
        if (link.kind == "ed2k") return 3
        return 4
    }

    // ---- HTML 工具 ----

    fun decodeEntities(input: String): String {
        if (input.isEmpty()) return input
        val entityRegex = Regex("&(#x[0-9a-fA-F]+|#\\d+|amp|lt|gt|quot|apos|nbsp);")
        return entityRegex.replace(input) { match ->
            val token = match.groupValues[1]
            when {
                token == "amp" -> "&"
                token == "lt" -> "<"
                token == "gt" -> ">"
                token == "quot" -> "\""
                token == "apos" -> "'"
                token == "nbsp" -> " "
                token.startsWith("#x") -> token.substring(2).toIntOrNull(16)?.let { codePointToString(it) } ?: match.value
                token.startsWith("#") -> token.substring(1).toIntOrNull()?.let { codePointToString(it) } ?: match.value
                else -> match.value
            }
        }
    }

    private fun codePointToString(codePoint: Int): String = runCatching {
        String(Character.toChars(codePoint))
    }.getOrDefault("")

    fun stripTags(input: String): String {
        if (input.isEmpty()) return ""
        val withoutScripts = input.replace(Regex("(?is)<(script|style)[^>]*>.*?</\\1>"), " ")
        val noTags = withoutScripts.replace(Regex("(?is)<[^>]+>"), " ")
        return decodeEntities(noTags).replace(Regex("\\s+"), " ").trim()
    }

    fun firstMatch(input: String, pattern: String): String {
        if (input.isEmpty()) return ""
        val match = Regex(pattern, RegexOption.IGNORE_CASE).find(input) ?: return ""
        return match.groupValues.getOrNull(1).orEmpty()
    }

    fun allMatches(input: String, pattern: String): List<List<String>> {
        if (input.isEmpty()) return emptyList()
        val regex = Regex(pattern, RegexOption.IGNORE_CASE)
        return regex.findAll(input).map { m ->
            val groups = ArrayList<String>(m.groupValues.size)
            for (i in 0 until m.groupValues.size) groups.add(m.groupValues[i])
            groups
        }.toList()
    }

    fun encodeQuery(value: String): String = URLEncoder.encode(value, "UTF-8").replace("+", "%20")
}
