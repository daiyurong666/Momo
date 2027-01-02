package com.hzs.mo.ui.discover

import android.content.Context
import android.os.SystemClock
import android.webkit.CookieManager
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.hzs.mo.data.DiagnosticsLogger
import com.hzs.mo.data.PlaybackKernelPrefs
import com.hzs.mo.data.GateRuntimeBridge
import com.hzs.mo.data.GoSpeedDownloadEngine
import com.hzs.mo.data.MomStoragePaths
import com.hzs.mo.data.discover.BrandAssets
import com.hzs.mo.data.discover.BuyGuaSource
import com.hzs.mo.data.discover.CoverCache
import com.hzs.mo.data.discover.DiscoverDetailCache
import com.hzs.mo.data.discover.DiscoverFeedCache
import com.hzs.mo.data.discover.DiscoverRepository
import com.hzs.mo.data.discover.HuangguoSource
import com.hzs.mo.data.discover.JavFavoritesStore
import com.hzs.mo.data.discover.JavPlaybackSource
import com.hzs.mo.data.discover.JavPlaybackGateway
import com.hzs.mo.data.discover.JavQualityProbe
import com.hzs.mo.data.discover.LtxExportManager
import com.hzs.mo.data.MomStorage
import com.hzs.mo.data.cloud.Cloud115Client
import com.hzs.mo.data.cloud.Cloud115Source
import com.hzs.mo.data.cloud.Cloud115Store
import com.hzs.mo.data.cloud.CloudPikPakClient
import com.hzs.mo.data.cloud.CloudPikPakStore
import com.hzs.mo.data.cloud.PikPakDeviceAuth
import com.hzs.mo.data.cloud.PikPakPollResult
import com.hzs.mo.domain.discover.DiscoverCategory
import com.hzs.mo.domain.discover.DiscoverDetail
import com.hzs.mo.domain.gate.GateCookieCodec
import com.hzs.mo.domain.discover.DiscoverFeed
import com.hzs.mo.domain.discover.DiscoverTopic
import com.hzs.mo.domain.discover.JavHomeData
import com.hzs.mo.domain.discover.JavHomeSection
import com.hzs.mo.domain.discover.JavHomeVideo
import com.hzs.mo.domain.discover.DiscoverItem
import com.hzs.mo.domain.discover.DiscoverModule
import com.hzs.mo.domain.discover.HuangguoEpisodes
import com.hzs.mo.domain.discover.OneAccount
import com.hzs.mo.domain.discover.OneCollectionBundle
import com.hzs.mo.domain.discover.OneCommentItem
import com.hzs.mo.domain.discover.OneDetail
import com.hzs.mo.domain.discover.OneMediaPlayback
import com.hzs.mo.domain.discover.OneMediaResourceLoader
import com.hzs.mo.domain.discover.OnePlaybackPlan
import com.hzs.mo.domain.discover.OnePlaybackSettings
import com.hzs.mo.domain.discover.OneSeriesInfo
import com.hzs.mo.domain.discover.OneTagOption
import com.hzs.mo.domain.discover.OneTagSummary
import com.hzs.mo.domain.repository.SettingsRepository
import com.hzs.mo.domain.gate.GatePhase
import com.hzs.mo.domain.gate.GateUiState
import com.hzs.mo.domain.model.ShellTab
import com.hzs.mo.domain.model.MpvHwdec
import com.hzs.mo.domain.model.PlaybackKernel
import com.hzs.mo.ui.flash.FlashPlayerController
import com.hzs.mo.ui.player.KernelFramePlayerController
import com.hzs.mo.ui.player.VideoPlaybackController
import com.hzs.mo.ui.flash.FlashPlayerEntry
import com.hzs.mo.ui.player.PlayerSubtitleSearchService
import com.hzs.mo.ui.player.PlayerSubtitleStore
import com.hzs.mo.ui.player.SubtitleCue
import com.hzs.mo.ui.player.SubtitleParser
import com.hzs.mo.ui.player.SubtitleTrack
import com.hzs.mo.ui.player.VideoHealthInspector
import dagger.hilt.android.lifecycle.HiltViewModel
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import java.io.File
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.LinkedHashMap
import java.util.Locale
import javax.inject.Inject

/**
 * 发现页状态（MOM 0.12.1 DiscoverSection + 5 个子模块完整页面流）：
 *  - stage = list（5 个模块入口）/ module（分类、搜索、列表、分页）/ detail（详情与资源）；
 *  - 所有网络、封面下载、解析在 IO 线程，UI 只接收 StateFlow 并由 native UiUi 页渲染；
 *  - 封面预取完成后递增 coverRevision，native 页从磁盘缓存 `Image::fromFile` 渲染。
 */
@HiltViewModel
class DiscoverViewModel @Inject constructor(
    @param:ApplicationContext private val context: Context,
    private val repository: DiscoverRepository,
    private val coverCache: CoverCache,
    private val detailCache: DiscoverDetailCache,
    private val logger: DiagnosticsLogger,
    private val settingsRepository: SettingsRepository,
) : ViewModel() {

    data class JavSourceUiState(
        val id: String,
        val title: String,
        val detail: String,
        val loading: Boolean = false,
        val available: Boolean = false,
        val message: String = "检测中…",
        val qualities: List<String> = emptyList(),
        val probingQuality: Boolean = false,
        val selected: Boolean = false,
    )

    data class UiState(
        val stage: String = "list",
        val selectedModuleId: String = "",
        val notice: String = "",
        val gate: GateUiState = GateUiState(),
        val categories: List<DiscoverCategory> = emptyList(),
        val selectedCategoryId: String = "",
        val oneDate: String = "",
        val oneDateOptions: List<Pair<String, String>> = emptyList(),
        /** ONE 整月归档月份（yyyy-MM）；空表示全部日期（仅兼容旧入口）。 */
        val oneMonth: String = "",
        /** ONE 按日筛选日期（yyyy-MM-dd）；空表示整月。 */
        val oneDay: String = "",
        val oneMonthOptions: List<Pair<String, String>> = emptyList(),
        val oneMonthDays: List<Pair<String, String>> = emptyList(),
        /** ONE 专区：空=时间线；LTX / FC2。 */
        val oneZone: String = "",
        /** ONE 当前选中的固定六类标签（展示名）；空=全部分类。 */
        val oneTag: String = "",
        /** ONE 当前整月归档派生的固定六类计数（仅 count>0）。 */
        val oneTags: List<OneTagOption> = emptyList(),
        val oneContentCount: Int = 0,
        /** ONE 弹层：空 / account / login / speed。 */
        val oneAccountMode: String = "",
        val oneAccountTitle: String = "游客",
        val oneAccountSubtitle: String = "未连接",
        val oneAccountIsGuest: Boolean = true,
        val oneAccountBusy: Boolean = false,
        val oneAccountMessage: String = "",
        val oneLoginMobile: String = "",
        val oneLoginPassword: String = "",
        val oneHlsPlayback: Boolean = true,
        val oneShowStartupDuration: Boolean = false,
        val oneFastStart: Boolean = false,
        val huangguoLines: List<String> = emptyList(),
        val huangguoLineIndex: Int = 0,
        val huangguoLineSummary: String = "",
        val huangguoLineMessage: String = "",
        val huangguoLineBusy: Boolean = false,
        val huangguoLineProbes: Map<String, Int> = emptyMap(),
        val huangguoDeadLines: List<String> = emptyList(),
        val detailActionMessage: String = "",
        val huangguoTopics: List<DiscoverTopic> = emptyList(),
        val huangguoTopicsOpen: Boolean = false,
        val huangguoTopicsLoading: Boolean = false,
        val huangguoTopicsError: String = "",
        val huangguoTopicSlug: String = "",
        val huangguoTopicTitle: String = "",
        /** 黄果短剧详情齿轮菜单：选集顺序（仅内存，默认正序）与自动下一集（持久化键 PeachHuangguo.autoNext）。 */
        val huangguoAscending: Boolean = true,
        val huangguoAutoNext: Boolean = true,
        val javHome: JavHomeData? = null,
        val javHomeLoading: Boolean = false,
        val javHomeError: String = "",
        val javShuffleSeed: Long = 0L,
        val javSources: List<JavSourceUiState> = emptyList(),
        val javSourcePanelOpen: Boolean = false,
        val javSelectedSource: String = "javplaypro",
        val javAutoDetecting: Boolean = false,
        val javSubpageUrl: String = "",
        val javSubpageTitle: String = "",
        val ltx115LoggedIn: Boolean = false,
        val ltxPikPakLoggedIn: Boolean = false,
        val ltxCloudRunning: Boolean = false,
        val ltxCloudStage: String = "",
        val ltxCloudPercent: Int = 0,
        val ltxCloudElapsedMs: Long = 0L,
        val ltxCloudError: String = "",
        val ltxCloudKind: String = "",
        /** LTX 云播账号面板：空 / 115 / pikpak。 */
        val ltxAccountMode: String = "",
        val ltxAccountBusy: Boolean = false,
        val ltxAccountMessage: String = "",
        val ltx115Nickname: String = "",
        val ltxCookieDraft: String = "",
        val ltxCookieDraftMasked: String = "",
        val ltxPikPakUserCode: String = "",
        val ltxPikPakVerifyUrl: String = "",
        val ltxPikPakExpiresAt: Long = 0L,
        val query: String = "",
        val items: List<DiscoverItem> = emptyList(),
        val page: Int = 1,
        val hasMore: Boolean = false,
        val totalLabel: String = "",
        val loading: Boolean = false,
        val loadingMore: Boolean = false,
        val refreshing: Boolean = false,
        val error: String = "",
        val detail: DiscoverDetail? = null,
        val detailLoading: Boolean = false,
        val detailError: String = "",
        val detailLiked: Boolean = false,
        // 第十八轮：ONE 完整详情（全标签/线路测速/剧集/合集/评论）与 ONE 单次播放器。
        val oneDetail: OneDetail? = null,
        val oneDetailLoading: Boolean = false,
        val oneDetailError: String = "",
        val oneDetailMessage: String = "",
        val oneDetailLiked: Boolean = false,
        val oneDetailLineIndex: Int? = null,
        val oneLineLatencies: Map<Int, Int> = emptyMap(),
        val oneTestingLines: Boolean = false,
        val oneSeries: OneSeriesInfo? = null,
        val oneComments: List<OneCommentItem> = emptyList(),
        val oneCommentsExpanded: Boolean = false,
        val oneCommentsPage: Int = 0,
        val oneCommentsHasMore: Boolean = false,
        val oneCommentsLoading: Boolean = false,
        val oneCollection: OneCollectionBundle? = null,
        val oneDownloading: Boolean = false,
        val onePlayerOpen: Boolean = false,
        val onePlayerTitle: String = "",
        val onePlayerLoading: Boolean = false,
        val onePlayerPaused: Boolean = false,
        val onePlayerMuted: Boolean = false,
        val onePlayerError: String = "",
        val onePlayerPositionMs: Long = 0L,
        val onePlayerDurationMs: Long = 0L,
        val onePlayerLineIndex: Int? = null,
        val onePlayerResumeMs: Int = 0,
        val onePlayerSpeed: Float = 1f,
        val onePlayerHoldSpeedRate: Float = 2f,
        val coverRevision: Int = 0,
        val coverDir: String = "",
        val markDir: String = "",
        val syncSummary: String = "",
        val syncing: Boolean = false,
    )

    private val _uiState = MutableStateFlow(UiState())
    val uiState: StateFlow<UiState> = _uiState.asStateFlow()
    private var feedGeneration = 0
    private var detailGeneration = 0
    private var coverJobGeneration = 0
    private val coverNotifyLock = Any()
    private val feedCache = runCatching { DiscoverFeedCache(File(context.filesDir, "discover_feeds")) }.getOrNull()
    private val feedMemoryLock = Any()
    // 第四十七轮 P2-9：最近打开过的首屏快照保存在内存（LRU 6），返回发现页不再主线程读盘解析 JSON。
    private val feedMemoryCache = object : LinkedHashMap<String, DiscoverFeedCache.Entry>(8, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, DiscoverFeedCache.Entry>?): Boolean =
            size > 6
    }
    private var gateCookie: String = ""
    private var ltxExporting: Boolean = false
    private var syncRunning = false
    private var pendingForceSync = false
    private var lastSyncAttemptAt = 0L

    /** 封面下载完成回调（IO 线程触发）：MainActivity 绑定后走 JNI 单张刷新，不重建整页。 */
    var coverListener: ((path: String) -> Unit)? = null
    private var detailPrefetchJob: Job? = null
    private var javHomeJob: Job? = null
    private var javHomeGeneration = 0
    private var javSourcesJob: Job? = null
    private var javSourceGeneration = 0
    private var javSourceCode = ""
    private var javSourceDetailId = ""
    private var javDidSelectSource = false
    private var javManuallySelected = false
    private val javPlaybacks = mutableMapOf<String, JavPlaybackSource.Playback>()
    private val javLoadingSources = mutableSetOf<String>()
    private val javSourceErrors = mutableMapOf<String, String>()
    private val javQualityProbing = mutableSetOf<String>()
    private val javQualityPermits = Semaphore(4)
    private var oneDetailDepsKey = ""
    private var genericPlaybackActive = false
    private var genericPlaybackResourceIndex = -1
    private var genericPlaybackTitle = ""
    private var genericPlaybackAutoNext = true
    private var huangguoDetailKey = ""
    private val javFavorites by lazy { JavFavoritesStore.from(context) }
    private var detailPlaybackJob: Job? = null

    // ── 第十八轮：ONE 详情 / 单次播放器运行时（帧与进度直推 host，不进入 StateFlow 触发整页刷新） ──
    var oneFrameListener: ((width: Int, height: Int, rgba: ByteArray) -> Unit)? = null
    var oneProgressListener: ((positionMs: Long, durationMs: Long, paused: Boolean) -> Unit)? = null
    /** 第二十六轮：实时网速 / 字幕文本 / 字幕状态 / 字幕轨道列表 / 播放统计与健康信息（直推 native，不触发 StateFlow 整页重建）。 */
    var oneLiveListener: ((bytesPerSec: Long, caption: String, subtitleStatus: String, tracksData: String, statsData: String) -> Unit)? = null
    private var oneRequestId: String = ""
    private var oneRequestModel: Int = 0
    private var onePlayer: VideoPlaybackController? = null
    private var onePlayerKernel: PlaybackKernel = PlaybackKernel.System
    private var onePlayerMpvHwdec: MpvHwdec = MpvHwdec.Copy
    private var oneResourceLoader: OneMediaResourceLoader? = null
    private val oneResumePositions = mutableMapOf<Int, Int>()
    private val oneDetailCache = HashMap<String, Pair<OneDetail, Long>>()
    private val subtitleStore by lazy { PlayerSubtitleStore(context) }
    private var oneSubtitleKey: String = ""
    private var oneSubtitleTracks: List<SubtitleTrack> = emptyList()
    private var oneSubtitleTrack: SubtitleTrack? = null
    private var oneSubtitleCues: List<SubtitleCue> = emptyList()
    private var oneSubtitleOffsetMs: Long = 0L
    private var oneSubtitleCaption: String = ""
    private var oneSubtitleNotice: String = ""
    private var oneSubtitleSearching: Boolean = false
    private var oneSubtitleJob: Job? = null
    private var onePlayerNetworkSpeedBps: Long = 0L
    // 第二十六轮：播放统计 / 健康检查（对齐 MOMPlaybackStats 与 MOMVideoHealth 的 Android 等价实现）
    private var oneHealthTarget: String = ""
    private var oneHealthJob: Job? = null
    private var oneVideoCodec: String = ""
    private var oneVideoWidth: Int = 0
    private var oneVideoHeight: Int = 0
    private var oneVideoRotation: Int = 0
    private var oneVideoFps: Float = 0f
    private var oneVideoBitrateKbps: Int = 0
    private var oneVideoHealth: String = "未检测"
    private var oneBlackFrameStreak: Int = 0
    private var onePlaybackGeneration = 0
    private var onePlaybackCandidates: List<String> = emptyList()
    private var onePlaybackCursor = 0
    private var onePlaybackHeaders: Map<String, String> = emptyMap()
    private var onePlaybackStartedAt = 0L
    private var onePlaybackStartupReported = false
    private var oneLastPositionMs = 0
    private var oneLastDurationMs = 0
    private var onePlaybackIsLtx = false
    private var ltxCloudJob: Job? = null
    private var ltxPikPakJob: Job? = null
    private var ltxPikPakAuth: PikPakDeviceAuth? = null

    init {
        viewModelScope.launch {
            settingsRepository.settings.collect { persisted ->
                val rate = persisted.playback.holdSpeed.toFloat()
                if (_uiState.value.onePlayerHoldSpeedRate != rate) {
                    _uiState.value = _uiState.value.copy(onePlayerHoldSpeedRate = rate)
                }
            }
        }
        // 第四十七轮 P2-9：启动兜底读取（115/PikPak 会话、黄果自动连播偏好、品牌图标检查/首次拷贝、
        // 封面目录创建）全部下沉 IO；构造期只保留纯内存字段，避免冷启动主线程 I/O。
        viewModelScope.launch {
            val bootstrap = withContext(Dispatchers.IO) {
                val saved115 = runCatching { Cloud115Store.cookie(context) }.getOrDefault("")
                val saved115Nick = runCatching { Cloud115Store.nickname(context) }.getOrDefault("")
                val savedPikPak = runCatching { CloudPikPakStore.session(context) }.getOrNull()
                val savedHuangguoAutoNext = runCatching {
                    context.getSharedPreferences(HuangguoEpisodes.PREFS_NAME, Context.MODE_PRIVATE)
                        .getBoolean(HuangguoEpisodes.AUTO_NEXT_KEY, true)
                }.getOrDefault(true)
                BootstrapState(
                    coverDir = runCatching { coverCache.directoryPath() }.getOrDefault(""),
                    markDir = runCatching { BrandAssets.ensure(context) }.getOrDefault(""),
                    ltx115LoggedIn = saved115.isNotBlank(),
                    ltx115Nickname = if (saved115.isNotBlank()) saved115Nick.ifBlank { "115 账号" } else "",
                    ltxPikPakLoggedIn = savedPikPak != null,
                    huangguoAutoNext = savedHuangguoAutoNext,
                )
            }
            _uiState.value = _uiState.value.copy(
                coverDir = bootstrap.coverDir,
                markDir = bootstrap.markDir,
                ltx115LoggedIn = bootstrap.ltx115LoggedIn,
                ltx115Nickname = bootstrap.ltx115Nickname,
                ltxPikPakLoggedIn = bootstrap.ltxPikPakLoggedIn,
                huangguoAutoNext = bootstrap.huangguoAutoNext,
            )
        }
        // ONE 整月归档后台补齐后，用本地完整快照重切列表（不再发网络请求）。
        repository.setOneArchiveUpdatedListener {
            viewModelScope.launch(Dispatchers.Main) {
                val current = _uiState.value
                if (current.selectedModuleId == "one" && current.stage == "module" &&
                    current.oneZone.isBlank() && current.query.isBlank() &&
                    (current.oneMonth.isNotBlank() || current.oneDay.isNotBlank()) &&
                    !current.loading && !current.refreshing
                ) {
                    loadFeed(reset = true, announceError = false)
                }
            }
        }
    }

    private data class BootstrapState(
        val coverDir: String,
        val markDir: String,
        val ltx115LoggedIn: Boolean,
        val ltx115Nickname: String,
        val ltxPikPakLoggedIn: Boolean,
        val huangguoAutoNext: Boolean,
    )

    fun onModuleClicked(moduleId: String) {
        val module = DiscoverModule.fromId(moduleId) ?: return
        if (javSourcesJob?.isActive == true || _uiState.value.javSourcePanelOpen) clearJavSources()
        val gate = _uiState.value.gate
        val gateNotice = when {
            module.gateHost == null -> ""
            gate.phase == GatePhase.Ready -> "LTX 过门会话已就绪"
            gate.phase == GatePhase.Failed -> "LTX 过门失败，可在详情页重试"
            gate.phase == GatePhase.Loading || gate.phase == GatePhase.Challenge ||
                gate.phase == GatePhase.Confirming || gate.phase == GatePhase.Verifying -> "LTX 过门验证中…"
            else -> "LTX 详情资源需先完成过门"
        }
        val oneMonths = if (module.id == "one") oneMonthOptions() else emptyList()
        val oneMonth = oneMonths.firstOrNull()?.first.orEmpty()
        if (module.id == "huangguo") huangguoDetailKey = ""
        // 分类读取改为 IO 异步后，进入模块立即作废旧请求，避免旧模块缓存/网络结果回填到新模块。
        feedGeneration += 1
        _uiState.value = _uiState.value.copy(
            stage = "module",
            selectedModuleId = moduleId,
            // 进入黄果模块时选集顺序回到默认正序（仅内存，对齐上游新建 HGDetailStore）。
            huangguoAscending = if (moduleId == "huangguo") true else _uiState.value.huangguoAscending,
            notice = gateNotice,
            categories = emptyList(),
            selectedCategoryId = "",
            oneDate = "",
            oneDateOptions = emptyList(),
            oneMonth = oneMonth,
            oneDay = "",
            oneMonthOptions = oneMonths,
            oneMonthDays = if (oneMonth.isNotBlank()) oneMonthDays(oneMonth) else emptyList(),
            oneZone = "",
            oneTag = "",
            oneTags = emptyList(),
            oneContentCount = 0,
            oneAccountMode = "",
            oneAccountTitle = "游客",
            oneAccountSubtitle = "未连接",
            oneAccountIsGuest = true,
            oneAccountBusy = false,
            oneAccountMessage = "",
            oneLoginMobile = "",
            oneLoginPassword = "",
            oneHlsPlayback = true,
            oneShowStartupDuration = false,
            oneFastStart = false,
            huangguoLines = emptyList(),
            huangguoLineIndex = 0,
            huangguoLineSummary = "",
            huangguoLineMessage = "",
            huangguoLineBusy = false,
            huangguoLineProbes = emptyMap(),
            huangguoDeadLines = emptyList(),
            detailActionMessage = "",
            huangguoTopics = emptyList(),
            huangguoTopicsOpen = false,
            huangguoTopicsLoading = false,
            huangguoTopicsError = "",
            huangguoTopicSlug = "",
            huangguoTopicTitle = "",
            javHome = null,
            javHomeLoading = false,
            javHomeError = "",
            javShuffleSeed = 0L,
            javSubpageUrl = "",
            javSubpageTitle = "",
            query = "",
            items = emptyList(),
            page = 1,
            hasMore = false,
            totalLabel = "",
            error = "",
            loading = true,
            loadingMore = false,
            refreshing = false,
            detail = null,
            detailLoading = false,
            detailError = "",
        ).clearedOneDetail()
        stopOnePlayerEngine(saveResume = false)
        if (module.id == "ltx") {
            val cookie = effectiveLtxCookie()
            if (cookie.isNotBlank()) gateCookie = cookie
            // 对齐 LTXCatalogModel.entryCheck：每次进入 LTX 都检查最新目录（12 秒防抖）；
            // 未过门时 LtxSource 自动回退公开 sitemap / __LTX_INIT__ 通道。
            syncLtx(force = false)
        }
        // 第四十七轮 P2-9：分类与黄果线路/探针配置可能读 SharedPreferences/文件，统一下沉 IO，
        // 主线程先完成模块切换与 loading 态渲染，IO 回来后再刷新分类条并发起列表请求。
        viewModelScope.launch {
            val local = withContext(Dispatchers.IO) {
                val categories = runCatching { repository.categories(module) }.getOrElse { error ->
                    logger.log("发现分类读取失败 ${module.id}: ${error.message}")
                    emptyList()
                }
                val hgLines = if (module.id == "huangguo") {
                    runCatching { repository.huangguoLines() }.getOrDefault(emptyList())
                } else {
                    emptyList()
                }
                val hgActive = if (module.id == "huangguo" && hgLines.isNotEmpty()) {
                    runCatching { repository.huangguoActiveLine() }.getOrDefault("")
                } else {
                    ""
                }
                val hgLineSummary = if (module.id == "huangguo") {
                    runCatching { repository.huangguoLineSummary() }.getOrDefault("")
                } else {
                    ""
                }
                val hgLineProbes = if (module.id == "huangguo") {
                    runCatching { repository.huangguoLineProbes() }.getOrDefault(emptyMap())
                } else {
                    emptyMap()
                }
                LocalModuleSettings(categories, hgLines, hgActive, hgLineSummary, hgLineProbes)
            }
            if (_uiState.value.selectedModuleId != moduleId || _uiState.value.stage != "module") return@launch
            _uiState.value = _uiState.value.copy(
                categories = local.categories,
                selectedCategoryId = local.categories.firstOrNull()?.id.orEmpty(),
                huangguoLines = local.hgLines,
                huangguoLineIndex = local.hgLines.indexOf(local.hgActive).coerceAtLeast(0),
                huangguoLineSummary = local.hgLineSummary,
                huangguoLineMessage = "",
                huangguoLineBusy = false,
                huangguoLineProbes = local.hgLineProbes,
                huangguoDeadLines = emptyList(),
            )
            logger.log("发现模块打开：${module.id}（${module.title}）")
            val javHomeEntry = module.id == "jav" && local.categories.firstOrNull()?.id == "home"
            if (javHomeEntry) {
                loadJavHome()
            } else {
                loadFeed(reset = true, announceError = true)
            }
            if (module.id == "one") {
                viewModelScope.launch {
                    val oneAccount = withContext(Dispatchers.IO) { runCatching { repository.oneAccount() }.getOrElse { OneAccount() } }
                    val onePlayback = withContext(Dispatchers.IO) { runCatching { repository.onePlaybackSettings() }.getOrElse { OnePlaybackSettings() } }
                    if (_uiState.value.selectedModuleId != moduleId || _uiState.value.stage != "module") return@launch
                    _uiState.value = _uiState.value.copy(
                        oneAccountTitle = oneAccount.title,
                        oneAccountSubtitle = oneAccount.subtitle,
                        oneAccountIsGuest = oneAccount.isGuest,
                        oneHlsPlayback = onePlayback.hlsPlayback,
                        oneShowStartupDuration = onePlayback.showStartupDuration,
                        oneFastStart = onePlayback.fastStart,
                    )
                }
                preloadOneZones()
            }
        }
    }

    private data class LocalModuleSettings(
        val categories: List<DiscoverCategory>,
        val hgLines: List<String>,
        val hgActive: String,
        val hgLineSummary: String,
        val hgLineProbes: Map<String, Int>,
    )

    fun onModuleClosed() {
        clearJavSources()
        feedGeneration += 1
        detailGeneration += 1
        coverJobGeneration += 1
        stopOnePlayerEngine(saveResume = false)
        _uiState.value = _uiState.value.copy(
            stage = "list",
            selectedModuleId = "",
            notice = "",
            categories = emptyList(),
            selectedCategoryId = "",
            oneDate = "",
            oneDateOptions = emptyList(),
            oneMonth = "",
            oneDay = "",
            oneMonthOptions = emptyList(),
            oneMonthDays = emptyList(),
            oneZone = "",
            oneTag = "",
            oneTags = emptyList(),
            oneContentCount = 0,
            oneAccountMode = "",
            oneAccountTitle = "游客",
            oneAccountSubtitle = "未连接",
            oneAccountIsGuest = true,
            oneAccountBusy = false,
            oneAccountMessage = "",
            oneLoginMobile = "",
            oneLoginPassword = "",
            huangguoLines = emptyList(),
            huangguoLineIndex = 0,
            huangguoTopics = emptyList(),
            huangguoTopicsOpen = false,
            huangguoTopicSlug = "",
            huangguoTopicTitle = "",
            javHome = null,
            javSubpageUrl = "",
            javSubpageTitle = "",
            query = "",
            items = emptyList(),
            hasMore = false,
            loading = false,
            loadingMore = false,
            refreshing = false,
            error = "",
            detail = null,
            detailLoading = false,
            detailError = "",
        ).clearedOneDetail()
    }

    // ---- 黄果专题 Sheet / 专题条目页（对齐 HGTopicSheet + HGTopicItemsView） ----

    fun onHuangguoTopicsOpen() {
        val state = _uiState.value
        if (state.stage != "module" || state.selectedModuleId != "huangguo") return
        _uiState.value = state.copy(huangguoTopicsOpen = true, huangguoTopicsLoading = true, huangguoTopicsError = "")
        viewModelScope.launch {
            val result = withContext(Dispatchers.IO) { runCatching { repository.huangguoTopics() } }
            val current = _uiState.value
            if (current.stage != "module" || current.selectedModuleId != "huangguo") return@launch
            result.onSuccess { topics ->
                _uiState.value = current.copy(huangguoTopics = topics, huangguoTopicsLoading = false, huangguoTopicsError = "")
                prefetchCovers(topics.map { it.coverUrl })
            }.onFailure { error ->
                _uiState.value = current.copy(
                    huangguoTopicsLoading = false,
                    huangguoTopicsError = error.message ?: "专题加载失败",
                )
            }
        }
    }

    fun onHuangguoTopicsClose() {
        _uiState.value = _uiState.value.copy(huangguoTopicsOpen = false)
    }

    fun onHuangguoTopicSelected(index: Int) {
        val state = _uiState.value
        val topic = state.huangguoTopics.getOrNull(index) ?: return
        _uiState.value = state.copy(
            huangguoTopicsOpen = false,
            huangguoTopicSlug = topic.slug,
            huangguoTopicTitle = topic.title,
            items = emptyList(),
            page = 1,
            hasMore = false,
            loading = true,
            loadingMore = false,
            error = "",
            totalLabel = "",
        )
        loadFeed(reset = true, announceError = true)
    }

    fun onHuangguoTopicClose() {
        val state = _uiState.value
        if (state.selectedModuleId != "huangguo") return
        _uiState.value = state.copy(huangguoTopicSlug = "", huangguoTopicTitle = "", items = emptyList(), page = 1, hasMore = false, loading = true, error = "")
        loadFeed(reset = true, announceError = true)
    }

    // ---- JAV 首页分区 / 换一批 / 榜单与女优子页 ----

    private fun loadJavHome(force: Boolean = false) {
        val state = _uiState.value
        if (state.selectedModuleId != "jav") return
        // 同一时间只允许一轮 JAV 首页请求：页面反复进入/切回首页时复用正在进行的请求，避免 21s/35s 两次成功重复建树。
        if (!force && javHomeJob?.isActive == true) {
            _uiState.value = state.copy(javHomeLoading = true, javHomeError = "", error = "", loading = false)
            return
        }
        if (force) javHomeJob?.cancel()
        val seed = state.javShuffleSeed
        val generation = ++javHomeGeneration
        _uiState.value = state.copy(javHomeLoading = true, javHomeError = "", error = "", loading = false)
        javHomeJob = viewModelScope.launch {
            val startedAt = SystemClock.elapsedRealtime()
            val result = withContext(Dispatchers.IO) { runCatching { repository.javHome(seed, force) } }
            if (generation != javHomeGeneration) return@launch
            val current = _uiState.value
            if (current.selectedModuleId != "jav" || current.selectedCategoryId != "home") return@launch
            result.onSuccess { home ->
                _uiState.value = current.copy(
                    javHome = home,
                    javHomeLoading = false,
                    javHomeError = "",
                    error = "",
                    loading = false,
                    refreshing = false,
                )
                val covers = ArrayList<String>()
                for (section in home.sections) {
                    for (video in section.videos) if (covers.size < 24 && video.coverUrl.isNotBlank()) covers.add(video.coverUrl)
                }
                for (link in home.rankingLinks) if (covers.size < 24 && link.coverUrl.isNotBlank()) covers.add(link.coverUrl)
                for (actor in home.actorPreviews) for (video in actor.videos) if (covers.size < 24 && video.coverUrl.isNotBlank()) covers.add(video.coverUrl)
                if (covers.isNotEmpty()) prefetchCovers(covers)
                logger.log("JAV 首页加载成功：${home.sections.size} 分区 ${SystemClock.elapsedRealtime() - startedAt}ms")
            }.onFailure { error ->
                if (error is kotlinx.coroutines.CancellationException) return@onFailure
                _uiState.value = current.copy(
                    javHomeLoading = false,
                    javHomeError = error.message ?: "JAV 首页加载失败",
                    loading = false,
                    refreshing = false,
                )
                logger.log("JAV 首页加载失败：${error.message}")
            }
        }
    }

    fun onJavShuffle() {
        val state = _uiState.value
        if (state.selectedModuleId != "jav" || state.selectedCategoryId != "home") return
        val home = state.javHome ?: return
        val seed = state.javShuffleSeed + 1
        val random = kotlin.random.Random(seed)
        val nextSections = home.sections.map { section ->
            if (!section.isRandom) section else {
                val pool = if (home.discoveryPool.isNotEmpty()) home.discoveryPool else section.videos
                section.copy(videos = pool.shuffled(random).take(8))
            }
        }
        _uiState.value = state.copy(javShuffleSeed = seed, javHome = home.copy(sections = nextSections))
    }

    fun onJavOpenUrl(url: String, title: String = "") {
        val state = _uiState.value
        if (state.selectedModuleId != "jav" || url.isBlank()) return
        val target = if (url.startsWith("http")) url else "https://javranking.cc$url"
        _uiState.value = state.copy(
            javSubpageUrl = target,
            javSubpageTitle = title,
            items = emptyList(),
            page = 1,
            hasMore = false,
            loading = true,
            loadingMore = false,
            error = "",
            totalLabel = "",
        )
        val token = ++feedGeneration
        viewModelScope.launch {
            val result = withContext(Dispatchers.IO) { runCatching { repository.javPage(target, 1) } }
            if (token != feedGeneration) return@launch
            val current = _uiState.value
            if (current.javSubpageUrl != target) return@launch
            result.onSuccess { feed ->
                _uiState.value = current.copy(
                    items = feed.items,
                    page = feed.page,
                    hasMore = feed.hasMore,
                    totalLabel = feed.totalLabel,
                    loading = false,
                    error = "",
                )
                prefetchCovers(feed.items.map { it.coverUrl })
                prefetchDetails(DiscoverModule.Jav, feed.items, null)
            }.onFailure { error ->
                _uiState.value = current.copy(loading = false, error = error.message ?: "JAV 页面加载失败")
            }
        }
    }

    fun onJavBackHome() {
        val state = _uiState.value
        if (state.selectedModuleId != "jav") return
        _uiState.value = state.copy(javSubpageUrl = "", javSubpageTitle = "", items = emptyList(), page = 1, hasMore = false, loading = true, error = "")
        val index = state.categories.indexOfFirst { it.id == "home" }
        if (index >= 0) onCategorySelected(index) else {
            loadFeed(reset = true, announceError = true)
            loadJavHome()
        }
    }

    fun onBack(): Boolean {
        val state = _uiState.value
        if (state.javSourcePanelOpen) {
            onJavSourcePanelClose()
            return true
        }
        if (state.huangguoTopicsOpen) {
            onHuangguoTopicsClose()
            return true
        }
        if (state.stage == "module" && state.selectedModuleId == "huangguo" && state.huangguoTopicSlug.isNotBlank()) {
            onHuangguoTopicClose()
            return true
        }
        if (state.stage == "module" && state.selectedModuleId == "jav" && state.javSubpageUrl.isNotBlank()) {
            onJavBackHome()
            return true
        }
        if (state.onePlayerOpen) {
            onOnePlayerClose()
            return true
        }
        return when (state.stage) {
            "detail" -> {
                closeDetail()
                true
            }
            "module" -> {
                onModuleClosed()
                true
            }
            else -> false
        }
    }

    fun onCategorySelected(index: Int) {
        val state = _uiState.value
        val category = state.categories.getOrNull(index) ?: return
        if (category.id == state.selectedCategoryId && state.query.isBlank() && state.huangguoTopicSlug.isBlank() && state.javSubpageUrl.isBlank()) return
        val isJavHome = state.selectedModuleId == "jav" && category.id == "home"
        _uiState.value = state.copy(
            selectedCategoryId = category.id,
            query = "",
            items = emptyList(),
            page = 1,
            hasMore = false,
            huangguoTopicSlug = "",
            huangguoTopicTitle = "",
            huangguoTopicsOpen = false,
            javSubpageUrl = "",
            javSubpageTitle = "",
            javHome = if (state.selectedModuleId == "jav" && !isJavHome) null else state.javHome,
        )
        if (isJavHome) {
            loadJavHome()
            // 预热首页分区时同时拉一次通用视频列表，搜索/非首页分类切回时可立即展示。
        } else {
            loadFeed(reset = true, announceError = true)
        }
    }

    /** 按模块 id 选择分类（黄果专题/排行菜单、JAV 六宫格入口复用同一路径）。 */
    fun onCategoryIdSelected(id: String) {
        val index = _uiState.value.categories.indexOfFirst { it.id == id }
        if (index >= 0) onCategorySelected(index)
    }

    /** ONE 日历日期选择（兼容旧事件）：all=全部日期；yyyy-MM=整月；yyyy-MM-dd=按日。 */
    fun onOneDateSelected(raw: String) {
        val state = _uiState.value
        if (state.stage != "module" || state.selectedModuleId != "one") return
        val text = raw.trim()
        when {
            text == "all" -> selectOneArchive(state, month = "", day = "")
            text.matches(Regex("""\d{4}-\d{2}""")) -> selectOneArchive(state, month = text, day = "")
            text.matches(Regex("""\d{4}-\d{2}-\d{2}""")) -> selectOneArchive(state, month = text.take(7), day = text)
        }
    }

    /** ONE 整月归档：选择月份后按日重置为整月。 */
    fun onOneMonthSelected(raw: String) {
        val state = _uiState.value
        if (state.stage != "module" || state.selectedModuleId != "one") return
        val month = raw.trim()
        if (!month.matches(Regex("""\d{4}-\d{2}"""))) return
        selectOneArchive(state, month = month, day = "")
    }

    /** ONE 按日筛选：all 清除日期筛选仅看整月；yyyy-MM-dd 选中具体一天。 */
    fun onOneDaySelected(raw: String) {
        val state = _uiState.value
        if (state.stage != "module" || state.selectedModuleId != "one") return
        val text = raw.trim()
        if (text == "all" || text.isEmpty()) {
            selectOneArchive(state, month = state.oneMonth, day = "")
            return
        }
        if (!text.matches(Regex("""\d{4}-\d{2}-\d{2}"""))) return
        selectOneArchive(state, month = text.take(7), day = text)
    }

    /** ONE 专区切换：ltx / fc2 进入对应专区归集；all/空 返回时间线。 */
    fun onOneZoneSelected(raw: String) {
        val state = _uiState.value
        if (state.stage != "module" || state.selectedModuleId != "one") return
        val zone = when (raw.trim().lowercase(Locale.ROOT)) {
            "ltx" -> "LTX"
            "fc2" -> "FC2"
            else -> ""
        }
        if (zone == state.oneZone) return
        _uiState.value = state.copy(
            oneZone = zone,
            query = "",
            items = emptyList(),
            page = 1,
            hasMore = false,
            loading = true,
            loadingMore = false,
            refreshing = false,
            error = "",
            totalLabel = "",
            notice = if (zone.isEmpty()) "" else "正在归集 ${zone}专区…",
        )
        loadFeed(reset = true, announceError = true)
    }

    /** ONE 固定六类标签筛选：同月/同日内只做本地归档过滤，不重新请求上游。 */
    fun onOneTagSelected(raw: String) {
        val state = _uiState.value
        if (state.stage != "module" || state.selectedModuleId != "one") return
        val text = raw.trim()
        val next = if (text.isEmpty() || text.equals("all", ignoreCase = true)) {
            ""
        } else {
            state.oneTags.firstOrNull { it.key == text || it.label == text }?.label ?: return
        }
        if (next == state.oneTag) return
        _uiState.value = state.copy(
            oneTag = next,
            query = "",
            items = emptyList(),
            page = 1,
            hasMore = false,
            loading = true,
            loadingMore = false,
            refreshing = false,
            error = "",
            totalLabel = "",
        )
        loadFeed(reset = true, announceError = true)
    }

    /** 打开 ONE 账号 / 登录 / 起播速度弹层（empty 关闭）。 */
    fun onOnePanelOpen(raw: String) {
        val state = _uiState.value
        if (state.stage != "module" || state.selectedModuleId != "one") return
        val mode = when (raw.trim().lowercase(Locale.ROOT)) {
            "account" -> "account"
            "login" -> "login"
            "speed" -> "speed"
            else -> ""
        }
        if (mode.isEmpty()) {
            onOnePanelClose()
            return
        }
        if (state.oneAccountBusy) return
        _uiState.value = state.copy(
            oneAccountMode = mode,
            oneAccountMessage = "",
            oneLoginPassword = if (mode == "login") state.oneLoginPassword else "",
        )
        if (mode == "account" || mode == "login") {
            viewModelScope.launch {
                val account = withContext(Dispatchers.IO) { runCatching { repository.oneAccount() }.getOrNull() }
                val current = _uiState.value
                if (account != null && current.stage == "module" && current.selectedModuleId == "one" &&
                    current.oneAccountMode == mode
                ) {
                    _uiState.value = current.copy(
                        oneAccountTitle = account.title,
                        oneAccountSubtitle = account.subtitle,
                        oneAccountIsGuest = account.isGuest,
                    )
                }
            }
        }
    }

    fun onOnePanelClose() {
        val state = _uiState.value
        if (state.stage != "module" || state.selectedModuleId != "one") return
        if (state.oneAccountBusy) return
        _uiState.value = state.copy(
            oneAccountMode = "",
            oneAccountMessage = "",
            oneLoginPassword = "",
        )
    }

    fun onOneAccountFieldChanged(field: String, value: String) {
        val state = _uiState.value
        if (state.stage != "module" || state.selectedModuleId != "one" || state.oneAccountMode != "login") return
        _uiState.value = when (field) {
            "mobile" -> state.copy(oneLoginMobile = value.filter { it.isDigit() }.take(11), oneAccountMessage = "")
            "password" -> state.copy(oneLoginPassword = value.take(64), oneAccountMessage = "")
            else -> state
        }
    }

    /** 换一个新游客：清空会话并重新 bootstrap，时间线回到全新内容。 */
    fun onOneAccountSwitchGuest() {
        switchOneAccount(logout = false, successMessage = "已切换为新的游客账号。")
    }

    /** 退出登录：清理会话并回到游客身份。 */
    fun onOneAccountLogout() {
        switchOneAccount(logout = true, successMessage = "已退出，当前是游客身份。")
    }

    private fun switchOneAccount(logout: Boolean, successMessage: String) {
        val state = _uiState.value
        if (state.stage != "module" || state.selectedModuleId != "one" || state.oneAccountBusy) return
        _uiState.value = state.copy(oneAccountBusy = true, oneAccountMessage = "正在切换账号…")
        viewModelScope.launch {
            val outcome = withContext(Dispatchers.IO) {
                runCatching {
                    if (logout) repository.oneLogout() else repository.oneSwitchGuest()
                }
            }
            val current = _uiState.value
            if (current.stage != "module" || current.selectedModuleId != "one") return@launch
            outcome.onSuccess { account ->
                refreshOneAfterAccountChange(account, successMessage)
            }.onFailure { error ->
                _uiState.value = current.copy(
                    oneAccountBusy = false,
                    oneAccountMessage = "切换账号失败：${error.message ?: "未知错误"}",
                )
            }
        }
    }

    /** 手机号 + 密码登录；成功后回到账号弹层并刷新时间线，失败保留在当前登录弹层并展示原因。 */
    fun onOneAccountLogin() {
        val state = _uiState.value
        if (state.stage != "module" || state.selectedModuleId != "one" || state.oneAccountBusy) return
        val mobile = state.oneLoginMobile.trim()
        val password = state.oneLoginPassword
        if (mobile.isEmpty() || password.isEmpty()) {
            _uiState.value = state.copy(oneAccountMessage = "手机号和密码都要填。")
            return
        }
        _uiState.value = state.copy(oneAccountBusy = true, oneAccountMessage = "登录中…")
        viewModelScope.launch {
            val outcome = withContext(Dispatchers.IO) {
                runCatching {
                    val result = repository.oneLogin(mobile, password)
                    val account = if (result.first) repository.oneAccount() else null
                    Triple(result.first, result.second, account)
                }
            }
            val current = _uiState.value
            if (current.stage != "module" || current.selectedModuleId != "one") return@launch
            outcome.onSuccess { result ->
                val ok = result.first
                val message = result.second
                val account = result.third
                if (ok && account != null) {
                    refreshOneAfterAccountChange(account, message, closePanel = false)
                } else {
                    _uiState.value = current.copy(
                        oneAccountMode = "login",
                        oneAccountBusy = false,
                        oneAccountMessage = message.ifBlank { "登录失败" },
                    )
                }
            }.onFailure { error ->
                _uiState.value = current.copy(
                    oneAccountMode = "login",
                    oneAccountBusy = false,
                    oneAccountMessage = error.message ?: "登录失败",
                )
            }
        }
    }

    private fun refreshOneAfterAccountChange(account: OneAccount, message: String, closePanel: Boolean = false) {
        val current = _uiState.value
        _uiState.value = current.copy(
            oneZone = "",
            oneTag = "",
            oneTags = emptyList(),
            oneContentCount = 0,
            oneAccountMode = if (closePanel) "" else "account",
            oneAccountTitle = account.title,
            oneAccountSubtitle = account.subtitle,
            oneAccountIsGuest = account.isGuest,
            oneAccountBusy = false,
            oneAccountMessage = message,
            oneLoginPassword = "",
            items = emptyList(),
            page = 1,
            hasMore = false,
            loading = true,
            loadingMore = false,
            refreshing = false,
            error = "",
            totalLabel = "",
        )
        loadFeed(reset = true, announceError = true)
    }

    /** 起播速度三项开关（与 OnePlaybackSettings 键名一致，立即持久化）。 */
    fun onOneSpeedToggle(key: String) {
        val state = _uiState.value
        if (state.stage != "module" || state.selectedModuleId != "one") return
        val enabled = when (key) {
            "hls" -> !state.oneHlsPlayback
            "showStartup" -> !state.oneShowStartupDuration
            "fastStart" -> !state.oneFastStart
            else -> return
        }
        val settings = runCatching { repository.setOnePlaybackSetting(key, enabled) }.getOrNull() ?: return
        _uiState.value = state.copy(
            oneHlsPlayback = settings.hlsPlayback,
            oneShowStartupDuration = settings.showStartupDuration,
            oneFastStart = settings.fastStart,
        )
    }

    /** 进入 ONE 后静默预载 LTX / FC2 专区并预热首批 100 条封面（对齐 OneZoneStore.preloadIfNeeded）。 */
    private fun preloadOneZones() {
        viewModelScope.launch(Dispatchers.IO) {
            for (zone in listOf("LTX", "FC2")) {
                val feed = runCatching { repository.oneZone(DiscoverModule.One, zone) }.getOrNull() ?: continue
                val urls = feed.items.take(100).map { it.coverUrl }
                if (urls.isNotEmpty()) runCatching { coverCache.prefetch(urls, limit = 100) }
            }
        }
    }

    private fun selectOneArchive(state: UiState, month: String, day: String) {
        if (month == state.oneMonth && day == state.oneDay) return
        val options = state.oneMonthOptions.ifEmpty { oneMonthOptions() }
        _uiState.value = state.copy(
            oneZone = "",
            oneTag = "",
            oneTags = emptyList(),
            oneContentCount = 0,
            oneMonth = month,
            oneDay = day,
            oneDate = day,
            oneMonthOptions = options,
            oneMonthDays = if (month.isNotBlank()) oneMonthDays(month) else emptyList(),
            query = "",
            items = emptyList(),
            page = 1,
            hasMore = false,
            loading = true,
            loadingMore = false,
            refreshing = false,
            error = "",
            totalLabel = "",
        )
        loadFeed(reset = true, announceError = true)
    }

    /** 黄果短剧线路切换（镜像主机轮转）。 */
    fun onHuangguoLineSelected(index: Int) {
        val state = _uiState.value
        if (state.stage != "module" || state.selectedModuleId != "huangguo") return
        val host = state.huangguoLines.getOrNull(index) ?: return
        if (index == state.huangguoLineIndex) {
            _uiState.value = state.copy(huangguoLineMessage = "当前已是该线路")
            return
        }
        val ok = runCatching { repository.selectHuangguoLine(host) }.getOrDefault(false)
        if (!ok) {
            _uiState.value = state.copy(huangguoLineMessage = "线路地址无效，需以 http:// 或 https:// 开头")
            return
        }
        _uiState.value = state.copy(
            huangguoLineIndex = index,
            huangguoLineMessage = "已切换到 ${host.removePrefix("https://")}",
            items = emptyList(),
            page = 1,
            hasMore = false,
            loading = true,
            refreshing = true,
            error = "",
            notice = "已切换黄果线路：${host.removePrefix("https://")}",
        )
        loadFeed(reset = true, announceError = true)
    }

    private fun applyHuangguoLineState(
        lines: List<String> = _uiState.value.huangguoLines,
        probes: Map<String, Int> = _uiState.value.huangguoLineProbes,
        dead: List<String> = _uiState.value.huangguoDeadLines,
        summary: String = _uiState.value.huangguoLineSummary,
        message: String = _uiState.value.huangguoLineMessage,
        busy: Boolean = false,
        reloadFeed: Boolean = false,
    ) {
        val current = _uiState.value
        val active = runCatching { repository.huangguoActiveLine() }.getOrDefault("")
        val idx = lines.indexOf(active).coerceAtLeast(0)
        _uiState.value = current.copy(
            huangguoLines = lines,
            huangguoLineIndex = idx,
            huangguoLineProbes = probes,
            huangguoDeadLines = dead,
            huangguoLineSummary = summary,
            huangguoLineMessage = message,
            huangguoLineBusy = busy,
            notice = if (message.isNotBlank()) message else current.notice,
            loading = if (reloadFeed) true else current.loading,
            refreshing = if (reloadFeed) true else current.refreshing,
            items = if (reloadFeed) emptyList() else current.items,
            page = if (reloadFeed) 1 else current.page,
            hasMore = if (reloadFeed) false else current.hasMore,
            error = if (reloadFeed) "" else current.error,
        )
        if (reloadFeed) loadFeed(reset = true, announceError = true)
    }

    private fun runHuangguoLineAction(busyMessage: String, block: () -> Pair<String, List<String>?>) {
        val state = _uiState.value
        if (state.stage != "module" || state.selectedModuleId != "huangguo" || state.huangguoLineBusy) return
        _uiState.value = state.copy(huangguoLineBusy = true, huangguoLineMessage = busyMessage)
        viewModelScope.launch {
            val outcome = withContext(Dispatchers.IO) { runCatching(block) }
            if (_uiState.value.stage != "module" || _uiState.value.selectedModuleId != "huangguo") return@launch
            val current = _uiState.value
            outcome.onSuccess { result ->
                val message = result.first
                val lines = runCatching { repository.huangguoLines() }.getOrDefault(current.huangguoLines)
                val probes = runCatching { repository.huangguoLineProbes() }.getOrDefault(current.huangguoLineProbes)
                val summary = runCatching { repository.huangguoLineSummary() }.getOrDefault(current.huangguoLineSummary)
                val reload = message.startsWith("已选择") || message.startsWith("已恢复自动线路") || message.startsWith("已保存自定义线路")
                val active = runCatching { repository.huangguoActiveLine() }.getOrDefault("")
                _uiState.value = current.copy(
                    huangguoLines = lines,
                    huangguoLineIndex = lines.indexOf(active).coerceAtLeast(0),
                    huangguoLineProbes = probes,
                    huangguoDeadLines = result.second ?: current.huangguoDeadLines,
                    huangguoLineSummary = summary,
                    huangguoLineMessage = message,
                    huangguoLineBusy = false,
                    notice = message,
                    loading = if (reload) true else current.loading,
                    refreshing = if (reload) true else current.refreshing,
                    items = if (reload) emptyList() else current.items,
                    page = if (reload) 1 else current.page,
                    hasMore = if (reload) false else current.hasMore,
                    error = if (reload) "" else current.error,
                )
                if (reload) loadFeed(reset = true, announceError = true)
            }.onFailure { error ->
                _uiState.value = current.copy(huangguoLineBusy = false, huangguoLineMessage = error.message ?: "线路操作失败")
            }
        }
    }

    fun onHuangguoLineProbe() {
        runHuangguoLineAction("正在检测候选线路…") {
            val results = repository.probeHuangguoLineCandidates()
            val reachable = results.values.count { it > 0 }
            "已检测 ${results.size} 条，$reachable 条可用" to null
        }
    }

    fun onHuangguoLineAuto() {
        runHuangguoLineAction("正在测速并选择最快线路…") {
            val result = repository.autoSelectHuangguoLine()
            (if (result.second) "已选择 ${result.first.removePrefix("https://")}" else "没有找到可用线路，请检查网络") to null
        }
    }

    fun onHuangguoLineRefresh() {
        runHuangguoLineAction("正在从发布页刷新候选线路…") {
            val lines = repository.refreshHuangguoLineCandidates()
            "已刷新，共 ${lines.size} 条候选线路" to null
        }
    }

    fun onHuangguoLinePublishCheck() {
        runHuangguoLineAction("正在核对发布页新增线路…") {
            val added = repository.checkHuangguoPublishLines()
            (if (added.isEmpty()) "发布页没有新增线路" else "新增 ${added.size} 条线路：" + added.joinToString("、") { it.removePrefix("https://") }) to null
        }
    }

    fun onHuangguoLineReset() {
        val state = _uiState.value
        if (state.stage != "module" || state.selectedModuleId != "huangguo" || state.huangguoLineBusy) return
        runCatching { repository.resetHuangguoAutomaticLine() }
        val lines = runCatching { repository.huangguoLines() }.getOrDefault(state.huangguoLines)
        applyHuangguoLineState(lines = lines, message = "已恢复自动线路", reloadFeed = true)
    }

    fun onHuangguoLineCustom(value: String) {
        val state = _uiState.value
        if (state.stage != "module" || state.selectedModuleId != "huangguo" || state.huangguoLineBusy) return
        val raw = value.trim()
        if (raw.isBlank()) {
            onHuangguoLineReset()
            return
        }
        val ok = runCatching { repository.setHuangguoCustomLine(raw) }.getOrDefault(false)
        if (!ok) {
            _uiState.value = state.copy(huangguoLineMessage = "自定义线路需以 http:// 或 https:// 开头")
            return
        }
        val lines = runCatching { repository.huangguoLines() }.getOrDefault(state.huangguoLines)
        applyHuangguoLineState(lines = lines, message = "已保存自定义线路：${raw.trimEnd('/').removePrefix("https://")}", reloadFeed = true)
    }

    fun onHuangguoLineProbeDead() {
        runHuangguoLineAction("正在检测既有线路…") {
            val dead = repository.probeHuangguoExistingLines()
            (if (dead.isEmpty()) "全部线路可用" else "发现 ${dead.size} 条不可用线路，确认后可删除") to dead
        }
    }

    fun onHuangguoLineRemoveDead() {
        val state = _uiState.value
        if (state.stage != "module" || state.selectedModuleId != "huangguo" || state.huangguoLineBusy) return
        val dead = state.huangguoDeadLines
        if (dead.isEmpty()) {
            _uiState.value = state.copy(huangguoLineMessage = "请先检测失效线路")
            return
        }
        runCatching { repository.removeHuangguoLines(dead) }
        val lines = runCatching { repository.huangguoLines() }.getOrDefault(state.huangguoLines)
        applyHuangguoLineState(lines = lines, dead = emptyList(), message = "已删除 ${dead.size} 条失效线路", reloadFeed = false)
    }

    fun onSearchInputChanged(text: String) {
        if (_uiState.value.query == text) return
        _uiState.value = _uiState.value.copy(query = text.take(80))
    }

    fun onSearchSubmitted(text: String) {
        val query = text.trim().take(80)
        val state = _uiState.value
        val one = state.selectedModuleId == "one"
        _uiState.value = state.copy(
            query = query,
            items = emptyList(),
            page = 1,
            hasMore = false,
            error = "",
            loading = true,
            oneTag = if (one) "" else state.oneTag,
            oneTags = if (one) emptyList() else state.oneTags,
            oneContentCount = if (one) 0 else state.oneContentCount,
            huangguoTopicSlug = if (one) state.huangguoTopicSlug else "",
            huangguoTopicTitle = if (one) state.huangguoTopicTitle else "",
            huangguoTopicsOpen = false,
            javSubpageUrl = "",
            javSubpageTitle = "",
            javHome = if (state.selectedModuleId == "jav" && state.selectedCategoryId == "home") null else state.javHome,
        )
        loadFeed(reset = true, announceError = true)
        if (state.selectedModuleId == "jav" && state.selectedCategoryId == "home") loadJavHome()
    }

    fun onSearchCleared() {
        val state = _uiState.value
        val one = state.selectedModuleId == "one"
        _uiState.value = state.copy(
            query = "",
            items = emptyList(),
            page = 1,
            hasMore = false,
            error = "",
            loading = true,
            oneTag = if (one) "" else state.oneTag,
            oneTags = if (one) emptyList() else state.oneTags,
            oneContentCount = if (one) 0 else state.oneContentCount,
            huangguoTopicSlug = "",
            huangguoTopicTitle = "",
            huangguoTopicsOpen = false,
            javSubpageUrl = "",
            javSubpageTitle = "",
        )
        loadFeed(reset = true, announceError = true)
        if (state.selectedModuleId == "jav" && state.selectedCategoryId == "home") loadJavHome()
    }

    fun onRefresh() {
        val state = _uiState.value
        if (state.stage == "detail") {
            if (state.selectedModuleId == "one") {
                val detail = state.oneDetail
                if (detail != null) openOneDetail(detail.id.toString(), detail.modelId)
                else if (oneRequestId.isNotBlank()) openOneDetail(oneRequestId, oneRequestModel)
                return
            }
            val detail = state.detail
            if (detail != null) openDetail(detail.id, detail.pageUrl)
            return
        }
        if (state.stage != "module" || state.selectedModuleId.isBlank()) return
        if (state.selectedModuleId == "ltx") {
            _uiState.value = state.copy(refreshing = true)
            val cookie = effectiveLtxCookie()
            if (cookie.isNotBlank()) gateCookie = cookie
            syncLtx(force = true)
            return
        }
        _uiState.value = state.copy(refreshing = true)
        if (state.selectedModuleId == "huangguo" && state.huangguoTopicsOpen) onHuangguoTopicsOpen()
        if (state.selectedModuleId == "jav" && state.selectedCategoryId == "home" && state.javSubpageUrl.isBlank() && state.query.isBlank()) {
            loadJavHome(force = true)
            return
        }
        loadFeed(reset = true, announceError = true)
    }

    fun onLoadMore() {
        val state = _uiState.value
        if (state.stage != "module" || state.loading || state.loadingMore || !state.hasMore) return
        _uiState.value = state.copy(loadingMore = true)
        loadFeed(reset = false, announceError = false)
    }

    fun onRetry() {
        val state = _uiState.value
        when (state.stage) {
            "detail" -> {
                if (state.selectedModuleId == "one") {
                    val detail = state.oneDetail
                    if (detail != null) openOneDetail(detail.id.toString(), detail.modelId)
                    else if (oneRequestId.isNotBlank()) openOneDetail(oneRequestId, oneRequestModel)
                } else {
                    state.detail?.let { openDetail(it.id, it.pageUrl, forceRefresh = true) }
                }
            }
            "module" -> {
                _uiState.value = state.copy(error = "", loading = true)
                loadFeed(reset = true, announceError = true)
            }
        }
    }

    fun openItem(index: Int) {
        val item = _uiState.value.items.getOrNull(index) ?: return
        openDetail(item.id, item.url)
    }

    private fun maskCookie(cookie: String): String {
        if (cookie.isBlank()) return ""
        val parts = cookie.split(';').map { it.trim() }.filter { it.contains('=') }
        return parts.joinToString(" · ") { part ->
            val name = part.substringBefore('=').trim()
            val value = part.substringAfter('=').trim()
            val tail = if (value.length > 6) value.takeLast(4) else ""
            "$name=••••${tail}"
        }
    }

    /** 打开 LTX 云播账号面板（115 / PikPak）。 */
    fun onLtxAccountOpen(kind: String) {
        val normalized = if (kind == "pikpak") "pikpak" else "115"
        val state = _uiState.value
        _uiState.value = state.copy(
            ltxAccountMode = normalized,
            ltxAccountBusy = false,
            ltxAccountMessage = "",
            ltxPikPakUserCode = "",
            ltxPikPakVerifyUrl = "",
            ltxCookieDraft = "",
            ltxCookieDraftMasked = "",
        )
    }

    fun onLtxAccountClose() {
        ltxPikPakJob?.cancel()
        ltxPikPakJob = null
        ltxPikPakAuth = null
        _uiState.value = _uiState.value.copy(ltxAccountMode = "", ltxAccountBusy = false, ltxAccountMessage = "")
    }

    fun onLtxCookieChanged(value: String) {
        val cleaned = value.replace("\n", "").replace("\r", "").take(4096)
        _uiState.value = _uiState.value.copy(ltxCookieDraft = cleaned, ltxCookieDraftMasked = maskCookie(cleaned), ltxAccountMessage = "")
    }

    fun onLtxCookieSubmit() {
        val state = _uiState.value
        if (state.ltxAccountMode != "115" || state.ltxAccountBusy) return
        val draft = state.ltxCookieDraft.trim()
        if (draft.isBlank()) {
            _uiState.value = state.copy(ltxAccountMessage = "先粘贴包含 UID、CID、SEID 的 115 Cookie")
            return
        }
        _uiState.value = state.copy(ltxAccountBusy = true, ltxAccountMessage = "正在验证 115 Cookie…")
        viewModelScope.launch {
            val result = withContext(Dispatchers.IO) { runCatching { Cloud115Client.validateCookie(draft) } }
            if (_uiState.value.ltxAccountMode != "115") return@launch
            result.onSuccess { validation ->
                Cloud115Store.save(context, validation.cookie, validation.nickname)
                Cloud115Client.clearCache()
                _uiState.value = _uiState.value.copy(
                    ltx115LoggedIn = true,
                    ltx115Nickname = validation.nickname,
                    ltxAccountBusy = false,
                    ltxCookieDraft = "",
                    ltxCookieDraftMasked = "",
                    ltxAccountMessage = "已登录：${validation.nickname}，现在可以直接使用 115 云播",
                    ltxCloudError = "",
                )
            }.onFailure { error ->
                _uiState.value = _uiState.value.copy(
                    ltxAccountBusy = false,
                    ltxAccountMessage = "登录失败：${error.message ?: "未知错误"}",
                )
            }
        }
    }

    fun onLtxPikPakAuth() {
        val state = _uiState.value
        if (state.ltxAccountMode != "pikpak" || state.ltxAccountBusy) return
        ltxPikPakJob?.cancel()
        _uiState.value = state.copy(
            ltxAccountBusy = true,
            ltxAccountMessage = "正在获取 PikPak 授权码…",
            ltxPikPakUserCode = "",
            ltxPikPakVerifyUrl = "",
            ltxPikPakExpiresAt = 0L,
        )
        viewModelScope.launch {
            val result = withContext(Dispatchers.IO) { runCatching { CloudPikPakClient.beginDeviceAuthorization() } }
            if (_uiState.value.ltxAccountMode != "pikpak") return@launch
            result.onSuccess { auth ->
                ltxPikPakAuth = auth
                _uiState.value = _uiState.value.copy(
                    ltxPikPakUserCode = auth.userCode,
                    ltxPikPakVerifyUrl = auth.verificationUrl,
                    ltxPikPakExpiresAt = auth.expiresAt,
                    ltxAccountMessage = "已生成授权码，请打开授权页完成登录；完成后会自动确认授权",
                )
                startPikPakDevicePolling(auth, immediate = true)
            }.onFailure { error ->
                _uiState.value = _uiState.value.copy(
                    ltxAccountBusy = false,
                    ltxAccountMessage = "获取授权码失败：${error.message ?: "未知错误"}",
                )
            }
        }
    }

    /** 手动“我已完成授权”：立即再查一次授权状态，不等自动轮询间隔。 */
    fun onLtxPikPakPoll() {
        val state = _uiState.value
        if (state.ltxAccountMode != "pikpak" || state.ltxAccountBusy) return
        val auth = ltxPikPakAuth
        if (auth == null) {
            onLtxPikPakAuth()
            return
        }
        if (System.currentTimeMillis() / 1000L >= auth.expiresAt) {
            _uiState.value = state.copy(ltxAccountMessage = "授权码已过期，请重新生成", ltxAccountBusy = false)
            return
        }
        ltxPikPakJob?.cancel()
        _uiState.value = state.copy(ltxAccountBusy = true, ltxAccountMessage = "正在确认 PikPak 授权…")
        startPikPakDevicePolling(auth, immediate = true)
    }

    private fun startPikPakDevicePolling(auth: PikPakDeviceAuth, immediate: Boolean) {
        ltxPikPakJob?.cancel()
        _uiState.value = _uiState.value.copy(ltxAccountBusy = true)
        ltxPikPakJob = viewModelScope.launch {
            var interval = auth.intervalSeconds.coerceAtLeast(2)
            var first = immediate
            while (true) {
                if (!first) delay(interval * 1000L)
                first = false
                if (_uiState.value.ltxAccountMode != "pikpak") break
                if (System.currentTimeMillis() / 1000L >= auth.expiresAt) {
                    _uiState.value = _uiState.value.copy(
                        ltxAccountBusy = false,
                        ltxAccountMessage = "授权码已过期，请重新生成",
                    )
                    break
                }
                val result = withContext(Dispatchers.IO) {
                    runCatching { CloudPikPakClient.pollDeviceAuthorization(context, auth) }
                }
                if (result.exceptionOrNull() is CancellationException) throw result.exceptionOrNull()!!
                val outcome = result.getOrElse { error ->
                    _uiState.value = _uiState.value.copy(
                        ltxAccountBusy = false,
                        ltxAccountMessage = "授权失败：${error.message ?: "未知错误"}",
                    )
                    break
                }
                when (outcome) {
                    is PikPakPollResult.Pending -> {
                        _uiState.value = _uiState.value.copy(ltxAccountMessage = "等待在浏览器或 PikPak App 确认授权…")
                    }
                    is PikPakPollResult.SlowDown -> {
                        interval = outcome.intervalSeconds.coerceAtLeast(interval + 2)
                    }
                    is PikPakPollResult.Authorized -> {
                        ltxPikPakAuth = null
                        _uiState.value = _uiState.value.copy(
                            ltxPikPakLoggedIn = true,
                            ltxAccountBusy = false,
                            ltxPikPakUserCode = "",
                            ltxPikPakVerifyUrl = "",
                            ltxPikPakExpiresAt = 0L,
                            ltxAccountMessage = "PikPak 已登录，现在可以直接使用 PikPak 秒播",
                            ltxCloudError = "",
                        )
                        break
                    }
                }
            }
            ltxPikPakJob = null
        }
    }

    fun onLtxLogout(kind: String) {
        val state = _uiState.value
        if (state.ltxAccountBusy) return
        val normalized = if (kind == "pikpak") "pikpak" else "115"
        if (normalized == "115") {
            Cloud115Store.clear(context)
            Cloud115Client.clearCache()
            _uiState.value = state.copy(
                ltx115LoggedIn = false,
                ltx115Nickname = "",
                ltxCookieDraft = "",
                ltxCookieDraftMasked = "",
                ltxAccountMessage = "115 账号已退出",
                ltxCloudError = "",
            )
        } else {
            ltxPikPakJob?.cancel()
            ltxPikPakAuth = null
            CloudPikPakStore.clear(context)
            _uiState.value = state.copy(
                ltxPikPakLoggedIn = false,
                ltxPikPakUserCode = "",
                ltxPikPakVerifyUrl = "",
                ltxPikPakExpiresAt = 0L,
                ltxAccountMessage = "PikPak 账号已退出",
                ltxCloudError = "",
            )
        }
    }

    private fun updateLtxCloudProgress(detailId: String, stage: String, percent: Int, startedAt: Long, kind: String, error: String = "", running: Boolean = true) {
        val state = _uiState.value
        if (state.stage != "detail" || state.selectedModuleId !in setOf("ltx", "jav") || state.detail?.id != detailId) return
        val nextPercent = percent.coerceIn(0, 100)
        val nextElapsed = (SystemClock.elapsedRealtime() - startedAt).coerceAtLeast(0L)
        // 第四十六轮：同一阶段内每 5% 或 900ms 才下发一次，避免云播轮询回调每 1% 触发整页重排。
        if (running && state.ltxCloudRunning && state.ltxCloudKind == kind && state.ltxCloudStage == stage &&
            state.ltxCloudError == error && nextPercent < 100 &&
            nextPercent - state.ltxCloudPercent < 5 && nextElapsed - state.ltxCloudElapsedMs < 900L
        ) {
            return
        }
        _uiState.value = state.copy(
            ltxCloudKind = kind,
            ltxCloudRunning = running,
            ltxCloudStage = stage,
            ltxCloudPercent = nextPercent,
            ltxCloudElapsedMs = nextElapsed,
            ltxCloudError = error,
        )
    }

    /** 115 云播 / PikPak 秒播入口：真实账号校验、磁力解析、云任务提交/轮询、签名取链并交给 LTX 播放器。 */
    fun onLtxCloudPlay(kind: String) {
        val state = _uiState.value
        if (state.stage != "detail" || state.selectedModuleId !in setOf("ltx", "jav")) return
        val detail = state.detail ?: return
        val normalized = if (kind == "pikpak") "pikpak" else "115"
        if (ltxCloudJob?.isActive == true) return
        val loggedIn = if (normalized == "115") state.ltx115LoggedIn else state.ltxPikPakLoggedIn
        if (!loggedIn) {
            val message = if (normalized == "115") {
                "尚未登录 115 网盘，请先登录后使用 115 云播"
            } else {
                "尚未登录 PikPak 网盘，请先登录后使用 PikPak 秒播"
            }
            _uiState.value = state.copy(
                ltxCloudKind = normalized,
                ltxCloudRunning = false,
                ltxCloudStage = "",
                ltxCloudPercent = 0,
                ltxCloudElapsedMs = 0L,
                ltxCloudError = message,
                ltxAccountMode = normalized,
                ltxAccountBusy = false,
                ltxAccountMessage = if (normalized == "115") "请粘贴 115 Cookie 后验证登录" else "点击下方生成 PikPak 授权码",
                ltxPikPakUserCode = "",
                ltxPikPakVerifyUrl = "",
                notice = message,
            )
            return
        }
        val links = detail.resources.map { it.url }.filter { it.startsWith("magnet:", true) || it.startsWith("ed2k://", true) }
        if (links.isEmpty()) {
            val message = "当前资源未解析到磁力或 ed2k 链接，无法使用 ${if (normalized == "115") "115 云播" else "PikPak 秒播"}"
            _uiState.value = state.copy(ltxCloudKind = normalized, ltxCloudRunning = false, ltxCloudError = message, notice = message)
            return
        }
        val startedAt = SystemClock.elapsedRealtime()
        _uiState.value = state.copy(
            ltxCloudKind = normalized,
            ltxCloudRunning = true,
            ltxCloudStage = "正在准备 ${if (normalized == "115") "115 云播" else "PikPak 秒播"}…",
            ltxCloudPercent = 0,
            ltxCloudElapsedMs = 0L,
            ltxCloudError = "",
            notice = "正在解析 ${if (normalized == "115") "115 云播" else "PikPak 秒播"}…",
        )
        ltxCloudJob = viewModelScope.launch {
            val detailId = detail.id
            val title = detail.title.ifBlank { if (state.selectedModuleId == "jav") "JAV 视频" else "LTX 视频" }
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    if (normalized == "115") {
                        val cookie = Cloud115Store.cookie(context)
                        val sources = Cloud115Client.resolveCloudPlayback(cookie, links, title, "", progress = { stage, percent ->
                            viewModelScope.launch { updateLtxCloudProgress(detailId, stage, percent, startedAt, normalized) }
                        })
                        sources.map { LtxPlayItem(it.url, it.headers) }
                    } else {
                        val magnet = links.firstOrNull { it.startsWith("magnet:", true) } ?: links.first()
                        val playback = CloudPikPakClient.playableStream(context, magnet, 90L, progress = { stage, percent ->
                            viewModelScope.launch { updateLtxCloudProgress(detailId, stage, percent, startedAt, normalized) }
                        })
                        val headers = mapOf(
                            "User-Agent" to CloudPikPakClient.USER_AGENT,
                            "Referer" to "https://mypikpak.com/",
                            "Accept" to "*/*",
                        )
                        playback.variants.map { LtxPlayItem(it.url, headers) }
                    }
                }
            }
            if (_uiState.value.stage != "detail" || _uiState.value.selectedModuleId !in setOf("ltx", "jav") || _uiState.value.detail?.id != detailId) return@launch
            result.onSuccess { items ->
                val playable = items.filter { it.url.isNotBlank() }.distinctBy { it.url }
                if (playable.isEmpty()) {
                    updateLtxCloudProgress(detailId, "", 0, startedAt, normalized, error = "云播解析未返回可播放地址", running = false)
                    return@launch
                }
                updateLtxCloudProgress(detailId, "云端已就绪，正在起播…", 100, startedAt, normalized, running = false)
                startLtxPlayback(detailId, title, playable, normalized)
            }.onFailure { error ->
                val message = error.message ?: "云播解析失败"
                updateLtxCloudProgress(detailId, "", _uiState.value.ltxCloudPercent, startedAt, normalized, error = message, running = false)
                _uiState.value = _uiState.value.copy(notice = message)
            }
        }
    }

    private data class LtxPlayItem(val url: String, val headers: Map<String, String>)

    private fun startLtxPlayback(detailId: String, title: String, items: List<LtxPlayItem>, kind: String) {
        val state = _uiState.value
        if (state.stage != "detail" || state.selectedModuleId !in setOf("ltx", "jav") || state.detail?.id != detailId) return
        stopOnePlayerEngine(saveResume = false)
        ensureOnePlayer()
        onePlaybackGeneration += 1
        onePlaybackIsLtx = true
        onePlaybackCandidates = items.map { it.url }
        onePlaybackCursor = 0
        onePlaybackHeaders = items.first().headers
        oneLastPositionMs = 0
        oneLastDurationMs = 0
        onePlaybackStartedAt = SystemClock.elapsedRealtime()
        onePlaybackStartupReported = false
        _uiState.value = _uiState.value.copy(
            onePlayerOpen = true,
            onePlayerTitle = "${if (state.selectedModuleId == "jav") "JAV" else "LTX"} · $title",
            onePlayerLoading = true,
            onePlayerPaused = false,
            onePlayerMuted = false,
            onePlayerError = "",
            onePlayerPositionMs = 0L,
            onePlayerDurationMs = 0L,
            onePlayerLineIndex = null,
            onePlayerResumeMs = 0,
            onePlayerSpeed = 1f,
            ltxCloudKind = kind,
        )
        val controller = ensureOnePlayer()
        controller.configureSinglePlayback(onePlaybackHeaders, 0)
        controller.setPlaybackSpeed(1f)
        controller.playAround(
            listOf(FlashPlayerEntry(0, oneProxyPlayUrl(onePlaybackCandidates.first(), onePlaybackHeaders))),
            activeId = 0,
            muted = false,
            autoPlay = true,
        )
    }

    /** LTX 详情页手动刷新：重新调用加密 `/api/items/query` 补链并回写目录。 */
    fun onDetailRefresh() {
        val state = _uiState.value
        if (state.selectedModuleId == "one") {
            state.oneDetail?.let { openOneDetail(it.id.toString(), it.modelId) }
            return
        }
        val detail = state.detail ?: return
        openDetail(detail.id, detail.pageUrl, forceRefresh = true)
    }

    fun closeDetail() {
        detailGeneration += 1
        clearJavSources()
        oneRequestId = ""
        oneRequestModel = 0
        ltxCloudJob?.cancel()
        ltxCloudJob = null
        ltxPikPakJob?.cancel()
        ltxPikPakJob = null
        ltxPikPakAuth = null
        onePlaybackIsLtx = false
        detailPlaybackJob?.cancel()
        detailPlaybackJob = null
        genericPlaybackActive = false
        genericPlaybackResourceIndex = -1
        stopOnePlayerEngine(saveResume = true)
        _uiState.value = _uiState.value.copy(
            stage = if (_uiState.value.selectedModuleId.isBlank()) "list" else "module",
            detail = null,
            detailLoading = false,
            detailError = "",
            detailActionMessage = "",
            ltxCloudRunning = false,
            ltxCloudStage = "",
            ltxCloudPercent = 0,
            ltxCloudElapsedMs = 0L,
            ltxCloudError = "",
            ltxCloudKind = "",
            ltxAccountMode = "",
            ltxAccountBusy = false,
            ltxAccountMessage = "",
            ltxCookieDraft = "",
            ltxCookieDraftMasked = "",
            ltxPikPakUserCode = "",
            ltxPikPakVerifyUrl = "",
            ltxPikPakExpiresAt = 0L,
        ).clearedOneDetail()
    }

    private fun prepareDetail(moduleId: String, detail: DiscoverDetail, huangguoAscending: Boolean): DiscoverDetail =
        if (moduleId == "huangguo") {
            detail.copy(resources = HuangguoEpisodes.ordered(detail.resources, huangguoAscending))
        } else {
            detail
        }

    private fun likedFor(moduleId: String, detail: DiscoverDetail?): Boolean {
        if (moduleId != "jav" || detail == null) return false
        return runCatching { javFavorites.isFavorite(detail) }.getOrDefault(false)
    }

    private fun openDetail(itemId: String, url: String, forceRefresh: Boolean = false) {
        val moduleId = _uiState.value.selectedModuleId
        val module = DiscoverModule.fromId(moduleId) ?: return
        if (module.id != "jav" && (javSourcesJob?.isActive == true || _uiState.value.javSources.isNotEmpty())) clearJavSources()
        if (module == DiscoverModule.One) {
            openOneDetail(itemId)
            return
        }
        if (module.id == "huangguo" && huangguoDetailKey != itemId) {
            huangguoDetailKey = itemId
            if (!_uiState.value.huangguoAscending) {
                _uiState.value = _uiState.value.copy(huangguoAscending = true)
            }
        }
        val token = ++detailGeneration
        val detailStartedAt = SystemClock.elapsedRealtime()
        val ltxCookie = if (module.id == "ltx") effectiveLtxCookie().ifBlank { gateCookie }.ifBlank { null } else null
        ltxCloudJob?.cancel()
        ltxCloudJob = null
        stopOnePlayerEngine(saveResume = false)
        genericPlaybackActive = false
        val state = _uiState.value
        val cached = if (forceRefresh) null else runCatching { detailCache.get(module.id, itemId, url) }.getOrNull()
        val cachedDetail = cached?.let { prepareDetail(module.id, it.detail, state.huangguoAscending) }
        val item = state.items.firstOrNull { it.id == itemId }
        val detailCodeHint = if (module.id == "jav" || module.id == "ltxSelect") javCodeFromItem(item) else null
        val reset = state.copy(
            stage = "detail",
            detailLoading = true,
            detailError = "",
            detailActionMessage = "",
            detailLiked = false,
            ltxCloudRunning = false,
            ltxCloudStage = "",
            ltxCloudPercent = 0,
            ltxCloudElapsedMs = 0L,
            ltxCloudError = "",
            ltxCloudKind = "",
            onePlayerOpen = false,
            onePlayerLoading = false,
            onePlayerPaused = false,
            onePlayerError = "",
        )
        if (cached != null) {
            val fresh = System.currentTimeMillis() - cached.savedAtMs <= DiscoverDetailCache.FRESH_MS
            val shownCached = cachedDetail ?: prepareDetail(module.id, cached.detail, state.huangguoAscending)
            _uiState.value = reset.copy(
                detail = shownCached,
                detailLiked = likedFor(module.id, shownCached),
                detailLoading = !fresh,
                detailError = "",
            )
            val cachedImages = listOf(shownCached.coverUrl) + shownCached.blocks.filter { it.kind == "image" }.map { it.value }
            if (cachedImages.any { it.isNotBlank() }) prefetchCovers(cachedImages.filter { it.isNotBlank() })
            viewModelScope.launch(Dispatchers.IO) {
                logger.log("发现详情缓存命中 ${module.id}/$itemId：${cached.detail.resources.size} 个资源 ${SystemClock.elapsedRealtime() - detailStartedAt}ms" + if (fresh) "" else "（后台刷新）")
            }
            if (module.id == "jav") detailCodeHint?.let { startJavSources(itemId, it) }
            if (fresh) return
        } else {
            // 秒开骨架：先展示列表已有的标题/封面/简介，网络返回后原地回填资源，不再整页转圈等待。
            val skeleton = DiscoverDetail(
                id = itemId,
                moduleId = module.id,
                title = item?.title?.ifBlank { "正在加载详情…" } ?: "正在加载详情…",
                subtitle = item?.subtitle.orEmpty(),
                coverUrl = item?.coverUrl.orEmpty(),
                meta = item?.tags?.joinToString(" · ").orEmpty(),
                synopsis = item?.description.orEmpty(),
                pageUrl = url,
                resources = emptyList(),
            )
            _uiState.value = reset.copy(
                detail = skeleton,
                detailLiked = likedFor(module.id, skeleton),
                detailLoading = true,
                detailError = "",
            )
            if (skeleton.coverUrl.isNotBlank()) prefetchCovers(listOf(skeleton.coverUrl))
            if (module.id == "jav") detailCodeHint?.let { startJavSources(itemId, it) }
        }
        viewModelScope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching { repository.detail(module, itemId, url, ltxCookie, detailCodeHint) }
            }
            if (token != detailGeneration) return@launch
            result.onSuccess { detail ->
                runCatching { detailCache.put(module.id, itemId, url, detail) }
                val current = _uiState.value
                val shown = prepareDetail(module.id, detail, current.huangguoAscending)
                _uiState.value = current.copy(
                    detail = shown,
                    detailLiked = likedFor(module.id, shown),
                    detailLoading = false,
                    detailError = "",
                )
                if (module.id == "jav") javCodeFromDetail(shown)?.let { startJavSources(itemId, it) }
                val successImages = listOf(detail.coverUrl) + detail.blocks.filter { it.kind == "image" }.map { it.value }
                if (successImages.any { it.isNotBlank() }) prefetchCovers(successImages.filter { it.isNotBlank() })
                viewModelScope.launch(Dispatchers.IO) {
                    logger.log("发现详情成功 ${module.id}/$itemId：${detail.resources.size} 个资源 ${SystemClock.elapsedRealtime() - detailStartedAt}ms")
                }
            }.onFailure { error ->
                val message = error.message ?: "详情加载失败"
                val current = _uiState.value
                if (cached != null) {
                    _uiState.value = current.copy(
                        detail = cachedDetail ?: cached.detail,
                        detailLiked = likedFor(module.id, cachedDetail ?: cached.detail),
                        detailLoading = false,
                        detailError = "",
                        notice = "详情刷新失败，已保留上次内容：$message",
                    )
                } else {
                    _uiState.value = current.copy(detailLoading = false, detailError = message)
                }
                viewModelScope.launch(Dispatchers.IO) {
                    logger.log("发现详情失败 ${module.id}/$itemId：$message（${SystemClock.elapsedRealtime() - detailStartedAt}ms）")
                }
            }
        }
    }

    private fun javCodeFromItem(item: DiscoverItem?): String? {
        if (item == null) return null
        val candidates = buildList {
            addAll(item.tags)
            add(item.subtitle.substringBefore(" ·"))
        }
        return candidates.map { it.trim() }.firstOrNull { text ->
            text.length in 4..24 && text.any(Char::isLetter) && text.any(Char::isDigit) &&
                text.matches(Regex("""[A-Za-z0-9][A-Za-z0-9._-]*"""))
        }
    }

    private fun prefetchDetails(module: DiscoverModule, items: List<DiscoverItem>, ltxCookie: String?) {
        if (module == DiscoverModule.One) {
            prefetchOneDetails(items)
            return
        }
        // LTX精选 详情需要源站登录 + 磁力 / ed2k 聚合，点开时按需加载，列表阶段不并发预取。
        if (module == DiscoverModule.LtxSelect) return
        if (items.isEmpty()) return
        detailPrefetchJob?.cancel()
        val limit = if (module == DiscoverModule.BuyGua) 4 else 6
        val candidates = items.filter { it.id.isNotBlank() && it.url.isNotBlank() }.take(limit)
        if (candidates.isEmpty()) return
        detailPrefetchJob = viewModelScope.launch(Dispatchers.IO) {
            candidates.chunked(2).forEach { chunk ->
                coroutineScope {
                    chunk.map { item ->
                        async {
                            runCatching {
                                val existing = detailCache.get(module.id, item.id, item.url)
                                if (existing != null && System.currentTimeMillis() - existing.savedAtMs <= DiscoverDetailCache.FRESH_MS) {
                                    return@async
                                }
                                val detail = repository.detail(module, item.id, item.url, ltxCookie, if (module.id == "jav" || module.id == "ltxSelect") javCodeFromItem(item) else null)
                                detailCache.put(module.id, item.id, item.url, detail)
                            }.onFailure { error ->
                                logger.log("详情预取失败 ${module.id}/${item.id}：${error.message ?: "未知错误"}")
                            }
                        }
                    }.awaitAll()
                }
            }
        }
    }

    // ═══════════════════════════════════════════════════════════════════════════════════════
    // 第十八轮：ONE 详情页完整化（全标签/线路测速/剧集/合集/评论/播放）+ ONE 单次播放器闭环
    // ═══════════════════════════════════════════════════════════════════════════════════════

    private fun UiState.clearedOneDetail(): UiState = copy(
        oneDetail = null,
        oneDetailLoading = false,
        oneDetailError = "",
        oneDetailMessage = "",
        oneDetailLiked = false,
        oneDetailLineIndex = null,
        oneLineLatencies = emptyMap(),
        oneTestingLines = false,
        oneSeries = null,
        oneComments = emptyList(),
        oneCommentsExpanded = false,
        oneCommentsPage = 0,
        oneCommentsHasMore = false,
        oneCommentsLoading = false,
        oneCollection = null,
        oneDownloading = false,
        onePlayerOpen = false,
        onePlayerTitle = "",
        onePlayerLoading = false,
        onePlayerPaused = false,
        onePlayerError = "",
        onePlayerPositionMs = 0L,
        onePlayerDurationMs = 0L,
        onePlayerLineIndex = null,
        onePlayerResumeMs = 0,
        onePlayerSpeed = 1f,
    )

    private fun prefetchOneDetails(items: List<DiscoverItem>) {
        val candidates = items.filter { it.id.isNotBlank() }.take(2)
        if (candidates.isEmpty()) return
        detailPrefetchJob?.cancel()
        detailPrefetchJob = viewModelScope.launch(Dispatchers.IO) {
            candidates.chunked(2).forEach { chunk ->
                coroutineScope {
                    chunk.map { item ->
                        async {
                            val fresh = synchronized(oneDetailCache) {
                                oneDetailCache[item.id]?.let { System.currentTimeMillis() - it.second <= DiscoverDetailCache.FRESH_MS } == true
                            }
                            if (fresh) return@async
                            val model = item.group.toIntOrNull() ?: 0
                            runCatching { repository.oneArticleDetail(item.id, model) }.getOrNull()?.let { detail ->
                                synchronized(oneDetailCache) {
                                    oneDetailCache[item.id] = detail to System.currentTimeMillis()
                                    if (oneDetailCache.size > 24) {
                                        val oldest = oneDetailCache.entries.minByOrNull { it.value.second }?.key
                                        if (oldest != null) oneDetailCache.remove(oldest)
                                    }
                                }
                            }
                        }
                    }.awaitAll()
                }
            }
        }
    }

    private fun openOneDetail(itemId: String, modelIdHint: Int = -1) {
        val state = _uiState.value
        val hint = if (modelIdHint >= 0) {
            modelIdHint
        } else {
            state.items.firstOrNull { it.id == itemId }?.group?.toIntOrNull() ?: 0
        }
        stopOnePlayerEngine(saveResume = false)
        genericPlaybackActive = false
        oneRequestId = itemId
        oneRequestModel = hint
        val token = ++detailGeneration
        oneDetailDepsKey = ""
        val cached = synchronized(oneDetailCache) { oneDetailCache[itemId] }
        val cachedFresh = cached != null && System.currentTimeMillis() - cached.second <= DiscoverDetailCache.FRESH_MS
        val item = state.items.firstOrNull { it.id == itemId }
        val skeleton = if (item != null) {
            OneDetail(
                id = itemId.toIntOrNull() ?: 0,
                modelId = hint,
                title = item.title,
                description = item.description,
                coverUrl = item.coverUrl,
                coverUrls = listOfNotNull(item.coverUrl.takeIf { it.isNotBlank() }),
            )
        } else null
        val base = state.copy(
            stage = "detail",
            detail = null,
            detailLoading = false,
            detailError = "",
        ).clearedOneDetail()
        if (cached != null) {
            val detail = cached.first
            _uiState.value = base.copy(
                oneDetail = detail,
                oneDetailLoading = false,
                oneDetailError = "",
                oneDetailMessage = "",
                onePlayerTitle = detail.title,
                onePlayerResumeMs = oneResumePositions[detail.id] ?: 0,
            )
            loadOneDetailDependencies(detail, token)
            scheduleOneLineProbe(detail, token)
            if (cachedFresh) return
        } else if (skeleton != null) {
            // 秒开骨架：先用列表项标题/封面/简介呈现详情页，网络回来后就地回填线路、剧集、评论与合集。
            // 仅兼容覆盖有封面时尽量复用已落盘封面缓存，不再整页空白等待 ONE 接口。
            _uiState.value = base.copy(
                oneDetail = skeleton,
                oneDetailLoading = false,
                oneDetailError = "",
                oneDetailMessage = "正在加载详情…",
                onePlayerTitle = skeleton.title,
                onePlayerResumeMs = oneResumePositions[skeleton.id] ?: 0,
            )
            if (skeleton.coverUrl.isNotBlank()) {
                viewModelScope.launch {
                    coverCache.prefetch(listOf(skeleton.coverUrl), limit = 1, onFile = { notifyCoverReady(it) })
                }
            }
        } else {
            _uiState.value = base.copy(oneDetailLoading = true, oneCommentsLoading = true)
        }
        viewModelScope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching { repository.oneArticleDetail(itemId, hint) }
            }
            if (token != detailGeneration) return@launch
            result.onSuccess { detail ->
                synchronized(oneDetailCache) { oneDetailCache[itemId] = detail to System.currentTimeMillis() }
                _uiState.value = _uiState.value.copy(
                    oneDetail = detail,
                    oneDetailLoading = false,
                    oneDetailError = "",
                    oneDetailMessage = "",
                    onePlayerTitle = detail.title,
                    onePlayerResumeMs = oneResumePositions[detail.id] ?: 0,
                )
                loadOneDetailDependencies(detail, token)
                scheduleOneLineProbe(detail, token)
            }.onFailure { error ->
                val message = error.message ?: "详情加载失败"
                if (cached != null) {
                    _uiState.value = _uiState.value.copy(oneDetailLoading = false, oneDetailMessage = "详情刷新失败，已保留上次内容：$message")
                } else if (skeleton != null && _uiState.value.oneDetail?.id == skeleton.id) {
                    _uiState.value = _uiState.value.copy(
                        oneDetailLoading = false,
                        oneCommentsLoading = false,
                        oneDetailError = "",
                        oneDetailMessage = "详情加载失败：$message",
                    )
                } else {
                    _uiState.value = _uiState.value.copy(
                        oneDetailLoading = false,
                        oneCommentsLoading = false,
                        oneDetailError = message,
                    )
                }
                viewModelScope.launch(Dispatchers.IO) { logger.log("ONE 详情失败 $itemId：$message") }
            }
        }
    }

    private fun scheduleOneLineProbe(detail: OneDetail, token: Int) {
        if (detail.mp4Paths.isEmpty() && detail.hlsPaths.isEmpty()) return
        viewModelScope.launch {
            kernelDelay(650L)
            if (token != detailGeneration || _uiState.value.oneDetail?.id != detail.id) return@launch
            startOneLineProbe(detail, announce = false)
        }
    }

    private suspend fun kernelDelay(ms: Long) {
        kotlinx.coroutines.delay(ms)
    }

    private fun loadOneDetailDependencies(detail: OneDetail, token: Int) {
        val depsKey = "${detail.id}:${detail.seriesId}"
        if (oneDetailDepsKey == depsKey) return
        oneDetailDepsKey = depsKey
        // 详情首屏先渲染与预取封面；评论 / 剧集 / 合集错峰延后，避免同时打满 ONE 客户端与线程池。
        viewModelScope.launch {
            val urls = detail.coverUrls.take(4)
            if (urls.isEmpty()) return@launch
            coverCache.prefetch(urls, limit = 4, onFile = { notifyCoverReady(it) })
        }
        // 剧集章节（延后 450ms）
        if (detail.seriesId > 0) {
            viewModelScope.launch {
                kernelDelay(450L)
                if (token != detailGeneration || _uiState.value.oneDetail?.id != detail.id) return@launch
                val series = withContext(Dispatchers.IO) {
                    runCatching { repository.oneSeriesInfo(detail.seriesId) }.getOrNull()
                }
                if (token != detailGeneration || _uiState.value.oneDetail?.id != detail.id) return@launch
                if (series == null) return@launch
                val thumbs = series.chapters.map { it.thumbUrl }.filter { it.isNotBlank() }.take(12)
                if (thumbs.isNotEmpty()) {
                    coverCache.prefetch(thumbs, limit = 12, onFile = { notifyCoverReady(it) })
                }
                if (token == detailGeneration && _uiState.value.oneDetail?.id == detail.id) {
                    _uiState.value = _uiState.value.copy(oneSeries = series)
                }
            }
        }
        // 评论第一页（延后 180ms）
        viewModelScope.launch {
            kernelDelay(180L)
            if (token != detailGeneration || _uiState.value.oneDetail?.id != detail.id) return@launch
            fetchOneComments(detail.id, page = 1, reset = true, token = token)
        }
        // 合集（延后 1100ms，最多 2 页）
        viewModelScope.launch {
            kernelDelay(1100L)
            if (token != detailGeneration || _uiState.value.oneDetail?.id != detail.id) return@launch
            val bundle = withContext(Dispatchers.IO) {
                runCatching { repository.oneCollection(detail) }.getOrElse { OneCollectionBundle() }
            }
            if (token != detailGeneration || _uiState.value.oneDetail?.id != detail.id) return@launch
            if (bundle.items.isNotEmpty()) {
                val urls = bundle.items.map { it.coverUrl }.filter { it.isNotBlank() }.take(12)
                if (urls.isNotEmpty()) {
                    coverCache.prefetch(urls, limit = 12, onFile = { notifyCoverReady(it) })
                }
            }
            _uiState.value = _uiState.value.copy(oneCollection = bundle)
        }
    }

    private fun fetchOneComments(articleId: Int, page: Int, reset: Boolean, token: Int) {
        val current = _uiState.value
        if (!reset && (current.oneCommentsLoading || !current.oneCommentsHasMore)) return
        _uiState.value = current.copy(oneCommentsLoading = true)
        viewModelScope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching { repository.oneComments(articleId, page, 20) }
            }
            if (token != detailGeneration || _uiState.value.oneDetail?.id != articleId) return@launch
            result.onSuccess { items ->
                val latest = _uiState.value
                val merged = if (reset) {
                    items
                } else {
                    val seen = latest.oneComments.map { it.id }.toHashSet()
                    latest.oneComments + items.filter { seen.add(it.id) }
                }
                val urls = ArrayList<String>()
                for (comment in merged.take(12)) {
                    if (urls.size >= 12) break
                    if (comment.avatarUrl.isNotBlank() && urls.size < 4) urls.add(comment.avatarUrl)
                    for (image in comment.images) {
                        if (urls.size >= 12) break
                        if (image !in urls) urls.add(image)
                    }
                }
                if (urls.isNotEmpty()) {
                    coverCache.prefetch(urls, limit = 12, onFile = { notifyCoverReady(it) })
                }
                if (token != detailGeneration || _uiState.value.oneDetail?.id != articleId) return@launch
                _uiState.value = _uiState.value.copy(
                    oneComments = merged,
                    oneCommentsPage = page,
                    oneCommentsHasMore = items.size >= 20,
                    oneCommentsLoading = false,
                )
            }.onFailure { error ->
                if (token != detailGeneration || _uiState.value.oneDetail?.id != articleId) return@launch
                _uiState.value = _uiState.value.copy(
                    oneCommentsLoading = false,
                    oneDetailMessage = "评论加载失败：${error.message ?: "未知错误"}",
                )
            }
        }
    }

    fun onOneDetailLike() {
        val state = _uiState.value
        if (state.stage != "detail" || state.oneDetail == null) return
        _uiState.value = state.copy(oneDetailLiked = !state.oneDetailLiked)
    }

    fun onOneDetailLine(index: Int) {
        val state = _uiState.value
        if (state.stage != "detail" || state.oneDetail == null || index < 0) return
        _uiState.value = state.copy(
            oneDetailLineIndex = index,
            oneDetailMessage = "已选择线路 ${index + 1}",
        )
    }

    fun onOneDetailAutoLine() {
        val state = _uiState.value
        if (state.stage != "detail" || state.oneDetail == null) return
        _uiState.value = state.copy(oneDetailLineIndex = null, oneDetailMessage = "自动选择最快线路")
    }

    fun onOneDetailTestLines() {
        val detail = _uiState.value.oneDetail ?: return
        startOneLineProbe(detail, announce = true)
    }

    /** 自动/手动测速共用：详情打开后自动跑一轮（对齐 Swift `.task`），失败静默不打扰阅读。 */
    private fun startOneLineProbe(detail: OneDetail, announce: Boolean) {
        val state = _uiState.value
        if (state.oneTestingLines) return
        if (!announce) {
            val hasVideo = detail.mp4Paths.isNotEmpty() || detail.hlsPaths.isNotEmpty()
            if (!hasVideo || repository.oneLineHosts().isEmpty()) return
        }
        _uiState.value = state.copy(
            oneTestingLines = true,
            oneDetailMessage = if (announce) "正在测试线路速度…" else state.oneDetailMessage,
        )
        val allowHls = state.oneHlsPlayback
        viewModelScope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching { repository.oneTestLineLatencies(detail, allowHls, 2500) }
            }
            if (_uiState.value.oneDetail?.id != detail.id) return@launch
            result.onSuccess { latencies ->
                val current = _uiState.value
                val successMessage = if (latencies.isEmpty()) "暂无可用线路" else "测速完成，${latencies.size} 条线路有响应"
                _uiState.value = current.copy(
                    oneTestingLines = false,
                    oneLineLatencies = latencies,
                    oneDetailMessage = when {
                        announce -> successMessage
                        current.oneDetailMessage.startsWith("正在测试线路速度") -> ""
                        else -> current.oneDetailMessage
                    },
                )
            }.onFailure { error ->
                if (_uiState.value.oneDetail?.id != detail.id) return@launch
                if (!announce) {
                    _uiState.value = _uiState.value.copy(oneTestingLines = false)
                    return@launch
                }
                _uiState.value = _uiState.value.copy(
                    oneTestingLines = false,
                    oneDetailMessage = "测速失败：${error.message ?: "未知错误"}",
                )
            }
        }
    }

    /** 未手动指定线路时按实测延迟选最快（对齐 Swift `effectiveLine = selectedLine ?? bestLine`）。 */
    private fun oneBestLineIndex(state: UiState = _uiState.value): Int? {
        if (state.oneLineLatencies.isEmpty()) return null
        val count = repository.oneLineHosts().size
        return state.oneLineLatencies.entries
            .filter { it.key in 0 until count && it.value > 0 }
            .minByOrNull { it.value }
            ?.key
    }

    fun onOneDetailChapter(index: Int) {
        val state = _uiState.value
        val detail = state.oneDetail ?: return
        val chapter = state.oneSeries?.chapters?.getOrNull(index) ?: return
        if (chapter.id == detail.id) {
            _uiState.value = state.copy(oneDetailMessage = "当前正在浏览这一话")
            return
        }
        openOneDetail(chapter.id.toString(), detail.modelId)
    }

    fun onOneDetailCollection(index: Int) {
        val state = _uiState.value
        val detail = state.oneDetail ?: return
        val item = state.oneCollection?.items?.getOrNull(index) ?: return
        if (item.id == detail.id.toString()) {
            _uiState.value = state.copy(oneDetailMessage = "当前正在浏览该条目")
            return
        }
        openOneDetail(item.id, item.modelId)
    }

    fun onOneDetailCommentsToggle() {
        val state = _uiState.value
        if (state.stage != "detail" || state.oneDetail == null) return
        val expanded = !state.oneCommentsExpanded
        _uiState.value = state.copy(oneCommentsExpanded = expanded)
        if (expanded && state.oneComments.isEmpty() && !state.oneCommentsLoading && state.oneCommentsPage == 0) {
            fetchOneComments(state.oneDetail.id, page = 1, reset = true, token = detailGeneration)
        }
    }

    fun onOneDetailCommentsMore() {
        val state = _uiState.value
        val detail = state.oneDetail ?: return
        if (!state.oneCommentsHasMore || state.oneCommentsLoading || state.oneCommentsExpanded.not()) return
        fetchOneComments(detail.id, page = state.oneCommentsPage + 1, reset = false, token = detailGeneration)
    }

    fun onOneDetailDownload() {
        val state = _uiState.value
        val detail = state.oneDetail ?: return
        if (state.oneDownloading) return
        if (detail.mp4Paths.isEmpty()) {
            _uiState.value = state.copy(oneDetailMessage = "这条内容没有可下载的 MP4 地址")
            return
        }
        val lineIndex = state.oneDetailLineIndex ?: oneBestLineIndex(state)
        val allowHls = state.oneHlsPlayback
        _uiState.value = state.copy(oneDownloading = true, oneDetailMessage = "正在准备下载…")
        viewModelScope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    val plan = repository.onePlaybackPlan(detail, lineIndex, allowHls)
                    val url = plan.preferredMp4 ?: throw IllegalStateException("这条内容没有可下载的 MP4 地址")
                    val directory = MomStoragePaths.downloadDir(MomStorage.momRoot(context))
                    val safeName = detail.title
                        .replace(Regex("[\\\\/:*?\"<>|\\p{Cntrl}]"), "_")
                        .trim()
                        .take(80)
                        .ifEmpty { "one-video" }
                    val target = File(directory, "$safeName.mp4")
                    GoSpeedDownloadEngine.download(url, plan.headers, directory, target, 30_000)
                }
            }
            if (_uiState.value.oneDetail?.id != detail.id) return@launch
            result.onSuccess { path ->
                _uiState.value = _uiState.value.copy(
                    oneDownloading = false,
                    oneDetailMessage = "已下载到本地下载文件夹：${path.substringAfterLast('/')}",
                )
            }.onFailure { error ->
                _uiState.value = _uiState.value.copy(
                    oneDownloading = false,
                    oneDetailMessage = "下载失败：${error.message ?: "未知错误"}",
                )
            }
        }
    }

    /** 买瓜正文视频下载：GoSpeed 下载到本地下载文件夹（对齐 BuyGuaDetailView 下载按钮）。 */
    fun onBuyGuaDownload() {
        val state = _uiState.value
        val detail = state.detail ?: return
        if (state.stage != "detail" || detail.moduleId != "buygua") return
        if (state.detailActionMessage.startsWith("正在准备下载") || state.detailActionMessage.startsWith("正在下载")) return
        val videoId = detail.blocks.firstOrNull { it.kind == "video" }?.value.orEmpty()
        val resource = detail.resources.firstOrNull { it.kind.lowercase(Locale.ROOT) == "video" && it.url.startsWith("http", true) }
            ?: detail.resources.firstOrNull { it.url.contains(".mp4", true) || it.url.contains(".m3u8", true) }
        if (resource == null && videoId.isBlank()) {
            _uiState.value = state.copy(detailActionMessage = "这条内容没有可下载的视频地址")
            return
        }
        _uiState.value = state.copy(detailActionMessage = "正在准备下载视频…")
        val headers = LinkedHashMap<String, String>()
        if (detail.pageUrl.startsWith("http")) {
            headers["Referer"] = detail.pageUrl
            runCatching { java.net.URI(detail.pageUrl) }.getOrNull()?.let { "${it.scheme}://${it.host}" }?.let {
                headers["Origin"] = it
            }
        }
        headers["User-Agent"] = BuyGuaSource.UA
        viewModelScope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    var downloadUrl = resource?.url?.trim().orEmpty()
                    if (!downloadUrl.startsWith("http", true)) {
                        downloadUrl = repository.buyguaVideo(detail.pageUrl, videoId)
                    }
                    val directory = MomStoragePaths.downloadDir(MomStorage.momRoot(context))
                    val safeName = detail.title
                        .replace(Regex("""[\\/:*?"<>|\p{Cntrl}]"""), "_")
                        .trim()
                        .take(80)
                        .ifEmpty { "buygua-video" }
                    val target = File(directory, "$safeName.mp4")
                    GoSpeedDownloadEngine.download(downloadUrl, headers, directory, target, 30_000)
                }
            }
            if (_uiState.value.detail?.id != detail.id) return@launch
            result.onSuccess { path ->
                _uiState.value = _uiState.value.copy(
                    detailActionMessage = "视频已下载到本地下载文件夹：${path.substringAfterLast('/')}",
                    notice = "视频已下载到本地下载文件夹",
                )
            }.onFailure { error ->
                _uiState.value = _uiState.value.copy(
                    detailActionMessage = "下载失败：${error.message ?: "未知错误"}",
                )
            }
        }
    }

    /** 通用详情资源应用内播放（黄果/买瓜/JAV 等）：返回 true 表示已接管，不再外部跳转浏览器。 */
    fun onDetailResource(index: Int): Boolean {
        val state = _uiState.value
        val detail = state.detail
        if (state.stage != "detail" || detail == null) return false
        val resource = detail.resources.getOrNull(index) ?: return false
        val url = resource.url.trim()
        val kind = resource.kind.lowercase(Locale.ROOT)
        logger.log("详情资源点击：module=${detail.moduleId} id=${detail.id} #$index label=${resource.label} kind=$kind urlEmpty=${url.isEmpty()}")
        if (kind == "web" || kind == "link" || kind == "image" || kind == "magnet" || kind == "ed2k") {
            logger.log("详情资源交给复制/外链：label=${resource.label} kind=$kind")
            return false
        }
        if (url.startsWith("magnet:", true) || url.startsWith("ed2k:", true)) {
            logger.log("详情资源交给复制/外链：label=${resource.label} 协议=${url.substringBefore(':')}")
            return false
        }
        if (detail.moduleId == "ltxSelect" && url.startsWith("ltxselect://")) {
            var code = detail.tags.firstOrNull { tag ->
                tag.matches(Regex("""[A-Za-z0-9][A-Za-z0-9._-]{2,23}""")) && tag.any(Char::isDigit) && tag.any(Char::isLetter)
            }.orEmpty().trim()
            if (code.isBlank()) code = javCodeFromItem(state.items.firstOrNull { it.id == detail.id }) ?: detail.subtitle.substringBefore(" ").trim()
            if (code.isBlank()) {
                logger.log("LTX精选播放未发起：workId=${detail.id} 缺少番号")
                return false
            }
            logger.log("LTX精选播放解析开始：workId=${detail.id} code=$code")
            startGenericResolution(index, detail, detail.title, autoNext = false) {
                val playback = repository.ltxSelectPlayback(detail.id, code)
                val lease = JavPlaybackGateway.lease(playback.url, playback.headers)
                JavPlaybackGateway.prewarm(playback.url, playback.headers)
                if (lease != null) listOf(lease.url) to emptyMap() else listOf(playback.url) to playback.headers
            }
            return true
        }
        if (detail.moduleId == "buygua" && kind == "video") {
            val videoId = detail.blocks.firstOrNull { it.kind == "video" }?.value.orEmpty()
            if (url.isEmpty() && videoId.isBlank()) {
                logger.log("买瓜播放未发起：detailId=${detail.id} 资源地址与 videoId 均为空")
                return false
            }
            logger.log("买瓜播放解析开始：detailId=${detail.id} videoId=$videoId urlEmpty=${url.isEmpty()} page=${playbackHost(detail.pageUrl)}")
            val headers = LinkedHashMap<String, String>()
            if (detail.pageUrl.startsWith("http")) {
                headers["Referer"] = detail.pageUrl
                runCatching { java.net.URI(detail.pageUrl) }.getOrNull()?.let { "${it.scheme}://${it.host}" }?.let {
                    headers["Origin"] = it
                }
            }
            headers["User-Agent"] = BuyGuaSource.UA
            startGenericResolution(index, detail, detail.title, autoNext = false) {
                val playUrl = if (url.startsWith("http", true)) url else repository.buyguaVideo(detail.pageUrl, videoId)
                listOf(playUrl) to headers
            }
            return true
        }
        if (url.isEmpty()) {
            logger.log("详情资源未接管：module=${detail.moduleId} id=${detail.id} label=${resource.label} kind=$kind URL 为空")
            return false
        }
        if (detail.moduleId == "huangguo" || url.startsWith("huangguo://") || detail.id.matches(Regex("\\d+"))) {
            if (detail.moduleId == "huangguo") {
                val videoId = when {
                    url.startsWith("huangguo://") -> url.removePrefix("huangguo://video/").substringBefore('/').substringBefore('?').ifBlank { detail.id }
                    url.contains("video=") -> url.substringAfter("video=").substringBefore('&').ifBlank { detail.id }
                    else -> detail.id
                }
                val episode = when {
                    url.startsWith("huangguo://video/") -> url.substringAfterLast('/').substringBefore('?').toIntOrNull()
                    url.contains("ep=") -> url.substringAfter("ep=").substringBefore('&').toIntOrNull()
                    else -> Regex("""第\s*(\d+)\s*集""").find(resource.label)?.groupValues?.getOrNull(1)?.toIntOrNull()
                } ?: 1
                if (videoId.isBlank() || episode <= 0) {
                    logger.log("黄果播放未发起：videoId=$videoId episode=$episode")
                    return false
                }
                val title = if (detail.resources.size > 1) "${detail.title} · 第 $episode 集" else detail.title
                logger.log("黄果播放解析开始：videoId=$videoId episode=$episode title=$title")
                startGenericResolution(index, detail, title, autoNext = state.huangguoAutoNext) {
                    val activeLine = runCatching { repository.huangguoActiveLine() }.getOrDefault(HuangguoSource.DEFAULT_LINE)
                        .trim().trimEnd('/').ifBlank { HuangguoSource.DEFAULT_LINE }
                    val playUrl = repository.huangguoPlayback(videoId, episode)
                    listOf(playUrl) to mapOf(
                        "User-Agent" to HuangguoSource.UA,
                        "Referer" to "$activeLine/",
                        "Origin" to activeLine,
                    )
                }
                return true
            }
        }
        if (url.startsWith(JavPlaybackSource.PLAY_SCHEME)) {
            val code = url.removePrefix(JavPlaybackSource.PLAY_SCHEME)
            logger.log("JAV 播放解析开始：code=$code title=${detail.title}")
            val selectedSource = state.javSelectedSource
            if (state.javAutoDetecting && javPlaybacks[selectedSource] == null) {
                _uiState.value = state.copy(notice = "正在探测 JavPlayPro / 123AV / JavDay / Jable 可用性…")
                return true
            }
            startGenericResolution(index, detail, detail.title, autoNext = false) {
                val playback = javPlaybacks[selectedSource] ?: repository.javPlayback(code, selectedSource)
                playback.variants.take(2).forEach { JavPlaybackGateway.prewarm(it.url, it.headers) }
                val leased = playback.variants.mapNotNull { variant ->
                    JavPlaybackGateway.lease(variant.url, variant.headers)?.url
                }
                if (leased.isNotEmpty()) leased to emptyMap() else playback.candidates to playback.headers
            }
            return true
        }
        if (kind == "video" || kind == "episode" || looksLikePlayableUrl(url)) {
            logger.log("通用资源播放：module=${detail.moduleId} id=${detail.id} kind=$kind host=${playbackHost(url)}")
            val headers = LinkedHashMap<String, String>()
            if (detail.pageUrl.startsWith("http")) {
                headers["Referer"] = detail.pageUrl
                runCatching { java.net.URI(detail.pageUrl).let { "${it.scheme}://${it.host}" } }.getOrNull()?.let {
                    headers["Origin"] = it
                }
            }
            if (detail.moduleId == "buygua") headers["User-Agent"] = BuyGuaSource.UA
            overrideGenericPlayback(
                index, detail.title, listOf(url), headers,
                autoNext = detail.moduleId == "huangguo" && state.huangguoAutoNext
            )
            return true
        }
        logger.log("详情资源未接管：module=${detail.moduleId} id=${detail.id} label=${resource.label} kind=$kind url=${playbackHost(url)}")
        return false
    }

    private fun playbackHost(url: String): String = runCatching {
        val uri = java.net.URI(url.trim())
        if (!uri.host.isNullOrBlank()) uri.host else url.trim().take(96)
    }.getOrDefault("无效地址")

    private fun looksLikePlayableUrl(url: String): Boolean {
        val lower = url.lowercase(Locale.ROOT)
        if (!lower.startsWith("http://") && !lower.startsWith("https://")) return false
        return lower.contains(".m3u8") || lower.contains(".mp4") || lower.contains(".flv") || lower.contains("/hls/")
    }

    private fun startGenericResolution(
        index: Int,
        detail: DiscoverDetail,
        title: String,
        autoNext: Boolean,
        resolve: () -> Pair<List<String>, Map<String, String>>,
    ) {
        detailPlaybackJob?.cancel()
        stopOnePlayerEngine(saveResume = false)
        genericPlaybackActive = true
        genericPlaybackResourceIndex = index
        genericPlaybackTitle = title
        genericPlaybackAutoNext = autoNext
        onePlaybackIsLtx = false
        val gen = ++onePlaybackGeneration
        _uiState.value = _uiState.value.copy(
            onePlayerOpen = true,
            onePlayerTitle = title,
            onePlayerLoading = true,
            onePlayerPaused = false,
            onePlayerError = "",
            onePlayerPositionMs = 0L,
            onePlayerDurationMs = 0L,
            onePlayerLineIndex = null,
            onePlayerResumeMs = 0,
            onePlayerSpeed = 1f,
            oneDetailMessage = "正在解析播放地址…",
        )
        detailPlaybackJob = viewModelScope.launch {
            val result = withContext(Dispatchers.IO) { runCatching(resolve) }
            if (gen != onePlaybackGeneration || !genericPlaybackActive) {
                logger.log("播放解析结果已丢弃（过期或已退出）：title=$title gen=$gen")
                return@launch
            }
            result.onSuccess { (candidates, headers) ->
                val playable = candidates.map { it.trim() }.filter { it.startsWith("http://") || it.startsWith("https://") }.distinct()
                if (playable.isEmpty()) {
                    logger.log("播放解析结果为空：title=$title 返回${candidates.size}条均非 http(s)")
                    _uiState.value = _uiState.value.copy(
                        onePlayerLoading = false,
                        onePlayerPaused = true,
                        onePlayerError = "当前资源没有可用播放地址",
                    )
                    return@launch
                }
                logger.log("播放解析成功：title=$title 候选${playable.size}条 首条=${playbackHost(playable.first())}")
                beginGenericCandidates(gen, playable, headers)
            }.onFailure { error ->
                logger.log("播放解析失败：title=$title err=${error.message ?: error.javaClass.simpleName}")
                _uiState.value = _uiState.value.copy(
                    onePlayerLoading = false,
                    onePlayerPaused = true,
                    onePlayerError = error.message ?: "播放地址解析失败",
                )
            }
        }
    }

    private fun overrideGenericPlayback(
        index: Int,
        title: String,
        candidates: List<String>,
        headers: Map<String, String>,
        autoNext: Boolean,
    ) {
        detailPlaybackJob?.cancel()
        stopOnePlayerEngine(saveResume = false)
        genericPlaybackActive = true
        genericPlaybackResourceIndex = index
        genericPlaybackTitle = title
        genericPlaybackAutoNext = autoNext
        onePlaybackIsLtx = false
        val gen = ++onePlaybackGeneration
        _uiState.value = _uiState.value.copy(
            onePlayerOpen = true,
            onePlayerTitle = title,
            onePlayerLoading = true,
            onePlayerPaused = false,
            onePlayerError = "",
            onePlayerPositionMs = 0L,
            onePlayerDurationMs = 0L,
            onePlayerLineIndex = null,
            onePlayerResumeMs = 0,
            onePlayerSpeed = 1f,
            oneDetailMessage = "准备中…",
        )
        beginGenericCandidates(gen, candidates, headers)
    }

    private fun beginGenericCandidates(gen: Int, candidates: List<String>, headers: Map<String, String>) {
        if (gen != onePlaybackGeneration || !genericPlaybackActive) return
        onePlaybackCandidates = candidates
        onePlaybackCursor = 0
        onePlaybackHeaders = headers
        logger.log("播放开始：${genericPlaybackTitle.ifBlank { _uiState.value.onePlayerTitle }} 候选${candidates.size}条 首条=${playbackHost(candidates.first())}")
        onePlaybackStartedAt = SystemClock.elapsedRealtime()
        onePlaybackStartupReported = false
        oneLastPositionMs = 0
        oneLastDurationMs = 0
        _uiState.value = _uiState.value.copy(
            onePlayerLoading = true,
            onePlayerError = "",
            onePlayerPaused = false,
            oneDetailMessage = "准备中…",
        )
        val controller = ensureOnePlayer()
        val state = _uiState.value
        controller.configureSinglePlayback(headers, 0)
        controller.setPlaybackSpeed(state.onePlayerSpeed)
        controller.playAround(
            listOf(FlashPlayerEntry(0, oneProxyPlayUrl(candidates.first(), headers))),
            activeId = 0,
            muted = state.onePlayerMuted,
            autoPlay = true,
        )
    }

    /** JAV 四源面板：逐源状态、去重清晰度、手动选择与同源播放。 */
    fun onDetailSource() {
        val state = _uiState.value
        if (state.stage != "detail" || state.selectedModuleId != "jav") return
        _uiState.value = state.copy(javSourcePanelOpen = true)
        val detail = state.detail ?: return
        val code = javCodeFromDetail(detail)
        if (state.javSources.isEmpty() && !code.isNullOrBlank()) startJavSources(detail.id, code)
    }

    fun onJavSourcePanelClose() {
        if (!_uiState.value.javSourcePanelOpen) return
        _uiState.value = _uiState.value.copy(javSourcePanelOpen = false)
    }

    fun onJavSourceSelected(sourceId: String) {
        val state = _uiState.value
        if (state.stage != "detail" || state.selectedModuleId != "jav") return
        val playback = javPlaybacks[sourceId] ?: return
        if (playback.variants.isEmpty()) return
        javManuallySelected = true
        javDidSelectSource = true
        _uiState.value = state.copy(
            javSelectedSource = sourceId,
            javSourcePanelOpen = false,
            javAutoDetecting = false,
        )
        publishJavSources()
    }

    private fun javCodeFromDetail(detail: DiscoverDetail): String? {
        detail.resources.firstOrNull { it.url.startsWith(JavPlaybackSource.PLAY_SCHEME) }?.let {
            return JavPlaybackSource.normalizeCode(it.url.removePrefix(JavPlaybackSource.PLAY_SCHEME))
        }
        val candidates = buildList {
            add(detail.subtitle.substringBefore(" ·").removePrefix("JAV").trim())
            addAll(detail.tags)
            add(detail.id)
        }
        return candidates.map { JavPlaybackSource.normalizeCode(it) }.firstOrNull {
            it.length in 4..24 && it.any(Char::isLetter) && it.any(Char::isDigit)
        }
    }

    private fun clearJavSources() {
        javSourceGeneration += 1
        javSourcesJob?.cancel()
        javSourcesJob = null
        javSourceCode = ""
        javSourceDetailId = ""
        javDidSelectSource = false
        javManuallySelected = false
        javPlaybacks.clear()
        javLoadingSources.clear()
        javSourceErrors.clear()
        javQualityProbing.clear()
        _uiState.value = _uiState.value.copy(
            javSources = emptyList(),
            javSourcePanelOpen = false,
            javSelectedSource = "javplaypro",
            javAutoDetecting = false,
        )
    }

    private fun startJavSources(detailId: String, rawCode: String, force: Boolean = false) {
        val code = JavPlaybackSource.normalizeCode(rawCode)
        if (code.isEmpty()) return
        if (!force && javSourceDetailId == detailId && javSourceCode == code &&
            (javSourcesJob?.isActive == true || javPlaybacks.isNotEmpty())
        ) return
        javSourceGeneration += 1
        val generation = javSourceGeneration
        javSourcesJob?.cancel()
        javSourceCode = code
        javSourceDetailId = detailId
        javDidSelectSource = false
        javManuallySelected = false
        javPlaybacks.clear()
        javSourceErrors.clear()
        javQualityProbing.clear()
        javLoadingSources.clear()
        javLoadingSources.addAll(JavPlaybackSource.primarySources.map { it.id })
        _uiState.value = _uiState.value.copy(
            javSelectedSource = "javplaypro",
            javAutoDetecting = true,
        )
        publishJavSources()
        javSourcesJob = viewModelScope.launch {
            coroutineScope {
                JavPlaybackSource.primarySources.map { spec ->
                    async {
                        val result = withContext(Dispatchers.IO) {
                            runCatching { repository.javPlayback(code, spec.id) }
                        }
                        if (generation != javSourceGeneration || javSourceDetailId != detailId) return@async
                        javLoadingSources.remove(spec.id)
                        result.onSuccess { playback ->
                            if (playback.variants.isEmpty()) {
                                javSourceErrors[spec.id] = "${spec.title} 没有可播放的正片资源"
                            } else {
                                javPlaybacks[spec.id] = playback
                                javSourceErrors.remove(spec.id)
                                if (playback.variants.any { it.quality == "未知" }) javQualityProbing.add(spec.id)
                            }
                            chooseAutomaticJavSource()
                            publishJavSources()
                            if (playback.variants.isNotEmpty() && spec.id in javQualityProbing) {
                                val probed = probeJavQualities(playback)
                                if (generation != javSourceGeneration || javSourceDetailId != detailId) return@async
                                javQualityProbing.remove(spec.id)
                                val latest = javPlaybacks[spec.id]
                                if (latest != null && latest.candidates == playback.candidates) {
                                    javPlaybacks[spec.id] = probed
                                    publishJavSources()
                                }
                            }
                        }.onFailure { error ->
                            if (error is CancellationException) throw error
                            javSourceErrors[spec.id] = error.message ?: "${spec.title} 解析失败"
                            chooseAutomaticJavSource()
                            publishJavSources()
                        }
                    }
                }.awaitAll()
            }
            if (generation != javSourceGeneration) return@launch
            if (!javDidSelectSource && javLoadingSources.isEmpty()) {
                javDidSelectSource = true
                _uiState.value = _uiState.value.copy(javAutoDetecting = false)
                publishJavSources()
            }
        }
    }

    private suspend fun probeJavQualities(playback: JavPlaybackSource.Playback): JavPlaybackSource.Playback {
        if (playback.variants.none { it.quality == "未知" }) return playback
        return withContext(Dispatchers.IO) {
            coroutineScope {
                val updated = playback.variants.map { variant ->
                    if (variant.quality != "未知") return@map async { variant }
                    async {
                        val measured = javQualityPermits.withPermit {
                            runCatching {
                                JavQualityProbe.probeStream(
                                    variant.url, variant.kind, variant.container, variant.headers, timeoutMs = 6_000,
                                )
                            }.getOrNull()
                        }
                        if (measured.isNullOrBlank() || measured == "自动") variant else variant.copy(quality = measured)
                    }
                }.awaitAll()
                playback.copy(variants = updated)
            }
        }
    }

    private fun chooseAutomaticJavSource() {
        if (javDidSelectSource || javManuallySelected) return
        val chosen = JavPlaybackSource.automaticSource(javLoadingSources, javPlaybacks.keys)
        if (chosen != null) {
            javDidSelectSource = true
            _uiState.value = _uiState.value.copy(javSelectedSource = chosen, javAutoDetecting = false)
        } else if (javLoadingSources.isEmpty()) {
            javDidSelectSource = true
            _uiState.value = _uiState.value.copy(javAutoDetecting = false)
        } else {
            _uiState.value = _uiState.value.copy(javAutoDetecting = true)
        }
    }

    private fun publishJavSources() {
        val selected = _uiState.value.javSelectedSource
        val rows = JavPlaybackSource.primarySources.map { spec ->
            val playback = javPlaybacks[spec.id]
            val loading = spec.id in javLoadingSources
            val error = javSourceErrors[spec.id].orEmpty()
            val qualities = playback?.variants?.map {
                when {
                    it.quality.isNotBlank() && it.quality != "自动" -> it.quality
                    spec.id in javQualityProbing -> "探测中…"
                    else -> "未知"
                }
            }?.distinct().orEmpty()
            JavSourceUiState(
                id = spec.id,
                title = spec.title,
                detail = spec.detail,
                loading = loading,
                available = playback?.variants?.isNotEmpty() == true,
                message = when {
                    loading -> "检测中…"
                    playback?.variants?.isNotEmpty() == true -> "可用 · ${playback.variants.size} 条线路"
                    error.isNotBlank() -> error
                    else -> "未返回可播放的正片线路"
                },
                qualities = qualities,
                probingQuality = spec.id in javQualityProbing,
                selected = javDidSelectSource && selected == spec.id && playback?.variants?.isNotEmpty() == true,
            )
        }
        _uiState.value = _uiState.value.copy(javSources = rows)
    }

    /** 详情页「磁力 / 链接」圆钮：提示下方即有可复制链接列表。 */
    fun onDetailMagnet() {
        _uiState.value = _uiState.value.copy(notice = "磁力 / ed2k 链接列在页面下方，点按整行即可复制")
    }

    fun onDetailLike() {
        val state = _uiState.value
        val detail = state.detail ?: return
        if (state.stage != "detail") return
        if (detail.moduleId == "jav") {
            val liked = runCatching { javFavorites.toggle(detail) }.getOrElse { !state.detailLiked }
            _uiState.value = state.copy(
                detailLiked = liked,
                notice = if (liked) "已喜欢 ${detail.title}" else "已取消喜欢 ${detail.title}",
            )
            return
        }
        val liked = !state.detailLiked
        _uiState.value = state.copy(detailLiked = liked, notice = if (liked) "已加入收藏" else "已取消收藏")
    }

    /** 黄果短剧详情齿轮菜单：切换选集正序/倒序（仅内存，默认正序，与上游 toggleEpisodeOrder 一致）。 */
    fun onHuangguoEpisodeOrder() {
        val state = _uiState.value
        val next = !state.huangguoAscending
        val detail = state.detail
        val updated = if (detail?.moduleId == "huangguo") {
            detail.copy(resources = HuangguoEpisodes.ordered(detail.resources, next))
        } else {
            detail
        }
        _uiState.value = state.copy(
            huangguoAscending = next,
            detail = updated,
            notice = if (next) "选集顺序：正序" else "选集顺序：倒序",
        )
    }

    /** 黄果短剧详情齿轮菜单：切换自动下一集并持久化到 PeachHuangguo.autoNext。 */
    fun onHuangguoAutoNext() {
        val state = _uiState.value
        val next = !state.huangguoAutoNext
        runCatching {
            context.getSharedPreferences(HuangguoEpisodes.PREFS_NAME, Context.MODE_PRIVATE)
                .edit()
                .putBoolean(HuangguoEpisodes.AUTO_NEXT_KEY, next)
                .apply()
        }
        _uiState.value = state.copy(
            huangguoAutoNext = next,
            notice = if (next) "自动下一集：开" else "自动下一集：关",
        )
    }

    // ── ONE 单次播放器（复用快闪已自证的 MediaPlayer + 离屏 EGL 帧通路；不循环、不预热相邻视频） ──

    private fun ensureOnePlayer(): VideoPlaybackController {
        // 快闪页继续固定系统 MediaPlayer；ONE 播放器按设置页「播放内核」选择 ExoPlayer / MPV，
        // MPV 仅在 arm64-v8a 且随包 libmpv/libplayer 存在时启用，否则静默回退系统播放器。
        val desired = PlaybackKernelPrefs.read(context)
        val effectiveKernel = when (desired.kernel) {
            PlaybackKernel.Mpv -> if (PlaybackKernelPrefs.isMpvBundled(context)) PlaybackKernel.Mpv else PlaybackKernel.System
            else -> desired.kernel
        }
        if (desired.kernel == PlaybackKernel.Mpv && effectiveKernel == PlaybackKernel.System) {
            logger.log("MPV 内核不可用（仅随包 arm64-v8a），已回退系统播放器")
        }
        onePlayer?.let { existing ->
            val sameBackend = onePlayerKernel == effectiveKernel
            val sameHwdec = effectiveKernel != PlaybackKernel.Mpv || onePlayerMpvHwdec == desired.mpvHwdec
            if (sameBackend && sameHwdec) return existing
            runCatching { existing.release() }
            onePlayer = null
        }
        val onFrameCb: (Int, Int, Int, ByteArray) -> Unit = frame@{ _, width, height, rgba ->
            val frameState = _uiState.value
            if (frameState.onePlayerOpen) {
                // 播放健康：起播 2.5 秒后仍持续纯黑（约 48 帧 ≈ 1.6 秒）判定黑屏，仅在同源候选中切换。
                val luma = VideoHealthInspector.luminanceOf(rgba)
                if (!frameState.onePlayerPaused && !frameState.onePlayerLoading && oneLastPositionMs > 2500 && luma >= 0.0) {
                    if (luma < 5.0) {
                        oneBlackFrameStreak += 1
                        if (oneBlackFrameStreak >= 48) {
                            oneBlackFrameStreak = 0
                            oneVideoHealth = "异常：持续黑屏"
                            publishOnePlayerLive()
                            viewModelScope.launch {
                                handleOnePlaybackError("播放健康检查：画面持续黑屏，已尝试同源备用线路")
                            }
                        }
                    } else {
                        oneBlackFrameStreak = 0
                        if (oneVideoHealth == "检测中") oneVideoHealth = "正常"
                    }
                }
                oneFrameListener?.invoke(width, height, rgba)
            }
        }
        val onPreparedCb: (Int, Int, Int, Int) -> Unit = prepared@{ _, durationMs, width, height ->
            if (!_uiState.value.onePlayerOpen) return@prepared
            oneLastDurationMs = durationMs.coerceAtLeast(0)
            if (width > 0 && height > 0) {
                oneVideoWidth = width
                oneVideoHeight = height
            }
            val state = _uiState.value
            if (!onePlaybackStartupReported) {
                onePlaybackStartupReported = true
                val elapsed = (SystemClock.elapsedRealtime() - onePlaybackStartedAt).coerceAtLeast(0L)
                val message = when {
                    state.oneShowStartupDuration -> "起播耗时 ${elapsed} ms"
                    state.oneFastStart -> "快速起播已启用 · ${elapsed} ms"
                    else -> ""
                }
                _uiState.value = state.copy(
                    onePlayerLoading = false,
                    onePlayerError = "",
                    onePlayerDurationMs = oneLastDurationMs.toLong(),
                    onePlayerPaused = state.onePlayerPaused,
                    onePlayerPositionMs = oneLastPositionMs.toLong(),
                    oneDetailMessage = message.ifEmpty { state.oneDetailMessage },
                )
            } else {
                _uiState.value = state.copy(
                    onePlayerLoading = false,
                    onePlayerDurationMs = oneLastDurationMs.toLong(),
                )
            }
            if (state.onePlayerTitle.isNotBlank() && oneSubtitleKey != state.onePlayerTitle) {
                prepareOnePlayerSubtitles(state.onePlayerTitle)
            }
            oneProgressListener?.invoke(
                oneLastPositionMs.toLong(),
                oneLastDurationMs.toLong(),
                _uiState.value.onePlayerPaused,
            )
            val healthUrl = onePlaybackCandidates.getOrNull(onePlaybackCursor).orEmpty()
            if (healthUrl.isNotBlank() && oneHealthTarget != healthUrl) {
                startOnePlayerHealthInspection(healthUrl, onePlaybackHeaders, onePlaybackGeneration)
            }
            publishOnePlayerLive()
        }
        val onPositionCb: (Int, Int, Boolean) -> Unit = { positionMs, durationMs, paused ->
            if (_uiState.value.onePlayerOpen) {
                val liveTitle = _uiState.value.onePlayerTitle
                if (liveTitle.isNotBlank() && oneSubtitleKey != liveTitle) prepareOnePlayerSubtitles(liveTitle)
                updateOneSubtitleAt(positionMs.toLong())
                oneLastPositionMs = positionMs.coerceAtLeast(0)
                if (durationMs > 0) oneLastDurationMs = durationMs
                oneProgressListener?.invoke(positionMs.toLong(), durationMs.toLong(), paused)
                val state = _uiState.value
                val durationChanged = state.onePlayerDurationMs != oneLastDurationMs.toLong()
                if (state.onePlayerPaused != paused || durationChanged) {
                    _uiState.value = state.copy(
                        onePlayerPaused = paused,
                        onePlayerDurationMs = oneLastDurationMs.toLong(),
                        onePlayerPositionMs = oneLastPositionMs.toLong(),
                    )
                }
            }
        }
        val onErrorCb: (String) -> Unit = { message -> handleOnePlaybackError(message) }
        val onFinishedCb: () -> Unit = { handleOnePlaybackFinished() }
        val onNetworkCb: (Long) -> Unit = { bytesPerSec ->
            if (_uiState.value.onePlayerOpen && bytesPerSec != onePlayerNetworkSpeedBps) {
                onePlayerNetworkSpeedBps = bytesPerSec
                publishOnePlayerLive()
            }
        }
        val controller: VideoPlaybackController = if (effectiveKernel == PlaybackKernel.System) {
            FlashPlayerController(
                onFrame = onFrameCb,
                onPrepared = onPreparedCb,
                onPosition = onPositionCb,
                onError = onErrorCb,
                onFinished = onFinishedCb,
                onNetworkSpeed = onNetworkCb,
                options = FlashPlayerController.Options(
                    loop = false,
                    maxPlayers = 1,
                    maxFrameLongSide = 640.0,
                    frameIntervalMs = 33L,
                    prewarm = false,
                    context = context,
                ),
            )
        } else {
            KernelFramePlayerController(
                context = context,
                backend = effectiveKernel,
                mpvHwdec = desired.mpvHwdec,
                onFrame = onFrameCb,
                onPrepared = onPreparedCb,
                onPosition = onPositionCb,
                onError = onErrorCb,
                onFinished = onFinishedCb,
                onNetworkSpeed = onNetworkCb,
                options = KernelFramePlayerController.Options(
                    maxFrameLongSide = 640.0,
                    frameIntervalMs = 33L,
                ),
            )
        }
        onePlayer = controller
        onePlayerKernel = effectiveKernel
        onePlayerMpvHwdec = desired.mpvHwdec
        logger.log("ONE 播放器内核：${effectiveKernel.title}" + if (effectiveKernel == PlaybackKernel.Mpv) " · ${desired.mpvHwdec.label}" else "")
        return controller
    }

    private fun saveOneResumePosition() {
        val detailId = _uiState.value.oneDetail?.id ?: return
        val position = oneLastPositionMs
        val duration = oneLastDurationMs
        if (duration > 0 && position > 1000 && position < duration - 500) {
            oneResumePositions[detailId] = position
        } else if (duration > 0 && position >= duration - 500) {
            oneResumePositions.remove(detailId)
        }
    }

    private fun stopOnePlayerEngine(saveResume: Boolean) {
        if (saveResume) saveOneResumePosition()
        onePlaybackGeneration += 1
        onePlaybackCandidates = emptyList()
        onePlaybackCursor = 0
        onePlaybackStartupReported = false
        oneBlackFrameStreak = 0
        oneHealthJob?.cancel()
        oneHealthJob = null
        oneHealthTarget = ""
        oneVideoCodec = ""
        oneVideoWidth = 0
        oneVideoHeight = 0
        oneVideoRotation = 0
        oneVideoFps = 0f
        oneVideoBitrateKbps = 0
        oneVideoHealth = "未检测"
        runCatching { onePlayer?.stop() }
        resetOnePlayerLive()
    }

    fun onOneDetailPlay() {
        val state = _uiState.value
        val detail = state.oneDetail ?: return
        if (detail.mp4Paths.isEmpty() && detail.hlsPaths.isEmpty()) {
            logger.log("ONE 播放未发起：id=${detail.id} 无 mp4/hls 线路")
            _uiState.value = state.copy(oneDetailMessage = "当前条目没有可用视频")
            return
        }
        logger.log("ONE 播放解析开始：id=${detail.id} mp4=${detail.mp4Paths.size} hls=${detail.hlsPaths.size}")
        startOnePlayback(detail, state.oneDetailLineIndex ?: oneBestLineIndex(state), oneResumePositions[detail.id] ?: 0)
    }

    @Synchronized
    private fun oneProxyPlayUrl(url: String, headers: Map<String, String> = onePlaybackHeaders): String {
        var loader = oneResourceLoader
        if (loader == null) {
            loader = OneMediaResourceLoader()
            oneResourceLoader = loader
        }
        return if (headers.isEmpty()) loader.proxyUrl(url) else loader.proxyUrl(url, headers)
    }

    private fun startOnePlayback(detail: OneDetail, lineIndex: Int?, startPositionMs: Int) {
        stopOnePlayerEngine(saveResume = false)
        ensureOnePlayer()
        onePlaybackIsLtx = false
        val gen = ++onePlaybackGeneration
        oneLastPositionMs = startPositionMs.coerceAtLeast(0)
        oneLastDurationMs = 0
        _uiState.value = _uiState.value.copy(
            onePlayerOpen = true,
            onePlayerTitle = detail.title,
            onePlayerLoading = true,
            onePlayerPaused = false,
            onePlayerError = "",
            onePlayerPositionMs = oneLastPositionMs.toLong(),
            onePlayerDurationMs = 0L,
            onePlayerLineIndex = lineIndex,
            onePlayerResumeMs = startPositionMs.coerceAtLeast(0),
            onePlayerSpeed = 1f,
            oneDetailMessage = "准备中…",
        )
        val muted = _uiState.value.onePlayerMuted
        viewModelScope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    val settings = repository.onePlaybackSettings()
                    var plan: OnePlaybackPlan = repository.onePlaybackPlan(detail, lineIndex, settings.hlsPlayback)
                    // 对齐 Swift OnePlayerView.makePlan：MP4 与 HLS 都先做轻量 HEAD/Range 排序（前 4 条、1.4s 超时），
                    // 把可达镜像提到最前，避免第一条半死不活的线路卡住起播。
                    if (plan.mp4Urls.size > 1 || plan.hlsUrls.size > 1) {
                        plan = repository.oneOrderPlaybackPlan(plan, limit = 4, timeoutMs = 1400)
                    }
                    plan
                }
            }
            if (gen != onePlaybackGeneration) {
                logger.log("ONE 播放计划已丢弃（过期）：title=${detail.title} gen=$gen")
                return@launch
            }
            result.onSuccess { plan ->
                val candidates = plan.mp4Urls + plan.hlsUrls
                if (candidates.isEmpty()) {
                    logger.log("ONE 播放计划为空：title=${detail.title}")
                    _uiState.value = _uiState.value.copy(
                        onePlayerLoading = false,
                        onePlayerPaused = true,
                        onePlayerError = "当前条目没有可用视频",
                    )
                    return@launch
                }
                logger.log("ONE 播放开始：title=${detail.title} 候选${candidates.size}条 首条=${playbackHost(candidates.first())}")
                onePlaybackCandidates = candidates
                onePlaybackCursor = 0
                onePlaybackHeaders = plan.headers
                onePlaybackStartedAt = SystemClock.elapsedRealtime()
                onePlaybackStartupReported = false
                _uiState.value = _uiState.value.copy(
                    onePlayerLoading = true,
                    onePlayerError = "",
                    onePlayerLineIndex = lineIndex,
                    onePlayerResumeMs = oneLastPositionMs,
                )
                val controller = ensureOnePlayer()
                controller.configureSinglePlayback(plan.headers, oneLastPositionMs)
                controller.setPlaybackSpeed(1f)
                controller.playAround(
                    listOf(FlashPlayerEntry(0, oneProxyPlayUrl(candidates.first()))),
                    activeId = 0,
                    muted = muted,
                    autoPlay = true,
                )
            }.onFailure { error ->
                logger.log("ONE 播放计划失败：title=${detail.title} err=${error.message ?: error.javaClass.simpleName}")
                _uiState.value = _uiState.value.copy(
                    onePlayerLoading = false,
                    onePlayerPaused = true,
                    onePlayerError = error.message ?: "无法开始播放",
                )
            }
        }
    }

    private fun handleOnePlaybackError(message: String) {
        val state = _uiState.value
        logger.log("播放器报错：$message 候选=${onePlaybackCursor + 1}/${onePlaybackCandidates.size} 标题=${state.onePlayerTitle} 打开=${state.onePlayerOpen}")
        if (!state.onePlayerOpen) return
        val next = onePlaybackCursor + 1
        if (next < onePlaybackCandidates.size) {
            onePlaybackCursor = next
            logger.log("切换备用线路：${next + 1}/${onePlaybackCandidates.size} host=${playbackHost(onePlaybackCandidates[next])}")
            onePlaybackStartupReported = false
            oneBlackFrameStreak = 0
            onePlaybackStartedAt = SystemClock.elapsedRealtime()
            _uiState.value = state.copy(
                onePlayerLoading = true,
                onePlayerPaused = false,
                onePlayerError = "",
                oneDetailMessage = "正在切换备用线路…",
            )
            val controller = ensureOnePlayer()
            controller.configureSinglePlayback(onePlaybackHeaders, oneLastPositionMs)
            controller.setPlaybackSpeed(state.onePlayerSpeed)
            controller.playAround(
                listOf(FlashPlayerEntry(0, oneProxyPlayUrl(onePlaybackCandidates[next]))),
                activeId = 0,
                muted = state.onePlayerMuted,
                autoPlay = true,
            )
            return
        }
        logger.log("播放失败：全部 ${onePlaybackCandidates.size} 条候选均失败，最后错误=$message")
        _uiState.value = state.copy(
            onePlayerLoading = false,
            onePlayerPaused = true,
            onePlayerError = message,
        )
    }

    /** PeachAfterPlaybackMode：0 默认（有下一集播下一集，否则停在结尾）/ 1 重播 / 2 下一集或结束 / 3 播完停止 / 4 播完关闭。 */
    private fun oneAfterPlaybackMode(): Int = runCatching {
        context.getSharedPreferences("mom_player_prefs", Context.MODE_PRIVATE)
            .getInt("PeachAfterPlaybackMode", 0)
    }.getOrDefault(0)

    private fun handleOnePlaybackFinished() {
        val state = _uiState.value
        if (!state.onePlayerOpen) return
        when (oneAfterPlaybackMode()) {
            1 -> {
                val controller = onePlayer ?: return
                oneLastPositionMs = 0
                oneBlackFrameStreak = 0
                controller.seekTo(0)
                controller.resume()
                val resumed = _uiState.value
                _uiState.value = resumed.copy(
                    onePlayerPaused = false,
                    onePlayerPositionMs = 0L,
                    onePlayerDurationMs = oneLastDurationMs.toLong(),
                )
                oneProgressListener?.invoke(0L, oneLastDurationMs.toLong(), false)
                publishOnePlayerLive()
                return
            }
            4 -> {
                onOnePlayerClose()
                return
            }
            else -> Unit
        }
        val mode = oneAfterPlaybackMode()
        if (mode == 0 || mode == 2) {
            if (genericPlaybackActive && genericPlaybackAutoNext && state.detail?.moduleId == "huangguo") {
                val detail = state.detail
                val current = detail.resources.getOrNull(genericPlaybackResourceIndex)
                val currentNumber = current?.let { HuangguoEpisodes.episodeNumber(it) }
                val next = if (currentNumber != null) {
                    HuangguoEpisodes.nextEpisodeIndex(detail.resources, currentNumber)
                } else {
                    detail.resources.indices.firstOrNull { index ->
                        index > genericPlaybackResourceIndex && detail.resources[index].kind == "episode"
                    }
                }
                if (next != null) {
                    onDetailResource(next)
                    return
                }
            }
        }
        state.oneDetail?.let { oneResumePositions.remove(it.id) }
        oneLastPositionMs = oneLastDurationMs
        _uiState.value = state.copy(
            onePlayerPaused = true,
            onePlayerPositionMs = oneLastDurationMs.toLong(),
            onePlayerDurationMs = oneLastDurationMs.toLong(),
        )
        oneProgressListener?.invoke(oneLastDurationMs.toLong(), oneLastDurationMs.toLong(), true)
        publishOnePlayerLive()
    }

    fun onOnePlayerToggle() {
        val state = _uiState.value
        if (!state.onePlayerOpen || state.onePlayerLoading || state.onePlayerError.isNotEmpty()) return
        val controller = onePlayer ?: return
        if (state.onePlayerPaused) {
            if (state.onePlayerDurationMs > 0 && oneLastPositionMs.toLong() >= state.onePlayerDurationMs - 300L) {
                controller.seekTo(0)
                oneLastPositionMs = 0
            }
            controller.resume()
            _uiState.value = state.copy(onePlayerPaused = false, onePlayerPositionMs = oneLastPositionMs.toLong())
            oneProgressListener?.invoke(oneLastPositionMs.toLong(), oneLastDurationMs.toLong(), false)
        } else {
            controller.pause()
            saveOneResumePosition()
            _uiState.value = state.copy(
                onePlayerPaused = true,
                onePlayerPositionMs = oneLastPositionMs.toLong(),
            )
            oneProgressListener?.invoke(oneLastPositionMs.toLong(), oneLastDurationMs.toLong(), true)
        }
        publishOnePlayerLive()
    }

    /** ONE 播放器倍速：0.75x / 1.0x / 1.25x / 1.5x / 2.0x（对齐 MOMPlayerView 倍速能力）。 */
    fun onOnePlayerSpeed(speed: Float) {
        val state = _uiState.value
        if (!state.onePlayerOpen) return
        val safe = OneMediaPlayback.speedClamp(speed)
        onePlayer?.setPlaybackSpeed(safe)
        val message = if (kotlin.math.abs(safe - 1f) < 0.01f) "" else "倍速 " + OneMediaPlayback.speedLabel(safe)
        _uiState.value = state.copy(onePlayerSpeed = safe, oneDetailMessage = message)
        publishOnePlayerLive()
    }

    private var onePlayerLongPressRestoreSpeed: Float? = null

    fun onOnePlayerLongPress(active: Boolean) {
        val state = _uiState.value
        if (!state.onePlayerOpen || state.onePlayerLoading || state.onePlayerError.isNotEmpty()) {
            if (!active) {
                onePlayerLongPressRestoreSpeed?.let { restore ->
                    onePlayer?.setPlaybackSpeed(restore)
                    _uiState.value = _uiState.value.copy(onePlayerSpeed = restore)
                }
                onePlayerLongPressRestoreSpeed = null
            }
            return
        }
        if (active) {
            val holdRate = state.onePlayerHoldSpeedRate
            if (holdRate <= 0f) return
            if (onePlayerLongPressRestoreSpeed == null) {
                onePlayerLongPressRestoreSpeed = state.onePlayerSpeed
                onePlayer?.setPlaybackSpeed(holdRate)
                _uiState.value = state.copy(
                    onePlayerSpeed = holdRate,
                    oneDetailMessage = "${OneMediaPlayback.speedLabel(holdRate)} 长按倍速播放中",
                )
            }
        } else {
            val restore = onePlayerLongPressRestoreSpeed ?: return
            onePlayerLongPressRestoreSpeed = null
            onePlayer?.setPlaybackSpeed(restore)
            _uiState.value = _uiState.value.copy(onePlayerSpeed = restore, oneDetailMessage = "")
        }
    }

    fun onOnePlayerMute() {
        val state = _uiState.value
        if (!state.onePlayerOpen) return
        val muted = !state.onePlayerMuted
        onePlayer?.setMuted(muted)
        _uiState.value = state.copy(onePlayerMuted = muted)
        publishOnePlayerLive()
    }

    fun onOnePlayerSeekPermille(permille: Int) {
        val state = _uiState.value
        if (!state.onePlayerOpen || state.onePlayerLoading || state.onePlayerError.isNotEmpty()) return
        val duration = maxOf(oneLastDurationMs, state.onePlayerDurationMs.toInt())
        if (duration <= 0) return
        val ratio = permille.coerceIn(0, 1000)
        val target = ((duration.toLong() * ratio) / 1000L).toInt()
        onePlayer?.seekTo(target)
        oneLastPositionMs = target
        _uiState.value = state.copy(onePlayerPositionMs = target.toLong(), onePlayerPaused = state.onePlayerPaused)
        updateOneSubtitleAt(target.toLong(), force = true)
        oneProgressListener?.invoke(target.toLong(), duration.toLong(), state.onePlayerPaused)
        if (state.onePlayerPaused) saveOneResumePosition()
    }

    fun onOnePlayerRetry() {
        val state = _uiState.value
        if (!state.onePlayerOpen) return
        if (genericPlaybackActive) {
            if (onePlaybackCandidates.isNotEmpty()) {
                beginGenericCandidates(onePlaybackGeneration, onePlaybackCandidates, onePlaybackHeaders)
            } else {
                val index = genericPlaybackResourceIndex
                if (index >= 0) onDetailResource(index)
            }
            return
        }
        if (onePlaybackIsLtx || (state.selectedModuleId == "ltx" && state.oneDetail == null)) {
            if (onePlaybackCandidates.isNotEmpty()) {
                _uiState.value = state.copy(onePlayerLoading = true, onePlayerPaused = false, onePlayerError = "")
                val controller = ensureOnePlayer()
                controller.configureSinglePlayback(onePlaybackHeaders, 0)
                controller.setPlaybackSpeed(state.onePlayerSpeed)
                controller.playAround(
                    listOf(FlashPlayerEntry(0, oneProxyPlayUrl(onePlaybackCandidates.first(), onePlaybackHeaders))),
                    activeId = 0,
                    muted = state.onePlayerMuted,
                    autoPlay = true,
                )
            } else {
                val kind = if (state.ltxCloudKind == "pikpak") "pikpak" else "115"
                onLtxCloudPlay(kind)
            }
            return
        }
        val detail = state.oneDetail ?: return
        startOnePlayback(detail, state.onePlayerLineIndex, oneLastPositionMs.coerceAtLeast(0))
    }

    // ── 第二十五轮续：字幕搜索/导入/轨道/偏移/关闭 + 线路切换（对齐 MOMPlayerView 能力） ──

    private fun oneSubtitleStatusText(): String {
        if (oneSubtitleSearching) return "正在搜索中文字幕…"
        if (oneSubtitleNotice.isNotEmpty()) return oneSubtitleNotice
        val track = oneSubtitleTrack
        val base = if (track == null) "当前：未选择字幕" else "当前：${track.title} · ${track.language}"
        if (kotlin.math.abs(oneSubtitleOffsetMs) >= 50L) {
            val sec = oneSubtitleOffsetMs / 1000.0
            return base + String.format(Locale.ROOT, " ｜ 偏移 %+.1fs", sec)
        }
        return base
    }

    private fun oneClockText(ms: Long): String {
        val total = if (ms > 0) ms / 1000L else 0L
        val h = total / 3600L
        val m = (total % 3600L) / 60L
        val sec = total % 60L
        return if (h > 0) String.format(Locale.ROOT, "%02d:%02d:%02d", h, m, sec)
        else String.format(Locale.ROOT, "%02d:%02d", m, sec)
    }

    private fun oneTracksData(): String {
        val selected = oneSubtitleTrack?.path
        return oneSubtitleTracks.take(12).joinToString("\n") { track ->
            val prefix = if (track.path == selected) "*" else ""
            prefix + track.label.replace('\t', ' ').replace('\n', ' ').replace('\r', ' ')
        }
    }

    /** 对齐 MOMPlaybackStats：1Hz 随网速/字幕刷新直推，字段缺失时写「—」，不编造数值。 */
    private fun oneStatsData(): String {
        val state = _uiState.value
        val speed = when {
            onePlayerNetworkSpeedBps < 0L -> "—"
            onePlayerNetworkSpeedBps >= 1024L * 1024L ->
                String.format(Locale.ROOT, "%.1f MB/s", onePlayerNetworkSpeedBps / 1048576.0)
            onePlayerNetworkSpeedBps >= 1024L ->
                String.format(Locale.ROOT, "%.1f KB/s", onePlayerNetworkSpeedBps / 1024.0)
            else -> "${onePlayerNetworkSpeedBps} B/s"
        }
        val playbackState = when {
            state.onePlayerLoading -> "缓冲中"
            state.onePlayerError.isNotEmpty() -> "错误"
            state.onePlayerPaused -> "已暂停"
            else -> "播放中"
        }
        val bufferHealth = when {
            state.onePlayerLoading -> "等待首帧"
            state.onePlayerError.isNotEmpty() -> "异常"
            state.onePlayerPaused -> "暂停"
            else -> "正常"
        }
        val codecText = when {
            oneVideoCodec.isBlank() -> "—"
            oneVideoRotation == 90 || oneVideoRotation == 270 -> "${oneVideoCodec.trim()}（旋转 $oneVideoRotation°）"
            else -> oneVideoCodec.trim()
        }
        val rows = buildList {
            add("片名" to state.onePlayerTitle.ifBlank { "—" })
            add("状态" to playbackState)
            add("进度 / 时长" to "${oneClockText(oneLastPositionMs.toLong())} / ${oneClockText(oneLastDurationMs.toLong())}")
            add("分辨率" to if (oneVideoWidth > 0 && oneVideoHeight > 0) "${oneVideoWidth}×${oneVideoHeight}" else "—")
            add("帧率" to if (oneVideoFps > 0f) String.format(Locale.ROOT, "%.1f fps", oneVideoFps) else "—")
            add("文件码率" to if (oneVideoBitrateKbps > 0) "$oneVideoBitrateKbps kbps" else "—")
            add("编码" to codecText)
            add("缓冲健康" to bufferHealth)
            add("实际倍速" to String.format(Locale.ROOT, "%.2fx", state.onePlayerSpeed))
            add("观测吞吐" to speed)
            add("播放健康" to oneVideoHealth)
        }
        return rows.joinToString("\n") { (title, value) ->
            title + "\t" + value.replace('\t', ' ').replace('\n', ' ').replace('\r', ' ')
        }
    }

    private fun publishOnePlayerLive() {
        oneLiveListener?.invoke(
            onePlayerNetworkSpeedBps,
            oneSubtitleCaption,
            oneSubtitleStatusText(),
            oneTracksData(),
            oneStatsData(),
        )
    }

    private fun startOnePlayerHealthInspection(url: String, headers: Map<String, String>, gen: Int) {
        oneHealthJob?.cancel()
        oneHealthTarget = url
        oneVideoHealth = "检测中"
        oneHealthJob = viewModelScope.launch {
            val inspection = withContext(Dispatchers.IO) {
                runCatching { VideoHealthInspector.inspect(url, headers) }.getOrNull()
            }
            if (gen != onePlaybackGeneration || oneHealthTarget != url || !_uiState.value.onePlayerOpen) return@launch
            if (inspection == null) {
                oneVideoHealth = "元数据不可用"
                publishOnePlayerLive()
                return@launch
            }
            if (inspection.mime.isNotBlank()) oneVideoCodec = inspection.mime
            if (inspection.width > 0 && inspection.height > 0) {
                oneVideoWidth = inspection.width
                oneVideoHeight = inspection.height
            }
            oneVideoRotation = inspection.rotationDegrees
            oneVideoFps = inspection.fps
            oneVideoBitrateKbps = inspection.bitrateKbps
            oneVideoHealth = inspection.unsupportedReason?.let { "异常：$it" } ?: "正常"
            publishOnePlayerLive()
            val unsupported = inspection.unsupportedReason
            if (!unsupported.isNullOrBlank() && _uiState.value.onePlayerOpen) {
                handleOnePlaybackError("视频健康预检失败：$unsupported")
            }
        }
    }

    private fun resetOnePlayerLive() {
        oneSubtitleJob?.cancel()
        oneSubtitleJob = null
        oneSubtitleKey = ""
        oneSubtitleTracks = emptyList()
        oneSubtitleTrack = null
        oneSubtitleCues = emptyList()
        oneSubtitleOffsetMs = 0L
        oneSubtitleCaption = ""
        oneSubtitleNotice = ""
        oneSubtitleSearching = false
        onePlayerNetworkSpeedBps = 0L
        oneLiveListener?.invoke(0L, "", "当前：未选择字幕", "", "")
    }

    private fun prepareOnePlayerSubtitles(title: String) {
        if (title.isBlank() || title == oneSubtitleKey) return
        oneSubtitleKey = title
        oneSubtitleTracks = emptyList()
        oneSubtitleTrack = null
        oneSubtitleCues = emptyList()
        oneSubtitleOffsetMs = 0L
        oneSubtitleCaption = ""
        oneSubtitleNotice = ""
        oneSubtitleSearching = false
        onePlayerNetworkSpeedBps = 0L
        oneSubtitleJob?.cancel()
        publishOnePlayerLive()
        oneSubtitleJob = viewModelScope.launch {
            val loaded = withContext(Dispatchers.IO) {
                val tracks = runCatching { subtitleStore.tracks(title) }.getOrDefault(emptyList())
                val selected = runCatching { subtitleStore.selectedTrack(title, tracks) }.getOrNull()
                val cues = if (selected != null) subtitleStore.loadCues(selected) else emptyList()
                val offsetMs = if (selected != null) (subtitleStore.offsetSeconds(selected) * 1000.0).toLong() else 0L
                Triple(tracks, selected, cues to offsetMs)
            }
            if (oneSubtitleKey != title) return@launch
            oneSubtitleTracks = loaded.first
            oneSubtitleTrack = loaded.second
            oneSubtitleCues = loaded.third.first
            oneSubtitleOffsetMs = loaded.third.second
            updateOneSubtitleAt(oneLastPositionMs.toLong(), force = true)
        }
    }

    private fun updateOneSubtitleAt(positionMs: Long, force: Boolean = false) {
        if (oneSubtitleKey.isBlank()) return
        val cue = if (oneSubtitleCues.isEmpty()) null else {
            SubtitleParser.cueAt(oneSubtitleCues, positionMs - oneSubtitleOffsetMs)
        }
        val text = cue?.text.orEmpty()
        if (force || text != oneSubtitleCaption) {
            oneSubtitleCaption = text
            publishOnePlayerLive()
        }
    }

    private fun selectOneSubtitle(track: SubtitleTrack?) {
        val key = oneSubtitleKey
        if (key.isBlank()) return
        oneSubtitleTrack = track
        oneSubtitleNotice = ""
        oneSubtitleSearching = false
        if (track == null) {
            oneSubtitleCues = emptyList()
            oneSubtitleOffsetMs = 0L
            oneSubtitleCaption = ""
        }
        runCatching { subtitleStore.select(key, track) }
        publishOnePlayerLive()
        oneSubtitleJob?.cancel()
        oneSubtitleJob = viewModelScope.launch {
            val data = withContext(Dispatchers.IO) {
                val cues = if (track != null) subtitleStore.loadCues(track) else emptyList()
                val offsetMs = if (track != null) (subtitleStore.offsetSeconds(track) * 1000.0).toLong() else 0L
                cues to offsetMs
            }
            if (oneSubtitleKey != key || oneSubtitleTrack?.path != track?.path) return@launch
            oneSubtitleCues = data.first
            oneSubtitleOffsetMs = data.second
            updateOneSubtitleAt(oneLastPositionMs.toLong(), force = true)
        }
    }

    fun onOnePlayerSubtitleCycle() {
        if (!_uiState.value.onePlayerOpen) return
        val tracks = oneSubtitleTracks
        if (tracks.isEmpty()) {
            oneSubtitleNotice = "暂无字幕：可搜索或导入本地字幕"
            publishOnePlayerLive()
            return
        }
        val current = tracks.indexOfFirst { it.path == oneSubtitleTrack?.path }
        val next = if (current < 0) 0 else (current + 1) % tracks.size
        selectOneSubtitle(tracks[next])
    }

    fun onOnePlayerSubtitleSelect(index: Int) {
        if (!_uiState.value.onePlayerOpen) return
        val track = oneSubtitleTracks.getOrNull(index)
        if (track == null) {
            oneSubtitleNotice = "暂无字幕：可搜索或导入本地字幕"
            publishOnePlayerLive()
            return
        }
        selectOneSubtitle(track)
    }

    fun onOnePlayerSubtitleOff() {
        if (!_uiState.value.onePlayerOpen) return
        selectOneSubtitle(null)
    }

    fun onOnePlayerSubtitleOffset(deltaSeconds: Float, reset: Boolean = false) {
        if (!_uiState.value.onePlayerOpen) return
        val track = oneSubtitleTrack
        if (track == null) {
            oneSubtitleNotice = "请先选择或导入字幕"
            publishOnePlayerLive()
            return
        }
        val nextMs = if (reset) 0L else (oneSubtitleOffsetMs + (deltaSeconds * 1000f).toLong()).coerceIn(-60_000L, 60_000L)
        oneSubtitleOffsetMs = nextMs
        oneSubtitleNotice = ""
        viewModelScope.launch(Dispatchers.IO) {
            runCatching { subtitleStore.setOffset(track, nextMs / 1000.0) }
        }
        updateOneSubtitleAt(oneLastPositionMs.toLong(), force = true)
    }

    fun onOnePlayerSubtitleImportCancelled() {
        if (!_uiState.value.onePlayerOpen) return
        oneSubtitleNotice = "已取消导入"
        publishOnePlayerLive()
    }

    fun onOnePlayerSubtitleImported(fileName: String, text: String?) {
        if (!_uiState.value.onePlayerOpen) return
        val key = oneSubtitleKey.ifBlank { _uiState.value.onePlayerTitle }
        if (key.isBlank()) return
        if (oneSubtitleKey.isBlank()) oneSubtitleKey = key
        if (text.isNullOrBlank() || runCatching { SubtitleParser.parseCues(text) }.getOrDefault(emptyList()).isEmpty()) {
            oneSubtitleNotice = "导入失败：不是可识别的 SRT/VTT/ASS 字幕"
            publishOnePlayerLive()
            return
        }
        oneSubtitleNotice = "正在保存字幕…"
        publishOnePlayerLive()
        oneSubtitleJob?.cancel()
        oneSubtitleJob = viewModelScope.launch {
            val saved = withContext(Dispatchers.IO) {
                val track = runCatching { subtitleStore.saveSubtitle(text, fileName, key) }.getOrNull()
                if (track == null) null else {
                    val tracks = subtitleStore.tracks(key)
                    val cues = subtitleStore.loadCues(track)
                    runCatching { subtitleStore.select(key, track) }
                    val offsetMs = (subtitleStore.offsetSeconds(track) * 1000.0).toLong()
                    Triple(track, tracks, cues to offsetMs)
                }
            }
            if (oneSubtitleKey != key) return@launch
            if (saved == null) {
                oneSubtitleNotice = "字幕保存失败"
                publishOnePlayerLive()
                return@launch
            }
            oneSubtitleTracks = saved.second
            oneSubtitleTrack = saved.first
            oneSubtitleCues = saved.third.first
            oneSubtitleOffsetMs = saved.third.second
            oneSubtitleNotice = "已导入并挂载：${saved.first.title}"
            updateOneSubtitleAt(oneLastPositionMs.toLong(), force = true)
        }
    }

    fun onOnePlayerSubtitleSearch() {
        val state = _uiState.value
        if (!state.onePlayerOpen || oneSubtitleSearching) return
        val key = oneSubtitleKey.ifBlank { state.onePlayerTitle }
        if (key.isBlank()) return
        if (oneSubtitleKey.isBlank()) oneSubtitleKey = key
        oneSubtitleSearching = true
        oneSubtitleNotice = ""
        publishOnePlayerLive()
        oneSubtitleJob?.cancel()
        oneSubtitleJob = viewModelScope.launch {
            val outcome = withContext(Dispatchers.IO) {
                val candidates = runCatching { PlayerSubtitleSearchService.search("", key) }.getOrDefault(emptyList())
                val ordered = candidates.filter { it.languagePriority >= 3 } + candidates.filter { it.languagePriority < 3 }
                for (candidate in ordered) {
                    val content = runCatching { PlayerSubtitleSearchService.download(candidate) }.getOrNull() ?: continue
                    if (candidate.languagePriority < 3 && !SubtitleParser.containsChineseText(content)) continue
                    val track = runCatching { subtitleStore.saveSubtitle(content, candidate.fileName, key) }.getOrNull() ?: continue
                    val tracks = subtitleStore.tracks(key)
                    val cues = subtitleStore.loadCues(track)
                    runCatching { subtitleStore.select(key, track) }
                    val offsetMs = (subtitleStore.offsetSeconds(track) * 1000.0).toLong()
                    return@withContext Triple(track, tracks, cues to offsetMs)
                }
                null
            }
            if (oneSubtitleKey != key) return@launch
            oneSubtitleSearching = false
            val found = outcome
            if (found == null) {
                oneSubtitleNotice = "未找到可用的中文字幕"
                publishOnePlayerLive()
                return@launch
            }
            oneSubtitleTracks = found.second
            oneSubtitleTrack = found.first
            oneSubtitleCues = found.third.first
            oneSubtitleOffsetMs = found.third.second
            oneSubtitleNotice = "已挂载${found.first.language}字幕"
            updateOneSubtitleAt(oneLastPositionMs.toLong(), force = true)
        }
    }

    /** 错误态「切换线路」：手动在已解析候选中轮换下一条，从当前位置续播。 */
    fun onOnePlayerSwitchLine() {
        val state = _uiState.value
        if (!state.onePlayerOpen || onePlaybackCandidates.size <= 1) return
        onePlaybackCursor = (onePlaybackCursor + 1) % onePlaybackCandidates.size
        onePlaybackStartupReported = false
        onePlaybackStartedAt = SystemClock.elapsedRealtime()
        _uiState.value = state.copy(
            onePlayerLoading = true,
            onePlayerPaused = false,
            onePlayerError = "",
            oneDetailMessage = "正在切换备用线路…",
        )
        val controller = ensureOnePlayer()
        controller.configureSinglePlayback(onePlaybackHeaders, oneLastPositionMs.coerceAtLeast(0))
        controller.setPlaybackSpeed(state.onePlayerSpeed)
        controller.playAround(
            listOf(FlashPlayerEntry(0, oneProxyPlayUrl(onePlaybackCandidates[onePlaybackCursor], onePlaybackHeaders))),
            activeId = 0,
            muted = state.onePlayerMuted,
            autoPlay = true,
        )
    }

    fun onOnePlayerClose() {
        if (!_uiState.value.onePlayerOpen) return
        onePlayerLongPressRestoreSpeed = null
        detailPlaybackJob?.cancel()
        detailPlaybackJob = null
        genericPlaybackActive = false
        genericPlaybackResourceIndex = -1
        saveOneResumePosition()
        val detailId = _uiState.value.oneDetail?.id
        stopOnePlayerEngine(saveResume = false)
        onePlaybackIsLtx = false
        val resume = if (detailId != null) oneResumePositions[detailId] ?: 0 else 0
        _uiState.value = _uiState.value.copy(
            onePlayerOpen = false,
            onePlayerLoading = false,
            onePlayerPaused = false,
            onePlayerError = "",
            onePlayerPositionMs = 0L,
            onePlayerDurationMs = 0L,
            onePlayerLineIndex = null,
            onePlayerResumeMs = resume,
        )
    }

    override fun onCleared() {
        repository.setOneArchiveUpdatedListener(null)
        ltxCloudJob?.cancel()
        ltxPikPakJob?.cancel()
        detailPlaybackJob?.cancel()
        detailPrefetchJob?.cancel()
        stopOnePlayerEngine(saveResume = false)
        onePlayer?.release()
        onePlayer = null
        oneResourceLoader?.close()
        oneResourceLoader = null
        super.onCleared()
    }

    private data class FeedOutcome(
        val feed: com.hzs.mo.domain.discover.DiscoverFeed,
        val tagSummary: OneTagSummary? = null,
    )

    private fun oneDateToken(state: UiState): String? =
        if (state.selectedModuleId == DiscoverModule.One.id) {
            when {
                state.oneDay.isNotBlank() -> state.oneDay
                state.oneMonth.isNotBlank() -> state.oneMonth
                else -> null
            }
        } else {
            null
        }

    private fun feedCacheKey(module: DiscoverModule, state: UiState, oneToken: String?): String {
        val query = state.query.trim()
        if (query.isNotEmpty()) return ""
        // ONE 整月/按日由 OneSource 的归档快照与后台补齐管理，避免旧的首屏切片快照压住补齐后的完整归档。
        if (module == DiscoverModule.One && !oneToken.isNullOrBlank()) return ""
        return listOf(
            "v22",
            module.id,
            state.selectedCategoryId,
            oneToken.orEmpty(),
            if (module == DiscoverModule.One) state.oneTag else "",
            if (module == DiscoverModule.One) state.oneZone else "",
            if (module == DiscoverModule.Huangguo) state.huangguoTopicSlug else "",
            if (module == DiscoverModule.Jav) state.javSubpageUrl else "",
        ).joinToString("|")
    }

    private fun readCachedFeed(key: String): DiscoverFeedCache.Entry? {
        if (key.isBlank()) return null
        synchronized(feedMemoryLock) {
            feedMemoryCache[key]?.let { return it }
        }
        val loaded = runCatching { feedCache?.load(key) }.getOrNull() ?: return null
        synchronized(feedMemoryLock) {
            feedMemoryCache[key] = loaded
        }
        return loaded
    }

    private fun rememberCachedFeed(key: String, feed: DiscoverFeed) {
        if (key.isBlank() || feed.items.isEmpty()) return
        synchronized(feedMemoryLock) {
            feedMemoryCache[key] = DiscoverFeedCache.Entry(feed, System.currentTimeMillis())
        }
    }

    private fun loadFeed(reset: Boolean, announceError: Boolean) {
        val state = _uiState.value
        val module = DiscoverModule.fromId(state.selectedModuleId) ?: return
        if (module == DiscoverModule.Jav && state.javSubpageUrl.isBlank() &&
            state.selectedCategoryId == "home" && state.query.isBlank()
        ) {
            loadJavHome(force = state.refreshing)
            return
        }
        val token = ++feedGeneration
        val requestedPage = if (reset) 1 else state.page + 1
        val categoryId = state.selectedCategoryId
        val query = state.query.trim()
        val startedAt = SystemClock.elapsedRealtime()
        val oneToken = oneDateToken(state)
        val cacheKey = if (requestedPage == 1) feedCacheKey(module, state, oneToken) else ""
        val cacheEligible = requestedPage == 1 && cacheKey.isNotEmpty() &&
            !state.refreshing && state.items.isEmpty()
        if (cacheEligible) {
            // 第四十七轮 P2-9：首屏快照读取/JSON 解析放到 IO；命中后回主线程应用快照并继续网络刷新。
            viewModelScope.launch {
                val cachedEntry = withContext(Dispatchers.IO) { readCachedFeed(cacheKey) }
                if (token != feedGeneration || _uiState.value.selectedModuleId != module.id) return@launch
                if (cachedEntry != null) {
                    val snapshot = cachedEntry.feed
                    _uiState.value = _uiState.value.copy(
                        items = snapshot.items,
                        page = 1,
                        hasMore = snapshot.hasMore,
                        totalLabel = snapshot.totalLabel,
                        loading = false,
                        loadingMore = false,
                        error = "",
                    )
                    prefetchCovers(snapshot.items.map { it.coverUrl })
                    prefetchDetails(
                        module,
                        snapshot.items,
                        if (module == DiscoverModule.Ltx) effectiveLtxCookie().ifBlank { gateCookie }.ifBlank { null } else null,
                    )
                    if (cachedEntry.isFresh(DiscoverFeedCache.FRESH_MS)) {
                        _uiState.value = _uiState.value.copy(refreshing = false)
                        logger.log("发现列表快照命中 ${module.id}/$categoryId：${snapshot.items.size} 条 ${SystemClock.elapsedRealtime() - startedAt}ms")
                        return@launch
                    }
                }
                fetchFeed(
                    module = module,
                    state = state,
                    token = token,
                    reset = reset,
                    requestedPage = requestedPage,
                    categoryId = categoryId,
                    query = query,
                    oneToken = oneToken,
                    startedAt = startedAt,
                    cacheKey = cacheKey,
                    cachedEntry = cachedEntry,
                    announceError = announceError,
                )
            }
            return
        }
        fetchFeed(
            module = module,
            state = state,
            token = token,
            reset = reset,
            requestedPage = requestedPage,
            categoryId = categoryId,
            query = query,
            oneToken = oneToken,
            startedAt = startedAt,
            cacheKey = cacheKey,
            cachedEntry = null,
            announceError = announceError,
        )
    }

    private fun fetchFeed(
        module: DiscoverModule,
        state: UiState,
        token: Int,
        reset: Boolean,
        requestedPage: Int,
        categoryId: String,
        query: String,
        oneToken: String?,
        startedAt: Long,
        cacheKey: String,
        cachedEntry: DiscoverFeedCache.Entry?,
        announceError: Boolean,
    ) {
        if (!reset) _uiState.value = _uiState.value.copy(loadingMore = true)
        viewModelScope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    if (module == DiscoverModule.Jav && state.javSubpageUrl.isNotBlank()) {
                        FeedOutcome(repository.javPage(state.javSubpageUrl, requestedPage))
                    } else if (module == DiscoverModule.Huangguo && state.huangguoTopicSlug.isNotBlank()) {
                        val topicItems = repository.huangguoTopicItems(state.huangguoTopicSlug)
                        FeedOutcome(DiscoverFeed(topicItems, 1, false, "专题 · ${topicItems.size} 部"))
                    } else if (module == DiscoverModule.One && state.oneZone.isNotBlank()) {
                        val feed = if (state.refreshing) {
                            repository.oneZone(module, state.oneZone, force = true)
                        } else {
                            repository.oneZone(module, state.oneZone)
                        }
                        FeedOutcome(feed)
                    } else {
                        val feed = repository.feed(
                            module,
                            categoryId,
                            requestedPage,
                            query,
                            oneDate = oneToken,
                            oneTag = if (module == DiscoverModule.One) state.oneTag else null,
                        )
                        val summary = if (module == DiscoverModule.One && query.isBlank()) {
                            runCatching { repository.oneTagSummary(module, state.oneMonth, state.oneDay) }.getOrNull()
                        } else {
                            null
                        }
                        FeedOutcome(feed, summary)
                    }
                }
            }
            if (token != feedGeneration) return@launch
            val latest = _uiState.value
            result.onSuccess { outcome ->
                val page = outcome.feed
                val merged = if (reset) {
                    page.items
                } else {
                    val existing = latest.items.map { it.id }.toHashSet()
                    latest.items + page.items.filter { existing.add(it.id) }
                }
                val summary = outcome.tagSummary
                val tagStillValid = summary == null || latest.oneTag.isBlank() ||
                    summary.options.any { it.label == latest.oneTag }
                _uiState.value = latest.copy(
                    items = merged,
                    page = page.page,
                    hasMore = page.hasMore,
                    totalLabel = page.totalLabel,
                    oneTags = summary?.options ?: latest.oneTags,
                    oneContentCount = summary?.totalCount ?: latest.oneContentCount,
                    oneTag = if (tagStillValid) latest.oneTag else "",
                    loading = false,
                    loadingMore = false,
                    refreshing = false,
                    error = "",
                )
                prefetchCovers(merged.map { it.coverUrl })
                if (requestedPage == 1) {
                    prefetchDetails(
                        module,
                        merged,
                        if (module == DiscoverModule.Ltx) effectiveLtxCookie().ifBlank { gateCookie }.ifBlank { null } else null,
                    )
                }
                viewModelScope.launch(Dispatchers.IO) {
                    if (cacheKey.isNotEmpty() && requestedPage == 1) {
                        runCatching { feedCache?.save(cacheKey, page) }
                        rememberCachedFeed(cacheKey, page)
                    }
                    logger.log("发现列表成功 ${module.id}/$categoryId p$requestedPage：${merged.size} 条 ${SystemClock.elapsedRealtime() - startedAt}ms")
                }
            }.onFailure { error ->
                val message = error.message ?: "加载失败"
                _uiState.value = latest.copy(
                    loading = false,
                    loadingMore = false,
                    refreshing = false,
                    error = if (cachedEntry != null) "" else if (announceError || latest.items.isEmpty()) message else "",
                )
                logger.log(
                    if (cachedEntry != null) {
                        "发现列表刷新失败，保留快照 ${module.id}/$categoryId：$message（${SystemClock.elapsedRealtime() - startedAt}ms）"
                    } else {
                        "发现列表失败 ${module.id}/$categoryId p$requestedPage：$message（${SystemClock.elapsedRealtime() - startedAt}ms）"
                    }
                )
            }
        }
    }

    /** 第六十轮：新列表/筛选到来时取消上一轮封面预取，避免旧列表 36 张继续占满 12 路连接拖慢当前首屏。 */
    private var coverPrefetchJob: Job? = null

    private fun prefetchCovers(urls: List<String>) {
        val token = ++coverJobGeneration
        val targets = urls.filter { it.isNotBlank() }.distinct().take(48)
        if (targets.isEmpty()) return
        coverPrefetchJob?.cancel()
        coverPrefetchJob = viewModelScope.launch {
            coverCache.prefetch(
                targets,
                limit = 48,
                concurrency = 16,
                onFile = { path -> if (token == coverJobGeneration) notifyCoverReady(path) },
            )
        }
    }

    /** 单张封面就绪：直推 native 替换占位图，不再递增 coverRevision 触发整包重建。 */
    private fun notifyCoverReady(path: String) {
        if (path.isBlank()) return
        viewModelScope.launch(Dispatchers.Main) {
            if (_uiState.value.stage == "list" || _uiState.value.stage == "module" || _uiState.value.stage == "detail") {
                coverListener?.invoke(path)
            }
        }
    }

    fun onGateState(gate: GateUiState) {
        val previous = _uiState.value.gate.phase
        var incoming = gate
        val storedAt = storedVerifiedAt()
        val freshStored = storedAt > 0L && System.currentTimeMillis() - storedAt <= LTX_GATE_TTL_MS &&
            currentLtxCookie().isNotBlank()
        if (incoming.phase == GatePhase.Idle && freshStored) {
            incoming = incoming.copy(
                phase = GatePhase.Ready,
                message = "已过门（12 小时内有效）",
                verifiedAtMs = storedAt,
            )
        }
        _uiState.value = _uiState.value.copy(gate = incoming)
        if (incoming.phase == GatePhase.Ready) {
            if (gate.phase == GatePhase.Ready && previous != GatePhase.Ready) {
                context.getSharedPreferences(LTX_GATE_PREFS, Context.MODE_PRIVATE)
                    .edit()
                    .putLong(LTX_VERIFIED_AT_KEY, System.currentTimeMillis())
                    .apply()
            }
            val cookie = currentLtxCookie()
            if (cookie.isNotBlank()) gateCookie = cookie
            if (previous != GatePhase.Ready && _uiState.value.selectedModuleId == "ltx" &&
                (_uiState.value.stage == "module" || _uiState.value.stage == "detail")) {
                syncLtx(force = true)
            }
        } else if (incoming.phase == GatePhase.Failed) {
            viewModelScope.launch(Dispatchers.IO) { logger.log("LTX 过门失败：${incoming.message}") }
        }
    }

    /** 供 MainActivity 判断 LTX 是否还在 12 小时过门有效期内（有效则不再重复打开隐藏 WebView）。 */
    fun hasFreshLtxVerification(): Boolean {
        if (_uiState.value.gate.phase == GatePhase.Ready) return currentLtxCookie().isNotBlank()
        val storedAt = storedVerifiedAt()
        if (storedAt <= 0L || System.currentTimeMillis() - storedAt > LTX_GATE_TTL_MS) return false
        return currentLtxCookie().isNotBlank()
    }

    /** 离开发现 tab 时立即收尾 ONE 播放器并记住续播点，避免在其它 tab 继续出声/解码。 */
    fun onSelectedTabChanged(tab: ShellTab) {
        if (tab != ShellTab.Discover && _uiState.value.onePlayerOpen) {
            onOnePlayerClose()
        }
    }

    /** Activity 进入后台：收尾 ONE 播放器，保留续播点。 */
    fun onAppBackground() {
        if (_uiState.value.onePlayerOpen) onOnePlayerClose()
    }

    /** App 从后台回到前台：若正停留在 LTX 专区，按 12 秒防抖检查一次最新目录（对齐 handleAppBecameActive）。 */
    fun onAppForeground() {
        if (_uiState.value.selectedModuleId == "ltx" &&
            (_uiState.value.stage == "module" || _uiState.value.stage == "detail")) {
            syncLtx(force = false)
        }
    }

    private fun currentLtxCookie(): String {
        val global = runCatching {
            CookieManager.getInstance().getCookie("https://ltxlib.dpdns.org/").orEmpty()
        }.getOrDefault("")
        val stored = runCatching {
            GateRuntimeBridge.cookieHeaderFor("https://ltxlib.dpdns.org/")
        }.getOrDefault("")
        return runCatching { GateCookieCodec.mergeCookieHeaders(global, stored) }.getOrDefault(global)
    }

    private fun storedVerifiedAt(): Long = context.getSharedPreferences(LTX_GATE_PREFS, Context.MODE_PRIVATE)
        .getLong(LTX_VERIFIED_AT_KEY, 0L)

    private fun effectiveLtxCookie(): String {
        if (_uiState.value.gate.phase != GatePhase.Ready && gateCookie.isBlank()) {
            val verifiedAt = storedVerifiedAt()
            if (verifiedAt <= 0L || System.currentTimeMillis() - verifiedAt > LTX_GATE_TTL_MS) return ""
        }
        val cookie = currentLtxCookie()
        return if (cookie.isNotBlank()) cookie else gateCookie
    }

    private fun syncLtx(force: Boolean) {
        if (syncRunning) {
            if (force) pendingForceSync = true
            return
        }
        val now = System.currentTimeMillis()
        if (!force && lastSyncAttemptAt > 0L && now - lastSyncAttemptAt < LTX_SYNC_DEBOUNCE_MS) return
        lastSyncAttemptAt = now
        syncRunning = true
        val cookie = effectiveLtxCookie().ifBlank { null }
        _uiState.value = _uiState.value.copy(syncing = true, syncSummary = "正在检查更新…")
        viewModelScope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    repository.syncLtx(cookie, force) { message ->
                        _uiState.value = _uiState.value.copy(syncSummary = message)
                    }
                }.getOrElse { error ->
                    com.hzs.mo.data.discover.LtxSource.LtxSyncResult(
                        success = false, added = 0, updated = 0, removed = 0,
                        total = _uiState.value.items.size,
                        summary = "同步失败：${error.message ?: "未知错误"}",
                        usedEncryptedApi = false,
                        error = error.message.orEmpty(),
                    )
                }
            }
            syncRunning = false
            val current = _uiState.value
            _uiState.value = current.copy(
                syncing = false,
                refreshing = false,
                syncSummary = result.summary,
            )
            withContext(Dispatchers.IO) {
                logger.log("LTX 同步${if (result.success) "成功" else "失败"}：${result.summary}${if (result.error.isNotBlank()) "（${result.error}）" else ""}")
            }
            if (result.success && _uiState.value.selectedModuleId == "ltx" && _uiState.value.stage == "module") {
                _uiState.value = _uiState.value.copy(loading = true, error = "")
                loadFeed(reset = true, announceError = true)
            } else if (result.success && _uiState.value.selectedModuleId == "ltx" && _uiState.value.stage == "detail") {
                val detail = _uiState.value.detail
                if (detail != null) openDetail(detail.id, detail.pageUrl)
            }
            if (pendingForceSync) {
                pendingForceSync = false
                syncLtx(force = true)
            }
        }
    }

    fun onGateFailed(message: String) {
        _uiState.value = _uiState.value.copy(notice = message)
    }

    /**
     * LTX 右上角 More → 刷新封面列表：清空缓存目录、递增 coverRevision 并重新拉取当前列表，
     * 让已缓存旧封面不再遮蔽新封面（对齐 LTXCoverCache.removeAll() + reloadToken）。
     */
    fun onLtxCoverRefresh() {
        if (_uiState.value.selectedModuleId != "ltx" || _uiState.value.stage != "module") return
        coverJobGeneration += 1
        val removed = coverCache.clear()
        _uiState.value = _uiState.value.copy(
            coverRevision = _uiState.value.coverRevision + 1,
            items = emptyList(),
            page = 1,
            hasMore = false,
            loading = true,
            error = "",
            notice = "已清空 $removed 个封面缓存，正在重新加载封面…",
        )
        viewModelScope.launch(Dispatchers.IO) { logger.log("LTX 刷新封面列表：清除 $removed 个缓存文件") }
        loadFeed(reset = true, announceError = true)
    }

    /**
     * LTX 右上角 More → 导出：
     *  - 有有效过门 Cookie 时，先按 Swift `LTXExportManager` 对本地缺链条目批量调用加密 `/api/items/query`
     *    补链（50 条/批、24 worker、共享 0.8s 串行节流、429 全局冷却），并回写持久目录；
     *  - 未过门则只导出本地目录已有链接，并明确提示；
     *  - 按女优→番号→磁力 / ed2k 分组写 UTF-8 TXT 到 mom/Downloads。
     */
    fun onLtxExport() {
        if (_uiState.value.selectedModuleId != "ltx" || _uiState.value.stage != "module") return
        if (ltxExporting) {
            _uiState.value = _uiState.value.copy(notice = "已有 LTX 导出任务正在进行，请稍候…")
            return
        }
        ltxExporting = true
        _uiState.value = _uiState.value.copy(notice = "正在准备导出 LTX 磁力 / ed2k 链接…")
        viewModelScope.launch {
            val cookie = effectiveLtxCookie().ifBlank { gateCookie }
            val outcome = withContext(Dispatchers.IO) {
                runCatching {
                    val enrich = if (cookie.isNotBlank()) {
                        repository.enrichLtxForExport(cookie) { done, total ->
                            val percent = if (total > 0) done * 100 / total else 100
                            _uiState.value = _uiState.value.copy(
                                notice = "正在补链 $done / $total 条（$percent%）…",
                            )
                        }
                    } else {
                        null
                    }
                    val root = runCatching { MomStorage.momRoot(context) }.getOrElse { context.filesDir }
                    val result = LtxExportManager.writeToDirectory(
                        directory = java.io.File(root, "Downloads"),
                        items = repository.ltxExportSnapshot(),
                    )
                    logger.log(
                        "LTX 导出完成：${result.fileName} 条目=${result.stats.itemCount} " +
                            "含链接=${result.stats.linkedItemCount} 唯一链接=${result.stats.uniqueLinkCount} " +
                            "女优=${result.stats.actressCount} 缺链=${result.stats.missingLinkCount} 路径=${result.path} " +
                            "补链查询=${enrich?.queriedCodes ?: 0} 返回=${enrich?.fetchedItems ?: 0} " +
                            "补齐=${enrich?.enrichedItems ?: 0} 失败=${enrich?.failedCodes ?: 0}"
                    )
                    Pair(result, enrich)
                }
            }
            ltxExporting = false
            outcome.onSuccess { (result, enrich) ->
                val enrichText = when {
                    enrich == null -> "未过门，仅导出本地已有链接 · "
                    enrich.queriedCodes == 0 -> "目录链接已齐全 · "
                    else -> "补链查询 ${enrich.queriedCodes} 条，补齐 ${enrich.enrichedItems} 条" +
                        (if (enrich.failedCodes > 0) "，失败 ${enrich.failedCodes} 条" else "") + " · "
                }
                _uiState.value = _uiState.value.copy(
                    notice = "已导出 ${result.fileName} · $enrichText" +
                        "含链接 ${result.stats.linkedItemCount} 条 · 唯一链接 ${result.stats.uniqueLinkCount} 条" +
                        (if (result.stats.missingLinkCount > 0) " · 缺链 ${result.stats.missingLinkCount} 条（未导出）" else "") +
                        " · 保存到 mom/Downloads/${result.fileName}",
                )
            }.onFailure { error ->
                val message = error.message ?: "导出失败"
                _uiState.value = _uiState.value.copy(notice = "LTX 导出失败：$message")
                withContext(Dispatchers.IO) { logger.log("LTX 导出失败：$message") }
            }
        }
    }

    /** 生成 native 行协议 payload（每行 key=value；字符串去掉换行并替换 '=' 防止破坏协议）。 */
    fun toNativePayload(state: UiState = _uiState.value): String {
        val module = DiscoverModule.fromId(state.selectedModuleId)
        val gate = state.gate
        return buildString {
            appendLine("stage=${wire(state.stage)}")
            appendLine("selected=${wire(state.selectedModuleId)}")
            appendLine("notice=${wire(state.notice)}")
            appendLine("gatePhase=${gate.phase.wireValue}")
            appendLine("gateStatus=${wire(gate.message)}")
            appendLine("gateUrl=${wire(gate.url)}")
            appendLine("moduleTitle=${wire(module?.title.orEmpty())}")
            appendLine("moduleSubtitle=${wire(module?.subtitle.orEmpty())}")
            appendLine("moduleIcon=${wire(module?.icon.orEmpty())}")
            appendLine("moduleGateHost=${wire(module?.gateHost.orEmpty())}")
            appendLine("loading=${if (state.loading) 1 else 0}")
            appendLine("loadingMore=${if (state.loadingMore) 1 else 0}")
            appendLine("refreshing=${if (state.refreshing) 1 else 0}")
            appendLine("error=${wire(state.error)}")
            appendLine("query=${wire(state.query)}")
            appendLine("totalLabel=${wire(state.totalLabel)}")
            appendLine("syncSummary=${wire(state.syncSummary)}")
            appendLine("syncing=${if (state.syncing) 1 else 0}")
            appendLine("hasMore=${if (state.hasMore) 1 else 0}")
            appendLine("page=${state.page}")
            appendLine("coverDir=${wire(state.coverDir)}")
            appendLine("markDir=${wire(state.markDir, 600)}")
            appendLine("oneDate=${wire(state.oneDate)}")
            appendLine("oneDateOptionCount=${state.oneDateOptions.size}")
            state.oneDateOptions.forEachIndexed { index, option ->
                appendLine("oneDateOption.$index.date=${wire(option.first)}")
                appendLine("oneDateOption.$index.label=${wire(option.second)}")
            }
            appendLine("oneMonth=${wire(state.oneMonth)}")
            appendLine("oneDay=${wire(state.oneDay)}")
            appendLine("oneZone=${wire(state.oneZone)}")
            appendLine("oneTag=${wire(state.oneTag)}")
            appendLine("oneContentCount=${state.oneContentCount}")
            appendLine("oneTagCount=${state.oneTags.size}")
            state.oneTags.forEachIndexed { index, option ->
                appendLine("oneTag.$index.key=${wire(option.key)}")
                appendLine("oneTag.$index.label=${wire(option.label)}")
                appendLine("oneTag.$index.count=${option.count}")
            }
            appendLine("oneAccountMode=${wire(state.oneAccountMode)}")
            appendLine("oneAccountTitle=${wire(state.oneAccountTitle)}")
            appendLine("oneAccountSubtitle=${wire(state.oneAccountSubtitle)}")
            appendLine("oneAccountIsGuest=${if (state.oneAccountIsGuest) 1 else 0}")
            appendLine("oneAccountBusy=${if (state.oneAccountBusy) 1 else 0}")
            appendLine("oneAccountMessage=${wire(state.oneAccountMessage)}")
            appendLine("oneLoginMobile=${wire(state.oneLoginMobile)}")
            appendLine("oneLoginPasswordLength=${state.oneLoginPassword.length}")
            appendLine("oneHlsPlayback=${if (state.oneHlsPlayback) 1 else 0}")
            appendLine("oneShowStartupDuration=${if (state.oneShowStartupDuration) 1 else 0}")
            appendLine("oneFastStart=${if (state.oneFastStart) 1 else 0}")
            appendLine("oneMonthOptionCount=${state.oneMonthOptions.size}")
            state.oneMonthOptions.forEachIndexed { index, option ->
                appendLine("oneMonthOption.$index.key=${wire(option.first)}")
                appendLine("oneMonthOption.$index.label=${wire(option.second)}")
            }
            appendLine("oneMonthDayCount=${state.oneMonthDays.size}")
            state.oneMonthDays.forEachIndexed { index, option ->
                appendLine("oneMonthDay.$index.key=${wire(option.first)}")
                appendLine("oneMonthDay.$index.label=${wire(option.second)}")
            }
            appendLine("huangguoLineCount=${state.huangguoLines.size}")
            appendLine("huangguoLineIndex=${state.huangguoLineIndex}")
            state.huangguoLines.forEachIndexed { index, line ->
                appendLine("huangguoLine.$index=${wire(line.removePrefix("https://"), 200)}")
                val latency = state.huangguoLineProbes[line] ?: -1
                appendLine("huangguoLine.$index.latency=$latency")
            }
            appendLine("huangguoLineSummary=${wire(state.huangguoLineSummary, 240)}")
            appendLine("huangguoLineMessage=${wire(state.huangguoLineMessage, 300)}")
            appendLine("huangguoLineBusy=${if (state.huangguoLineBusy) 1 else 0}")
            appendLine("huangguoDeadLineCount=${state.huangguoDeadLines.size}")
            state.huangguoDeadLines.forEachIndexed { index, line ->
                appendLine("huangguoDeadLine.$index=${wire(line.removePrefix("https://"), 200)}")
            }
            appendLine("huangguoTopicsOpen=${if (state.huangguoTopicsOpen) 1 else 0}")
            appendLine("huangguoTopicsLoading=${if (state.huangguoTopicsLoading) 1 else 0}")
            appendLine("huangguoTopicsError=${wire(state.huangguoTopicsError)}")
            appendLine("huangguoTopicSlug=${wire(state.huangguoTopicSlug)}")
            appendLine("huangguoTopicTitle=${wire(state.huangguoTopicTitle)}")
            appendLine("huangguoAscending=${if (state.huangguoAscending) 1 else 0}")
            appendLine("huangguoAutoNext=${if (state.huangguoAutoNext) 1 else 0}")
            appendLine("huangguoTopicCount=${state.huangguoTopics.size}")
            state.huangguoTopics.forEachIndexed { index, topic ->
                val prefix = "huangguoTopic.$index."
                appendLine("${prefix}slug=${wire(topic.slug)}")
                appendLine("${prefix}title=${wire(topic.title, 160)}")
                appendLine("${prefix}count=${wire(topic.countText)}")
                appendLine("${prefix}intro=${wire(topic.intro, 260)}")
                appendLine("${prefix}cover=${wire(coverCache.expectedPath(topic.coverUrl), 600)}")
            }
            appendLine("ltx115LoggedIn=${if (state.ltx115LoggedIn) 1 else 0}")
            appendLine("ltxPikPakLoggedIn=${if (state.ltxPikPakLoggedIn) 1 else 0}")
            appendLine("ltxCloudRunning=${if (state.ltxCloudRunning) 1 else 0}")
            appendLine("ltxCloudStage=${wire(state.ltxCloudStage)}")
            appendLine("ltxCloudPercent=${state.ltxCloudPercent}")
            appendLine("ltxCloudElapsedMs=${state.ltxCloudElapsedMs}")
            appendLine("ltxCloudError=${wire(state.ltxCloudError)}")
            appendLine("ltxCloudKind=${wire(state.ltxCloudKind)}")
            appendLine("ltxAccountMode=${wire(state.ltxAccountMode)}")
            appendLine("ltxAccountBusy=${if (state.ltxAccountBusy) 1 else 0}")
            appendLine("ltxAccountMessage=${wire(state.ltxAccountMessage)}")
            appendLine("ltx115Nickname=${wire(state.ltx115Nickname)}")
            appendLine("ltxCookieDraftLength=${state.ltxCookieDraft.length}")
            appendLine("ltxCookieDraftMasked=${wire(state.ltxCookieDraftMasked.take(160))}")
            appendLine("ltxPikPakUserCode=${wire(state.ltxPikPakUserCode)}")
            appendLine("ltxPikPakVerifyUrl=${wire(state.ltxPikPakVerifyUrl)}")
            appendLine("ltxPikPakExpiresIn=${((state.ltxPikPakExpiresAt * 1000L - System.currentTimeMillis()).coerceAtLeast(0L) / 1000L)}")
            appendLine("javHomeLoading=${if (state.javHomeLoading) 1 else 0}")
            appendLine("javHomeError=${wire(state.javHomeError)}")
            appendLine("javShuffleSeed=${state.javShuffleSeed}")
            appendLine("javSourcePanelOpen=${state.javSourcePanelOpen}")
            appendLine("javSelectedSource=${wire(state.javSelectedSource)}")
            appendLine("javAutoDetecting=${state.javAutoDetecting}")
            appendLine("javSourceCount=${state.javSources.size}")
            state.javSources.forEachIndexed { index, source ->
                val prefix = "javSource.$index."
                appendLine("${prefix}id=${wire(source.id)}")
                appendLine("${prefix}title=${wire(source.title)}")
                appendLine("${prefix}detail=${wire(source.detail)}")
                appendLine("${prefix}loading=${source.loading}")
                appendLine("${prefix}available=${source.available}")
                appendLine("${prefix}message=${wire(source.message)}")
                appendLine("${prefix}qualities=${wire(source.qualities.joinToString(" / "))}")
                appendLine("${prefix}probingQuality=${source.probingQuality}")
                appendLine("${prefix}selected=${source.selected}")
            }
            appendLine("javSubpageUrl=${wire(state.javSubpageUrl, 500)}")
            appendLine("javSubpageTitle=${wire(state.javSubpageTitle)}")
            state.javHome?.let { home ->
                appendLine("javRankingCount=${home.rankingLinks.size}")
                home.rankingLinks.forEachIndexed { index, link ->
                    val prefix = "javRanking.$index."
                    appendLine("${prefix}slug=${wire(link.slug)}")
                    appendLine("${prefix}title=${wire(link.title, 120)}")
                    appendLine("${prefix}badge=${wire(link.badge)}")
                    appendLine("${prefix}url=${wire(link.url, 400)}")
                    appendLine("${prefix}cover=${wire(coverCache.expectedPath(link.coverUrl), 600)}")
                }
                appendLine("javActorCount=${home.actorPreviews.size}")
                home.actorPreviews.forEachIndexed { index, actor ->
                    val prefix = "javActor.$index."
                    appendLine("${prefix}slug=${wire(actor.slug)}")
                    appendLine("${prefix}name=${wire(actor.name, 100)}")
                    appendLine("${prefix}score=${wire(actor.score)}")
                    appendLine("${prefix}specs=${wire(actor.specs)}")
                    appendLine("${prefix}url=${wire(actor.url, 400)}")
                    appendLine("${prefix}videoCount=${actor.videos.size}")
                    actor.videos.forEachIndexed { vi, video ->
                        val vp = "${prefix}video.$vi."
                        appendLine("${vp}id=${wire(video.id)}")
                        appendLine("${vp}title=${wire(video.title, 160)}")
                        appendLine("${vp}code=${wire(video.code)}")
                        appendLine("${vp}cover=${wire(coverCache.expectedPath(video.coverUrl), 600)}")
                        appendLine("${vp}url=${wire(video.url, 400)}")
                    }
                }
                appendLine("javSectionCount=${home.sections.size}")
                home.sections.forEachIndexed { index, section ->
                    val prefix = "javSection.$index."
                    appendLine("${prefix}id=${wire(section.id)}")
                    appendLine("${prefix}title=${wire(section.title, 120)}")
                    appendLine("${prefix}more=${wire(section.moreUrl, 400)}")
                    appendLine("${prefix}random=${if (section.isRandom) 1 else 0}")
                    appendLine("${prefix}videoCount=${section.videos.size}")
                    section.videos.forEachIndexed { vi, video ->
                        val vp = "${prefix}video.$vi."
                        appendLine("${vp}id=${wire(video.id)}")
                        appendLine("${vp}title=${wire(video.title, 180)}")
                        appendLine("${vp}code=${wire(video.code)}")
                        appendLine("${vp}cover=${wire(coverCache.expectedPath(video.coverUrl), 600)}")
                        appendLine("${vp}url=${wire(video.url, 400)}")
                        appendLine("${vp}score=${wire(video.score)}")
                        appendLine("${vp}badge=${wire(video.badge)}")
                    }
                }
            }
            appendLine("categoryCount=${state.categories.size}")
            appendLine("selectedCategory=${wire(state.selectedCategoryId)}")
            state.categories.forEachIndexed { index, category ->
                appendLine("category.$index.id=${wire(category.id)}")
                appendLine("category.$index.label=${wire(category.label)}")
            }
            appendLine("itemCount=${state.items.size}")
            state.items.forEachIndexed { index, item ->
                val local = coverCache.expectedPath(item.coverUrl)
                appendLine("item.$index.id=${wire(item.id)}")
                appendLine("item.$index.title=${wire(item.title)}")
                appendLine("item.$index.subtitle=${wire(item.subtitle)}")
                appendLine("item.$index.cover=${wire(local, 600)}")
                appendLine("item.$index.coverUrl=${wire(item.coverUrl, 600)}")
                appendLine("item.$index.tags=${wire(item.tags.joinToString(" · "))}")
                appendLine("item.$index.badge=${wire(item.badge)}")
                appendLine("item.$index.pageUrl=${wire(item.url, 600)}")
            }
            val detail = state.detail
            appendLine("detailLoading=${if (state.detailLoading) 1 else 0}")
            appendLine("detailError=${wire(state.detailError)}")
            appendLine("detailCount=${if (detail != null) 1 else 0}")
            if (detail != null) {
                val localDetailCover = coverCache.expectedPath(detail.coverUrl)
                appendLine("detail.id=${wire(detail.id)}")
                appendLine("detail.module=${wire(detail.moduleId)}")
                appendLine("detail.liked=${if (state.detailLiked) 1 else 0}")
                appendLine("detail.title=${wire(detail.title, 500)}")
                appendLine("detail.subtitle=${wire(detail.subtitle, 700)}")
                appendLine("detail.meta=${wire(detail.meta, 700)}")
            appendLine("detail.date=${wire(detail.dateText, 100)}")
            appendLine("detail.actionMessage=${wire(state.detailActionMessage, 240)}")
            appendLine("detailTagCount=${detail.tags.size}")
            detail.tags.forEachIndexed { index, tag ->
                appendLine("detailTag.$index=${wire(tag, 120)}")
            }
            appendLine("detailBlockCount=${detail.blocks.size}")
            detail.blocks.forEachIndexed { index, block ->
                val prefix = "detailBlock.$index"
                appendLine("$prefix.kind=${wire(block.kind, 20)}")
                val isImage = block.kind == "image"
                appendLine("$prefix.cover=${wire(if (isImage) coverCache.expectedPath(block.value) else "", 600)}")
                appendLine("$prefix.alt=${wire(block.alt, 200)}")
                appendLine("$prefix.value=${wire(block.value, if (isImage) 600 else 1600)}")
                appendLine("$prefix.url=${wireUrl(block.url)}")
            }
                appendLine("detail.cover=${wire(localDetailCover, 600)}")
                appendLine("detail.coverUrl=${wire(detail.coverUrl, 600)}")
                appendLine("detail.synopsis=${wireLong(detail.synopsis, 1600)}")
                appendLine("detail.pageUrl=${wire(detail.pageUrl, 900)}")
                appendLine("resourceCount=${detail.resources.size}")
                detail.resources.forEachIndexed { index, resource ->
                    appendLine("resource.$index.label=${wire(resource.label, 240)}")
                    appendLine("resource.$index.kind=${wire(resource.kind)}")
                }
            }
            // ── 第十八轮：ONE 详情页 + ONE 播放器 ──────────────────────────────────────────
            val oneDetail = state.oneDetail
            appendLine("oneDetailLoading=${if (state.oneDetailLoading) 1 else 0}")
            appendLine("oneDetailError=${wire(state.oneDetailError, 500)}")
            appendLine("oneDetailMessage=${wire(state.oneDetailMessage, 500)}")
            appendLine("oneDetailCount=${if (oneDetail != null) 1 else 0}")
            appendLine("onePlayerOpen=${if (state.onePlayerOpen) 1 else 0}")
            appendLine("onePlayerTitle=${wire(state.onePlayerTitle, 500)}")
            appendLine("onePlayerLoading=${if (state.onePlayerLoading) 1 else 0}")
            appendLine("onePlayerPaused=${if (state.onePlayerPaused) 1 else 0}")
            appendLine("onePlayerMuted=${if (state.onePlayerMuted) 1 else 0}")
            appendLine("onePlayerError=${wire(state.onePlayerError, 500)}")
            appendLine("onePlayerPositionMs=${state.onePlayerPositionMs}")
            appendLine("onePlayerDurationMs=${state.onePlayerDurationMs}")
            appendLine("onePlayerLineIndex=${state.onePlayerLineIndex?.toString().orEmpty()}")
            appendLine("onePlayerResumeMs=${state.onePlayerResumeMs}")
            appendLine("onePlayerSpeed=${String.format(java.util.Locale.ROOT, "%.2f", state.onePlayerSpeed)}")
            appendLine("onePlayerHoldSpeedRate=${String.format(java.util.Locale.ROOT, "%.2f", state.onePlayerHoldSpeedRate)}")
            appendLine("onePlayerCanSwitchLine=${if (state.onePlayerOpen && onePlaybackCandidates.size > 1) 1 else 0}")
            if (oneDetail != null) {
                appendLine("oneDetail.id=${oneDetail.id}")
                appendLine("oneDetail.title=${wire(oneDetail.title, 500)}")
                appendLine("oneDetail.author=${wire(oneDetail.author, 200)}")
                appendLine("oneDetail.day=${wire(oneDetail.publishedDay, 40)}")
                appendLine("oneDetail.desc=${wireLong(oneDetail.description, 1800)}")
                appendLine("oneDetail.cover=${wire(coverCache.expectedPath(oneDetail.coverUrl), 600)}")
                appendLine("oneDetail.coverUrl=${wire(oneDetail.coverUrl, 600)}")
                appendLine("oneDetail.videoLength=${wire(oneDetail.videoLength, 40)}")
                appendLine("oneDetail.views=${wire(OneMediaPlayback.countText(oneDetail.views))}")
                appendLine("oneDetail.likes=${wire(OneMediaPlayback.countText(oneDetail.likeNumber))}")
                appendLine("oneDetail.collections=${wire(OneMediaPlayback.countText(oneDetail.collectionNumber))}")
                appendLine("oneDetail.replies=${wire(OneMediaPlayback.countText(oneDetail.replyCounts))}")
                appendLine("oneDetail.liked=${if (state.oneDetailLiked) 1 else 0}")
                appendLine("oneDetail.downloading=${if (state.oneDownloading) 1 else 0}")
                appendLine("oneDetail.hasVideo=${if (oneDetail.mp4Paths.isNotEmpty() || oneDetail.hlsPaths.isNotEmpty()) 1 else 0}")
                appendLine("oneDetail.mp4Count=${oneDetail.mp4Paths.size}")
                appendLine("oneDetail.hlsCount=${oneDetail.hlsPaths.size}")
                appendLine("oneDetail.tagCount=${oneDetail.tags.size}")
                oneDetail.tags.forEachIndexed { index, tag ->
                    appendLine("oneDetail.tag.$index=${wire(tag, 120)}")
                }
                val lineHosts = repository.oneLineHosts()
                appendLine("oneDetail.lineCount=${lineHosts.size}")
                appendLine("oneDetail.lineIndex=${state.oneDetailLineIndex?.toString().orEmpty()}")
                appendLine("oneDetail.testingLines=${if (state.oneTestingLines) 1 else 0}")
                lineHosts.forEachIndexed { index, host ->
                    appendLine("oneDetail.line.$index.label=${wire(host.removePrefix("https://").removePrefix("http://"), 200)}")
                    appendLine("oneDetail.line.$index.latency=${state.oneLineLatencies[index] ?: -1}")
                }
                val series = state.oneSeries
                appendLine("oneSeriesCount=${series?.chapters?.size ?: 0}")
                appendLine("oneSeries.title=${wire(series?.title.orEmpty(), 400)}")
                series?.chapters?.forEachIndexed { index, chapter ->
                    appendLine("oneSeries.chapter.$index.id=${chapter.id}")
                    appendLine("oneSeries.chapter.$index.index=${chapter.index}")
                    appendLine("oneSeries.chapter.$index.title=${wire(chapter.title, 300)}")
                    appendLine("oneSeries.chapter.$index.cover=${wire(coverCache.expectedPath(chapter.thumbUrl), 600)}")
                    appendLine("oneSeries.chapter.$index.day=${wire(chapter.publishedDay, 40)}")
                }
                val collection = state.oneCollection
                appendLine("oneCollection.title=${wire(collection?.title.orEmpty(), 400)}")
                appendLine("oneCollection.count=${collection?.items?.size ?: 0}")
                collection?.items?.forEachIndexed { index, item ->
                    appendLine("oneCollection.item.$index.id=${wire(item.id, 40)}")
                    appendLine("oneCollection.item.$index.title=${wire(item.title, 500)}")
                    appendLine("oneCollection.item.$index.cover=${wire(coverCache.expectedPath(item.coverUrl), 600)}")
                    appendLine("oneCollection.item.$index.summary=${wire(item.summary, 500)}")
                    appendLine("oneCollection.item.$index.author=${wire(item.author, 160)}")
                }
                appendLine("oneCommentCount=${state.oneComments.size}")
                appendLine("oneCommentsExpanded=${if (state.oneCommentsExpanded) 1 else 0}")
                appendLine("oneCommentsPage=${state.oneCommentsPage}")
                appendLine("oneCommentsHasMore=${if (state.oneCommentsHasMore) 1 else 0}")
                appendLine("oneCommentsLoading=${if (state.oneCommentsLoading) 1 else 0}")
                state.oneComments.forEachIndexed { index, comment ->
                    appendLine("oneComment.$index.id=${comment.id}")
                    appendLine("oneComment.$index.author=${wire(comment.author, 160)}")
                    appendLine("oneComment.$index.text=${wireLong(comment.text, 1200)}")
                    appendLine("oneComment.$index.day=${wire(comment.createdDay, 40)}")
                    appendLine("oneComment.$index.likes=${wire(OneMediaPlayback.countText(comment.likes))}")
                    appendLine("oneComment.$index.replies=${wire(OneMediaPlayback.countText(comment.replyCount))}")
                    appendLine("oneComment.$index.avatar=${wire(coverCache.expectedPath(comment.avatarUrl), 600)}")
                    appendLine("oneComment.$index.imgCount=${comment.images.take(3).size}")
                    comment.images.take(3).forEachIndexed { imageIndex, image ->
                        appendLine("oneComment.$index.img.$imageIndex=${wire(coverCache.expectedPath(image), 600)}")
                    }
                }
            }
        }
    }

    /** 供事件路由读取某条资源链接（native 不保存完整长 URL）。 */
    fun resourceAt(index: Int): com.hzs.mo.domain.discover.DiscoverResource? =
        _uiState.value.detail?.resources?.getOrNull(index)

    fun detailPageUrl(): String = _uiState.value.detail?.pageUrl.orEmpty()

    private fun wire(value: String, limit: Int = 360): String =
        value.replace('\n', ' ').replace('\r', ' ').replace("=", "＝").take(limit)

    /** URL 字段保留查询串里的 '='，只清掉换行并把事件分隔符 '|' 做百分号转义。 */
    private fun wireUrl(value: String, limit: Int = 900): String =
        value.replace('\n', ' ').replace('\r', ' ').replace("|", "%7C").take(limit)

    private fun wireLong(value: String, limit: Int): String =
        value.replace("\n", " ⏎ ").replace('\r', ' ').replace("=", "＝").take(limit)

    companion object {
        const val LTX_GATE_PREFS = "mom_ltx_gate"
        const val LTX_VERIFIED_AT_KEY = "mom.ltx.gate.verifiedAt.v2"
        const val LTX_GATE_TTL_MS = 12L * 60L * 60L * 1000L
        const val LTX_SYNC_DEBOUNCE_MS = 12_000L

        /** 最近 N 天日期选项（第一项为今天），用于 ONE 模块日历胶囊菜单。 */
        fun oneDateOptions(now: Long = System.currentTimeMillis(), days: Int = 7): List<Pair<String, String>> {
            val count = days.coerceIn(1, 31)
            val calendar = Calendar.getInstance()
            calendar.time = Date(now)
            val format = SimpleDateFormat("yyyy-MM-dd", Locale.ROOT)
            val labelFormat = SimpleDateFormat("MM-dd", Locale.CHINA)
            val result = ArrayList<Pair<String, String>>(count)
            for (offset in 0 until count) {
                val date = calendar.time
                val label = if (offset == 0) "今天 · ${labelFormat.format(date)}" else labelFormat.format(date)
                result.add(format.format(date) to label)
                calendar.add(Calendar.DAY_OF_YEAR, -1)
            }
            return result
        }

        /** ONE 整月归档选项：本月起向前 N 个月，第一项为「本月 · M月」。 */
        fun oneMonthOptions(now: Long = System.currentTimeMillis(), months: Int = 60): List<Pair<String, String>> {
            val count = months.coerceIn(1, 120)
            val calendar = Calendar.getInstance()
            calendar.time = Date(now)
            val keyFormat = SimpleDateFormat("yyyy-MM", Locale.ROOT)
            val result = ArrayList<Pair<String, String>>(count)
            for (offset in 0 until count) {
                val date = calendar.time
                val key = keyFormat.format(date)
                val monthNumber = Calendar.getInstance().apply { time = date }.get(Calendar.MONTH) + 1
                val year = Calendar.getInstance().apply { time = date }.get(Calendar.YEAR)
                val label = if (offset == 0) "本月 · ${monthNumber}月" else "${year}年${monthNumber}月"
                result.add(key to label)
                calendar.add(Calendar.MONTH, -1)
            }
            return result
        }

        /** ONE 按日筛选选项：指定自然月的全部日期，倒序排列（今天在首位并标注）。 */
        fun oneMonthDays(month: String, now: Long = System.currentTimeMillis()): List<Pair<String, String>> {
            if (!month.matches(Regex("""\d{4}-\d{2}"""))) return emptyList()
            val (year, monthNumber) = month.split("-").mapNotNull { it.toIntOrNull() }.takeIf { it.size == 2 } ?: return emptyList()
            if (monthNumber !in 1..12) return emptyList()
            val calendar = Calendar.getInstance().apply {
                clear()
                set(year, monthNumber - 1, 1)
            }
            val lastDay = calendar.getActualMaximum(Calendar.DAY_OF_MONTH)
            val today = Calendar.getInstance().apply { time = Date(now) }
            val todayKey = SimpleDateFormat("yyyy-MM-dd", Locale.ROOT).format(today.time)
            val result = ArrayList<Pair<String, String>>(lastDay)
            for (day in lastDay downTo 1) {
                val key = String.format(Locale.ROOT, "%04d-%02d-%02d", year, monthNumber, day)
                val label = if (key == todayKey) "今天 · ${monthNumber}月${day}日"
                else String.format(Locale.ROOT, "%d月%d日", monthNumber, day)
                result.add(key to label)
            }
            return result
        }
    }

}