package com.hzs.mo.domain.flash

import com.hzs.mo.domain.model.FlashFilterCacheEntry
import com.hzs.mo.domain.model.FlashItem
import com.hzs.mo.domain.repository.FlashRepository
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.withContext
import kotlin.random.Random

/**
 * 快闪随机 Feed 状态机，对齐 ios_ref_013/MOMFlash/FlashFeedStore.swift。
 *
 * 本机源使用 1...10 随机页队列；已展示 ID 跨启动持久化并限制为最近 3500 个。
 * Cloud 开启时优先每批 24 条，耗尽或失败后回退本机。所有仓库 I/O 离开调用方主线程；
 * 动漫元数据补判最多 4 条并发，保持原始顺序，网络失败不误删候选。
 */
class FlashFeedEngine(
    private val repository: FlashRepository,
    private val nowMs: () -> Long = System::currentTimeMillis,
    private val random: Random = Random.Default,
    private val ioDispatcher: CoroutineDispatcher = Dispatchers.IO,
) {
    var items: List<FlashItem> = emptyList()
        private set
    var isLoading: Boolean = false
        private set
    var hasMore: Boolean = true
        private set
    var errorText: String? = null
        private set

    /** 仅供旧调用方显示/迁移；实际页码由 [pageQueue] 驱动。 */
    val nextPage: Int
        get() = pageQueue.firstOrNull() ?: 0

    private var filterCache: MutableMap<String, FlashFilterCacheEntry> = mutableMapOf()
    private var seenIds = LinkedHashSet<Int>()
    private var pageQueue = ArrayDeque<Int>()
    private var didHydrate = false
    private var cloudFallback = false
    private var cloudExhausted = false
    private var lastFirstID: Int? = null
    private var lastError: String? = null

    /** 冷启动仅恢复过滤缓存和持久已看 ID；不回放旧 Feed 快照。 */
    suspend fun hydrate() {
        if (didHydrate) return
        filterCache = try {
            withContext(ioDispatcher) { repository.loadFilterCache() }.toMutableMap()
        } catch (error: CancellationException) {
            throw error
        } catch (_: Exception) {
            mutableMapOf()
        }
        val restored = try {
            withContext(ioDispatcher) { repository.loadSeenIds() }
        } catch (error: CancellationException) {
            throw error
        } catch (_: Exception) {
            emptyList()
        }
        seenIds.clear()
        restored.filter { it > 0 }.takeLast(SEEN_IDS_LIMIT).forEach(seenIds::add)
        didHydrate = true
    }

    suspend fun loadFirstPageIfNeeded() {
        hydrate()
        if (items.isEmpty()) refreshRandom() else reshuffle()
    }

    suspend fun loadNext() {
        hydrate()
        if (isLoading || !hasMore) return
        if (items.isEmpty()) {
            refreshRandom()
            return
        }
        isLoading = true
        errorText = null
        lastError = null
        try {
            if (cloudEnabled() && !cloudFallback && !cloudExhausted) {
                try {
                    val page = withContext(ioDispatcher) { repository.fetchCloudRandom(CLOUD_BATCH_SIZE) }
                    cloudExhausted = page.exhausted
                    if (page.items.isNotEmpty() && appendUnique(page.items)) return
                    val local = localFallbackRandom()
                    if (!appendUnique(local)) {
                        hasMore = false
                        return
                    }
                    return
                } catch (error: CancellationException) {
                    throw error
                } catch (error: Exception) {
                    cloudFallback = true
                    lastError = error.message ?: "云端随机池请求失败"
                    val local = localFallbackRandom()
                    if (!appendUnique(local)) {
                        hasMore = false
                        errorText = "云端快闪续页失败：${error.message ?: lastError}"
                        return
                    }
                    return
                }
            }

            val fresh = takeFreshFromRandomPages(filterSeen = true)
            if (fresh.isEmpty()) {
                hasMore = pageQueue.isNotEmpty()
                if (items.isEmpty()) errorText = lastError ?: "暂无可播放的视频"
                return
            }
            val current = items.mapTo(HashSet()) { it.id }
            val unique = fresh.filter { it.id !in current }
            if (unique.isEmpty()) {
                hasMore = pageQueue.isNotEmpty()
                return
            }
            items = items + unique.shuffled(random)
            rememberSeen(unique)
            persistSeenIds()
            hasMore = pageQueue.isNotEmpty()
        } finally {
            isLoading = false
        }
    }

    suspend fun refresh() = refreshRandom()

    suspend fun refreshFromScratch() = refreshRandom()

    suspend fun retry() {
        if (items.isEmpty()) refreshRandom() else loadNext()
    }

    private suspend fun refreshRandom() {
        if (isLoading) return
        isLoading = true
        errorText = null
        lastError = null
        cloudFallback = false
        cloudExhausted = false
        try {
            if (cloudEnabled()) {
                try {
                    val page = withContext(ioDispatcher) { repository.fetchCloudRandom(CLOUD_BATCH_SIZE) }
                    cloudExhausted = page.exhausted
                    val fresh = if (page.items.isEmpty()) localFallbackRandom() else page.items
                    if (fresh.isNotEmpty()) {
                        applyRandomBatch(fresh)
                        return
                    }
                    errorText = lastError?.let { "云端快闪加载失败：$it" } ?: "暂无可播放的视频"
                    return
                } catch (error: CancellationException) {
                    throw error
                } catch (error: Exception) {
                    cloudFallback = true
                    lastError = error.message ?: "云端随机池请求失败"
                    val fresh = localFallbackRandom()
                    if (fresh.isNotEmpty()) {
                        applyRandomBatch(fresh)
                        return
                    }
                    errorText = "云端快闪加载失败：${error.message ?: lastError}"
                    return
                }
            }

            resetPageQueue()
            var fresh = takeFreshFromRandomPages(filterSeen = true)
            if (fresh.isEmpty()) {
                clearSeenIds()
                val current = items.mapTo(HashSet()) { it.id }
                resetPageQueue()
                fresh = takeFreshFromRandomPages(filterSeen = false).filter { it.id !in current }
            }
            if (fresh.isEmpty()) {
                errorText = lastError?.let { "网络请求失败：$it" } ?: "暂无可播放的视频"
                return
            }
            items = fresh.shuffled(random)
            avoidRepeatedFirst()
            rememberSeen(items)
            persistSeenIds()
            hasMore = pageQueue.isNotEmpty()
        } finally {
            isLoading = false
        }
    }

    private suspend fun localFallbackRandom(): List<FlashItem> {
        resetPageQueue()
        return takeFreshFromRandomPages(filterSeen = true)
    }

    private suspend fun applyRandomBatch(fresh: List<FlashItem>) {
        val unseen = fresh.filter { it.id !in seenIds }
        items = (if (unseen.isEmpty()) fresh else unseen).shuffled(random)
        avoidRepeatedFirst()
        rememberSeen(items)
        persistSeenIds()
        hasMore = true
    }

    private suspend fun appendUnique(fresh: List<FlashItem>): Boolean {
        val known = items.mapTo(HashSet()) { it.id }
        val unique = fresh.filter { it.id !in known && it.id !in seenIds }
        if (unique.isEmpty()) return false
        items = items + unique.shuffled(random)
        rememberSeen(unique)
        persistSeenIds()
        hasMore = true
        return true
    }

    private fun avoidRepeatedFirst() {
        if (items.size > 1 && items.first().id == lastFirstID) {
            val swapIndex = 1 + random.nextInt(items.size - 1)
            val mutable = items.toMutableList()
            val first = mutable[0]
            mutable[0] = mutable[swapIndex]
            mutable[swapIndex] = first
            items = mutable
        }
        lastFirstID = items.firstOrNull()?.id
    }

    private suspend fun clearSeenIds() {
        seenIds.clear()
        withContext(ioDispatcher) { repository.saveSeenIds(emptyList()) }
    }

    fun reshuffle() {
        if (items.size < 2) {
            lastFirstID = items.firstOrNull()?.id
            return
        }
        items = items.shuffled(random)
        avoidRepeatedFirst()
    }

    private fun resetPageQueue() {
        pageQueue.clear()
        pageQueue.addAll((1..10).shuffled(random))
    }

    private suspend fun takeFreshFromRandomPages(filterSeen: Boolean): List<FlashItem> {
        var attempts = 0
        while (pageQueue.isNotEmpty() && attempts < 3) {
            val page = pageQueue.removeFirst()
            attempts += 1
            val raw = try {
                withContext(ioDispatcher) { repository.fetchPage(page) }
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                lastError = error.message ?: "网络请求失败"
                continue
            }
            if (raw.isEmpty()) {
                lastError = "这一页没有解析到视频"
                continue
            }
            val filtered = filterItems(raw)
            val fresh = filtered.filter { item ->
                !filterSeen || item.id !in seenIds
            }
            if (fresh.isNotEmpty()) return fresh
        }
        return emptyList()
    }

    private fun rememberSeen(newItems: List<FlashItem>) {
        newItems.forEach { item -> seenIds.add(item.id) }
        if (seenIds.size > SEEN_IDS_LIMIT) {
            val keep = seenIds.toList().takeLast(SEEN_IDS_LIMIT)
            seenIds.clear()
            seenIds.addAll(keep)
        }
    }

    private suspend fun persistSeenIds() {
        val ids = seenIds.toList()
        withContext(ioDispatcher) { repository.saveSeenIds(ids) }
    }

    private suspend fun cloudEnabled(): Boolean = try {
        withContext(ioDispatcher) { repository.cloudRandomEnabled() }
    } catch (error: CancellationException) {
        throw error
    } catch (_: Exception) {
        false
    }

    private suspend fun filterItems(raw: List<FlashItem>): List<FlashItem> {
        val allowed = BooleanArray(raw.size)
        val now = nowMs()
        val pendingByCode = LinkedHashMap<String, Unit>()
        for ((index, item) in raw.withIndex()) {
            if (!FlashContentFilter.allowsBeforeMetadata(item)) continue
            val code = item.urlCode?.trim().orEmpty()
            if (code.isEmpty()) {
                allowed[index] = true
                continue
            }
            val cached = filterCache[code]
            if (cached != null && now - cached.checkedAtMs <= FILTER_CACHE_TTL_MS) {
                allowed[index] = !cached.blocked
            } else {
                pendingByCode[code] = Unit
            }
        }

        if (pendingByCode.isNotEmpty()) {
            val decisionMap = LinkedHashMap<String, Boolean?>()
            val codes = pendingByCode.keys.toList()
            var cursor = 0
            while (cursor < codes.size) {
                val end = minOf(cursor + METADATA_BATCH_SIZE, codes.size)
                val decisions = coroutineScope {
                    codes.subList(cursor, end).map { code ->
                        async(ioDispatcher) {
                            code to try {
                                repository.fetchMetadataBlocked(code)
                            } catch (error: CancellationException) {
                                throw error
                            } catch (_: Exception) {
                                null
                            }
                        }
                    }.awaitAll()
                }
                decisionMap.putAll(decisions)
                cursor = end
            }
            var changed = false
            for ((code, blocked) in decisionMap) {
                if (blocked == null) continue
                filterCache[code] = FlashFilterCacheEntry(blocked, now)
                changed = true
            }
            for ((index, item) in raw.withIndex()) {
                val code = item.urlCode?.trim().orEmpty()
                if (code !in pendingByCode) continue
                // null（网络/解析失败）保留候选，避免误删。
                allowed[index] = decisionMap[code] != true
            }
            if (changed) {
                val snapshot = HashMap(filterCache)
                withContext(ioDispatcher) { repository.saveFilterCache(snapshot) }
            }
        }
        return raw.filterIndexed { index, _ -> allowed[index] }
    }

    companion object {
        const val FILTER_CACHE_TTL_MS = 24L * 60L * 60L * 1000L
        const val SNAPSHOT_SCHEMA_VERSION = 2
        const val SNAPSHOT_MAX_AGE_MS = 12L * 60L * 60L * 1000L
        const val SEEN_IDS_LIMIT = 3_500
        const val METADATA_BATCH_SIZE = 20
        const val cloudBatchSize = 24
        const val CLOUD_BATCH_SIZE = cloudBatchSize
    }
}
