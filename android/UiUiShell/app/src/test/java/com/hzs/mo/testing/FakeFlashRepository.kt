package com.hzs.mo.testing

import com.hzs.mo.domain.model.FlashAVScanResult
import com.hzs.mo.domain.model.FlashCloudRandomPage
import com.hzs.mo.domain.model.FlashFeedSnapshot
import com.hzs.mo.domain.model.FlashFilterCacheEntry
import com.hzs.mo.domain.model.FlashItem
import com.hzs.mo.domain.repository.FlashRepository

/** 快闪仓库的内存假实现：页面、Cloud、已看 ID、元数据、异常与识图均可编排。 */
class FakeFlashRepository : FlashRepository {
    val pages = mutableMapOf<Int, List<FlashItem>>()
    val pageErrors = mutableMapOf<Int, Exception>()
    val pageRequests = mutableListOf<Int>()

    var cloudEnabled = false
    val cloudPages = ArrayDeque<FlashCloudRandomPage>()
    val cloudErrors = ArrayDeque<Exception>()
    val cloudRequests = mutableListOf<Int>()

    val metadataBlocked = mutableMapOf<String, Boolean>()
    val metadataErrors = mutableSetOf<String>()
    val metadataRequests = mutableListOf<String>()

    var snapshot: FlashFeedSnapshot? = null
    val savedSnapshots = mutableListOf<FlashFeedSnapshot>()
    var filterCache: Map<String, FlashFilterCacheEntry> = emptyMap()
    val savedFilterCaches = mutableListOf<Map<String, FlashFilterCacheEntry>>()
    var seenIds: List<Int> = emptyList()
    val savedSeenIds = mutableListOf<List<Int>>()

    var favoriteIds: Set<Int> = emptySet()
    var autoRefresh = 0
    var lastAutoRefresh = 0L

    var thumbnailBytes: ByteArray? = null
    var thumbnailRequests = mutableListOf<String>()
    var remoteImages: MutableMap<String, ByteArray?> = mutableMapOf()
    val remoteImageRequests = mutableListOf<Pair<String, String>>()
    var downloadError: Exception? = null
    val downloads = mutableListOf<Pair<String, String>>()
    var capturedFrame: ByteArray? = null
    var captureFrameError: Exception? = null
    val captureFrameRequests = mutableListOf<Pair<String, Double?>>()
    var scanResults: List<FlashAVScanResult> = emptyList()
    var scanError: Exception? = null
    val scanRequests = mutableListOf<ByteArray>()

    override suspend fun fetchPage(page: Int): List<FlashItem> {
        pageRequests.add(page)
        pageErrors[page]?.let { throw it }
        return pages[page].orEmpty()
    }

    override fun cloudRandomEnabled(): Boolean = cloudEnabled

    override suspend fun fetchCloudRandom(limit: Int): FlashCloudRandomPage {
        cloudRequests.add(limit)
        if (cloudErrors.isNotEmpty()) throw cloudErrors.removeFirst()
        return if (cloudPages.isNotEmpty()) cloudPages.removeFirst()
        else FlashCloudRandomPage(emptyList(), exhausted = true)
    }

    override suspend fun fetchMetadataBlocked(code: String): Boolean? {
        metadataRequests.add(code)
        if (code in metadataErrors) return null
        return metadataBlocked[code] ?: false
    }

    override suspend fun loadSnapshot(): FlashFeedSnapshot? = snapshot

    override suspend fun saveSnapshot(snapshot: FlashFeedSnapshot) {
        savedSnapshots.add(snapshot)
        this.snapshot = snapshot
    }

    override suspend fun loadFilterCache(): Map<String, FlashFilterCacheEntry> = filterCache

    override suspend fun saveFilterCache(cache: Map<String, FlashFilterCacheEntry>) {
        savedFilterCaches.add(cache)
        filterCache = cache
    }

    override suspend fun loadSeenIds(): List<Int> = seenIds

    override suspend fun saveSeenIds(ids: List<Int>) {
        seenIds = ids
        savedSeenIds.add(ids)
    }

    override suspend fun fetchThumbnail(url: String): ByteArray? {
        thumbnailRequests.add(url)
        return thumbnailBytes
    }

    override suspend fun fetchRemoteImage(url: String, referer: String): ByteArray? {
        remoteImageRequests.add(url to referer)
        return remoteImages[url]
    }

    override suspend fun downloadVideo(videoUrl: String, fileName: String): String {
        downloadError?.let { throw it }
        downloads.add(videoUrl to fileName)
        return "/storage/emulated/0/mom/Downloads/$fileName"
    }

    override suspend fun captureFrame(videoUrl: String, seconds: Double?): ByteArray? {
        captureFrameRequests.add(videoUrl to seconds)
        captureFrameError?.let { throw it }
        return capturedFrame
    }

    override suspend fun scanImage(jpeg: ByteArray): List<FlashAVScanResult> {
        scanRequests.add(jpeg)
        scanError?.let { throw it }
        return scanResults
    }

    override fun favorites(): Set<Int> = favoriteIds

    override fun toggleFavorite(id: Int): Set<Int> {
        favoriteIds = if (id in favoriteIds) favoriteIds - id else favoriteIds + id
        return favoriteIds
    }

    override fun autoRefreshHours(): Int = autoRefresh

    override fun lastAutoRefreshAtMs(): Long = lastAutoRefresh

    override fun setLastAutoRefreshAtMs(value: Long) {
        lastAutoRefresh = value
    }
}
