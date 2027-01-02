package com.hzs.mo.domain.flash

import com.hzs.mo.domain.model.FlashFeedSnapshot
import com.hzs.mo.domain.model.FlashFilterCacheEntry
import com.hzs.mo.domain.model.FlashItem
import com.hzs.mo.domain.repository.FlashRepository
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlin.random.Random

/**
 * 快闪信息流引擎（等价移植 MOM 0.11.9 `FlashFeedStore`）：
 *
 *  - 入口页固定为收藏排序第 6 页（[BASE_PAGE]），滑到底自动续页；
 *  - 单次续页最多连续翻 3 页，跳过「整页被过滤 / 全是重复」的页；
 *  - 过滤：时长 > 20 秒 + 非动漫；候选先过列表字段，再并发（每批 20 条）补齐 /api/media 元数据；
 *  - 元数据判定缓存 24 小时、最多 2000 条（超限保留最新 3/4）；
 *  - 快照 Schema v2 保存前 200 条，12 小时内启动直接恢复；
 *  - 自动刷新 / 手动刷新从入口页重拉；reshuffle 打乱现有条目。
 *
 * 纯 Kotlin（无 Android / 协程调度器依赖），由 FlashViewModel 注入 [FlashRepository] 驱动。
 */
class FlashFeedEngine(
    private val repository: FlashRepository,
    private val nowMs: () -> Long = System::currentTimeMillis,
    private val random: Random = Random.Default,
) {
    var items: List<FlashItem> = emptyList()
        private set

    var isLoading: Boolean = false
        private set

    var errorText: String? = null
        private set

    var hasMore: Boolean = true
        private set

    var nextPage: Int = BASE_PAGE
        private set

    private var running = false
    private var filterCache: MutableMap<String, FlashFilterCacheEntry> = mutableMapOf()
    private var hydrated = false

    /** 启动时调用一次：恢复过滤缓存与 12 小时内的快照（快照只取通过列表过滤的条目）。 */
    suspend fun hydrate() {
        if (hydrated) return
        hydrated = true
        val cutoff = nowMs() - FILTER_CACHE_TTL_MS
        filterCache = repository.loadFilterCache()
            .filterValues { it.checkedAtMs >= cutoff }
            .toMutableMap()
        val snapshot = repository.loadSnapshot() ?: return
        if (snapshot.schemaVersion != SNAPSHOT_SCHEMA_VERSION) return
        if (nowMs() - snapshot.savedAtMs > SNAPSHOT_MAX_AGE_MS) return
        val allowed = snapshot.items.filter { FlashContentFilter.allowsBeforeMetadata(it) }
        if (allowed.isEmpty()) return
        items = allowed
        nextPage = snapshot.nextPage
        hasMore = true
        errorText = null
    }

    suspend fun loadFirstPageIfNeeded() {
        if (items.isNotEmpty() || running) return
        nextPage = BASE_PAGE
        hasMore = true
        loadNext()
    }

    suspend fun loadNext() {
        if (running || !hasMore) return
        running = true
        isLoading = true
        errorText = null
        try {
            var attempts = 0
            var parsedAnyRawItem = false
            while (attempts < MAX_PAGES_PER_LOAD && hasMore) {
                attempts += 1
                val page = nextPage
                val parsed = try {
                    repository.fetchPage(page)
                } catch (error: Exception) {
                    errorText = "网络请求失败：${error.message ?: error.javaClass.simpleName}"
                    return
                }
                if (parsed.isEmpty()) {
                    hasMore = false
                    if (items.isEmpty()) {
                        errorText = "这一页没有解析到视频"
                    }
                    return
                }
                parsedAnyRawItem = true
                val filtered = filterItems(parsed)
                val known = items.mapTo(HashSet()) { it.id }
                val fresh = filtered.filter { it.id !in known }
                items = items + fresh
                nextPage = page + 1
                hasMore = true
                if (fresh.isNotEmpty()) {
                    saveSnapshot()
                    return
                }
                // 本页全部被过滤或均为重复条目：继续尝试下一页，避免停在空白页。
            }
            if (items.isEmpty() && parsedAnyRawItem) {
                errorText = "暂无可播放的视频"
            }
        } finally {
            running = false
            isLoading = false
        }
    }

    /** 首页列表 → 时长/关键词过滤 → 并发元数据补判动漫标签 → 返回保留下来的条目。 */
    suspend fun filterItems(candidates: List<FlashItem>): List<FlashItem> {
        val prelim = candidates.filter { FlashContentFilter.allowsBeforeMetadata(it) }
        if (prelim.isEmpty()) return emptyList()

        val allowedIds = HashSet<Int>()
        val pending = ArrayList<Pair<Int, String>>()
        for (item in prelim) {
            val code = item.urlCode
            if (code.isNullOrEmpty()) {
                allowedIds.add(item.id)
                continue
            }
            val cached = validCachedEntry(code)
            if (cached != null) {
                if (!cached.blocked) {
                    allowedIds.add(item.id)
                }
                continue
            }
            pending.add(item.id to code)
        }

        if (pending.isNotEmpty()) {
            for (batch in pending.chunked(METADATA_BATCH_SIZE)) {
                val results = coroutineScope {
                    batch.map { (id, code) ->
                        async {
                            val blocked = try {
                                repository.fetchMetadataBlocked(code)
                            } catch (_: Exception) {
                                null
                            }
                            Triple(id, code, blocked)
                        }
                    }.awaitAll()
                }
                for ((id, code, blocked) in results) {
                    if (blocked != null) {
                        filterCache[code] = FlashFilterCacheEntry(blocked = blocked, checkedAtMs = nowMs())
                        if (!blocked) {
                            allowedIds.add(id)
                        }
                    } else {
                        // 元数据请求失败时不误删已通过时长/关键词过滤的条目；下次刷新会重新判定。
                        allowedIds.add(id)
                    }
                }
            }
            saveFilterCache()
        }
        return prelim.filter { it.id in allowedIds }
    }

    /** 自动刷新：清空现有视频流，从入口页重新拉取最新内容。 */
    suspend fun refreshFromScratch() {
        if (running) return
        items = emptyList()
        nextPage = BASE_PAGE
        hasMore = true
        errorText = null
        loadNext()
    }

    /** 刷新（手动）：清空现有条目，从入口页重拉。 */
    suspend fun refresh() {
        refreshFromScratch()
    }

    /** 打乱现有条目（洗牌）。 */
    fun reshuffle() {
        if (items.size <= 1) return
        val shuffled = items.toMutableList()
        shuffled.shuffle(random)
        items = shuffled
    }

    suspend fun retry() {
        errorText = null
        loadNext()
    }

    private fun validCachedEntry(code: String): FlashFilterCacheEntry? {
        val entry = filterCache[code] ?: return null
        if (nowMs() - entry.checkedAtMs <= FILTER_CACHE_TTL_MS) {
            return entry
        }
        filterCache.remove(code)
        return null
    }

    private suspend fun saveFilterCache() {
        if (filterCache.size > FILTER_CACHE_MAX_ENTRIES) {
            val kept = filterCache.entries
                .sortedByDescending { it.value.checkedAtMs }
                .take(FILTER_CACHE_MAX_ENTRIES * 3 / 4)
                .associate { it.key to it.value }
            filterCache = kept.toMutableMap()
        }
        repository.saveFilterCache(filterCache.toMap())
    }

    private suspend fun saveSnapshot() {
        repository.saveSnapshot(
            FlashFeedSnapshot(
                schemaVersion = SNAPSHOT_SCHEMA_VERSION,
                items = items.take(200),
                nextPage = nextPage,
                savedAtMs = nowMs(),
            )
        )
    }

    companion object {
        const val BASE_PAGE = 6
        const val SNAPSHOT_SCHEMA_VERSION = 2
        const val SNAPSHOT_MAX_AGE_MS = 12 * 60 * 60 * 1000L
        const val METADATA_BATCH_SIZE = 20
        const val MAX_PAGES_PER_LOAD = 3
        const val FILTER_CACHE_TTL_MS = 24 * 60 * 60 * 1000L
        const val FILTER_CACHE_MAX_ENTRIES = 2000
    }
}