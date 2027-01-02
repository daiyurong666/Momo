package com.hzs.mo.domain.repository

import com.hzs.mo.domain.model.FlashAVScanResult
import com.hzs.mo.domain.model.FlashCloudRandomPage
import com.hzs.mo.domain.model.FlashFeedSnapshot
import com.hzs.mo.domain.model.FlashFilterCacheEntry
import com.hzs.mo.domain.model.FlashItem

/**
 * 快闪数据仓库。所有 suspend 方法都可能执行同步网络/文件操作，调用方必须切换到 IO 调度器。
 * Cloud 随机与本机榜单是两条明确路径，避免在本机分页接口里隐式改变刷新语义。
 */
interface FlashRepository {
    suspend fun fetchPage(page: Int): List<FlashItem>

    /** Cloud 是否可用（包含源站熔断状态）。 */
    fun cloudRandomEnabled(): Boolean = false

    /** 对应 iOS FlashCloudRandomService.fetch(limit:)，默认批次由 FeedEngine 固定为 24。 */
    suspend fun fetchCloudRandom(limit: Int): FlashCloudRandomPage =
        throw UnsupportedOperationException("Cloud flash random is unavailable")

    suspend fun fetchMetadataBlocked(code: String): Boolean?

    /** 旧快照接口仅为数据迁移兼容保留；当前 FeedEngine 不回放旧 Feed。 */
    suspend fun loadSnapshot(): FlashFeedSnapshot?

    suspend fun saveSnapshot(snapshot: FlashFeedSnapshot)

    suspend fun loadFilterCache(): Map<String, FlashFilterCacheEntry>

    suspend fun saveFilterCache(cache: Map<String, FlashFilterCacheEntry>)

    /** PeachFlashSeenIDs，顺序即最近展示顺序。 */
    suspend fun loadSeenIds(): List<Int> = emptyList()

    suspend fun saveSeenIds(ids: List<Int>) = Unit

    suspend fun fetchThumbnail(url: String): ByteArray?

    suspend fun fetchRemoteImage(url: String, referer: String): ByteArray?

    suspend fun downloadVideo(videoUrl: String, fileName: String): String

    suspend fun captureFrame(videoUrl: String, seconds: Double?): ByteArray?

    suspend fun scanImage(jpeg: ByteArray): List<FlashAVScanResult>

    fun favorites(): Set<Int>

    fun toggleFavorite(id: Int): Set<Int>

    fun autoRefreshHours(): Int

    fun lastAutoRefreshAtMs(): Long

    fun setLastAutoRefreshAtMs(value: Long)
}
