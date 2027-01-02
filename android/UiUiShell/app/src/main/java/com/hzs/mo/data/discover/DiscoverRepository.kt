package com.hzs.mo.data.discover

import android.content.Context
import com.hzs.mo.data.cloud.MOMCloudClient
import com.hzs.mo.domain.discover.DiscoverCategory
import com.hzs.mo.domain.discover.DiscoverDetail
import com.hzs.mo.domain.discover.DiscoverException
import com.hzs.mo.domain.discover.DiscoverFeed
import com.hzs.mo.domain.discover.DiscoverModule
import com.hzs.mo.domain.discover.DiscoverTopic
import com.hzs.mo.domain.discover.JavHomeData
import com.hzs.mo.domain.discover.JavHomeVideo
import com.hzs.mo.domain.discover.OneAccount
import com.hzs.mo.domain.discover.OneCollectionBundle
import com.hzs.mo.domain.discover.OneCommentItem
import com.hzs.mo.domain.discover.OneDetail
import com.hzs.mo.domain.discover.OnePlaybackPlan
import com.hzs.mo.domain.discover.OnePlaybackSettings
import com.hzs.mo.domain.discover.OneSeriesInfo
import com.hzs.mo.domain.discover.OneTagSummary
import dagger.hilt.android.qualifiers.ApplicationContext
import java.util.concurrent.ConcurrentHashMap
import javax.inject.Inject
import javax.inject.Singleton

/** 发现 5 个子模块的统一仓库入口；每个模块独立解析器、独立错误消息，不混用数据。 */
@Singleton
class DiscoverRepository @Inject constructor(
    @param:ApplicationContext private val context: Context,
) {
    private val cloud: MOMCloudClient by lazy { MOMCloudClient(context) }
    private val ltx: LtxSource by lazy { LtxSource(context, cloud = cloud) }
    private val ltxSelect: LtxSelectSource by lazy { LtxSelectSource() }
    private val one: OneSource by lazy { OneSource(context) }
    private val huangguo: HuangguoSource by lazy { HuangguoSource(context) }
    private val jav: JavRankingSource by lazy { JavRankingSource(cloud) }
    private val buygua: BuyGuaSource by lazy { BuyGuaSource(cloud) }
    private val categoryCache = ConcurrentHashMap<String, List<DiscoverCategory>>()

    fun categories(module: DiscoverModule): List<DiscoverCategory> {
        categoryCache[module.id]?.let { return it }
        val fresh = when (module) {
            DiscoverModule.One -> one.categories()
            DiscoverModule.Huangguo -> huangguo.categories()
            DiscoverModule.Jav -> jav.categories()
            DiscoverModule.LtxSelect -> ltxSelect.categories()
            DiscoverModule.Ltx -> ltx.categories()
            DiscoverModule.BuyGua -> buygua.categories()
        }
        categoryCache[module.id] = fresh
        return fresh
    }

    fun feed(
        module: DiscoverModule,
        categoryId: String,
        page: Int,
        query: String,
        oneDate: String? = null,
        oneTag: String? = null,
    ): DiscoverFeed {
        return when (module) {
            DiscoverModule.One -> one.feed(categoryId, page, query, oneDate, oneTag)
            DiscoverModule.Huangguo -> huangguo.feed(categoryId, page, query)
            DiscoverModule.Jav -> jav.feed(categoryId, page, query)
            DiscoverModule.LtxSelect -> ltxSelect.feed(categoryId, query)
            DiscoverModule.Ltx -> ltx.feed(categoryId, page, query)
            DiscoverModule.BuyGua -> buygua.feed(categoryId, page, query)
        }
    }

    fun oneZone(module: DiscoverModule, keyword: String, force: Boolean = false): DiscoverFeed {
        if (module != DiscoverModule.One) throw DiscoverException("当前模块无专区")
        return one.zone(keyword, force)
    }

    /** ONE 整月归档后台补齐后回调（在工作线程触发，UI 侧自行切主线程）。 */
    fun setOneArchiveUpdatedListener(listener: (() -> Unit)?) {
        one.onArchiveUpdated = listener
    }

    fun oneTagSummary(module: DiscoverModule, month: String, day: String): OneTagSummary {
        if (module != DiscoverModule.One) return OneTagSummary()
        return one.tagSummary(month, day)
    }

    fun oneAccount(): OneAccount = one.account()

    fun oneSwitchGuest(): OneAccount = one.switchGuest()

    fun oneLogout(): OneAccount = one.logout()

    fun oneLogin(mobile: String, password: String): Pair<Boolean, String> = one.login(mobile, password)

    fun onePlaybackSettings(): OnePlaybackSettings = one.playbackSettings()

    fun setOnePlaybackSetting(key: String, enabled: Boolean): OnePlaybackSettings =
        one.setPlaybackSetting(key, enabled)

    // 第十八轮：ONE 详情页/播放器数据中转
    fun oneArticleDetail(id: String, modelId: Int): OneDetail = one.articleDetail(id, modelId)

    fun oneComments(articleId: Int, page: Int, size: Int = 20): List<OneCommentItem> =
        one.comments(articleId, page, size)

    fun oneSeriesInfo(seriesId: Int): OneSeriesInfo? = one.seriesInfo(seriesId)

    fun oneCollection(seed: OneDetail): OneCollectionBundle = one.collectionBundle(seed)

    fun oneLineHosts(): List<String> = one.lineHosts()

    fun onePlaybackPlan(detail: OneDetail, lineIndex: Int?, allowHls: Boolean): OnePlaybackPlan =
        one.playbackPlan(detail, lineIndex, allowHls)

    fun oneOrderPlaybackPlan(plan: OnePlaybackPlan, limit: Int = 4, timeoutMs: Int = 1400): OnePlaybackPlan =
        one.orderPlaybackPlan(plan, limit, timeoutMs)

    fun oneTestLineLatencies(detail: OneDetail, allowHls: Boolean, timeoutMs: Int = 2500): Map<Int, Int> =
        one.testLineLatencies(detail, allowHls, timeoutMs)

    fun detail(
        module: DiscoverModule,
        itemId: String,
        url: String,
        ltxCookie: String? = null,
        codeHint: String? = null,
    ): DiscoverDetail {
        return when (module) {
            DiscoverModule.One -> one.detail(itemId)
            DiscoverModule.Huangguo -> huangguo.detail(itemId)
            DiscoverModule.Jav -> jav.detail(url, itemId, "JAV 视频", codeHint)
            DiscoverModule.LtxSelect -> ltxSelect.detail(itemId, url, codeHint)
            DiscoverModule.Ltx -> ltx.detail(itemId, ltxCookie)
            DiscoverModule.BuyGua -> buygua.detail(itemId, url)
        }
    }

    fun syncLtx(gateCookie: String?, force: Boolean, onProgress: (String) -> Unit): LtxSource.LtxSyncResult {
        return ltx.sync(gateCookie, force, onProgress)
    }

    fun huangguoPlayback(videoId: String, episode: Int): String = huangguo.playback(videoId, episode)

    fun javPlayback(code: String): JavPlaybackSource.Playback = JavPlaybackSource.resolveWithCloud(code, cloud)

    fun javPlayback(code: String, sourceId: String): JavPlaybackSource.Playback =
        JavPlaybackSource.resolveSourceWithCloud(code, sourceId, cloud)

    fun ltxSelectPlayback(workId: String, code: String): JavcosmosSource.Playback =
        ltxSelect.playback(workId, code)

    fun huangguoTopics(): List<DiscoverTopic> = huangguo.topics()

    fun huangguoTopicItems(slug: String): List<com.hzs.mo.domain.discover.DiscoverItem> = huangguo.topicItems(slug)

    fun javHome(shuffleSeed: Long, force: Boolean = false): JavHomeData = jav.home(shuffleSeed, force)

    fun javPage(url: String, page: Int = 1): DiscoverFeed = jav.page(url, page)

    fun buyguaVideo(pageUrl: String, videoId: String): String = buygua.resolvePlayback(pageUrl, videoId)

    fun huangguoLines(): List<String> = huangguo.lines()

    fun huangguoActiveLine(): String = huangguo.activeLine()

    fun selectHuangguoLine(host: String): Boolean = huangguo.selectLine(host)

    fun huangguoLineSummary(): String = huangguo.publishKeywordSummaryText()

    fun huangguoLineProbes(): Map<String, Int> = huangguo.lastProbeStatus()

    fun refreshHuangguoLineCandidates(): List<String> = huangguo.refreshLineCandidates()

    fun checkHuangguoPublishLines(): List<String> = huangguo.checkPublishKeywordLines()

    fun probeHuangguoLineCandidates(): Map<String, Int> = huangguo.probeLines(huangguo.lines())

    fun autoSelectHuangguoLine(): Pair<String, Boolean> = huangguo.autoSelectLine()

    fun resetHuangguoAutomaticLine() = huangguo.resetAutomaticLine()

    fun setHuangguoCustomLine(raw: String): Boolean = huangguo.setCustomLine(raw)

    fun probeHuangguoExistingLines(): List<String> = huangguo.probeExistingLines()

    fun removeHuangguoLines(lines: List<String>) = huangguo.removeLines(lines)

    fun ltxExportSnapshot(): List<com.hzs.mo.domain.model.FlashLtxSearchItem> = ltx.exportSnapshot()

    fun enrichLtxForExport(
        gateCookie: String,
        onProgress: (Int, Int) -> Unit,
    ): LtxSource.LtxEnrichResult = ltx.enrichMissingLinks(gateCookie, onProgress)

    fun ensureAvailable(module: DiscoverModule) {
        if (module == DiscoverModule.Ltx && ltx.categories().isEmpty()) {
            throw DiscoverException("LTX 目录不可用")
        }
    }
}
