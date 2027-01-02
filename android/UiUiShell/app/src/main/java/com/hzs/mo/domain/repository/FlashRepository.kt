package com.hzs.mo.domain.repository

import com.hzs.mo.domain.model.FlashAVScanResult
import com.hzs.mo.domain.model.FlashFeedSnapshot
import com.hzs.mo.domain.model.FlashFilterCacheEntry
import com.hzs.mo.domain.model.FlashItem

/**
 * 快闪数据仓库（Domain 层接口）：网络抓取、本地快照/过滤缓存、收藏、自动刷新设置、
 * 缩略图/视频下载、按播放时间截帧、远程图片与 avscan 识图请求。实现见 `data/FlashRepositoryImpl.kt`。
 *
 * 约定：所有 suspend 方法都在 IO 线程执行；失败以异常或 null 上抛，由 [com.hzs.mo.domain.flash.FlashFeedEngine]
 * / FlashViewModel 决定错误文案，不吞异常也不伪造数据。
 */
interface FlashRepository {

    /** 拉取并解析榜单页（收藏排序）第 [page] 页。失败抛异常。 */
    suspend fun fetchPage(page: Int): List<FlashItem>

    /** 查询 /api/media/{code} 并判定是否应过滤；网络/解析失败返回 null（不误删条目）。 */
    suspend fun fetchMetadataBlocked(code: String): Boolean?

    suspend fun loadSnapshot(): FlashFeedSnapshot?

    suspend fun saveSnapshot(snapshot: FlashFeedSnapshot)

    suspend fun loadFilterCache(): Map<String, FlashFilterCacheEntry>

    suspend fun saveFilterCache(cache: Map<String, FlashFilterCacheEntry>)

    /** 拉取缩略图 JPEG；失败返回 null。 */
    suspend fun fetchThumbnail(url: String): ByteArray?

    /** 拉取识图匹配帧 / 搜索封面等远程图片；失败返回 null。 */
    suspend fun fetchRemoteImage(url: String, referer: String): ByteArray?

    /** 经 GoSpeed 下载引擎把视频下载到 `mom/Downloads`，返回保存路径；失败抛异常。 */
    suspend fun downloadVideo(videoUrl: String, fileName: String): String

    /**
     * 按播放时间截取视频帧并编码为 JPEG（等价 Swift FlashActions.captureRecognitionFrame）：
     * seconds 为 null 时按 1.0 秒截取；失败返回 null，由上层回退到最近渲染帧或报错。
     */
    suspend fun captureFrame(videoUrl: String, seconds: Double?): ByteArray?

    /** 上传一帧 JPEG 到 avscan 识图，返回番号 + 匹配帧 + 相似度；失败抛异常（文案与 Swift 一致）。 */
    suspend fun scanImage(jpeg: ByteArray): List<FlashAVScanResult>

    fun favorites(): Set<Int>

    /** 切换收藏状态并持久化，返回新的收藏集合。 */
    fun toggleFavorite(id: Int): Set<Int>

    /** 快闪自动刷新间隔（小时，0 表示关闭），对应 MOM 设置项 PeachFlashAutoRefreshHoursKey。 */
    fun autoRefreshHours(): Int

    fun lastAutoRefreshAtMs(): Long

    fun setLastAutoRefreshAtMs(value: Long)
}