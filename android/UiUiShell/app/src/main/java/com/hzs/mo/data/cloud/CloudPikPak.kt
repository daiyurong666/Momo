package com.hzs.mo.data.cloud

import android.content.Context
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import java.security.MessageDigest
import java.util.Locale
import java.util.UUID

data class PikPakSession(
    val accessToken: String,
    val refreshToken: String,
    val sub: String,
    val scope: String,
    val expiresAt: Long,
    val deviceId: String,
    val username: String = "",
)

data class PikPakDeviceAuth(
    val deviceCode: String,
    val deviceId: String,
    val userCode: String,
    val expiresAt: Long,
    val intervalSeconds: Int,
    val verificationUrl: String,
)

sealed class PikPakPollResult {
    data object Pending : PikPakPollResult()
    data class SlowDown(val intervalSeconds: Int) : PikPakPollResult()
    data class Authorized(val session: PikPakSession) : PikPakPollResult()
}

object CloudPikPakStore {
    private const val PREFS = "mom_cloud_pikpak"
    private const val KEY = "session"

    fun session(context: Context): PikPakSession? {
        val raw = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(KEY, "").orEmpty()
        if (raw.isBlank()) return null
        return runCatching {
            val o = JSONObject(raw)
            val access = o.optString("accessToken")
            if (access.isBlank()) return null
            PikPakSession(
                accessToken = access,
                refreshToken = o.optString("refreshToken"),
                sub = o.optString("sub"),
                scope = o.optString("scope", "user pan offline"),
                expiresAt = o.optLong("expiresAt", 0L),
                deviceId = o.optString("deviceId"),
                username = o.optString("username"),
            )
        }.getOrNull()
    }

    fun save(context: Context, session: PikPakSession) {
        val o = JSONObject()
            .put("accessToken", session.accessToken)
            .put("refreshToken", session.refreshToken)
            .put("sub", session.sub)
            .put("scope", session.scope)
            .put("expiresAt", session.expiresAt)
            .put("deviceId", session.deviceId)
            .put("username", session.username)
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putString(KEY, o.toString()).apply()
    }

    fun clear(context: Context) {
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().clear().apply()
    }
}

/** PikPak 原生协议客户端（对齐 Swift MOMPikPak/PikPakClient：设备授权、token 刷新、秒传/离线、清晰度直链）。 */
object CloudPikPakClient {
    private const val USER_BASE = "https://user.mypikpak.com"
    private const val DRIVE_BASE = "https://api-drive.mypikpak.com"
    private const val CLIENT_ID = "YNxT9w7GMdWvEOKa"
    private const val CLIENT_SECRET = "dbw2OtmVEeuUvIptb1Coyg"
    const val USER_AGENT = "ANDROID-com.pikcloud.pikpak/1.21.0"
    private const val PACKAGE_NAME = "com.pikcloud.pikpak"
    private const val CLIENT_VERSION = "1.21.0"
    private const val DEFAULT_SCOPE = "user pan offline"
    private val CAPTCHA_SALTS = listOf(
        "", "E32cSkYXC2bciKJGxRsE8ZgwmH/YwkvpD6/O9guSOa2irCwciH4xPHaH", "QtqgfMgHP2TFl",
        "zOKgHT56L7nIzFzDpUGhpWFrgP53m3G6ML", "S", "THxpsktzfFXizUv7DK1y/N7NZ1WhayViluBEvAJJ8bA1Wr6",
        "y9PXH3xGUhG/zQI8CaapRw2LhldCaFM9CRlKpZXJvj+pifu", "+RaaG7T8FRTI4cP019N5y9ofLyHE9ySFUr", "6Pf1l8UTeuzYldGtb/d",
    )
    private const val MAX_TRANSCODE = 8

    private data class Raw(val status: Int, val body: String, val json: JSONObject)

    private class Client(
        var session: PikPakSession?,
        val deviceId: String,
        val onSession: (PikPakSession) -> Unit,
    ) {
        private val captchaTokens = HashMap<String, String>()

        fun rawRequest(
            method: String,
            base: String,
            path: String,
            body: JSONObject? = null,
            auth: Boolean = true,
            captchaAction: String? = null,
            extraHeaders: Map<String, String> = emptyMap(),
        ): Raw {
            val connection = (URL(base + path).openConnection() as HttpURLConnection).apply {
                requestMethod = method
                connectTimeout = 10000
                readTimeout = 22000
                useCaches = false
                setRequestProperty("User-Agent", USER_AGENT)
                setRequestProperty("X-Device-Id", deviceId)
                setRequestProperty("X-Client-Id", CLIENT_ID)
                setRequestProperty("Accept", "application/json")
                if (body != null) {
                    setRequestProperty("Content-Type", "application/json")
                    doOutput = true
                }
                for ((k, v) in extraHeaders) setRequestProperty(k, v)
                if (auth) {
                    val token = ensureAccessToken() ?: throw IllegalStateException("尚未登录 PikPak 网盘")
                    setRequestProperty("Authorization", "Bearer $token")
                }
                if (captchaAction != null) {
                    val token = captchaTokens[captchaAction] ?: initCaptcha(captchaAction)
                    setRequestProperty("X-Captcha-Token", token)
                }
            }
            try {
                if (body != null) connection.outputStream.use { it.write(body.toString().toByteArray(Charsets.UTF_8)) }
                val status = connection.responseCode
                val text = (if (status in 200..299) connection.inputStream else connection.errorStream)
                    ?.use { it.readBytes() }?.toString(Charsets.UTF_8).orEmpty()
                val json = runCatching { if (text.isBlank()) JSONObject() else JSONObject(text) }.getOrDefault(JSONObject())
                return Raw(status, text, json)
            } finally {
                connection.disconnect()
            }
        }

        private fun errorMessage(raw: Raw): String {
            val json = raw.json
            return json.optString("error_description").ifBlank { json.optString("message") }.ifBlank { json.optString("error") }.ifBlank { "HTTP ${raw.status}" }
        }

        private fun initCaptcha(action: String): String {
            val body = JSONObject()
                .put("client_id", CLIENT_ID)
                .put("device_id", deviceId)
                .put("action", action)
                .put("meta", JSONObject().put("username", session?.username.orEmpty()))
            val raw = rawRequest("POST", USER_BASE, "/v1/shield/captcha/init", body, auth = false)
            val code = raw.json.optInt("error_code", 0)
            if (code != 0 || raw.status >= 400) throw IllegalStateException(errorMessage(raw).let { if (it.startsWith("HTTP")) "captcha init $it" else it })
            val token = raw.json.optString("captcha_token")
            if (token.isBlank()) throw IllegalStateException("captcha/init 缺少 captcha_token")
            captchaTokens[action] = token
            return token
        }

        private fun refreshCaptcha(action: String, rejected: String): String {
            val current = session ?: throw IllegalStateException("尚未登录 PikPak 网盘")
            val timestamp = (System.currentTimeMillis()).toString()
            var sign = CLIENT_ID + CLIENT_VERSION + PACKAGE_NAME + deviceId + timestamp
            for (salt in CAPTCHA_SALTS) sign = md5Hex(sign + salt)
            val body = JSONObject()
                .put("action", action)
                .put("captcha_token", rejected)
                .put("client_id", CLIENT_ID)
                .put("device_id", deviceId)
                .put("meta", JSONObject()
                    .put("captcha_sign", "1.$sign")
                    .put("user_id", current.sub)
                    .put("package_name", PACKAGE_NAME)
                    .put("client_version", CLIENT_VERSION)
                    .put("timestamp", timestamp))
                .put("redirect_uri", "ttps://api.mypikpak.com/v1/auth/callback")
            val raw = rawRequest("POST", USER_BASE, "/v1/shield/captcha/init?client_id=$CLIENT_ID", body, auth = false)
            val token = raw.json.optString("captcha_token")
            if (token.isBlank()) throw IllegalStateException(errorMessage(raw))
            captchaTokens[action] = token
            return token
        }

        fun request(
            method: String,
            base: String,
            path: String,
            body: JSONObject? = null,
            auth: Boolean = true,
            captchaAction: String? = null,
            retryOnCaptcha: Boolean = true,
            forceNoAuth: Boolean = false,
        ): JSONObject {
            var captchaRetried = false
            var authRetried = false
            while (true) {
                val raw = rawRequest(method, base, path, body, auth && !forceNoAuth, captchaAction)
                val json = raw.json
                val code = json.optInt("error_code", 0)
                val errorName = json.optString("error")
                if (code == 9 && retryOnCaptcha && !captchaRetried && captchaAction != null) {
                    captchaRetried = true
                    val rejected = captchaTokens[captchaAction].orEmpty()
                    runCatching { refreshCaptcha(captchaAction, rejected) }.onFailure { captchaTokens.remove(captchaAction) }
                    continue
                }
                if (auth && !forceNoAuth && !authRetried && (raw.status == 401 || code == 16 || errorName == "invalid_token" || errorName == "unauthenticated")) {
                    authRetried = true
                    if (runCatching { refreshSession() }.isSuccess) continue
                    throw IllegalStateException("PikPak 登录已失效，请重新登录")
                }
                if (raw.status >= 400 || code != 0 || (errorName.isNotBlank() && json.has("error_code"))) {
                    throw IllegalStateException(errorMessage(raw))
                }
                if (raw.status !in 200..299) throw IllegalStateException("PikPak HTTP ${raw.status}")
                return json
            }
        }

        private fun ensureAccessToken(): String? {
            val current = session ?: return null
            if (current.expiresAt <= System.currentTimeMillis() / 1000L + 60 && current.refreshToken.isNotBlank()) {
                runCatching { refreshSession() }
            }
            return session?.accessToken?.takeIf { it.isNotBlank() }
        }

        fun refreshSession(): PikPakSession {
            val current = session ?: throw IllegalStateException("尚未登录 PikPak 网盘")
            if (current.refreshToken.isBlank()) throw IllegalStateException("PikPak 登录已失效，请重新登录")
            val body = JSONObject()
                .put("client_id", CLIENT_ID)
                .put("client_secret", CLIENT_SECRET)
                .put("grant_type", "refresh_token")
                .put("refresh_token", current.refreshToken)
            val raw = rawRequest("POST", USER_BASE, "/v1/auth/token", body, auth = false)
            if (raw.status >= 400 || raw.json.optInt("error_code", 0) != 0) throw IllegalStateException(errorMessage(raw))
            val next = makeSession(raw.json, current)
            session = next
            onSession(next)
            return next
        }

        fun makeSession(json: JSONObject, previous: PikPakSession?): PikPakSession {
            val access = json.optString("access_token")
            val refresh = json.optString("refresh_token").ifBlank { previous?.refreshToken.orEmpty() }
            val expiresIn = json.optLong("expires_in", 3600L)
            val sub = json.optString("sub").ifBlank { previous?.sub?.ifBlank { null } ?: jwtSub(access) }
            return PikPakSession(
                accessToken = access,
                refreshToken = refresh,
                sub = sub,
                scope = json.optString("scope").ifBlank { previous?.scope ?: DEFAULT_SCOPE },
                expiresAt = System.currentTimeMillis() / 1000L + expiresIn.coerceAtLeast(0L) - 300L,
                deviceId = deviceId,
                username = previous?.username.orEmpty(),
            )
        }

        private fun jwtSub(token: String): String {
            val payload = token.split('.').getOrNull(1) ?: return ""
            return runCatching {
                val padded = payload + "=".repeat((4 - payload.length % 4) % 4)
                val bytes = java.util.Base64.getUrlDecoder().decode(padded)
                JSONObject(String(bytes, Charsets.UTF_8)).optString("sub")
            }.getOrDefault("")
        }

        fun listAllFiles(parentId: String): List<JSONObject> {
            val out = ArrayList<JSONObject>()
            var pageToken = ""
            for (page in 0 until 20) {
                val query = "parent_id=${enc(parentId)}&page_size=100&pass_code=&thumbnail_size=SIZE_SMALL" +
                    if (pageToken.isNotBlank()) "&page_token=${enc(pageToken)}" else ""
                val json = request("GET", DRIVE_BASE, "/drive/v1/files?$query", captchaAction = "GET:/drive/v1/files")
                val files = json.optJSONArray("files") ?: break
                for (i in 0 until files.length()) files.optJSONObject(i)?.let { out.add(it) }
                pageToken = json.optString("next_page_token")
                if (pageToken.isBlank() || files.length() == 0) break
            }
            return out
        }

        fun getFile(fileId: String): JSONObject {
            val json = request("GET", DRIVE_BASE, "/drive/v1/files/${enc(fileId)}?thumbnail_size=SIZE_SMALL", captchaAction = "GET:/drive/v1/files")
            val unwrapped = JSONObject(json.toString())
            val file = json.optJSONObject("file")
            if (file != null) {
                val keys = file.keys()
                while (keys.hasNext()) { val k = keys.next(); if (!unwrapped.has(k)) unwrapped.put(k, file.opt(k)) }
            }
            if (!unwrapped.has("medias") && json.has("medias")) unwrapped.put("medias", json.opt("medias"))
            return unwrapped
        }
    }

    private fun enc(value: String): String = URLEncoder.encode(value, "UTF-8")

    private fun md5Hex(text: String): String =
        MessageDigest.getInstance("MD5").digest(text.toByteArray(Charsets.UTF_8)).joinToString("") { "%02x".format(Locale.ROOT, it) }

    private fun newDeviceId(): String = UUID.randomUUID().toString().replace("-", "")

    private fun client(context: Context): Client {
        val current = CloudPikPakStore.session(context)
        val device = current?.deviceId?.takeIf { it.isNotBlank() } ?: run {
            val id = newDeviceId()
            if (current != null) CloudPikPakStore.save(context, current.copy(deviceId = id))
            id
        }
        return Client(current, device) { next -> CloudPikPakStore.save(context, next) }
    }

    suspend fun beginDeviceAuthorization(): PikPakDeviceAuth = withContext(Dispatchers.IO) {
        val body = JSONObject().put("client_id", CLIENT_ID).put("scope", DEFAULT_SCOPE)
        val deviceId = newDeviceId()
        val c = Client(null, deviceId, {})
        val raw = c.rawRequest("POST", USER_BASE, "/v1/auth/device/code", body, auth = false)
        if (raw.status >= 400 || raw.json.optInt("error_code", 0) != 0) throw IllegalStateException(raw.json.optString("error_description").ifBlank { "PikPak 设备授权失败（HTTP ${raw.status}）" })
        val deviceCode = raw.json.optString("device_code")
        val userCode = raw.json.optString("user_code")
        if (deviceCode.isBlank() || userCode.isBlank()) throw IllegalStateException("设备授权响应缺少 device_code / user_code")
        val expires = raw.json.optLong("expires_in", 300L).coerceAtLeast(10L)
        val interval = raw.json.optInt("interval", 5).coerceAtLeast(2)
        val qr = "https://mypikpak.com/drive/qr-login?client_id=$CLIENT_ID&scope=${enc(DEFAULT_SCOPE)}&user_code=${enc(userCode)}&platform=MOM"
        val verify = raw.json.optString("verification_uri") + raw.json.optString("verification_uri_complete")
        PikPakDeviceAuth(
            deviceCode = deviceCode,
            deviceId = deviceId,
            userCode = userCode,
            expiresAt = System.currentTimeMillis() / 1000L + expires,
            intervalSeconds = interval,
            verificationUrl = verify.ifBlank { qr },
        )
    }

    suspend fun pollDeviceAuthorization(context: Context, auth: PikPakDeviceAuth): PikPakPollResult = withContext(Dispatchers.IO) {
        if (System.currentTimeMillis() / 1000L >= auth.expiresAt) throw IllegalStateException("设备授权已过期，请重新发起登录")
        val previous = CloudPikPakStore.session(context)
        val c = Client(previous, auth.deviceId, { next -> CloudPikPakStore.save(context, next) })
        val body = JSONObject()
            .put("client_id", CLIENT_ID)
            .put("grant_type", "urn:ietf:params:oauth:grant-type:device_code")
            .put("device_code", auth.deviceCode)
        val raw = c.rawRequest("POST", USER_BASE, "/v1/auth/token", body, auth = false)
        val json = raw.json
        val error = json.optString("error")
        val code = json.optInt("error_code", 0)
        if (error == "authorization_pending" || code == 4050) return@withContext PikPakPollResult.Pending
        if (error == "slow_down" || code == 4051) {
            return@withContext PikPakPollResult.SlowDown(auth.intervalSeconds + 5)
        }
        if (error == "expired_token" || error == "access_denied" || code == 4052 || code == 4053) {
            throw IllegalStateException(json.optString("error_description").ifBlank { error.ifBlank { "设备授权已过期或被拒绝" } })
        }
        if (raw.status >= 400 || code != 0 || error.isNotBlank()) {
            throw IllegalStateException(json.optString("error_description").ifBlank { json.optString("message").ifBlank { error.ifBlank { "PikPak HTTP ${raw.status}" } } })
        }
        val access = json.optString("access_token")
        val refreshToken = json.optString("refresh_token")
        if (access.isBlank() || refreshToken.isBlank()) throw IllegalStateException("设备授权未返回完整 token")
        val session = c.makeSession(json, previous)
        CloudPikPakStore.save(context, session)
        PikPakPollResult.Authorized(session)
    }

    data class MagnetFile(val name: String, val size: Long, val gcid: String, val mime: String)
    data class PikPakFile(val id: String, val name: String, val phase: String)
    data class PikPakTask(val id: String, val phase: String, val fileId: String, val fileName: String, val name: String, val message: String)
    data class PikPakVariant(val id: String, val label: String, val quality: String, val url: String, val height: Int, val isOrigin: Boolean)
    data class Playback(val file: PikPakFile, val variants: List<PikPakVariant>, val usedOfflineFallback: Boolean)

    private fun parseMagnetFile(root: JSONObject): MagnetFile? {
        val list = root.optJSONObject("list") ?: return null
        val resources = list.optJSONArray("resources") ?: return null
        val top = ArrayList<JSONObject>()
        for (i in 0 until resources.length()) resources.optJSONObject(i)?.let { top.add(it) }
        val files = ArrayList<MagnetFile>()
        fun isDir(o: JSONObject): Boolean = o.optBoolean("is_dir", false) || o.optString("kind") == "drive#folder"
        fun collect(entries: List<JSONObject>, prefix: String) {
            for (o in entries) {
                val name = o.optString("name")
                if (name.isBlank()) continue
                val path = if (prefix.isBlank()) name else "$prefix/$name"
                if (isDir(o)) {
                    val dir = o.optJSONObject("dir")
                    val children = dir?.optJSONArray("resources") ?: JSONArray()
                    val list = ArrayList<JSONObject>()
                    for (i in 0 until children.length()) children.optJSONObject(i)?.let { list.add(it) }
                    collect(list, path)
                } else {
                    val meta = o.optJSONObject("meta") ?: JSONObject()
                    val hash = meta.optString("hash").trim().uppercase(Locale.ROOT)
                    if (hash.isBlank()) continue
                    val size = o.opt("file_size")?.toString()?.toLongOrNull() ?: 0L
                    files.add(MagnetFile(name, size, hash, meta.optString("mime_type")))
                }
            }
        }
        if (top.size == 1 && isDir(top[0])) {
            val children = top[0].optJSONObject("dir")?.optJSONArray("resources") ?: JSONArray()
            val list = ArrayList<JSONObject>()
            for (i in 0 until children.length()) children.optJSONObject(i)?.let { list.add(it) }
            collect(list, "")
        } else {
            collect(top, "")
        }
        val videos = files.filter { f ->
            f.gcid.isNotBlank() && (f.mime.startsWith("video/", true) || f.name.lowercase(Locale.ROOT).let { name ->
                listOf(".mp4", ".mkv", ".mov", ".avi", ".wmv", ".flv", ".ts", ".m2ts", ".webm", ".rmvb").any { name.endsWith(it) }
            })
        }
        return videos.maxByOrNull { it.size }
    }

    suspend fun playableStream(context: Context, magnet: String, taskTimeoutSeconds: Long = 90, progress: (String, Int) -> Unit = { _, _ -> }): Playback = withContext(Dispatchers.IO) {
        val c = client(context)
        val current = c.session ?: throw IllegalStateException("尚未登录 PikPak 网盘，请先登录后使用 PikPak 秒播")
        if (current.accessToken.isBlank()) throw IllegalStateException("尚未登录 PikPak 网盘，请先登录后使用 PikPak 秒播")
        val trimmed = magnet.trim()
        if (trimmed.isBlank()) throw IllegalStateException("当前资源缺少磁力链接")
        progress("正在解析磁力资源…", 8)
        var fileId = ""
        var usedOffline = false
        val isMagnet = trimmed.startsWith("magnet:", true)
        if (isMagnet) {
            val body = JSONObject().put("urls", trimmed).put("page_size", 500).put("thumbnail_type", "FROM_HASH")
            val json = c.request("POST", DRIVE_BASE, "/drive/v1/resource/list", body, captchaAction = "POST:/drive/v1/resource/list")
            val magnetFile = parseMagnetFile(json)
            if (magnetFile != null) {
                progress("命中 PikPak 秒传，正在创建文件…", 32)
                val create = JSONObject()
                    .put("kind", "drive#file")
                    .put("name", magnetFile.name)
                    .put("size", magnetFile.size.toString())
                    .put("hash", magnetFile.gcid)
                    .put("upload_type", "UPLOAD_TYPE_RESUMABLE")
                    .put("body", JSONObject().put("duration", "").put("width", "").put("height", ""))
                    .put("objProvider", JSONObject().put("provider", "UPLOAD_TYPE_UNKNOWN"))
                val created = c.request("POST", DRIVE_BASE, "/drive/v1/files", create, captchaAction = "POST:/drive/v1/files")
                val fileObj = created.optJSONObject("file")
                if (fileObj != null) {
                    val id = fileObj.optString("id")
                    if (fileObj.optString("phase") == "PHASE_TYPE_COMPLETE" && id.isNotBlank()) {
                        fileId = id
                    } else if (id.isNotBlank()) {
                        runCatching { c.request("DELETE", DRIVE_BASE, "/drive/v1/files/${enc(id)}", captchaAction = "DELETE:/drive/v1/files") }
                    }
                }
            }
        }
        if (fileId.isBlank()) {
            usedOffline = true
            progress("正在提交 PikPak 离线任务…", 46)
            val body = JSONObject()
                .put("kind", "drive#file")
                .put("upload_type", "UPLOAD_TYPE_URL")
                .put("url", JSONObject().put("url", trimmed))
            val created = c.request("POST", DRIVE_BASE, "/drive/v1/files", body, captchaAction = "POST:/drive/v1/files")
            val file = created.optJSONObject("file")
            val taskObj = created.optJSONObject("task")
            if (file != null && file.optString("id").isNotBlank()) {
                fileId = file.optString("id")
            } else if (taskObj != null && taskObj.optString("id").isNotBlank()) {
                val taskId = taskObj.optString("id")
                val started = System.currentTimeMillis()
                var task: PikPakTask? = null
                while (System.currentTimeMillis() - started < taskTimeoutSeconds * 1000L) {
                    val json = c.request("GET", DRIVE_BASE, "/drive/v1/tasks/${enc(taskId)}", captchaAction = "GET:/drive/v1/tasks")
                    val t = json.optJSONObject("task") ?: json
                    task = PikPakTask(
                        id = t.optString("id"),
                        phase = t.optString("phase"),
                        fileId = t.optString("file_id"),
                        fileName = t.optString("file_name"),
                        name = t.optString("name"),
                        message = t.optString("message"),
                    )
                    progress("PikPak 离线任务：${task.phase.ifBlank { "处理中" }}", 55)
                    if (task.phase == "PHASE_TYPE_COMPLETE") break
                    if (task.phase == "PHASE_TYPE_ERROR") throw IllegalStateException("PikPak 离线任务失败：${task.message.ifBlank { "PHASE_TYPE_ERROR" }}")
                    delay(1200)
                }
                val done = task
                if (done == null || done.phase != "PHASE_TYPE_COMPLETE") throw IllegalStateException("PikPak 离线任务等待超时（${taskTimeoutSeconds} 秒）")
                if (done.fileId.isNotBlank()) {
                    fileId = done.fileId
                } else {
                    val files = c.listAllFiles("")
                    val expected = done.fileName.ifBlank { done.name }
                    val found = files.firstOrNull { expected.isNotBlank() && it.optString("name") == expected }
                        ?: files.firstOrNull { it.optString("name").let { n -> listOf(".mp4", ".mkv", ".mov", ".avi", ".ts").any { n.endsWith(it, true) } } }
                    fileId = found?.optString("id").orEmpty()
                }
            }
        }
        if (fileId.isBlank()) throw IllegalStateException("PikPak 未返回可播放文件（磁力可能无视频或未被收录）")
        progress("正在获取 PikPak 清晰度直链…", 82)
        val detail = c.getFile(fileId)
        val name = detail.optString("name")
        val variants = ArrayList<PikPakVariant>()
        val seen = HashSet<String>()
        val medias = detail.optJSONArray("medias") ?: JSONArray()
        var originUrl = ""
        for (i in 0 until medias.length()) {
            val m = medias.optJSONObject(i) ?: continue
            val isOrigin = m.optBoolean("is_origin", false)
            val link = m.optJSONObject("link")?.optString("url").orEmpty()
            if (isOrigin && link.isNotBlank() && m.optJSONObject("video") != null) { originUrl = link; break }
        }
        if (originUrl.isBlank()) {
            val links = detail.optJSONObject("links")
            val fromLinks = (links?.optJSONObject("application/octet-stream") ?: links?.optJSONObject("octet-stream"))?.optString("url")
                ?.takeIf { it.isNotBlank() }
                ?: links?.let { obj ->
                    val keys = obj.keys(); var found: String? = null
                    while (keys.hasNext()) { val u = obj.optJSONObject(keys.next())?.optString("url").orEmpty(); if (u.isNotBlank() && found == null) found = u }
                    found
                }
                ?: detail.optString("web_content_link").takeIf { it.isNotBlank() }
            originUrl = fromLinks.orEmpty()
        }
        if (originUrl.isNotBlank()) {
            var height = 0
            for (i in 0 until medias.length()) {
                val m = medias.optJSONObject(i) ?: continue
                if (m.optBoolean("is_origin", false)) { height = m.optJSONObject("video")?.optInt("height", 0) ?: 0; break }
            }
            val quality = if (height > 0) "${height}P" else "原画"
            val label = if (height > 0) "原画 $quality" else "原画"
            variants.add(PikPakVariant("$fileId|$label|origin", label, quality, originUrl, height, true))
            seen.add(originUrl)
        }
        for (i in 0 until medias.length()) {
            val m = medias.optJSONObject(i) ?: continue
            if (m.optBoolean("is_origin", false)) continue
            val video = m.optJSONObject("video") ?: continue
            val url = m.optJSONObject("link")?.optString("url").orEmpty()
            if (url.isBlank() || !seen.add(url)) continue
            val height = video.optInt("height", 0)
            val baseLabel = m.optString("resolution_name").ifBlank { m.optString("media_name") }.ifBlank { if (height > 0) "${height}P" else "转码" }
            val label = if (variants.any { !it.isOrigin && it.label == baseLabel }) "$baseLabel-${m.optString("media_id").take(4)}" else baseLabel
            variants.add(PikPakVariant("$fileId|$label|${m.optString("media_id")}", label, baseLabel, url, height, false))
            if (variants.size >= MAX_TRANSCODE) break
        }
        if (variants.isEmpty()) throw IllegalStateException("PikPak 未返回可播放的直链")
        variants.sortWith(compareByDescending<PikPakVariant> { it.isOrigin }.thenByDescending { it.height }.thenBy { it.label })
        progress("PikPak 秒播直链就绪", 100)
        Playback(PikPakFile(fileId, name, detail.optString("phase")), variants, usedOffline)
    }
}
