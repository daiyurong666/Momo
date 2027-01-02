package com.hzs.mo.data.discover

import android.content.Context
import android.content.SharedPreferences
import com.hzs.mo.domain.discover.DiscoverCategory
import com.hzs.mo.domain.discover.DiscoverDetail
import com.hzs.mo.domain.discover.DiscoverException
import com.hzs.mo.domain.discover.DiscoverFeed
import com.hzs.mo.domain.discover.DiscoverItem
import com.hzs.mo.domain.discover.DiscoverResource
import com.hzs.mo.domain.discover.OneAccount
import com.hzs.mo.domain.discover.OneCategoryTaxonomy
import com.hzs.mo.domain.discover.OneCollectionBundle
import com.hzs.mo.domain.discover.OneCollectionItem
import com.hzs.mo.domain.discover.OneCommentItem
import com.hzs.mo.domain.discover.OneDetail
import com.hzs.mo.domain.discover.OneMediaPlayback
import com.hzs.mo.domain.discover.OnePlaybackPlan
import com.hzs.mo.domain.discover.OnePlaybackSettings
import com.hzs.mo.domain.discover.OneSeriesChapter
import com.hzs.mo.domain.discover.OneSeriesInfo
import com.hzs.mo.domain.discover.OneTagSummary
import org.json.JSONArray
import org.json.JSONObject
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import java.security.KeyStore
import java.security.MessageDigest
import java.util.Base64
import java.util.Locale
import java.util.UUID
import java.util.concurrent.Callable
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ExecutionException
import java.util.concurrent.ExecutorCompletionService
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * 会话 token / user_key 的本地安全存储：Android 上用 AndroidKeyStore AES-GCM 加密后写入
 * SharedPreferences；JVM 单测环境没有 Keystore 时自动退回明文存储，保证单测行为不变。
 */
private object OneSecretStore {
    private const val KEY_ALIAS = "mom_one_session_key"
    private const val TRANSFORMATION = "AES/GCM/NoPadding"

    fun put(editor: SharedPreferences.Editor, key: String, value: String) {
        val sealed = runCatching { encrypt(value) }.getOrNull()
        if (sealed != null) {
            editor.putString(key, sealed)
            editor.putBoolean(key + "_enc", true)
        } else {
            editor.putString(key, value)
            editor.putBoolean(key + "_enc", false)
        }
    }

    fun get(prefs: SharedPreferences, key: String, defaultValue: String = ""): String {
        val raw = prefs.getString(key, defaultValue).orEmpty()
        if (raw.isEmpty() || !prefs.getBoolean(key + "_enc", false)) return raw
        return runCatching { decrypt(raw) }.getOrNull() ?: ""
    }

    private fun secretKey(): SecretKey {
        val keyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (keyStore.getKey(KEY_ALIAS, null) as? SecretKey)?.let { return it }
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        generator.init(
            KeyGenParameterSpec.Builder(
                KEY_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .build(),
        )
        return generator.generateKey() as SecretKey
    }

    private fun encrypt(plain: String): String {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, secretKey())
        val iv = cipher.iv
        val body = cipher.doFinal(plain.toByteArray(Charsets.UTF_8))
        val encoder = Base64.getEncoder()
        return encoder.encodeToString(iv) + ":" + encoder.encodeToString(body)
    }

    private fun decrypt(stored: String): String {
        val parts = stored.split(":", limit = 2)
        require(parts.size == 2)
        val decoder = Base64.getDecoder()
        val iv = decoder.decode(parts[0])
        val body = decoder.decode(parts[1])
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.DECRYPT_MODE, secretKey(), GCMParameterSpec(128, iv))
        return String(cipher.doFinal(body), Charsets.UTF_8)
    }
}

/**
 * ONE 模块（MOM 0.12.1 MOMOne 的游客会话 + 时间线/搜索/详情协议完整移植）：
 *  - 请求体签名：md5("0.0.0.0.3.<ts>.<userKey>.<uuid>") + signKey → header sign；
 *  - 表单明文 AES-128-CBC/PKCS7 → Base64 作为请求体，响应支持 JSON / 多层 Base64 / AES 密文；
 *  - bootstrap 取得游客/登录用户 token、线路、图片与视频域名；
 *  - 第十七轮对齐 OneStore / OneZoneStore：
 *    ① 整月归档按 model 3+6 合并，首个满页后 4 路窗口并发翻到 12 页，单页 3 次退避重试，短页/失败不误清游标；
 *    ② 分类改为固定六类标签计数（欧美/日本/LTX破解/国产/AI短剧/直播）+ 本地标签筛选，缓存同时含全部原始标签；
 *    ③ 专区 320 页无 400 条硬上限、单页 3 次重试、失败页两轮补拉、同关键词单飞、内存 300 秒新鲜窗口 + 磁盘快照 + 归档回退；
 *    ④ 账号：游客换新、手机号密码登录、退出后回到新游客；起播速度三项设置独立持久化。
 */
class OneSource(
    private val context: Context?,
    private val prefsProvider: ((String) -> SharedPreferences)? = null,
) {
    // 第五十轮：共享 8 线程 HTTP 池 + 详情请求单飞表（替换每次请求新建/销毁最多 16 线程池）。
    private val requestPool = Executors.newFixedThreadPool(8) { runnable ->
        Thread(runnable, "one-http").apply { isDaemon = true }
    }
    private val detailInFlight = ConcurrentHashMap<Int, CompletableFuture<OneDetail>>()
    private val sessionPrefs = prefsProvider?.invoke("mom_one_session")
        ?: context?.getSharedPreferences("mom_one_session", Context.MODE_PRIVATE)
        ?: throw IllegalStateException("OneSource requires context or prefsProvider")
    private val playbackPrefs = prefsProvider?.invoke("mom_one_playback")
        ?: context?.getSharedPreferences("mom_one_playback", Context.MODE_PRIVATE)
        ?: throw IllegalStateException("OneSource requires context or prefsProvider")
    private fun filesDir(): File = context?.filesDir ?: File(System.getProperty("java.io.tmpdir") ?: "/tmp", "mom_one_jvm").apply { mkdirs() }
    private val hosts = ArrayDeque(
        listOf(
            "https://api.em1oifd0.com",
            "https://api.61c76a0.com",
            "https://api.3459381.com",
            "https://0325api.santiyu.com",
            "https://api.j7y675.com",
            "https://917api.fexsqz.com",
            "https://917api.b675211.com",
            "https://917api.deyhhc3.com",
            "https://917api.ecmxb7e.com",
            "https://917api.5ebd5d.com",
        )
    )
    private val imageHosts = ArrayList(
        listOf(
            "http://imgpw807.s7n7ue8.com",
            "http://imgpw807.2u7qzt7.com",
            "https://8bgg5z92803jp.gdliren123.com",
            "https://9gveb3ty1130jp.kzjyh.com",
            "https://enimg0203.u3wwetf.com",
            "https://enimg807.m6qzbb4.com",
        )
    )
    private val videoHosts = ArrayList(
        listOf(
            "http://46e9nz.mfpt8g.com",
            "http://f86xxm.upmf83.com",
            "http://bcem5f.scycjz.com",
            "http://9wf1ah11v16d.k6fpusvn.com",
            "http://5vkrue11v16d.4fc8gwzv.com",
            "https://46e9nz.mfpt8g.com",
            "https://f86xxm.upmf83.com",
            "https://9wf1ah11v16d.k6fpusvn.com",
        )
    )
    private val hlsHosts = ArrayList(
        listOf(
            "https://ydp25q92808jv.gdliren123.com",
            "https://qrq66ut51130jv.kzjyh.com",
            "https://kaef3k9k1130jv.kzjyh.com",
            "https://vd.qmq85ps.com",
            "https://vd.47d1fc4.com",
        )
    )
    private val lock = Any()
    private val bootstrapLock = Any()
    private val archiveLock = Any()
    private val archiveCache = HashMap<String, List<DiscoverItem>>()
    private val archiveHydrating = HashSet<String>()
    private val archivePool = Executors.newFixedThreadPool(2) { runnable ->
        Thread(runnable, "one-archive-hydrate").apply { isDaemon = true }
    }

    /** 首屏只等第 1 页，剩余页在后台补齐；补齐后回调通知 UI 用本地内存快照重切列表（对齐 Swift 分批发布）。 */
    @Volatile
    var onArchiveUpdated: (() -> Unit)? = null
    private data class ZoneCacheEntry(val items: List<DiscoverItem>, val savedAt: Long)
    private val zoneCache = HashMap<String, ZoneCacheEntry>()
    private val zoneLocks = ConcurrentHashMap<String, Any>()
    private var hostIndex = 0
    private var bootstrapped = false

    fun categories(): List<DiscoverCategory> = listOf(
        DiscoverCategory("all", "全部"),
        DiscoverCategory("3", "影视"),
        DiscoverCategory("6", "点播"),
    )

    fun feed(
        categoryId: String,
        page: Int,
        query: String,
        date: String? = null,
        tag: String? = null,
    ): DiscoverFeed {
        val pageNumber = page.coerceAtLeast(1)
        if (query.isNotBlank()) return searchFeed(query, pageNumber)
        val token = date?.trim().orEmpty()
        // 整月归档（yyyy-MM）/按日筛选（yyyy-MM-dd）均从本地整月归档切片；
        // 同月切分类/标签只走本地过滤，不再重新请求上游。
        if (token.matches(Regex("""\d{4}-\d{2}"""))) return archiveFeed(categoryId, pageNumber, token, "", tag)
        if (token.matches(Regex("""\d{4}-\d{2}-\d{2}"""))) return archiveFeed(categoryId, pageNumber, token.take(7), token, tag)
        ensureBootstrap()
        // “全部”= 影视(3) + 点播(6) 合并；其余分类为单一 model_id。
        val models = if (categoryId == "all") listOf(3, 6) else listOf(categoryId.toIntOrNull() ?: 3)
        val publishedAt = date?.trim().takeUnless { it.isNullOrEmpty() } ?: java.time.LocalDate.now().toString()
        val merged = LinkedHashMap<String, DiscoverItem>()
        var rawCount = 0
        val fieldsFor: (Int) -> Map<String, String> = { model ->
            linkedMapOf(
                "model_id" to model.toString(),
                "page" to pageNumber.toString(),
                "size" to "100",
                "sort" to "published_at",
                // 2026-12 起上游 discovery 接口把 published_at 设为必填，缺参会返回 412；
                // 空 startDate 时传当天日期（与 Swift 注释“空 startDate 表示全部时间线”保持兼容）。
                "published_at" to publishedAt,
            )
        }
        // “全部”需要同时拉影视(3)与点播(6)两条时间线；两路并发请求，首屏从约 4.5–5s 降到单路耗时。
        val dataByModel: Map<Int, JSONObject> = if (models.size > 1) {
            val futures = models.map { model ->
                model to requestPool.submit(java.util.concurrent.Callable {
                    requestWithRetry("article/discovery", fieldsFor(model), includeToken = true)
                })
            }
            futures.associate { (model, future) -> model to future.get() }
        } else {
            mapOf(models.first() to requestWithRetry("article/discovery", fieldsFor(models.first()), includeToken = true))
        }
        for (model in models) {
            val data = dataByModel[model] ?: continue
            val array = data.optJSONArray("data") ?: JSONArray()
            rawCount += array.length()
            for (i in 0 until array.length()) {
                array.optJSONObject(i)?.let { article -> toItem(article, model)?.let { item -> merged.putIfAbsent(item.id, item) } }
            }
        }
        val items = merged.values.sortedWith(
            compareByDescending<DiscoverItem> { it.publishedDay }.thenByDescending { it.id.toIntOrNull() ?: 0 }
        )
        return DiscoverFeed(
            items = items,
            page = pageNumber,
            hasMore = rawCount >= models.size * 12 && pageNumber < 12,
            totalLabel = "ONE · 全部日期 · ${items.size} 条",
        )
    }

    /** 本地整月归档按分类/日期/标签切片（每页 30 条）。 */
    private fun archiveFeed(
        categoryId: String,
        page: Int,
        month: String,
        day: String,
        tag: String?,
    ): DiscoverFeed {
        val modelFilter = categoryId.toIntOrNull()
        val models = if (modelFilter != null) listOf(modelFilter) else listOf(3, 6)
        val merged = LinkedHashMap<String, DiscoverItem>()
        for ((_, items) in monthArchiveForDisplay(models, month)) {
            for (item in items) {
                merged.putIfAbsent(item.id, item)
            }
        }
        val filtered = merged.values
            .filter { modelFilter == null || it.group == modelFilter.toString() }
            .filter { day.isBlank() || it.publishedDay == day }
            .filter { tag.isNullOrBlank() || OneCategoryTaxonomy.matchesTag(it, tag) }
            .sortedWith(compareByDescending<DiscoverItem> { it.publishedDay }.thenByDescending { it.id.toIntOrNull() ?: 0 })
        val from = (page - 1) * 30
        val slice = if (from >= filtered.size) emptyList() else filtered.subList(from, minOf(from + 30, filtered.size))
        val label = if (day.isNotBlank()) day else month
        return DiscoverFeed(
            items = slice,
            page = page,
            hasMore = from + 30 < filtered.size,
            totalLabel = "ONE · $label · ${filtered.size} 条",
        )
    }

    /**
     * 当前整月归档（可按日切片）的固定六类标签计数汇总：
     * 全部分类总数 + 欧美/日本/LTX破解/国产/AI短剧/直播 中计数大于 0 的标签（对齐 availableTags）。
     */
    fun tagSummary(month: String, day: String): OneTagSummary {
        val monthKey = month.trim()
        if (!monthKey.matches(Regex("""\d{4}-\d{2}"""))) return OneTagSummary()
        val byModel = monthArchiveForSummary(listOf(3, 6), monthKey)
        val merged = LinkedHashMap<String, DiscoverItem>()
        for (items in byModel.values) {
            for (item in items) merged.putIfAbsent(item.id, item)
        }
        val base = if (day.matches(Regex("""\d{4}-\d{2}-\d{2}"""))) {
            merged.values.filter { it.publishedDay == day }
        } else {
            merged.values.toList()
        }
        return OneCategoryTaxonomy.summary(base)
    }

    /**
     * 整月归档首屏：内存/磁盘命中直接返回；缺失的 model 只并发抓第 1 页（各 100 条）立即展示，
     * 剩余 2..12 页放到后台按原 4 路窗口补齐，成功后回调 UI 用本地完整快照重切（对齐 Swift 分批发布）。
     */
    private fun monthArchiveForDisplay(models: List<Int>, month: String): Map<Int, List<DiscoverItem>> {
        val result = LinkedHashMap<Int, List<DiscoverItem>>()
        val missing = ArrayList<Int>()
        for (model in models) {
            val key = "$month|$model"
            val memory = synchronized(archiveLock) { archiveCache[key] }
            if (memory != null) {
                result[model] = memory
                continue
            }
            val disk = loadArchiveFromDisk(key)
            if (disk != null) {
                synchronized(archiveLock) { archiveCache[key] = disk }
                result[model] = disk
                continue
            }
            missing.add(model)
        }
        if (missing.isNotEmpty()) {
            val first = fetchFirstArchivePages(missing, month)
            for (model in missing) {
                val items = first[model] ?: emptyList()
                if (items.isNotEmpty()) {
                    val key = "$month|$model"
                    synchronized(archiveLock) { archiveCache[key] = items }
                }
                result[model] = items
            }
            scheduleArchiveHydration(missing, month)
        }
        return result
    }

    /** 标签汇总只读当前内存/磁盘快照，不触发网络；首屏阶段先用第 1 页计数，后台补齐后再刷新。 */
    private fun monthArchiveForSummary(models: List<Int>, month: String): Map<Int, List<DiscoverItem>> {
        val result = LinkedHashMap<Int, List<DiscoverItem>>()
        for (model in models) {
            val key = "$month|$model"
            val memory = synchronized(archiveLock) { archiveCache[key] }
            if (memory != null) {
                result[model] = memory
                continue
            }
            val disk = loadArchiveFromDisk(key) ?: continue
            synchronized(archiveLock) { archiveCache[key] = disk }
            result[model] = disk
        }
        return result
    }

    /** 并发抓取缺失 model 的第 1 页（每页 100 条），全部失败时抛出可读错误。 */
    private fun fetchFirstArchivePages(models: List<Int>, month: String): Map<Int, List<DiscoverItem>> {
        ensureBootstrap()
        val start = "$month-01"
        val pool = Executors.newFixedThreadPool(maxOf(1, models.size))
        try {
            val futures = models.associateWith { model ->
                pool.submit(Callable {
                    runCatching { discoveryPageWithRetry(model, 1, start, 100, 12) }
                })
            }
            val result = LinkedHashMap<Int, List<DiscoverItem>>()
            var firstError: String? = null
            for (model in models) {
                futures.getValue(model).get()
                    .onSuccess { result[model] = it }
                    .onFailure { error ->
                        result[model] = emptyList()
                        if (firstError == null) firstError = error.message ?: "第 1 页请求失败"
                    }
            }
            if (result.values.all { it.isEmpty() } && firstError != null) {
                throw DiscoverException(firstError)
            }
            return result
        } finally {
            pool.shutdownNow()
        }
    }

    /** 后台补齐整月剩余页；成功后替换内存、落盘并通知 UI 重切，失败则丢弃首屏临时切片以便下次重试。 */
    private fun scheduleArchiveHydration(models: List<Int>, month: String) {
        val toStart = ArrayList<Int>()
        synchronized(archiveLock) {
            for (model in models) {
                if (archiveHydrating.add("$month|$model")) toStart.add(model)
            }
        }
        if (toStart.isEmpty()) return
        archivePool.execute {
            var hydrated = emptyMap<Int, List<DiscoverItem>>()
            var succeeded = false
            try {
                hydrated = fetchMonthArchive(toStart, month)
                for ((model, items) in hydrated) {
                    if (items.isEmpty()) continue
                    val key = "$month|$model"
                    synchronized(archiveLock) { archiveCache[key] = items }
                    saveArchiveToDisk(key, items)
                    succeeded = true
                }
            } catch (_: Throwable) {
                succeeded = false
            } finally {
                if (!succeeded) {
                    synchronized(archiveLock) {
                        for (model in toStart) archiveCache.remove("$month|$model")
                    }
                }
                synchronized(archiveLock) {
                    for (model in toStart) archiveHydrating.remove("$month|$model")
                }
            }
            if (succeeded) runCatching { onArchiveUpdated?.invoke() }
        }
    }

    /** 整月归档（对齐 OneStore.load 的并发窗口）：首屏后每个 model 满 100 条才继续翻页，窗口最多 4 路并发。 */
    private fun fetchMonthArchive(models: List<Int>, month: String): Map<Int, List<DiscoverItem>> {
        ensureBootstrap()
        val start = "$month-01"
        val maxPages = 12
        val pageSize = 100
        val firstPages = HashMap<Int, List<DiscoverItem>>()
        val firstErrors = HashMap<Int, String>()

        val firstPool = Executors.newFixedThreadPool(maxOf(1, models.size))
        try {
            val futures = models.associateWith { model ->
                firstPool.submit(Callable {
                    runCatching { discoveryPageWithRetry(model, 1, start, pageSize, maxPages) }
                })
            }
            for (model in models) {
                val outcome = futures.getValue(model).get()
                outcome.onSuccess { firstPages[model] = it }
                    .onFailure { error ->
                        firstPages[model] = emptyList()
                        firstErrors[model] = error.message ?: "第 1 页请求失败"
                    }
            }
        } finally {
            firstPool.shutdownNow()
        }

        val pagesByModel = HashMap<Int, MutableList<List<DiscoverItem>>>()
        val nextPages = LinkedHashMap<Int, Int>()
        for (model in models) {
            pagesByModel[model] = arrayListOf(firstPages[model].orEmpty())
            if ((firstPages[model]?.size ?: 0) >= pageSize) nextPages[model] = 2
        }

        val pool = Executors.newFixedThreadPool(4)
        try {
            while (nextPages.isNotEmpty()) {
                val batch = ArrayList<Pair<Int, Int>>()
                while (batch.size < 4) {
                    var added = false
                    for (model in models) {
                        if (batch.size >= 4) break
                        val page = nextPages[model] ?: continue
                        if (page > maxPages) continue
                        batch.add(model to page)
                        nextPages[model] = page + 1
                        added = true
                    }
                    if (!added) break
                }
                if (batch.isEmpty()) break
                val futures = batch.map { (model, page) ->
                    Triple(
                        model,
                        page,
                        pool.submit(Callable {
                            runCatching { discoveryPageWithRetry(model, page, start, pageSize, maxPages) }
                        }),
                    )
                }
                val results = ArrayList<Triple<Int, Int, Result<List<DiscoverItem>>>>()
                for ((model, page, future) in futures) {
                    results.add(Triple(model, page, future.get()))
                }
                for ((model, page, outcome) in results.sortedBy { it.second }) {
                    outcome.onSuccess { items ->
                        pagesByModel.getValue(model).add(items)
                        // 只有成功拿到短页才代表到底；单页失败不能清游标，否则会把后面的页全部丢掉。
                        if (items.size < pageSize) nextPages.remove(model)
                    }.onFailure { error ->
                        if (firstErrors[model] == null) firstErrors[model] = error.message ?: "第 $page 页请求失败"
                        val next = page + 1
                        if (next <= maxPages) nextPages[model] = next else nextPages.remove(model)
                    }
                }
                val iterator = nextPages.entries.iterator()
                while (iterator.hasNext()) {
                    if (iterator.next().value > maxPages) iterator.remove()
                }
            }
        } finally {
            pool.shutdownNow()
        }

        val merged = LinkedHashMap<Int, List<DiscoverItem>>()
        var any = false
        for (model in models) {
            val seen = LinkedHashSet<String>()
            val collected = ArrayList<DiscoverItem>()
            for (pageItems in pagesByModel[model].orEmpty()) {
                for (item in pageItems) {
                    if (seen.add(item.id)) collected.add(item)
                }
            }
            collected.sortWith(
                compareByDescending<DiscoverItem> { it.publishedDay }.thenByDescending { it.id.toIntOrNull() ?: 0 }
            )
            merged[model] = collected
            if (collected.isNotEmpty()) any = true
        }
        if (!any) {
            val error = models.mapNotNull { firstErrors[it] }.firstOrNull()
            if (error != null) throw DiscoverException(error)
        }
        return merged
    }

    /** 单页请求 3 次退避重试；非末页空响应也重试，不把瞬时空响应当成到底。 */
    private fun discoveryPageWithRetry(
        model: Int,
        page: Int,
        start: String,
        pageSize: Int,
        maxPages: Int,
    ): List<DiscoverItem> {
        var lastError: Exception? = null
        for (attempt in 0 until 3) {
            try {
                val items = discoveryPage(model, page, start, pageSize)
                if (items.isEmpty() && page < maxPages && attempt < 2) {
                    lastError = DiscoverException("第 $page 页空响应")
                    Thread.sleep(250L * (attempt + 1))
                    continue
                }
                return items
            } catch (error: Exception) {
                lastError = error
                Thread.sleep(300L * (attempt + 1))
            }
        }
        throw lastError ?: DiscoverException("第 $page 页请求失败")
    }

    private fun discoveryPage(model: Int, page: Int, start: String, pageSize: Int): List<DiscoverItem> {
        val selectedDate = start
        val fields = linkedMapOf(
            "model_id" to model.toString(),
            "page" to page.toString(),
            "size" to pageSize.toString(),
            "sort" to "published_at",
        )
        fields["published_at"] = selectedDate
        val data = requestWithRetry("article/discovery", fields, includeToken = true)
        val array = data.optJSONArray("data") ?: JSONArray()
        val items = ArrayList<DiscoverItem>()
        for (i in 0 until array.length()) {
            array.optJSONObject(i)?.let { article -> toItem(article, model)?.let(items::add) }
        }
        return items
    }

    private fun archiveFile(key: String): File = File(
        File(filesDir(), "one_archive").apply { mkdirs() },
        "archive_${md5(key)}.json",
    )

    private fun loadArchiveFromDisk(key: String): List<DiscoverItem>? {
        val file = archiveFile(key)
        if (!file.isFile || file.length() <= 0L) return null
        return runCatching {
            val root = JSONObject(file.readText(Charsets.UTF_8))
            if (root.optString("key") != key) return null
            val array = root.optJSONArray("items") ?: return null
            parseItems(array)
        }.getOrNull()?.takeIf { items ->
            items.isNotEmpty() && items.none { it.group.isBlank() }
        }
    }

    private fun saveArchiveToDisk(key: String, items: List<DiscoverItem>) {
        runCatching {
            val root = JSONObject()
                .put("key", key)
                .put("savedAt", System.currentTimeMillis())
                .put("items", serializeItems(items))
            archiveFile(key).writeText(root.toString(), Charsets.UTF_8)
        }
    }

    private fun serializeItems(items: List<DiscoverItem>): JSONArray {
        val array = JSONArray()
        for (item in items) {
            array.put(
                JSONObject()
                    .put("id", item.id)
                    .put("title", item.title)
                    .put("subtitle", item.subtitle)
                    .put("coverUrl", item.coverUrl)
                    .put("tags", JSONArray().apply { item.tags.forEach { put(it) } })
                    .put("badge", item.badge)
                    .put("description", item.description)
                    .put("publishedDay", item.publishedDay)
                    .put("group", item.group)
            )
        }
        return array
    }

    private fun parseItems(array: JSONArray): List<DiscoverItem> {
        val out = ArrayList<DiscoverItem>()
        for (i in 0 until array.length()) {
            val obj = array.optJSONObject(i) ?: continue
            val tags = ArrayList<String>()
            obj.optJSONArray("tags")?.let { tagArray ->
                for (j in 0 until tagArray.length()) tagArray.optString(j).takeIf { it.isNotBlank() }?.let(tags::add)
            }
            out.add(
                DiscoverItem(
                    id = obj.optString("id"),
                    title = obj.optString("title"),
                    subtitle = obj.optString("subtitle"),
                    coverUrl = obj.optString("coverUrl"),
                    tags = tags,
                    badge = obj.optString("badge"),
                    description = obj.optString("description"),
                    publishedDay = obj.optString("publishedDay"),
                    group = obj.optString("group"),
                )
            )
        }
        return out
    }

    /** ONE 专区（LTX / FC2）：对齐 OneZoneStore.zoneArticles，320 页上限、4 路窗口、失败页两轮补拉。 */
    fun zone(rawKeyword: String): DiscoverFeed = zone(rawKeyword, false)

    fun zone(rawKeyword: String, force: Boolean): DiscoverFeed {
        val keyword = rawKeyword.trim().uppercase(Locale.ROOT)
        if (keyword.isEmpty()) return DiscoverFeed(emptyList(), 1, false, "")
        val lower = keyword.lowercase(Locale.ROOT)
        val now = System.currentTimeMillis()

        synchronized(archiveLock) {
            val memo = zoneCache[keyword]
            if (!force && memo != null && now - memo.savedAt <= ZONE_FRESH_MS) {
                return DiscoverFeed(memo.items, 1, false, "ONE · ${keyword}专区 · ${memo.items.size} 条")
            }
        }
        val keywordLock = zoneLocks.computeIfAbsent(lower) { Any() }
        synchronized(keywordLock) {
            val checkNow = System.currentTimeMillis()
            synchronized(archiveLock) {
                val memo = zoneCache[keyword]
                if (!force && memo != null && checkNow - memo.savedAt <= ZONE_FRESH_MS) {
                    return DiscoverFeed(memo.items, 1, false, "ONE · ${keyword}专区 · ${memo.items.size} 条")
                }
            }
            val disk = loadZoneFromDisk(keyword)
            if (!force && disk != null && checkNow - disk.savedAt <= ZONE_FRESH_MS) {
                synchronized(archiveLock) { zoneCache[keyword] = disk }
                return DiscoverFeed(disk.items, 1, false, "ONE · ${keyword}专区 · ${disk.items.size} 条")
            }
            val staleItems = disk?.items?.takeIf { it.isNotEmpty() }

            val fetched = runCatching { fetchZone(keyword, lower) }
            fetched.onFailure { error ->
                if (staleItems != null) {
                    synchronized(archiveLock) { zoneCache[keyword] = ZoneCacheEntry(staleItems, checkNow) }
                    return DiscoverFeed(staleItems, 1, false, "ONE · ${keyword}专区 · ${staleItems.size} 条")
                }
                throw DiscoverException(error.message ?: "ONE 专区加载失败")
            }
            val collected = fetched.getOrThrow()
            if (collected.isNotEmpty()) {
                val entry = ZoneCacheEntry(collected, System.currentTimeMillis())
                synchronized(archiveLock) { zoneCache[keyword] = entry }
                saveZoneToDisk(keyword, entry)
                return DiscoverFeed(collected, 1, false, "ONE · ${keyword}专区 · ${collected.size} 条")
            }
            val fallback = archivedFallback(lower)
            if (fallback.isNotEmpty()) {
                val entry = ZoneCacheEntry(fallback, System.currentTimeMillis())
                synchronized(archiveLock) { zoneCache[keyword] = entry }
                saveZoneToDisk(keyword, entry)
                return DiscoverFeed(fallback, 1, false, "ONE · ${keyword}专区 · ${fallback.size} 条")
            }
            return DiscoverFeed(emptyList(), 1, false, "ONE · ${keyword}专区 · 0 条")
        }
    }

    private fun zoneFile(keyword: String): File = File(
        File(filesDir(), "one_zone").apply { mkdirs() },
        "zone_${md5(keyword.lowercase(Locale.ROOT))}.json",
    )

    private fun loadZoneFromDisk(keyword: String): ZoneCacheEntry? {
        val file = zoneFile(keyword)
        if (!file.isFile || file.length() <= 0L) return null
        return runCatching {
            val root = JSONObject(file.readText(Charsets.UTF_8))
            if (root.optString("keyword").uppercase(Locale.ROOT) != keyword.uppercase(Locale.ROOT)) return null
            val items = parseItems(root.optJSONArray("items") ?: return null)
            ZoneCacheEntry(items, root.optLong("savedAt", 0L))
        }.getOrNull()?.takeIf { it.items.isNotEmpty() }
    }

    private fun saveZoneToDisk(keyword: String, entry: ZoneCacheEntry) {
        runCatching {
            val root = JSONObject()
                .put("keyword", keyword)
                .put("savedAt", entry.savedAt)
                .put("items", serializeItems(entry.items))
            zoneFile(keyword).writeText(root.toString(), Charsets.UTF_8)
        }
    }

    private fun fetchZone(keyword: String, lower: String): List<DiscoverItem> {
        val pageSize = 24
        val maxPages = 320
        val windowSize = 4
        ensureBootstrap()
        val collected = LinkedHashMap<String, DiscoverItem>()
        var hadSuccess = false
        var firstFailure: String? = null
        val failedPages = ArrayList<Int>()
        var endPage: Int? = null
        var nextPage = 1
        val pool = Executors.newFixedThreadPool(4)
        try {
            while (nextPage <= maxPages && endPage == null) {
                val upper = minOf(nextPage + windowSize - 1, maxPages)
                val pages = (nextPage..upper).toList()
                val futures = pages.associateWith { page ->
                    pool.submit(Callable { searchZonePage(keyword, page, pageSize) })
                }
                val results = LinkedHashMap<Int, Result<List<DiscoverItem>>>()
                for (page in pages) results[page] = futures.getValue(page).get()
                for (page in pages) {
                    val stop = endPage
                    if (stop != null && page > stop) break
                    val outcome = results.getValue(page)
                    val batch = outcome.getOrNull()
                    if (batch != null) {
                        hadSuccess = true
                        if (batch.isEmpty()) {
                            endPage = page
                        } else {
                            appendZoneMatches(collected, batch, lower)
                            if (batch.size < pageSize) endPage = page + 1
                        }
                    } else {
                        failedPages.add(page)
                        if (firstFailure == null) firstFailure = outcome.exceptionOrNull()?.message ?: "搜索失败"
                    }
                    if (endPage != null) break
                }
                nextPage = endPage ?: (upper + 1)
            }

            // 失败页二次补拉：最多两轮，每轮 4 路并发（复用同一 4 线程池）。
            var pending = failedPages.filter { page -> endPage?.let { page < it } ?: true }
            for (round in 0..1) {
                if (pending.isEmpty()) break
                Thread.sleep(300L * (round + 1))
                val retryPages = pending
                val retried = HashMap<Int, List<DiscoverItem>?>()
                for (chunk in retryPages.chunked(4)) {
                    val futures = chunk.associateWith { page ->
                        pool.submit(Callable { retryZonePage(keyword, page, pageSize) })
                    }
                    for ((page, future) in futures) retried[page] = future.get()
                }
                val stillFailed = ArrayList<Int>()
                for (page in retryPages) {
                    val batch = retried[page]
                    if (batch != null) {
                        hadSuccess = true
                        appendZoneMatches(collected, batch, lower)
                    } else {
                        stillFailed.add(page)
                    }
                }
                pending = stillFailed
            }
        } finally {
            pool.shutdownNow()
        }
        if (collected.isEmpty()) {
            if (!hadSuccess && firstFailure != null) throw DiscoverException(firstFailure)
            return emptyList()
        }
        return collected.values.sortedWith(
            compareByDescending<DiscoverItem> { it.publishedDay }.thenByDescending { it.id.toIntOrNull() ?: 0 }
        )
    }

    private fun appendZoneMatches(target: LinkedHashMap<String, DiscoverItem>, batch: List<DiscoverItem>, lower: String) {
        for (item in batch) {
            if (!OneCategoryTaxonomy.matchesZoneKeyword(item, lower)) continue
            target.putIfAbsent(item.id, item)
        }
    }

    /** 专区单页 3 次退避重试（对齐 zoneArticles 每页 3 次尝试）。 */
    private fun searchZonePage(keyword: String, page: Int, pageSize: Int): Result<List<DiscoverItem>> {
        var lastError: Exception? = null
        for (attempt in 0 until 3) {
            try {
                return Result.success(searchZonePageOnce(keyword, page, pageSize))
            } catch (error: Exception) {
                lastError = error
                runCatching { Thread.sleep(220L * (attempt + 1)) }
            }
        }
        return Result.failure(lastError ?: DiscoverException("搜索失败"))
    }

    /** 失败页补拉：每页 2 次尝试。 */
    private fun retryZonePage(keyword: String, page: Int, pageSize: Int): List<DiscoverItem>? {
        for (attempt in 0 until 2) {
            try {
                return searchZonePageOnce(keyword, page, pageSize)
            } catch (_: Exception) {
                runCatching { Thread.sleep(240L * (attempt + 1)) }
            }
        }
        return null
    }

    private fun searchZonePageOnce(keyword: String, page: Int, pageSize: Int): List<DiscoverItem> {
        val fields = linkedMapOf(
            "keyword" to keyword,
            "model_id" to "0",
            "page" to page.toString(),
            "series_category" to "0",
            "size" to pageSize.toString(),
            "sort" to "published_at",
        )
        val data = requestWithRetry("article/search", fields, includeToken = true)
        val array = data.optJSONArray("data") ?: JSONArray()
        val batch = ArrayList<DiscoverItem>()
        for (i in 0 until array.length()) {
            array.optJSONObject(i)?.let { article -> toItem(article)?.let(batch::add) }
        }
        return batch
    }

    /** 远端无结果/失败时回退本地整月归档（内存 + 磁盘全部归档文件），对齐 archivedFallback。 */
    private fun archivedFallback(lower: String): List<DiscoverItem> {
        val merged = LinkedHashMap<String, DiscoverItem>()
        synchronized(archiveLock) {
            for (items in archiveCache.values) for (item in items) merged.putIfAbsent(item.id, item)
        }
        if (merged.isEmpty()) {
            val dir = File(filesDir(), "one_archive")
            dir.listFiles { file -> file.isFile && file.name.endsWith(".json") }?.forEach { file ->
                runCatching {
                    val root = JSONObject(file.readText(Charsets.UTF_8))
                    root.optJSONArray("items")?.let { array ->
                        for (item in parseItems(array)) merged.putIfAbsent(item.id, item)
                    }
                }
            }
        }
        return merged.values
            .filter { OneCategoryTaxonomy.matchesZoneKeyword(it, lower) }
            .sortedWith(compareByDescending<DiscoverItem> { it.publishedDay }.thenByDescending { it.id.toIntOrNull() ?: 0 })
    }

    private fun searchFeed(query: String, page: Int): DiscoverFeed {
        ensureBootstrap()
        val fields = linkedMapOf(
            "keyword" to query.trim(),
            "model_id" to "0",
            "page" to page.toString(),
            "series_category" to "0",
            "size" to "24",
            "sort" to "published_at",
        )
        val data = requestWithRetry("article/search", fields, includeToken = true)
        val array = data.optJSONArray("data") ?: JSONArray()
        val items = ArrayList<DiscoverItem>()
        for (i in 0 until array.length()) {
            array.optJSONObject(i)?.let { article -> toItem(article, 0)?.let(items::add) }
        }
        if (items.isEmpty()) throw DiscoverException("ONE 搜索未返回结果（可能瞬时限流，请稍后重试）")
        return DiscoverFeed(items, page, items.size >= 24 && page < 10, "ONE 搜索 · $query · ${items.size} 条")
    }

    fun detail(id: String): DiscoverDetail {
        ensureBootstrap()
        val articleId = id.toIntOrNull() ?: throw DiscoverException("ONE 条目编号无效：$id")
        val envelope = requestWithRetry("article/detail", linkedMapOf("id" to articleId.toString()), includeToken = true)
        val article = envelope.optJSONObject("data") ?: throw DiscoverException("ONE 详情为空")
        val base = toItem(article) ?: DiscoverItem(articleId.toString(), "ONE 条目")
        val resources = ArrayList<DiscoverResource>()
        val candidates = listOf(
            "video" to "视频播放（MP4）",
            "video_hls" to "视频播放（HLS）",
            "video_download" to "视频下载",
            "video_file" to "视频文件",
            "preview_video" to "预览片段",
        )
        for ((key, label) in candidates) {
            val raw = article.optString(key).trim()
            if (raw.isEmpty()) continue
            val url = absoluteMedia(raw)
            if (url.isNotBlank() && resources.none { it.url == url }) {
                val kind = if (key.contains("download")) "download" else "video"
                resources.add(DiscoverResource(label, url, kind))
            }
        }
        val meta = buildList {
            add("ONE")
            if (base.subtitle.isNotBlank()) add(base.subtitle)
            if (article.optInt("views", 0) > 0) add("浏览 ${article.optInt("views")}")
            if (article.optInt("like_number", 0) > 0) add("点赞 ${article.optInt("like_number")}")
            if (article.optInt("reply_counts", 0) > 0) add("评论 ${article.optInt("reply_counts")}")
        }.joinToString(" · ")
        val synopsis = buildString {
            append(article.optString("description").trim())
            if (article.optString("video_length").isNotBlank()) {
                if (isNotEmpty()) append("\n")
                append("时长：${article.optString("video_length").trim()}")
            }
            if (resources.isEmpty()) {
                if (isNotEmpty()) append("\n\n")
                append("该条目的视频地址需要登录或更高权限，当前仅展示文章信息。")
            }
        }
        return DiscoverDetail(
            id = id,
            moduleId = "one",
            title = base.title,
            subtitle = meta,
            coverUrl = base.coverUrl,
            meta = meta,
            synopsis = synopsis,
            pageUrl = "",
            resources = resources,
        )
    }

    // MARK: 第十八轮：ONE 详情 / 评论 / 剧集 / 合集 / 播放计划 / 线路测速

    /** 完整 ONE 文章详情；点播(model 6) 对齐 Swift 旧协议 3 轮 × 3 路并发挑选完整正片。 */
    /**
     * ONE 详情（按条目编号单飞）：预取与详情页同时打开同一篇时复用同一次网络请求，
     * 不再重复打 2~4 份 article/detail。
     */
    fun articleDetail(id: String, modelIdHint: Int = 0): OneDetail {
        val articleId = id.toIntOrNull() ?: throw DiscoverException("ONE 条目编号无效：$id")
        while (true) {
            detailInFlight[articleId]?.let { existing ->
                return try {
                    existing.get()
                } catch (error: ExecutionException) {
                    val cause = error.cause
                    if (cause is DiscoverException) throw cause
                    throw DiscoverException(cause?.message ?: "ONE 详情请求失败")
                } catch (error: Exception) {
                    throw DiscoverException(error.message ?: "ONE 详情请求失败")
                }
            }
            val future = CompletableFuture<OneDetail>()
            if (detailInFlight.putIfAbsent(articleId, future) != null) continue
            try {
                val detail = loadArticleDetail(articleId, modelIdHint)
                future.complete(detail)
                return detail
            } catch (error: Throwable) {
                future.completeExceptionally(error)
                throw error
            } finally {
                detailInFlight.remove(articleId, future)
            }
        }
    }

    private fun loadArticleDetail(articleId: Int, modelIdHint: Int): OneDetail {
        ensureBootstrap()
        val data = requestWithRetry("article/detail", linkedMapOf("id" to articleId.toString()), includeToken = true)
            .optJSONObject("data") ?: throw DiscoverException("ONE 详情为空")
        val parsed = parseOneDetail(data, articleId)
        val resolved = if (parsed.modelId == 0 && modelIdHint > 0) parsed.copy(modelId = modelIdHint) else parsed
        // 旧协议正片只在当前详情缺失视频路径或入口明确 model_id=6 时补拉一次，最多 1 次重试。
        val needsLegacy = resolved.modelId == 6 && (modelIdHint == 6 || (resolved.mp4Paths.isEmpty() && resolved.hlsPaths.isEmpty()))
        if (!needsLegacy) return resolved
        val best = fetchLegacyDetail(articleId)
        if (best != null) {
            val picked = parseOneDetail(best, articleId)
            return when {
                picked.modelId == 0 -> picked.copy(modelId = 6)
                picked.mp4Paths.isNotEmpty() || picked.hlsPaths.isNotEmpty() -> picked
                else -> resolved
            }
        }
        return resolved
    }

    private fun fetchLegacyDetail(articleId: Int): JSONObject? {
        var best: JSONObject? = null
        var bestScore = -1
        // 原先 3 轮 × 3 并发会给同一详情打最多 9 次请求；改为最多 2 次顺序补拉，取视频完整度最高的一份。
        for (attempt in 0 until 2) {
            val item = runCatching {
                requestWithRetry("article/detail", linkedMapOf("id" to articleId.toString()), includeToken = true)
                    .optJSONObject("data")
            }.getOrNull() ?: continue
            if (OneMediaPlayback.hasFullVideoDownload(item.optString("video_download"))) return item
            val score = OneMediaPlayback.videoRichness(
                item.optString("video_download"),
                item.optString("video"),
                item.optString("video_file"),
                item.optString("preview_video"),
                item.optString("video_hls"),
                item.optString("video_hls_h265"),
            )
            if (score > bestScore) {
                best = item
                bestScore = score
            }
            if (bestScore > 0 && attempt == 0) break
        }
        return best
    }

    private fun parseTags(article: JSONObject): List<String> {
        val tags = ArrayList<String>()
        for (key in listOf("tags", "tag_list")) {
            val array = article.optJSONArray(key) ?: continue
            for (i in 0 until array.length()) {
                val entry = array.opt(i)
                val text = when (entry) {
                    is JSONObject -> listOf("title", "name", "slug", "tag_name", "value")
                        .map { entry.optString(it).trim() }.firstOrNull { it.isNotEmpty() }.orEmpty()
                    null -> ""
                    else -> entry.toString().trim()
                }
                if (text.isNotEmpty() && text !in tags) tags.add(text)
            }
        }
        return tags
    }

    private fun parseOneDetail(article: JSONObject, fallbackId: Int): OneDetail {
        val id = article.optInt("id", 0).takeIf { it > 0 } ?: fallbackId
        val rawTitle = article.optString("title").trim()
        val rawAuthor = article.optString("author").trim()
        val author = if (rawAuthor.startsWith("by ")) rawAuthor.drop(3) else rawAuthor
        val coverRaw = OneMediaPlayback.coverCandidates(
            article.optString("thumb"),
            article.optString("thumbnail"),
            article.optString("video_cover"),
            article.optString("cover"),
            article.optString("cover_path"),
        )
        val coverUrls = coverRaw.map(::absoluteImage).filter { it.isNotBlank() }.distinct()
        val modelId = article.optInt("model_id", 0)
        val mp4Paths = OneMediaPlayback.directVideoPaths(
            modelId,
            article.optString("video_download"),
            article.optString("video"),
            article.optString("video_file"),
            article.optString("preview_video"),
        )
        val hlsPath = OneMediaPlayback.preferredHlsPath(
            article.optString("video_hls"),
            article.optString("video_hls_h265"),
        )
        return OneDetail(
            id = id,
            modelId = modelId,
            title = rawTitle.ifEmpty { "无标题" },
            author = author,
            publishedDay = article.optString("published_at").trim().take(10),
            description = article.optString("description").trim(),
            views = article.optInt("views", 0),
            likeNumber = article.optInt("like_number", 0),
            collectionNumber = article.optInt("collection_number", 0),
            replyCounts = article.optInt("reply_counts", 0),
            tags = parseTags(article),
            coverUrl = coverUrls.firstOrNull().orEmpty(),
            coverUrls = coverUrls,
            videoLength = article.optString("video_length").trim(),
            seriesId = article.optInt("series_id", 0),
            vol = article.optInt("vol", 0),
            mp4Paths = mp4Paths,
            hlsPaths = listOfNotNull(hlsPath),
        )
    }

    /** 评论第一页/翻页（sorting=likes，每页 size 默认 20）。 */
    fun comments(articleId: Int, page: Int, pageSize: Int = 20): List<OneCommentItem> {
        ensureBootstrap()
        val envelope = requestWithRetry(
            "comment/list",
            linkedMapOf(
                "article_id" to articleId.toString(),
                "page" to page.coerceAtLeast(1).toString(),
                "size" to pageSize.coerceIn(1, 50).toString(),
                "sorting" to "likes",
            ),
            includeToken = true,
        )
        val raw = envelope.opt("data")
        val array = when (raw) {
            is JSONArray -> raw
            is JSONObject -> raw.optJSONArray("list") ?: raw.optJSONArray("data") ?: JSONArray()
            else -> JSONArray()
        }
        val result = ArrayList<OneCommentItem>()
        for (i in 0 until array.length()) {
            val comment = array.optJSONObject(i) ?: continue
            val id = comment.optInt("id", 0)
            if (id <= 0) continue
            val author = listOf("author", "nickname", "username")
                .map { comment.optString(it).trim() }.firstOrNull { it.isNotEmpty() } ?: "匿名用户"
            val text = comment.optString("text").trim().ifEmpty { comment.optString("remark").trim() }
            val avatar = listOf("avatar_thumbnail", "avatar")
                .map { absoluteImage(it.let { key -> comment.optString(key) }) }
                .firstOrNull { it.isNotBlank() }.orEmpty()
            val images = ArrayList<String>()
            val imageArray = comment.optJSONArray("images")
            if (imageArray != null) {
                for (j in 0 until imageArray.length()) {
                    val image = imageArray.optJSONObject(j) ?: continue
                    val path = listOf("image_small_path", "image_path", "image_big_path")
                        .map { image.optString(it).trim() }.firstOrNull { it.isNotEmpty() }.orEmpty()
                    if (path.isNotEmpty()) {
                        val url = absoluteImage(path)
                        if (url.isNotBlank() && url !in images) images.add(url)
                    }
                }
            }
            if (images.isEmpty()) {
                val single = absoluteImage(comment.optString("image_path"))
                if (single.isNotBlank()) images.add(single)
            }
            result.add(
                OneCommentItem(
                    id = id,
                    author = comment.optString("author").trim().ifEmpty { author },
                    text = text,
                    createdDay = comment.optString("created_at").trim().take(10),
                    likes = comment.optInt("likes", 0),
                    replyCount = comment.optInt("reply_count", 0),
                    avatarUrl = avatar,
                    images = images,
                )
            )
        }
        return result
    }

    /** 剧集章节（series/chapters）；失败/空返回 null。 */
    fun seriesInfo(seriesId: Int): OneSeriesInfo? {
        if (seriesId <= 0) return null
        ensureBootstrap()
        val data = requestWithRetry(
            "series/chapters",
            linkedMapOf("series_id" to seriesId.toString()),
            includeToken = true,
        ).optJSONObject("data") ?: return null
        val array = data.optJSONArray("chapters") ?: JSONArray()
        val chapters = ArrayList<OneSeriesChapter>()
        for (i in 0 until array.length()) {
            val chapter = array.optJSONObject(i) ?: continue
            val id = chapter.optInt("id", 0)
            if (id <= 0) continue
            val thumbPath = listOf("thumb", "thumbnail")
                .map { chapter.optString(it).trim() }.firstOrNull { it.isNotEmpty() }.orEmpty()
            val index = chapter.optInt("chapter", 0).takeIf { it > 0 } ?: (i + 1)
            chapters.add(
                OneSeriesChapter(
                    id = id,
                    index = index,
                    title = chapter.optString("title").trim().ifEmpty { "第 $index 话" },
                    thumbUrl = absoluteImage(thumbPath),
                    description = chapter.optString("description").trim(),
                    publishedDay = chapter.optString("published_at").trim().take(10),
                )
            )
        }
        return OneSeriesInfo(
            title = data.optString("title").trim(),
            author = data.optString("author").trim(),
            end = data.optInt("end", 0),
            chapters = chapters,
        )
    }

    /**
     * 合集：对齐 Swift OneStore.buildCollection：
     * - 全时间线 article/search（model_id=0，每页 24 条），最多 6 页；
     * - 逐页累积去重，达到 limit 或短页/空页/无新增即停；
     * - 首轮不足 2 条且标题长度 > 6 时，用标题前 6 个字符补拉 1...3 页；
     * - 返回除当前条目外的相似条目（相似度 ≥ 0.30），数量与 Swift collectionArticles 一致不再截断 24。
     */
    fun collectionBundle(seed: OneDetail, limit: Int = 80): OneCollectionBundle {
        val keyword = seed.title.trim()
        if (keyword.length < 2) return OneCollectionBundle()
        ensureBootstrap()
        val gathered = LinkedHashMap<String, Pair<DiscoverItem, String>>()
        fun appendPage(pageItems: org.json.JSONArray): Boolean {
            var added = false
            for (i in 0 until pageItems.length()) {
                val obj = pageItems.optJSONObject(i) ?: continue
                val item = toItem(obj, 0)?.copy(group = obj.optInt("model_id", 0).toString()) ?: continue
                if (item.id !in gathered) {
                    val author = obj.optString("author").trim().removePrefix("by ").trim()
                    gathered[item.id] = item to author
                    added = true
                    if (gathered.size >= limit) break
                }
            }
            return added
        }

        fun fetchPage(words: String, page: Int): org.json.JSONArray? {
            val fields = linkedMapOf(
                "keyword" to words,
                "model_id" to "0",
                "page" to page.toString(),
                "series_category" to "0",
                "size" to "24",
                "sort" to "published_at",
            )
            return runCatching { requestWithRetry("article/search", fields, includeToken = true).optJSONArray("data") }.getOrNull()
        }

        for (page in 1..2) {
            val array = fetchPage(keyword, page)
            if (array == null) break
            if (array.length() == 0) break
            val added = appendPage(array)
            if (array.length() < 24 || gathered.size >= limit) break
            if (!added) break
        }
        if (gathered.size < 2 && keyword.length > 6) {
            val fallback = keyword.take(6).trim()
            if (fallback.isNotEmpty() && fallback != keyword) {
                for (page in 1..1) {
                    val array = fetchPage(fallback, page)
                    if (array == null) break
                    if (array.length() == 0) break
                    appendPage(array)
                    if (array.length() < 24 || gathered.size >= limit) break
                }
            }
        }
        val others = gathered.values.filter { pair ->
            pair.first.id != seed.id.toString() &&
                OneMediaPlayback.titleSimilarity(seed.title, pair.first.title) >= 0.30
        }
        if (others.isEmpty()) return OneCollectionBundle()
        val title = OneMediaPlayback.collectionTitle(seed.title, others.map { it.first.title })
        return OneCollectionBundle(
            title = title,
            items = others.map { pair ->
                val it = pair.first
                OneCollectionItem(
                    id = it.id,
                    title = it.title,
                    coverUrl = it.coverUrl,
                    summary = it.description,
                    modelId = it.group.toIntOrNull() ?: 0,
                    author = pair.second,
                )
            },
        )
    }

    /** 当前可用视频线路（bootstrap domain 合并后的顺序）。 */
    fun lineHosts(): List<String> = synchronized(lock) { videoHosts.toList() }

    /** 对齐 OneStore.playbackPlan：选定线路或全部线路展开全部 MP4 字段，再按设置追加 HLS；头只带 UA/Accept/Referer。 */
    fun playbackPlan(detail: OneDetail, lineIndex: Int? = null, allowHls: Boolean = true): OnePlaybackPlan {
        val (hostsSnapshot, apiHost) = synchronized(lock) {
            val v = videoHosts.toList()
            val api = hosts.getOrNull(hostIndex.mod(hosts.size.coerceAtLeast(1))).orEmpty()
            v to api
        }
        val chosenHosts = if (lineIndex != null && lineIndex in hostsSnapshot.indices) {
            listOf(hostsSnapshot[lineIndex])
        } else {
            hostsSnapshot
        }
        val mp4 = OneMediaPlayback.expand(detail.mp4Paths, chosenHosts)
        val hls = if (allowHls && detail.hlsPaths.isNotEmpty()) {
            val h = synchronized(lock) { hlsHosts.toList() }
            OneMediaPlayback.expand(detail.hlsPaths, h)
        } else {
            emptyList()
        }
        return OnePlaybackPlan(
            mp4Urls = mp4,
            hlsUrls = hls,
            headers = OneMediaPlayback.playbackHeaders(apiHost),
        )
    }

    /** 轻量测量媒体地址延迟（HEAD → GET Range 兜底，超时按 null 处理）；不触碰账号 token。 */
    fun probeLatency(url: String, headers: Map<String, String>, timeoutMs: Int = 2500): Int? {
        val start = System.nanoTime()
        for (method in listOf("HEAD", "GET")) {
            var connection: HttpURLConnection? = null
            try {
                connection = (URL(url).openConnection() as HttpURLConnection).apply {
                    requestMethod = method
                    connectTimeout = timeoutMs
                    readTimeout = timeoutMs
                    instanceFollowRedirects = true
                    useCaches = false
                    for ((key, value) in headers) setRequestProperty(key, value)
                    if (method == "GET") setRequestProperty("Range", "bytes=0-0")
                }
                val status = connection.responseCode
                if (status in 200..299 || status == 206) {
                    return ((System.nanoTime() - start) / 1_000_000L).toInt().coerceAtLeast(1)
                }
            } catch (_: Exception) {
                // 换下一个方法/直接判失败
            } finally {
                runCatching { connection?.disconnect() }
            }
        }
        return null
    }

    /** 起播前轻量排序：对前 limit 个 MP4 与 HLS 候选并发测速，可达者按延迟升序提前，失败者保留在后；不创建解码器。 */
    fun orderPlaybackPlan(plan: OnePlaybackPlan, limit: Int = 4, timeoutMs: Int = 1400): OnePlaybackPlan {
        if (plan.mp4Urls.size <= 1 && plan.hlsUrls.size <= 1) return plan
        return plan.copy(
            mp4Urls = orderCandidates(plan.mp4Urls, plan.headers, limit, timeoutMs),
            hlsUrls = orderCandidates(plan.hlsUrls, plan.headers, limit, timeoutMs),
        )
    }

    private fun orderCandidates(
        urls: List<String>,
        headers: Map<String, String>,
        limit: Int,
        timeoutMs: Int,
    ): List<String> {
        if (urls.size <= 1) return urls
        val count = limit.coerceIn(1, urls.size)
        val head = urls.take(count)
        val tail = urls.drop(count)
        val pool = Executors.newFixedThreadPool(count.coerceAtMost(4))
        try {
            val completion = java.util.concurrent.ExecutorCompletionService<Pair<Int, Int?>>(pool)
            for ((index, url) in head.withIndex()) {
                completion.submit {
                    index to probeLatency(url, headers, timeoutMs)
                }
            }
            val deadline = System.currentTimeMillis() + timeoutMs + 200L
            while (System.currentTimeMillis() < deadline) {
                val remain = (deadline - System.currentTimeMillis()).coerceAtLeast(1L)
                val item = completion.poll(remain, java.util.concurrent.TimeUnit.MILLISECONDS) ?: break
                val (index, latency) = runCatching { item.get() }.getOrNull() ?: continue
                if (latency != null) {
                    // 首个可达线路立即置顶，其余保持原顺序（死线路留在后面，交由播放器失败切换）。
                    return listOf(head[index]) + urls.filterIndexed { i, _ -> i != index }
                }
            }
            return urls
        } finally {
            pool.shutdownNow()
        }
    }

    /** 详情页线路测速：各线路首条优先 MP4（无 MP4 用 HLS）并发测真实媒体延迟，2.5 秒超时。 */
    fun testLineLatencies(detail: OneDetail, allowHls: Boolean, timeoutMs: Int = 2500): Map<Int, Int> {
        val count = lineHosts().size
        if (count <= 0) return emptyMap()
        val pool = Executors.newFixedThreadPool(count.coerceAtMost(8))
        try {
            val futures = (0 until count).map { index ->
                pool.submit<Pair<Int, Int?>?> {
                    val plan = playbackPlan(detail, index, allowHls)
                    val url = plan.preferredMp4 ?: plan.hlsUrls.firstOrNull()
                    index to (url?.let { probeLatency(it, plan.headers, timeoutMs) })
                }
            }
            val result = LinkedHashMap<Int, Int>()
            for (future in futures) {
                val item = runCatching { future.get() }.getOrNull() ?: continue
                val latency = item.second ?: continue
                result[item.first] = latency
            }
            return result
        } finally {
            pool.shutdownNow()
        }
    }

    private fun toItem(article: JSONObject, group: Int? = null): DiscoverItem? {
        val id = article.optInt("id", 0)
        if (id <= 0) return null
        val title = article.optString("title").trim().ifBlank { "无标题" }
        val author = article.optString("author").trim().removePrefix("by ").trim()
        val published = article.optString("published_at").trim().take(10)
        val coverPath = listOf("cover_path", "cover", "thumb", "thumbnail", "video_cover")
            .map { article.optString(it).trim() }
            .firstOrNull { it.isNotEmpty() }.orEmpty()
        val cover = absoluteImage(coverPath)
        val tags = parseTags(article)
        val subtitle = listOf(author, published).filter { it.isNotBlank() }.joinToString(" · ")
        return DiscoverItem(
            id = id.toString(),
            title = title,
            subtitle = subtitle,
            coverUrl = cover,
            // 保留全部原始标签供固定六类计数与标签筛选；展示卡仍由 native 单行截断。
            tags = tags,
            badge = article.optString("video_length").trim().take(10),
            url = "",
            description = article.optString("description").trim(),
            publishedDay = published,
            group = group?.toString().orEmpty(),
        )
    }

    private fun absoluteImage(path: String): String {
        val raw = path.trim()
        if (raw.isEmpty()) return ""
        // Swift OneImageLoader 注释：上游 HTTP 镜像直出真实 WebP，HTTPS 动态域名会返回混淆/占位字节。
        // 因此无论接口给的是绝对地址还是相对路径，都优先改写到 HTTP 镜像主机，保留原 path/query。
        var pathPart = raw
        var queryPart = ""
        if (raw.startsWith("http://") || raw.startsWith("https://")) {
            val uri = runCatching { java.net.URI(raw) }.getOrNull() ?: return raw
            pathPart = uri.rawPath.orEmpty().ifBlank { "/" }
            queryPart = uri.rawQuery?.let { "?$it" }.orEmpty()
            if (uri.scheme.equals("http", ignoreCase = true)) {
                recordCoverUrl(raw)
                return raw
            }
        }
        val hosts = synchronized(lock) { imageHosts.toList() }
        val host = hosts.firstOrNull { it.startsWith("http://", ignoreCase = true) }
            ?: BUILTIN_COVER_MIRRORS.first()
        val resolved = host.trimEnd('/') + "/" + pathPart.trimStart('/') + queryPart
        recordCoverUrl(resolved)
        return resolved
    }

    private fun absoluteMedia(path: String): String {
        val raw = path.trim()
        if (raw.isEmpty()) return ""
        if (raw.startsWith("http://") || raw.startsWith("https://")) return raw
        val host = synchronized(lock) { videoHosts.firstOrNull() } ?: return ""
        return host.trimEnd('/') + "/" + raw.trimStart('/')
    }

    // MARK: 账号（对齐 OneStore.login / logout / switchGuest）

    /** 当前账号快照；首次调用或旧安装没有账号字段时先 bootstrap。 */
    fun account(): OneAccount {
        if (!sessionPrefs.getBoolean("has_user", false) || sessionToken().isEmpty()) {
            runCatching { ensureBootstrap() }
        }
        return accountSnapshot()
    }

    private fun accountSnapshot(): OneAccount {
        if (!sessionPrefs.getBoolean("has_user", false)) return OneAccount()
        val nickname = sessionPrefs.getString("nickname", "").orEmpty().trim()
        val username = sessionPrefs.getString("username", "").orEmpty().trim()
        val displayName = listOf(nickname, username).firstOrNull { it.isNotEmpty() } ?: "One 用户"
        val id = sessionPrefs.getString("user_id", "").orEmpty().trim()
        val isGuest = sessionPrefs.getInt("is_visitor", 1) != 0
        val vipLevel = sessionPrefs.getInt("vip_level", 0)
        val vipExpiry = sessionPrefs.getString("vip_expiry", "").orEmpty().trim()
        val subtitle = when {
            isGuest -> "游客"
            vipLevel > 0 || vipExpiry.isNotEmpty() -> "已登录 · VIP"
            else -> "已登录 · 普通账号"
        }
        val title = listOf(displayName, id).filter { it.isNotEmpty() }.joinToString(" ")
        return OneAccount(
            displayName = displayName,
            id = id,
            title = title.ifBlank { "游客" },
            subtitle = subtitle,
            isGuest = isGuest,
        )
    }

    private fun persistUser(user: JSONObject) {
        val editor = sessionPrefs.edit()
        val token = user.optString("token").trim()
        val userKey = user.optString("user_key").trim()
        if (token.isNotEmpty()) OneSecretStore.put(editor, "token", token)
        if (userKey.isNotEmpty()) OneSecretStore.put(editor, "user_key", userKey)
        if (user.has("id")) editor.putString("user_id", user.opt("id")?.toString()?.trim().orEmpty())
        editor.putString("nickname", user.optString("nickname", "").trim())
        editor.putString("username", user.optString("username", "").trim())
        editor.putInt("is_visitor", user.optInt("is_visitor", 1))
        editor.putInt("vip_level", user.optInt("vip_level", 0))
        editor.putString("vip_expiry", user.optString("vip_expiry", "").trim())
        editor.putBoolean("has_user", true)
        editor.apply()
    }

    /** 手机号 + 密码登录；成功返回 (true, "登录成功")，服务端仍返回游客时返回失败与说明。 */
    fun login(mobile: String, password: String): Pair<Boolean, String> {
        val phone = mobile.trim()
        if (phone.isEmpty() || password.isEmpty()) return false to "手机号和密码都要填。"
        val fields = linkedMapOf(
            "area" to "86",
            "login_type" to "1",
            "mobile" to phone,
            "password" to password,
        )
        val staleToken = sessionToken()
        val envelope = try {
            requestEnvelope("user/login", fields, includeToken = true)
        } catch (_: OneUnauthorized) {
            // 旧游客 token 失效时清掉本地 token，重建游客会话后再提交一次登录。
            refreshSessionIfTokenStill(staleToken)
            requestEnvelope("user/login", fields, includeToken = true)
        }
        val message = envelope.optString("message").trim()
        envelope.optJSONObject("data")?.let { persistUser(it) }
        refreshBootstrap()
        val current = accountSnapshot()
        if (current.isGuest) {
            return false to message.ifBlank { "登录请求已提交，但服务端仍返回游客身份。" }
        }
        clearLocalSnapshots()
        return true to "登录成功"
    }

    /** 退出登录：清理会话后重新 bootstrap 成新游客（对齐 Swift logout / switchGuest 链路）。 */
    fun logout(): OneAccount = freshGuest()

    /** 换一个新游客：清空 token/user_key/uuid 与账号快照，重新 bootstrap。 */
    fun switchGuest(): OneAccount = freshGuest()

    private fun freshGuest(): OneAccount {
        if (sessionToken().isNotEmpty()) {
            runCatching { requestEnvelope("user/logout", emptyMap(), true, singleHost = true) }
        }
        sessionPrefs.edit().clear().apply()
        synchronized(lock) { bootstrapped = false }
        clearLocalSnapshots()
        ensureBootstrap()
        return accountSnapshot()
    }

    /** 清理整月归档与专区快照，切换账号后回到全新内容。 */
    private fun clearLocalSnapshots() {
        synchronized(archiveLock) {
            archiveCache.clear()
            zoneCache.clear()
        }
        runCatching {
            File(filesDir(), "one_archive").listFiles()?.forEach { it.delete() }
            File(filesDir(), "one_zone").listFiles()?.forEach { it.delete() }
        }
    }

    // MARK: 起播速度设置（对齐 OnePlaybackSettings 三项键名与默认值）

    fun playbackSettings(): OnePlaybackSettings = OnePlaybackSettings(
        hlsPlayback = playbackPrefs.getBoolean(KEY_HLS, true),
        showStartupDuration = playbackPrefs.getBoolean(KEY_STARTUP_DURATION, false),
        fastStart = playbackPrefs.getBoolean(KEY_FAST_START, false),
    )

    fun setPlaybackSetting(key: String, enabled: Boolean): OnePlaybackSettings {
        val prefKey = when (key) {
            "hls" -> KEY_HLS
            "showStartup" -> KEY_STARTUP_DURATION
            "fastStart" -> KEY_FAST_START
            else -> return playbackSettings()
        }
        playbackPrefs.edit().putBoolean(prefKey, enabled).apply()
        return playbackSettings()
    }

    private fun ensureBootstrap() = bootstrap(force = false)

    private fun refreshBootstrap() = bootstrap(force = true)

    private fun bootstrap(force: Boolean) {
        // 归档、专区预载、账号面板可能并发首次进入：整个 bootstrap 单飞，避免同时生成多个游客 token 互相覆盖。
        synchronized(bootstrapLock) {
            synchronized(lock) {
                if (!force && bootstrapped && sessionToken().isNotEmpty()) return
            }
            val fields = linkedMapOf(
                "channel_code" to "00",
                "device" to "iPhone",
                "language" to "zh",
                "source" to "Apple Computer, Inc.",
                "user-agent" to "CocoaCurveNx/2",
            )
            val envelope = requestEnvelope("bootstrap", fields, includeToken = false)
            val data = envelope.optJSONObject("data") ?: throw DiscoverException("ONE bootstrap 未返回用户")
            val user = data.optJSONObject("user") ?: throw DiscoverException("ONE bootstrap 缺少游客信息")
            val domain = data.optJSONObject("domain")
            val apiHosts = domain?.optJSONArray("api")
            if (apiHosts != null) {
                val newHosts = ArrayList<String>()
                for (i in 0 until apiHosts.length()) {
                    val h = apiHosts.optString(i).trim().trimEnd('/')
                    if (h.startsWith("https://") && h !in newHosts) newHosts.add(h)
                }
                synchronized(lock) {
                    for (h in newHosts) if (h !in hosts) hosts.add(h)
                    hostIndex = 0
                }
            }
            fun domainList(vararg keys: String): List<String> {
                val out = ArrayList<String>()
                for (key in keys) {
                    val array = domain?.optJSONArray(key) ?: continue
                    for (i in 0 until array.length()) {
                        val h = array.optString(i).trim().trimEnd('/')
                        if ((h.startsWith("http://") || h.startsWith("https://")) && h !in out) out.add(h)
                    }
                }
                return out
            }
            val imageAdd = domainList("image")
            val videoAdd = domainList("flutter_video_download", "flutter_video_play", "video")
            val hlsAdd = domainList("flutter_ts_domain", "video_hls")
            if (imageAdd.isNotEmpty() || videoAdd.isNotEmpty() || hlsAdd.isNotEmpty()) {
                synchronized(lock) {
                    fun prepend(target: MutableList<String>, additions: List<String>) {
                        val merged = additions.filter { it !in target }
                        target.addAll(0, merged)
                    }
                    prepend(imageHosts, imageAdd)
                    prepend(videoHosts, videoAdd)
                    prepend(hlsHosts, hlsAdd)
                }
            }
            persistUser(user)
            synchronized(lock) { bootstrapped = true }
        }
    }

    private fun sessionToken(): String = OneSecretStore.get(sessionPrefs, "token")
    private fun sessionUserKey(): String = OneSecretStore.get(sessionPrefs, "user_key")
    private fun sessionUuid(): String {
        val existing = sessionPrefs.getString("uuid", "").orEmpty()
        if (existing.matches(Regex("[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"))) return existing
        val fresh = UUID.randomUUID().toString().lowercase(Locale.ROOT)
        sessionPrefs.edit().putString("uuid", fresh).apply()
        return fresh
    }

    private fun requestWithRetry(path: String, fields: Map<String, String>, includeToken: Boolean): JSONObject {
        val staleToken = sessionToken()
        return try {
            requestEnvelope(path, fields, includeToken)
        } catch (_: OneUnauthorized) {
            refreshSessionIfTokenStill(staleToken)
            requestEnvelope(path, fields, includeToken)
        }
    }

    /** 并发请求同时遇到 401 时只允许第一个重置会话；其余请求直接复用新 token 重试。 */
    private fun refreshSessionIfTokenStill(failedToken: String) {
        synchronized(bootstrapLock) {
            if (sessionToken() != failedToken) return
            synchronized(lock) { bootstrapped = false }
            sessionPrefs.edit().remove("token").remove("token_enc").apply()
            ensureBootstrap()
        }
    }

    private class OneUnauthorized(message: String) : Exception(message)

    private fun requestEnvelope(
        path: String,
        fields: Map<String, String>,
        includeToken: Boolean,
        singleHost: Boolean = false,
    ): JSONObject {
        val orderedHosts = synchronized(lock) {
            val list = hosts.toList()
            if (list.isEmpty()) return@synchronized emptyList()
            val start = hostIndex % list.size
            val rotated = list.drop(start) + list.take(start)
            if (singleHost) rotated.take(1) else rotated
        }
        if (orderedHosts.isEmpty()) throw DiscoverException("ONE 全部线路均不可用")
        // 并发请求共享 8 线程池；每个请求最多同时竞速 4 条线路，并设 7.2 秒总截止时间。
        // 避免旧实现每次新建 16 线程 + 逐 future 2 秒等待导致线程爆炸、整体耗时滚雪球。
        val maxCandidates = minOf(4, orderedHosts.size)
        val completion = ExecutorCompletionService<JSONObject>(requestPool)
        for (host in orderedHosts.take(maxCandidates)) {
            completion.submit(Callable {
                val envelope = perform(host, path, fields, includeToken)
                val code = envelope.optInt("code", -1)
                if (code in listOf(0, 1, 200)) {
                    val index = synchronized(lock) { hosts.indexOf(host) }
                    if (index >= 0) synchronized(lock) { hostIndex = index }
                    return@Callable envelope
                }
                val message = envelope.optString("message").ifBlank { "未知错误" }
                if (code == 401) throw OneUnauthorized(message)
                throw DiscoverException("ONE 服务端返回 $code：$message")
            })
        }
        var lastError: Exception? = null
        val deadline = System.currentTimeMillis() + 7200L
        for (i in 0 until maxCandidates) {
            val remaining = deadline - System.currentTimeMillis()
            if (remaining <= 0L) break
            val future = completion.poll(remaining, TimeUnit.MILLISECONDS) ?: break
            try {
                return future.get()
            } catch (error: ExecutionException) {
                val cause = error.cause
                if (cause is OneUnauthorized) throw cause
                lastError = (cause as? Exception) ?: DiscoverException(cause?.message ?: "ONE 请求失败")
            } catch (error: Exception) {
                lastError = error
            }
        }
        throw DiscoverException(lastError?.message ?: "ONE 请求超时，请稍后重试")
    }

    private fun perform(host: String, path: String, fields: Map<String, String>, includeToken: Boolean): JSONObject {
        val token = sessionToken()
        val userKey = sessionUserKey()
        val uuid = sessionUuid()
        val timestamp = (System.currentTimeMillis() / 1000).toString()
        val form = fields.keys.sorted().joinToString("&") { key ->
            percent(key) + "=" + percent(fields[key].orEmpty())
        }
        val cipher = Cipher.getInstance("AES/CBC/PKCS5Padding")
        cipher.init(
            Cipher.ENCRYPT_MODE,
            SecretKeySpec(AES_KEY, "AES"),
            IvParameterSpec(AES_IV),
        )
        val bodyBase64 = java.util.Base64.getEncoder().encodeToString(
            cipher.doFinal(form.toByteArray(Charsets.UTF_8)),
        )
        val headers = linkedMapOf(
            "Content-Type" to "application/x-www-form-urlencoded",
            "app-version" to "1.6.0",
            "ip" to "0.0.0.0",
            "platform" to "3",
            "uuid" to uuid,
            "user-key" to userKey,
            "timestamp" to timestamp,
            "sign" to sign(timestamp, userKey, uuid),
            "User-Agent" to LEGACY_UA,
        )
        if (includeToken && token.isNotEmpty()) headers["token"] = token
        val response = DomainHttp.post(
            "$host/v2.5/$path",
            bodyBase64.toByteArray(Charsets.UTF_8),
            headers,
            timeoutMs = 5200,
        )
        if (response.status == 401) throw OneUnauthorized("ONE 登录态失效")
        if (!response.isSuccessful) throw DiscoverException("ONE 请求失败（HTTP ${response.status}）")
        val plain = decodeResponse(response.body)
        return runCatching { JSONObject(plain) }.getOrElse { throw DiscoverException("ONE 响应解析失败") }
    }

    private fun sign(timestamp: String, userKey: String, uuid: String): String {
        val core = "0.0.0.0.3.$timestamp.$userKey.$uuid"
        val first = md5(core)
        return md5(first + SIGN_KEY)
    }

    private fun md5(text: String): String {
        val digest = MessageDigest.getInstance("MD5").digest(text.toByteArray(Charsets.UTF_8))
        return digest.joinToString("") { "%02x".format(Locale.ROOT, it) }
    }

    private fun decodeResponse(rawText: String): String {
        val trimmed = rawText.trim()
        if (trimmed.isEmpty()) throw DiscoverException("ONE 响应为空")
        if (trimmed.startsWith("{") || trimmed.startsWith("[")) return trimmed
        val unquoted = trimmed.trim('"')
        var payload = base64Decode(unquoted) ?: throw DiscoverException("ONE 响应不是合法 Base64")
        if (payload.isEmpty()) throw DiscoverException("ONE 站点返回空数据")
        for (round in 0 until 3) {
            val text = String(payload, Charsets.UTF_8)
            if (text.trimStart().startsWith("{") || text.trimStart().startsWith("[")) return text
            val next = base64DecodeIfText(payload)
            if (next != null && next.size < payload.size) {
                payload = next
                continue
            }
            val plain = decrypt(payload)
            val plainText = String(plain, Charsets.UTF_8)
            if (plainText.trimStart().startsWith("{") || plainText.trimStart().startsWith("[")) return plainText
            val nested = base64DecodeIfText(plain)
            if (nested != null) {
                val second = String(decrypt(nested), Charsets.UTF_8)
                if (second.trimStart().startsWith("{") || second.trimStart().startsWith("[")) return second
            }
            return plainText
        }
        throw DiscoverException("ONE 响应解密失败")
    }

    private fun decrypt(data: ByteArray): ByteArray {
        val cipher = Cipher.getInstance("AES/CBC/PKCS5Padding")
        cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(AES_KEY, "AES"), IvParameterSpec(AES_IV))
        return cipher.doFinal(data)
    }

    private fun base64Decode(text: String): ByteArray? {
        return runCatching { java.util.Base64.getDecoder().decode(text.trim()) }.getOrNull()
    }

    private fun base64DecodeIfText(data: ByteArray): ByteArray? {
        val text = String(data, Charsets.UTF_8)
        val compact = text.replace(Regex("\\s+"), "")
        if (compact.length < 8 || compact.length % 4 != 0) return null
        if (!compact.matches(Regex("[A-Za-z0-9+/=]+"))) return null
        return base64Decode(compact)
    }

    private fun percent(value: String): String = URLEncoder.encode(value, "UTF-8")
        .replace("+", "%20")
        .replace("*", "%2A")
        .replace("%7E", "~")

    companion object {
        const val COVER_REFERER = "https://api.em1oifd0.com/"
        private val trackedCoverHosts: MutableSet<String> = java.util.Collections.newSetFromMap(java.util.concurrent.ConcurrentHashMap<String, Boolean>())

        internal fun recordCoverUrl(url: String) {
            val host = runCatching { java.net.URI(url).host }.getOrNull()?.lowercase(Locale.ROOT).orEmpty()
            if (host.isNotBlank()) trackedCoverHosts.add(host)
        }

        internal fun isCoverHost(host: String): Boolean {
            val normalized = host.lowercase(Locale.ROOT)
            if (normalized.isBlank()) return false
            if (trackedCoverHosts.contains(normalized)) return true
            return BUILTIN_COVER_MIRRORS.any { mirror ->
                val mirrorHost = runCatching { java.net.URI(mirror).host }.getOrNull()?.lowercase(Locale.ROOT).orEmpty()
                mirrorHost == normalized
            }
        }

        const val SIGN_KEY = "m4n2hjPeYWkD6tFpqKF^3HO^h24P@idT"
        val AES_KEY = "l*bv%Ziq000Biaog".toByteArray(Charsets.UTF_8)
        val AES_IV = "8597506002939249".toByteArray(Charsets.UTF_8)
        const val LEGACY_UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
        const val ZONE_FRESH_MS = 300_000L
        const val KEY_HLS = "mom.one.hlsPlayback"
        const val KEY_STARTUP_DURATION = "mom.one.showStartupDuration"
        const val KEY_FAST_START = "mom.one.fastStart"
        val BUILTIN_COVER_MIRRORS = listOf("http://imgpw807.s7n7ue8.com", "http://imgpw807.2u7qzt7.com")
    }
}
