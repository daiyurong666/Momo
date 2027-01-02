package com.hzs.mo.data.subscription

import android.content.Context
import android.content.SharedPreferences
import com.hzs.mo.data.discover.DomainHttp
import com.hzs.mo.domain.subscription.HubAuthResponseParser
import com.hzs.mo.domain.subscription.HubCatalogEntry
import com.hzs.mo.domain.subscription.HubPointsPolicy
import org.json.JSONObject

/**
 * Hub 订阅广场客户端（对齐 MOMHub/HubCatalogClient.swift，并补齐官网频道认证刷新）：
 *  - 内置凭据与上游 Info.plist 的 MOMHubAccessKey 一致；作者编号/昵称从登录响应读取，
 *    首次无缓存时回退内置账号（咔咔 / au_JmmUSjibt8sx）；
 *  - 登录 `POST /api/authors/login`，读取顶层 `author.id` / `author.nickname` / `channelFrozen`，
 *    保存 `hgplaza_author` Cookie；
 *  - 目录 `GET /api/catalog` 只返回元数据（没有下载路径），下载路径固定为 `/s/<slug>.json`；
 *  - 票据 `POST /api/download-link` body `{path, account, importHit}`，409 时重新登录一次；
 *  - 首次下载/导入需要积分时直接按官网同款 `POST /api/points/unlock` 自动同意解锁（无二次确认），
 *    解锁后重取票据并持久化余额与已解锁 slug；
 *  - 目录顶层 `site.points.unlockCost` 作为每条源的默认解锁单价；
 *  - 频道认证刷新 `POST /api/authors/me/channel-refresh`（官网顶部「刷新认证状态」同一接口）；
 *  - 非 2xx 时优先透出服务端 JSON 的 `error` 文案（例如频道关注校验），不再只报通用状态码。
 */
class HubCatalogClient(
    context: Context?,
    prefsProvider: ((String) -> SharedPreferences)? = null,
) {
    private val prefs = prefsProvider?.invoke("mom_hub_catalog")
        ?: context?.getSharedPreferences("mom_hub_catalog", Context.MODE_PRIVATE)
        ?: throw IllegalStateException("HubCatalogClient requires context or prefsProvider")
    private val base = "https://hub.zxsos.codes"
    private val cookies = LinkedHashMap<String, String>()
    private val hitPending = HashSet<String>()
    private val hitConfirmed = HashSet<String>()
    @Volatile
    private var lastUnlockNotice: String = ""

    init {
        val stored = prefs.getString("cookies", "").orEmpty()
        for (part in stored.split(';')) {
            val pair = part.trim()
            val eq = pair.indexOf('=')
            if (eq > 0) cookies[pair.substring(0, eq).trim()] = pair.substring(eq + 1).trim()
        }
    }

    fun savedKey(): String = prefs.getString("key", "").orEmpty().ifBlank { DEFAULT_KEY }

    fun savedAccount(): String = prefs.getString("account", "").orEmpty().ifBlank { DEFAULT_AUTHOR_ID }

    fun savedNickname(): String = prefs.getString("nickname", "").orEmpty().ifBlank { DEFAULT_NICKNAME }

    fun savedChannelFrozen(): Boolean = prefs.getBoolean("channelFrozen", true)

    fun hasChannelStatus(): Boolean = prefs.getBoolean("channelChecked", false)

    fun savedAuthMessage(): String = prefs.getString("authMessage", "").orEmpty()

    fun savedPoints(): Int = prefs.getInt("points", -1)

    fun savedUnlockedSlugs(): Set<String> = prefs.getStringSet("unlockedSlugs", emptySet()).orEmpty().toSet()

    fun lastPointsMessage(): String = lastUnlockNotice.ifBlank { prefs.getString("pointsMessage", "").orEmpty() }

    fun savedUnlockCost(): Int = prefs.getInt("unlockCost", DEFAULT_UNLOCK_COST)

    private fun savePoints(points: Int, slugs: Collection<String>? = null, message: String = "") {
        if (points >= 0) prefs.edit().putInt("points", points).apply()
        if (slugs != null && slugs.isNotEmpty()) {
            val merged = savedUnlockedSlugs() + slugs
            prefs.edit().putStringSet("unlockedSlugs", merged).apply()
        }
        if (message.isNotBlank()) {
            lastUnlockNotice = message
            prefs.edit().putString("pointsMessage", message).apply()
        }
    }

    /** 对齐官网顶部余额：`GET /api/authors/me` 读取 points / unlockedSlugs。 */
    fun refreshAccountState(): Int {
        var response = getWithCookie("$base/api/authors/me")
        if (response.status == 401 && savedKey().isNotBlank()) {
            login(savedKey())
            response = getWithCookie("$base/api/authors/me")
        }
        if (!response.isSuccessful) return savedPoints()
        val state = HubPointsPolicy.parseAccountPoints(response.body) ?: return savedPoints()
        val points = if (state.points >= 0) state.points else savedPoints()
        savePoints(points, state.unlockedSlugs)
        return points
    }

    /** 仅用于诊断日志：不输出完整 Cookie 值。 */
    fun sessionDiagnostic(): String =
        "account=${savedAccount()} nickname=${savedNickname()} channelFrozen=${savedChannelFrozen()} " +
            "cookieKeys=${cookies.keys.joinToString(",")} cookieLen=${cookieHeader().length}"

    fun isLoggedIn(): Boolean = cookies.containsKey("hgplaza_author") && savedAccount().isNotBlank()

    fun login(key: String = savedKey()): HubSession {
        val cleanKey = key.trim()
        if (cleanKey.isEmpty()) throw IllegalStateException("请先填写 Hub 作者访问 key")
        val response = DomainHttp.postJson(
            "$base/api/authors/login",
            JSONObject().put("key", cleanKey).toString(),
            headers = mapOf("Origin" to base, "Referer" to "$base/", "Accept" to "application/json"),
            timeoutMs = 14000,
        )
        mergeCookies(response.headers)
        if (!response.isSuccessful) {
            throw IllegalStateException(catalogHttpError(response.status, response.body))
        }
        val root = runCatching { JSONObject(response.body) }.getOrElse {
            throw IllegalStateException("Hub 广场返回的不是 JSON（可能被 Cloudflare 风控拦截，请稍后重试）")
        }
        val snapshot = HubAuthResponseParser.parseLogin(response.body)
        val storedAccount = prefs.getString("account", "").orEmpty()
        val rootAuthor = root.optJSONObject("author")
        val account = snapshot.account.ifBlank { rootAuthor?.optString("id").orEmpty() }.ifBlank { storedAccount }
        if (account.isBlank()) throw IllegalStateException("Hub 登录响应缺少作者编号，请稍后重试")
        val nickname = snapshot.nickname.ifBlank {
            prefs.getString("nickname", "").orEmpty().ifBlank { DEFAULT_NICKNAME }
        }
        val frozen = snapshot.channelFrozen ?: prefs.getBoolean("channelFrozen", true)
        cookies["hgplaza_author"] = cookies["hgplaza_author"].orEmpty()
        val editor = prefs.edit()
            .putString("key", cleanKey)
            .putString("account", account)
            .putString("nickname", nickname)
            .putBoolean("channelFrozen", frozen)
            .putString("cookies", cookieHeader())
        if (snapshot.channelFrozen != null) editor.putBoolean("channelChecked", true)
        editor.apply()
        if (cookies["hgplaza_author"].isNullOrBlank()) {
            throw IllegalStateException("Hub 登录响应未下发登录 Cookie，请稍后重试")
        }
        return HubSession(account, cleanKey, cookieHeader())
    }

    fun fetchCatalog(key: String = savedKey()): List<HubCatalogEntry> {
        if (!isLoggedIn() || savedKey() != key.trim()) login(key)
        val response = getWithCookie("$base/api/catalog")
        if (response.status == 401 || response.status == 403) {
            login(key)
            val retry = getWithCookie("$base/api/catalog")
            if (!retry.isSuccessful) throw IllegalStateException(catalogHttpError(retry.status, retry.body))
            return parseCatalog(retry.body)
        }
        if (!response.isSuccessful) throw IllegalStateException(catalogHttpError(response.status, response.body))
        runCatching { refreshAccountState() }
        return parseCatalog(response.body)
    }

    /**
     * 调用官网同款接口 `POST /api/authors/me/channel-refresh` 检测官方频道 @HGhubX 关注状态。
     * 返回 ok 表示服务端已确认关注；false 时 message 为站点原始提示。
     */
    fun refreshChannelAuth(key: String = savedKey()): HubChannelRefreshResult {
        if (!isLoggedIn() || savedKey() != key.trim()) login(key)
        var response = postChannelRefresh()
        if (response.status == 401 || response.status == 409) {
            login(key)
            response = postChannelRefresh()
        }
        val parsed = HubAuthResponseParser.parseStatus(response.body)
        val frozen = parsed.channelFrozen ?: if (response.isSuccessful) savedChannelFrozen() else true
        val account = parsed.account.ifBlank { prefs.getString("account", "").orEmpty() }
        val nickname = parsed.nickname.ifBlank { prefs.getString("nickname", "").orEmpty().ifBlank { DEFAULT_NICKNAME } }
        val root = runCatching { JSONObject(response.body) }.getOrNull()
        val serverError = root?.optString("error").orEmpty().trim()
        val message = when {
            response.isSuccessful && !frozen -> "已确认关注官方频道 @HGhubX，账号权限已恢复。"
            response.isSuccessful -> serverError.ifBlank { "尚未检测到关注 @HGhubX 官方频道，请先点击关注后再刷新。" }
            serverError.isNotBlank() -> serverError
            else -> catalogHttpError(response.status, response.body)
        }
        val editor = prefs.edit()
            .putBoolean("channelFrozen", frozen)
            .putBoolean("channelChecked", true)
            .putString("authMessage", message)
        if (account.isNotBlank()) editor.putString("account", account)
        if (nickname.isNotBlank()) editor.putString("nickname", nickname)
        editor.apply()
        return HubChannelRefreshResult(
            ok = response.isSuccessful && !frozen,
            channelFrozen = frozen,
            message = message,
        )
    }

    fun downloadPackage(entry: HubCatalogEntry, key: String = savedKey()): ByteArray {
        if (!isLoggedIn() || savedKey() != key.trim()) login(key)
        val slug = entry.id.trim().ifBlank { entry.path.substringAfterLast('/').substringBeforeLast(".json") }
        if (slug.isBlank()) throw IllegalStateException("广场条目缺少订阅编号")
        val path = "/s/$slug.json"
        val ticket = obtainTicket(path, slug, entry, key)
        val url = if (ticket.startsWith("http")) ticket else "$base/${ticket.trimStart('/')}"
        val headers = mapOf(
            "Cookie" to cookieHeader(),
            "Referer" to "$base/",
            "Accept" to "application/json, */*",
        )
        val packageResponse = DomainHttp.get(url, headers, timeoutMs = 18000)
        if (!packageResponse.isSuccessful) {
            throw IllegalStateException("订阅包下载失败：" + catalogHttpError(packageResponse.status, packageResponse.body))
        }
        val body = packageResponse.body.trim()
        if (body.startsWith("<")) throw IllegalStateException("订阅包下载被拦截（返回网页而非 JSON）")
        if (runCatching { JSONObject(body) }.isFailure) throw IllegalStateException("订阅包不是有效 JSON")
        val bytes = body.toByteArray(Charsets.UTF_8)
        if (bytes.size > 3 * 1024 * 1024) throw IllegalStateException("订阅包超过 3 MB 限制")
        return bytes
    }

    /**
     * 取票据：首次命中按官网 `importHit` 语义上报；遇到 402 POINTS_REQUIRED 时不再弹窗，
     * 直接调用 `/api/points/unlock` 自动同意扣积分解锁，成功后重取票据。
     */
    private fun obtainTicket(path: String, slug: String, entry: HubCatalogEntry, key: String): String {
        val pending = HubPointsPolicy.importHitPending(hitPending, slug)
        if (pending) hitPending.add(slug)
        var ticket: String?
        try {
            ticket = requestTicket(path, slug, pending)
        } catch (required: PointsRequiredException) {
            autoUnlock(entry, slug, required, key)
            ticket = requestTicket(path, slug, false)
        }
        if (ticket == null) {
            // 409：服务端会话已切换，重新登录一次再取票据；仍可能需要积分解锁。
            login(key)
            try {
                ticket = requestTicket(path, slug, false)
            } catch (required: PointsRequiredException) {
                autoUnlock(entry, slug, required, key)
                ticket = requestTicket(path, slug, false)
            }
        }
        if (ticket.isNullOrBlank()) throw IllegalStateException("未能取得订阅包下载票据，请稍后重试")
        return ticket
    }

    /** 官网 UnlockConfirmModal 确认后的同一请求：`POST /api/points/unlock`，无弹窗自动同意。 */
    private fun autoUnlock(entry: HubCatalogEntry, slug: String, required: PointsRequiredException, key: String) {
        val slugs = HubPointsPolicy.unlockSlugs(slug, required.missingSlugs)
        val cost = HubPointsPolicy.effectiveCost(required.cost, entry.unlockCost, savedUnlockCost())
        val knownBalance = if (required.balance >= 0) required.balance else savedPoints()
        if (knownBalance >= 0 && knownBalance < cost) {
            throw IllegalStateException(HubPointsPolicy.insufficientMessage(knownBalance, cost, entry.name))
        }
        val payload = HubPointsPolicy.unlockPayload(slugs, cost)
        var response = postPointsUnlock(payload)
        if (response.status == 401 || response.status == 409) {
            login(key)
            response = postPointsUnlock(payload)
        }
        val root = runCatching { JSONObject(response.body) }.getOrNull()
        if (!response.isSuccessful || root == null || (root.has("ok") && !root.optBoolean("ok", false))) {
            val message = root?.optString("error").orEmpty().ifBlank { root?.optString("message").orEmpty() }.trim()
            if (HubPointsPolicy.isInsufficient(response.status, root?.optString("code").orEmpty())) {
                val balance = root?.optInt("balance", knownBalance) ?: knownBalance
                throw IllegalStateException(HubPointsPolicy.insufficientMessage(balance, cost, entry.name))
            }
            throw IllegalStateException(message.ifBlank { "积分解锁失败：" + catalogHttpError(response.status, response.body) })
        }
        val unlockedResult = HubPointsPolicy.parseUnlock(response.body, slugs, cost, knownBalance, entry.name)
        savePoints(unlockedResult.balance, unlockedResult.unlockedSlugs, unlockedResult.notice)
        // 服务端可能对幂等重试返回已解锁集合；本地记录用于目录角标与后续直接取票据。
        prefs.edit().putInt("unlockCost", savedUnlockCost()).apply()
    }

    private fun postPointsUnlock(payload: String): DomainHttp.Response = DomainHttp.postJson(
        "$base/api/points/unlock",
        payload,
        headers = mapOf("Cookie" to cookieHeader(), "Origin" to base, "Referer" to "$base/", "Accept" to "application/json"),
        timeoutMs = 16000,
    )

    /** 返回票据 URL；HTTP 409 表示需要重新登录后重试（返回 null）；402 抛出待自动解锁异常。 */
    private fun requestTicket(path: String, slug: String, importHit: Boolean): String? {
        val account = savedAccount()
        if (account.isBlank()) throw IllegalStateException("Hub 登录账号缺失，请重新登录")
        val payload = JSONObject()
            .put("path", path)
            .put("account", account)
        // 对齐官网 Me(e)：仅首次命中 pending 传 true；解锁后重取/已确认命中固定 false。
        if (importHit) payload.put("importHit", true) else payload.put("importHit", false)
        val response = DomainHttp.postJson(
            "$base/api/download-link",
            payload.toString(),
            headers = mapOf("Cookie" to cookieHeader(), "Origin" to base, "Referer" to "$base/", "Accept" to "application/json"),
            timeoutMs = 15000,
        )
        if (response.status == 409) return null
        val parsedError = runCatching { JSONObject(response.body) }.getOrNull()
        val errorCode = parsedError?.optString("code").orEmpty()
        if (response.status == 402 || errorCode == "POINTS_REQUIRED") {
            val required = HubPointsPolicy.parsePointsRequired(response.body)
            throw PointsRequiredException(
                message = required.error.ifBlank { "获取该源需要消耗积分解锁" },
                cost = required.cost,
                balance = required.balance,
                missingSlugs = required.missingSlugs,
            )
        }
        if (!response.isSuccessful) {
            val parsed = runCatching { JSONObject(response.body) }.getOrNull()
            val code = parsed?.optString("code").orEmpty()
            if (response.status == 428 || code == "CHANNEL_AUTH_REQUIRED") {
                prefs.edit()
                    .putBoolean("channelFrozen", true)
                    .putBoolean("channelChecked", true)
                    .apply()
            }
            throw IllegalStateException("票据请求失败：" + catalogHttpError(response.status, response.body))
        }
        val root = runCatching { JSONObject(response.body) }.getOrNull()
            ?: throw IllegalStateException("下载地址响应不是 JSON")
        val hitsHeader = response.headers.entries.firstOrNull { it.key.equals("x-plaza-hits", ignoreCase = true) }?.value?.firstOrNull().orEmpty()
        if (HubPointsPolicy.hitsConfirmed(hitsHeader, slug)) hitConfirmed.add(slug)
        val data = root.optJSONObject("data") ?: root
        return listOf("url", "download_url", "downloadUrl", "link")
            .map { data.optString(it).trim() }
            .firstOrNull { it.isNotBlank() }
            ?: throw IllegalStateException("下载地址响应缺少 url")
    }

    private fun postChannelRefresh(): DomainHttp.Response = DomainHttp.postJson(
        "$base/api/authors/me/channel-refresh",
        "{}",
        headers = mapOf(
            "Cookie" to cookieHeader(),
            "Origin" to base,
            "Referer" to "$base/",
            "Accept" to "application/json",
        ),
        timeoutMs = 16000,
    )

    private fun getWithCookie(url: String): DomainHttp.Response = DomainHttp.get(
        url,
        headers = mapOf("Cookie" to cookieHeader(), "Origin" to base, "Referer" to "$base/", "Accept" to "application/json"),
        timeoutMs = 14000,
    )

    private fun parseCatalog(body: String): List<HubCatalogEntry> {
        val parsed = runCatching { JSONObject(body) }.getOrNull()
            ?: throw IllegalStateException("Hub 广场返回的不是 JSON（可能被 Cloudflare 风控拦截）")
        val data = parsed.opt("data") ?: parsed
        var array: org.json.JSONArray? = null
        if (data is org.json.JSONArray) array = data
        if (data is JSONObject) {
            array = data.optJSONArray("sources") ?: data.optJSONArray("items") ?: data.optJSONArray("list") ?: data.optJSONArray("packages")
        }
        if (array == null) {
            array = parsed.optJSONArray("sources") ?: parsed.optJSONArray("items") ?: parsed.optJSONArray("list")
        }
        if (array == null) throw IllegalStateException("订阅广场没有返回任何条目")
        val globalUnlockCost = HubPointsPolicy.catalogUnlockCost(body, savedUnlockCost())
        if (globalUnlockCost != savedUnlockCost()) prefs.edit().putInt("unlockCost", globalUnlockCost).apply()
        val entries = ArrayList<HubCatalogEntry>()
        for (i in 0 until array.length()) {
            val obj = array.optJSONObject(i) ?: continue
            val packageObj = obj.optJSONObject("package") ?: obj.optJSONObject("manifest") ?: obj
            val slug = firstText(obj, "slug", "id", "baseManifestId", "source_id")
            val id = slug.ifBlank { firstText(packageObj, "id", "slug") }
            val name = firstText(obj, "name", "title").ifBlank { firstText(packageObj, "name", "title") }.ifBlank { id }
            val explicitPath = firstText(obj, "path", "download_path", "downloadPath", "package_path", "file_path")
                .ifBlank { firstText(packageObj, "path", "download_path") }
            val path = explicitPath.ifBlank { if (id.isBlank()) "" else "/s/$id.json" }
            if (id.isBlank() && path.isBlank()) continue
            val authorRaw = obj.opt("author")
            val author = when (authorRaw) {
                is JSONObject -> firstText(authorRaw, "nickname", "name", "title")
                null -> ""
                else -> authorRaw.toString()
            }.ifBlank { firstText(obj, "authorNickname", "author_name").ifBlank { firstText(packageObj, "author") } }
            val tags = ArrayList<String>()
            obj.optJSONArray("tags")?.let { tagArray ->
                for (t in 0 until tagArray.length()) tagArray.optString(t).trim().takeIf { it.isNotEmpty() }?.let(tags::add)
            }
            obj.optJSONArray("topics")?.let { topicArray ->
                for (t in 0 until topicArray.length()) topicArray.optString(t).trim().takeIf { it.isNotEmpty() && it !in tags }?.let(tags::add)
            }
            val version = firstText(obj, "version").ifBlank { firstText(packageObj, "version") }.ifBlank { "1.0" }
            val summary = firstText(obj, "summary", "description", "intro").ifBlank { firstText(packageObj, "summary", "description") }
            val entryUnlockCost = HubPointsPolicy.entryUnlockCost(obj, packageObj, globalUnlockCost)
            entries.add(
                HubCatalogEntry(
                    id = id.ifBlank { path.substringAfterLast('/').substringBeforeLast(".json") },
                    name = name,
                    author = author.ifBlank { "未署名" },
                    version = version,
                    summary = summary,
                    tags = tags,
                    path = path,
                    installed = false,
                    unlockCost = entryUnlockCost,
                )
            )
        }
        if (entries.isEmpty()) throw IllegalStateException("订阅广场没有可用条目")
        return entries
    }

    private fun mergeCookies(headers: Map<String, List<String>>) {
        val values = headers.entries.firstOrNull { it.key.equals("set-cookie", ignoreCase = true) }?.value.orEmpty()
        for (header in values) {
            val pair = header.substringBefore(';').trim()
            val eq = pair.indexOf('=')
            if (eq > 0) cookies[pair.substring(0, eq).trim()] = pair.substring(eq + 1).trim()
        }
        prefs.edit().putString("cookies", cookieHeader()).apply()
    }

    private fun cookieHeader(): String = cookies.entries.joinToString("; ") { "${it.key}=${it.value}" }

    private fun catalogHttpError(status: Int, body: String): String {
        val parsed = runCatching { JSONObject(body) }.getOrNull()
        val serverError = parsed?.optString("error").orEmpty().ifBlank { parsed?.optString("message").orEmpty() }.trim()
        val serverCode = parsed?.optString("code").orEmpty().trim()
        if (serverError.isNotBlank()) {
            val suffix = "HTTP $status" + if (serverCode.isNotBlank() && serverCode !in serverError) " / $serverCode" else ""
            return "$serverError（$suffix）"
        }
        val short = body.trim().take(80)
        return when (status) {
            403, 429, 503 -> "Hub 广场被站点风控拦截（HTTP $status），请稍后重试"
            401 -> "Hub 作者 key 无效或已过期"
            409 -> "Hub 会话已切换，请重试"
            428 -> "请先关注官方频道 @HGhubX，再点「刷新认证状态」恢复下载权限"
            else -> "Hub 广场请求失败（HTTP $status）$short"
        }
    }

    private fun firstText(obj: JSONObject, vararg keys: String): String {
        for (key in keys) {
            val value = obj.opt(key) ?: continue
            if (value == JSONObject.NULL) continue
            val text = value.toString().trim()
            if (text.isNotEmpty()) return text
        }
        return ""
    }

    data class HubSession(val account: String, val key: String, val cookie: String)

    data class HubChannelRefreshResult(val ok: Boolean, val channelFrozen: Boolean, val message: String)

    private class PointsRequiredException(
        message: String,
        val cost: Int,
        val balance: Int,
        val missingSlugs: List<String>,
    ) : IllegalStateException(message)

    companion object {
        const val DEFAULT_KEY = "hgak_eoLq417KgzayYDR4Q2Dhe1EvOSfqefAm"
        const val DEFAULT_AUTHOR_ID = "au_JmmUSjibt8sx"
        const val DEFAULT_NICKNAME = "咔咔"
        const val DEFAULT_UNLOCK_COST = 10
    }
}