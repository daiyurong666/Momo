package com.hzs.mo.data

import android.content.Context
import com.hzs.mo.data.cloud.MOMCloudClient
import com.hzs.mo.domain.flash.FlashAVScanParser
import com.hzs.mo.domain.flash.FlashContentFilter
import com.hzs.mo.domain.flash.FlashParser
import com.hzs.mo.domain.model.FlashAVScanResult
import com.hzs.mo.domain.model.FlashFeedSnapshot
import com.hzs.mo.domain.model.FlashFilterCacheEntry
import com.hzs.mo.domain.model.FlashItem
import com.hzs.mo.domain.repository.FlashRepository
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.util.UUID
import javax.inject.Inject
import javax.inject.Singleton

/**
 * 快闪数据仓库实现（等价 MOM 0.12.1 FlashFeedStore / FlashAVScan / FlashActions）：
 *  - 页面：https://pektino.com/zh-CN?sort=favorite&page=N（固定桌面 UA，站点按 UA 分发结构）；
 *  - 元数据：https://pektino.com/api/media/{url_cd}；
 *  - 快照：filesDir/flash/feed-v2.json（原子写）；过滤缓存：filesDir/flash/filter-cache-v2.json；
 *  - 收藏 / 自动刷新时长：SharedPreferences；
 *  - 缩略图 / 识图匹配帧 / 搜索封面：内存 LRU；
 *  - 视频下载：统一走 GoSpeedDownloadEngine，保存到 `<mom>/Downloads`（不写系统相册）；
 *  - 识图：multipart POST https://www.avscan.cc/search（字段 file），返回番号 + 匹配帧 + 相似度。
 * 不编造数据：网络失败抛异常 / 返回 null，由上层给出真实错误文案。
 */
@Singleton
class FlashRepositoryImpl @Inject constructor(
    @param:ApplicationContext private val context: Context,
) : FlashRepository {

    private val flashDir: File by lazy { File(context.filesDir, "flash").apply { mkdirs() } }
    private val snapshotFile: File by lazy { File(flashDir, "feed-v2.json") }
    private val filterCacheFile: File by lazy { File(flashDir, "filter-cache-v2.json") }
    private val favoritesPrefs by lazy { context.getSharedPreferences(PREFS_FAVORITES, Context.MODE_PRIVATE) }
    private val settingsPrefs by lazy { context.getSharedPreferences(PREFS_SETTINGS, Context.MODE_PRIVATE) }
    private val cloudPrefs by lazy { context.getSharedPreferences(PREFS_FLASH_CLOUD, Context.MODE_PRIVATE) }
    private val cloudClient by lazy { MOMCloudClient(context) }
    private val cloudClientId: String by lazy {
        cloudPrefs.getString(KEY_FLASH_CLOUD_CLIENT, null)?.takeIf { it.isNotBlank() }
            ?: UUID.randomUUID().toString().replace("-", "").also { id ->
                cloudPrefs.edit().putString(KEY_FLASH_CLOUD_CLIENT, id).apply()
            }
    }
    private val cloudSeenIds = LinkedHashSet<Int>()

    /** 云端快闪池熔断截止时间：源站拒绝机房出口或连续失败时先走本机直连，避免每次翻页白等。 */
    @Volatile
    private var cloudFlashBlockedUntilMs: Long = 0L

    private val thumbCache = object : LinkedHashMap<String, ByteArray>(0, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, ByteArray>?): Boolean = size > 48
    }

    private val remoteImageCache = object : LinkedHashMap<String, ByteArray>(0, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, ByteArray>?): Boolean = size > 96
    }

    // ---- 网络 ----

    /**
     * 快闪分页：Cloud 开启时优先请求 `/api/flash/random`（对齐 MOM-Cloud 0.12.4 的跨区域聚合池），
     * 云端熔断/空池/失败时无感回退本机直连；两条通道都输出同一种 [FlashItem]，上层过滤逻辑不变。
     * 本机直连对瞬时网络错误再重试一次，减少 VPN 抖动导致的「网络请求失败」。
     */
    override suspend fun fetchPage(page: Int): List<FlashItem> = withContext(Dispatchers.IO) {
        if (page <= BASE_PAGE) cloudSeenIds.clear()
        if (cloudClient.enabled && System.currentTimeMillis() >= cloudFlashBlockedUntilMs) {
            val cloudItems = try {
                fetchCloudPage()
            } catch (_: Exception) {
                cloudFlashBlockedUntilMs = System.currentTimeMillis() + CLOUD_FAILURE_COOLDOWN_MS
                emptyList()
            }
            if (cloudItems.isNotEmpty()) return@withContext cloudItems
        }
        fetchDirectPage(page)
    }

    private fun fetchCloudPage(): List<FlashItem> {
        val root = cloudClient.flashRandom(cloudClientId, cloudSeenIds.toList(), limit = 60)
        if (root.optBoolean("source_blocked", false)) {
            cloudFlashBlockedUntilMs = System.currentTimeMillis() + CLOUD_BLOCKED_COOLDOWN_MS
            return emptyList()
        }
        val array = root.optJSONArray("items")
        if (array == null || array.length() == 0) {
            cloudFlashBlockedUntilMs = System.currentTimeMillis() + CLOUD_EMPTY_COOLDOWN_MS
            return emptyList()
        }
        val result = ArrayList<FlashItem>(array.length())
        for (i in 0 until array.length()) {
            val obj = array.optJSONObject(i) ?: continue
            val videoUrl = obj.optString("video_url").trim()
            if (videoUrl.isEmpty()) continue
            val id = obj.optInt("id", 0)
            if (id <= 0) continue
            val item = FlashItem(
                id = id,
                urlCode = optionalText(obj.optString("url_code")),
                videoUrl = videoUrl,
                thumbUrl = optionalText(obj.optString("thumb_url")),
                duration = obj.optInt("duration", 0),
                account = optionalText(obj.optString("account")),
                animeTitle = optionalText(obj.optString("anime_title")),
                views = obj.optInt("views", 0),
                favorites = obj.optInt("favorites", 0),
            )
            result.add(item)
            cloudSeenIds.add(id)
        }
        while (cloudSeenIds.size > 180) {
            val first = cloudSeenIds.firstOrNull() ?: break
            cloudSeenIds.remove(first)
        }
        cloudFlashBlockedUntilMs = 0L
        return result
    }

    private fun fetchDirectPage(page: Int): List<FlashItem> {
        val url = "https://pektino.com/zh-CN?sort=favorite&page=$page"
        var lastError: IOException? = null
        for (attempt in 0..1) {
            val connection = openConnection(url, pageHeaders(), timeoutMs = 20_000)
            try {
                val status = connection.responseCode
                if (status !in 200..299) {
                    val error = IOException("HTTP $status")
                    if (status in 500..599 && attempt == 0) {
                        lastError = error
                        continue
                    }
                    throw error
                }
                val bytes = connection.inputStream.use { it.readBytes() }
                return FlashParser.parse(String(bytes, Charsets.UTF_8))
            } catch (error: IOException) {
                lastError = error
                if (attempt == 1) throw error
            } finally {
                connection.disconnect()
            }
        }
        throw lastError ?: IOException("网络请求失败")
    }

    private fun optionalText(raw: String?): String? {
        val trimmed = raw?.trim().orEmpty()
        return trimmed.takeIf { it.isNotEmpty() && !it.equals("null", ignoreCase = true) }
    }

    override suspend fun fetchMetadataBlocked(code: String): Boolean? = withContext(Dispatchers.IO) {
        try {
            val connection = openConnection(FlashContentFilter.metadataUrl(code), metadataHeaders(), timeoutMs = 12_000)
            try {
                val status = connection.responseCode
                if (status !in 200..299) {
                    return@withContext null
                }
                val text = connection.inputStream.use { it.readBytes().toString(Charsets.UTF_8) }
                val metadata = FlashContentFilter.parseMetadata(text) ?: return@withContext null
                FlashContentFilter.isBlocked(metadata)
            } finally {
                connection.disconnect()
            }
        } catch (_: Exception) {
            null
        }
    }

    override suspend fun fetchThumbnail(url: String): ByteArray? = withContext(Dispatchers.IO) {
        synchronized(thumbCache) { thumbCache[url] }?.let { return@withContext it }
        try {
            val connection = openConnection(
                url,
                mapOf(
                    "User-Agent" to DESKTOP_USER_AGENT,
                    "Referer" to "https://pektino.com/",
                    "Accept" to "image/avif,image/webp,image/apng,image/*,*/*;q=0.8",
                ),
                timeoutMs = 15_000,
            )
            try {
                if (connection.responseCode !in 200..299) {
                    return@withContext null
                }
                val bytes = connection.inputStream.use { it.readBytes() }
                if (bytes.isEmpty()) return@withContext null
                synchronized(thumbCache) { thumbCache[url] = bytes }
                bytes
            } finally {
                connection.disconnect()
            }
        } catch (_: Exception) {
            null
        }
    }

    override suspend fun fetchRemoteImage(url: String, referer: String): ByteArray? = withContext(Dispatchers.IO) {
        val trimmed = url.trim()
        if (trimmed.isEmpty()) return@withContext null
        synchronized(remoteImageCache) { remoteImageCache[trimmed] }?.let { return@withContext it }
        try {
            val connection = openConnection(
                trimmed,
                mapOf(
                    "User-Agent" to IPHONE_USER_AGENT,
                    "Referer" to referer,
                    "Accept" to "image/avif,image/webp,image/apng,image/*,*/*;q=0.8",
                ),
                timeoutMs = 20_000,
            )
            try {
                if (connection.responseCode !in 200..299) return@withContext null
                val bytes = connection.inputStream.use { it.readBytes() }
                if (bytes.isEmpty()) return@withContext null
                synchronized(remoteImageCache) { remoteImageCache[trimmed] = bytes }
                bytes
            } finally {
                connection.disconnect()
            }
        } catch (_: Exception) {
            null
        }
    }

    override suspend fun downloadVideo(videoUrl: String, fileName: String): String = withContext(Dispatchers.IO) {
        val directory = MomStoragePaths.downloadDir(MomStorage.momRoot(context))
        val safeName = fileName
            .replace(Regex("[\\\\/:*?\"<>|\\p{Cntrl}]"), "_")
            .trim()
            .take(80)
            .ifEmpty { "flash-video" }
        val target = File(directory, "$safeName.mp4")
        GoSpeedDownloadEngine.download(
            url = videoUrl,
            headers = mapOf(
                "User-Agent" to IPHONE_USER_AGENT,
                "Accept" to "*/*",
            ),
            directory = directory,
            target = target,
            timeoutMs = 30_000,
        )
    }

    override suspend fun captureFrame(videoUrl: String, seconds: Double?): ByteArray? =
        withContext(Dispatchers.IO) { FlashFrameCapture.capture(videoUrl, seconds) }

    override suspend fun scanImage(jpeg: ByteArray): List<FlashAVScanResult> = withContext(Dispatchers.IO) {
        if (jpeg.isEmpty()) throw IOException("取不到有效画面，无法识图")
        val boundary = "MOMBoundary" + UUID.randomUUID().toString().replace("-", "")
        val header = ("--$boundary\r\n" +
            "Content-Disposition: form-data; name=\"file\"; filename=\"flash_frame.jpg\"\r\n" +
            "Content-Type: image/jpeg\r\n\r\n").toByteArray(Charsets.UTF_8)
        val footer = "\r\n--$boundary--\r\n".toByteArray(Charsets.UTF_8)
        val connection = openConnection(
            "https://www.avscan.cc/search",
            mapOf(
                "Content-Type" to "multipart/form-data; boundary=$boundary",
                "Accept" to "application/json",
                "Accept-Language" to "zh-CN,zh;q=0.9,en;q=0.6",
                "Referer" to "https://www.avscan.cc/",
                "Origin" to "https://www.avscan.cc",
                "User-Agent" to "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 " +
                    "(KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
            ),
            timeoutMs = 45_000,
        ).apply {
            requestMethod = "POST"
            doOutput = true
            setFixedLengthStreamingMode(header.size + jpeg.size + footer.size)
        }
        try {
            try {
                connection.outputStream.use { output ->
                    output.write(header)
                    output.write(jpeg)
                    output.write(footer)
                }
            } catch (error: IOException) {
                throw IOException("avscan 识图请求失败：${error.message ?: "网络错误"}")
            }
            val status = try {
                connection.responseCode
            } catch (error: IOException) {
                throw IOException("avscan 识图请求失败：${error.message ?: "网络错误"}")
            }
            val responseBytes = (if (status in 200..299) connection.inputStream else connection.errorStream)
                ?.use { it.readBytes() } ?: ByteArray(0)
            val responseText = String(responseBytes, Charsets.UTF_8)
            FlashAVScanParser.normalizeError(status, FlashAVScanParser.errorDetail(responseText)).let {
                if (it.isNotEmpty()) throw IOException(it)
            }
            try {
                FlashAVScanParser.parse(responseText, FlashAVScanParser.BASE_URL)
            } catch (_: RuntimeException) {
                throw IOException("avscan 返回了无法解析的识图结果")
            }
        } finally {
            connection.disconnect()
        }
    }

    private fun openConnection(url: String, headers: Map<String, String>, timeoutMs: Int): HttpURLConnection {
        val connection = URL(url).openConnection() as HttpURLConnection
        connection.connectTimeout = timeoutMs
        connection.readTimeout = timeoutMs
        connection.instanceFollowRedirects = true
        connection.useCaches = false
        headers.forEach { (key, value) -> connection.setRequestProperty(key, value) }
        return connection
    }

    private fun pageHeaders(): Map<String, String> = mapOf(
        "User-Agent" to DESKTOP_USER_AGENT,
        "Accept" to "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
        "Accept-Language" to "zh-CN,zh;q=0.9",
    )

    private fun metadataHeaders(): Map<String, String> = mapOf(
        "User-Agent" to DESKTOP_USER_AGENT,
        "Accept" to "application/json",
        "Accept-Language" to "zh-CN,zh;q=0.9",
    )

    // ---- 快照 / 过滤缓存 ----

    override suspend fun loadSnapshot(): FlashFeedSnapshot? = withContext(Dispatchers.IO) {
        try {
            if (!snapshotFile.exists()) return@withContext null
            val root = JSONObject(snapshotFile.readText(Charsets.UTF_8))
            val schema = root.optInt("schemaVersion", -1)
            val nextPage = root.optInt("nextPage", BASE_PAGE)
            val savedAt = root.optLong("savedAtMs", 0L)
            val array = root.optJSONArray("items") ?: JSONArray()
            val items = ArrayList<FlashItem>(array.length())
            for (i in 0 until array.length()) {
                val obj = array.optJSONObject(i) ?: continue
                val videoUrl = obj.optString("videoUrl")
                if (videoUrl.isEmpty()) continue
                items.add(
                    FlashItem(
                        id = obj.optInt("id"),
                        urlCode = optNullableString(obj, "urlCode"),
                        videoUrl = videoUrl,
                        thumbUrl = optNullableString(obj, "thumbUrl"),
                        duration = obj.optInt("duration"),
                        account = optNullableString(obj, "account"),
                        animeTitle = optNullableString(obj, "animeTitle"),
                        views = obj.optInt("views"),
                        favorites = obj.optInt("favorites"),
                    )
                )
            }
            FlashFeedSnapshot(schemaVersion = schema, items = items, nextPage = nextPage, savedAtMs = savedAt)
        } catch (_: Exception) {
            null
        }
    }

    override suspend fun saveSnapshot(snapshot: FlashFeedSnapshot) = withContext(Dispatchers.IO) {
        try {
            val root = JSONObject()
            root.put("schemaVersion", snapshot.schemaVersion)
            root.put("nextPage", snapshot.nextPage)
            root.put("savedAtMs", snapshot.savedAtMs)
            val array = JSONArray()
            for (item in snapshot.items) {
                val obj = JSONObject()
                obj.put("id", item.id)
                obj.put("urlCode", item.urlCode ?: JSONObject.NULL)
                obj.put("videoUrl", item.videoUrl)
                obj.put("thumbUrl", item.thumbUrl ?: JSONObject.NULL)
                obj.put("duration", item.duration)
                obj.put("account", item.account ?: JSONObject.NULL)
                obj.put("animeTitle", item.animeTitle ?: JSONObject.NULL)
                obj.put("views", item.views)
                obj.put("favorites", item.favorites)
                array.put(obj)
            }
            root.put("items", array)
            writeAtomically(snapshotFile, root.toString())
        } catch (_: Exception) {
            // 快照只是加速启动的旁路缓存；写失败不影响正常流程。
        }
    }

    override suspend fun loadFilterCache(): Map<String, FlashFilterCacheEntry> = withContext(Dispatchers.IO) {
        try {
            if (!filterCacheFile.exists()) return@withContext emptyMap()
            val root = JSONObject(filterCacheFile.readText(Charsets.UTF_8))
            val result = HashMap<String, FlashFilterCacheEntry>()
            val keys = root.keys()
            while (keys.hasNext()) {
                val code = keys.next()
                val obj = root.optJSONObject(code) ?: continue
                result[code] = FlashFilterCacheEntry(
                    blocked = obj.optBoolean("blocked", false),
                    checkedAtMs = obj.optLong("checkedAtMs", 0L),
                )
            }
            result
        } catch (_: Exception) {
            emptyMap()
        }
    }

    override suspend fun saveFilterCache(cache: Map<String, FlashFilterCacheEntry>) = withContext(Dispatchers.IO) {
        try {
            val root = JSONObject()
            for ((code, entry) in cache) {
                root.put(code, JSONObject().apply {
                    put("blocked", entry.blocked)
                    put("checkedAtMs", entry.checkedAtMs)
                })
            }
            writeAtomically(filterCacheFile, root.toString())
        } catch (_: Exception) {
            // 同上：缓存写失败可忽略。
        }
    }

    private fun writeAtomically(target: File, text: String) {
        AtomicCacheWriter.writeText(target, text)
    }

    private fun optNullableString(obj: JSONObject, key: String): String? {
        if (!obj.has(key) || obj.isNull(key)) return null
        return obj.optString(key).ifEmpty { null }
    }

    // ---- 收藏 / 设置 ----

    override fun favorites(): Set<Int> = synchronized(this) {
        favoritesPrefs.getStringSet(KEY_FAVORITE_IDS, emptySet()).orEmpty().mapNotNull { it.toIntOrNull() }.toSet()
    }

    override fun toggleFavorite(id: Int): Set<Int> = synchronized(this) {
        val updated = favorites().toMutableSet()
        if (!updated.add(id)) {
            updated.remove(id)
        }
        favoritesPrefs.edit().putStringSet(KEY_FAVORITE_IDS, updated.map { it.toString() }.toSet()).apply()
        updated.toSet()
    }

    override fun autoRefreshHours(): Int = settingsPrefs.getInt(KEY_AUTO_REFRESH_HOURS, 0)

    override fun lastAutoRefreshAtMs(): Long = settingsPrefs.getLong(KEY_LAST_AUTO_REFRESH_AT, 0L)

    override fun setLastAutoRefreshAtMs(value: Long) {
        settingsPrefs.edit().putLong(KEY_LAST_AUTO_REFRESH_AT, value).apply()
    }

    private companion object {
        const val PREFS_FAVORITES = "mom.flash.favorites"
        const val PREFS_SETTINGS = "mom.flash.settings"
        const val KEY_FAVORITE_IDS = "favorite_ids"
        const val KEY_AUTO_REFRESH_HOURS = "PeachFlashAutoRefreshHoursKey"
        const val KEY_LAST_AUTO_REFRESH_AT = "last_auto_refresh_at_ms"
        const val BASE_PAGE = 6
        const val PREFS_FLASH_CLOUD = "mom_flash_cloud"
        const val KEY_FLASH_CLOUD_CLIENT = "client_id"
        const val CLOUD_BLOCKED_COOLDOWN_MS = 5 * 60 * 1000L
        const val CLOUD_EMPTY_COOLDOWN_MS = 60 * 1000L
        const val CLOUD_FAILURE_COOLDOWN_MS = 30 * 1000L
        const val DESKTOP_USER_AGENT =
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) " +
                "Version/17.0 Safari/605.1.15"
        const val IPHONE_USER_AGENT =
            "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) " +
                "Version/18.6 Mobile/15E148 Safari/604.1"
    }
}