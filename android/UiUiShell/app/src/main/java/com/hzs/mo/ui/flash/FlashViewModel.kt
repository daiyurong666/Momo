package com.hzs.mo.ui.flash

import android.graphics.Bitmap
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.hzs.mo.domain.flash.FlashFeedEngine
import com.hzs.mo.domain.flash.LtxCatalog
import com.hzs.mo.domain.model.FlashAVScanResult
import com.hzs.mo.domain.model.FlashDownloadState
import com.hzs.mo.domain.model.FlashLtxSearchItem
import com.hzs.mo.domain.model.ShellTab
import com.hzs.mo.domain.repository.FlashRepository
import com.hzs.mo.domain.repository.FlashSearchRepository
import com.hzs.mo.domain.repository.SettingsRepository
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.ByteArrayOutputStream
import javax.inject.Inject

/**
 * 快闪页 ViewModel（UDF 状态枢轴，等价 MOM 0.12.1 FlashSection + FlashChromeOverlay + FlashRecognitionSearchModel）：
 *  - 下行：FlashFeedEngine + FlashPlayerController + FlashSearchRepository → [FlashUiState] → native UiUi；
 *  - 上行：native 事件（active / refresh / mute / favorite / download / recognize / recognizeClose /
 *    recognizeSelect|idx / recognizeSearch|code / searchBeginEdit|text / searchSubmit|text / searchLoadMore /
 *    searchClose / searchCover|group|idx / searchOpen|group|idx 等）；
 *  - 关键行为对齐 0.12.1：
 *      · 左上刷新只做 reshuffle，不重新请求网络；进入页面每次都 reseed（重排并回到第 0 条）；
 *      · 自动刷新 60s 轮询：首次 last<=0 只写当前时间，到期才 refreshFromScratch 并回到第一条；
 *      · 活跃切换预热 ±1 与后两条（最多 4 个播放器）与相邻缩略图；滑到倒数第 4 条继续 loadNext；
 *      · 识图：立即打开半屏 Sheet，截取当前帧上传 avscan，展示番号/最高相似度/候选切换/匹配帧；
 *      · 识图搜索：先展示 LTX 内置目录结果，再等待 JAV 全站索引，支持分页、重试、取消与关键词重搜；
 *      · 切换条目时重置识图/搜索/非进行中的下载状态，任务取消，不把旧结果带进新条目。
 */
@HiltViewModel
class FlashViewModel internal constructor(
    private val repository: FlashRepository,
    private val searchRepository: FlashSearchRepository,
    private val settingsRepository: SettingsRepository,
    private val clipboard: FlashClipboard,
    engineDispatcher: CoroutineDispatcher,
) : ViewModel() {
    @Inject
    constructor(
        repository: FlashRepository,
        searchRepository: FlashSearchRepository,
        settingsRepository: SettingsRepository,
        clipboard: FlashClipboard,
    ) : this(repository, searchRepository, settingsRepository, clipboard, Dispatchers.IO)

    private val engine = FlashFeedEngine(repository, ioDispatcher = engineDispatcher)
    private val _uiState = MutableStateFlow(
        FlashUiState(favorites = runCatching { repository.favorites() }.getOrDefault(emptySet()))
    )
    val uiState: StateFlow<FlashUiState> = _uiState.asStateFlow()

    /** MainActivity 绑定：视频帧直推 native（约 20fps，不进 StateFlow）。 */
    var frameListener: ((itemId: Int, width: Int, height: Int, rgba: ByteArray) -> Unit)? = null

    /** MainActivity 绑定：视频原始像素尺寸（竖屏「只缩不放」与转屏按钮判断）。 */
    var videoSizeListener: ((itemId: Int, width: Int, height: Int) -> Unit)? = null

    /** MainActivity 绑定：识图本地帧 / 匹配帧 / 搜索封面图片直推 native；空字节数组=移除该 key。 */
    var imageListener: ((key: String, bytes: ByteArray) -> Unit)? = null

    private val player = FlashPlayerController(
        onFrame = { itemId, width, height, rgba ->
            lastFrameItemId = itemId
            lastFrameWidth = width
            lastFrameHeight = height
            lastFrameRgba = rgba
            frameListener?.invoke(itemId, width, height, rgba)
        },
        onPrepared = { itemId, durationMs, videoWidth, videoHeight ->
            if (videoWidth > 0 && videoHeight > 0) {
                videoSizeListener?.invoke(itemId, videoWidth, videoHeight)
            }
            _uiState.update { state ->
                if (state.activeItem?.id == itemId) {
                    state.copy(durationMs = if (durationMs > 0) durationMs.toLong() else state.durationMs)
                } else {
                    state
                }
            }
        },
        onPosition = { positionMs, durationMs, paused ->
            if (!scrubbing) {
                val activeId = _uiState.value.activeItem?.id
                _uiState.update { state ->
                    if (state.activeItem?.id == activeId) {
                        state.copy(
                            positionMs = positionMs.toLong().coerceAtLeast(0L),
                            durationMs = if (durationMs > 0) durationMs.toLong() else state.durationMs,
                            isPaused = paused,
                        )
                    } else {
                        state
                    }
                }
            }
        },
        onError = { message -> toast(message) },
    )

    private var tabVisible = false
    private var playerItemId = 0
    private var scrubbing = false
    private var wasPlayingBeforeScrub = false
    private var enterJob: Job? = null
    private var loadMoreJob: Job? = null
    private var autoRefreshJob: Job? = null
    private var autoRefreshPollJob: Job? = null
    private var recognizeJob: Job? = null
    private var matchImageJob: Job? = null
    private var searchJavJob: Job? = null
    private var searchLtxJob: Job? = null
    private var searchSequence = 0L
    private val coverJobs = HashMap<String, Job>()
    private val requestedCovers = HashSet<String>()
    private val thumbRequests = HashSet<Int>()

    // 最近一帧（识图用）：RGBA8888 自下而上；仅在主线程读写。
    private var lastFrameItemId = 0
    private var lastFrameWidth = 0
    private var lastFrameHeight = 0
    private var lastFrameRgba: ByteArray? = null

    init {
        // 设置页隐私模式 → 快闪视频模糊（对应 mom.privacyMode；只模糊画面不遮挡操作层）。
        viewModelScope.launch {
            settingsRepository.settings.collect { settings ->
                val privacy = settings.privacyMode
                if (_uiState.value.privacyMode != privacy) {
                    _uiState.update { it.copy(privacyMode = privacy) }
                }
            }
        }
        // 第二十五轮：App 启动即后台恢复快照/拉取首屏并预加载第一条视频（暂停态 prepared），
        // 用户点开快闪 tab 时直接 resume，不再等待 hydrate + 网络首屏 + MediaPlayer prepare。
        viewModelScope.launch {
            engine.hydrate()
            publish(resetActive = true)
            engine.loadFirstPageIfNeeded()
            if (engine.items.isNotEmpty()) {
                engine.reshuffle()
            }
            publish(resetActive = true)
            prefetchThumbnails()
            preloadFirstItemForInstantOpen()
            if (tabVisible) {
                prefetchThumbnails()
                syncPlayer(forceReload = false, autoPlay = true)
                ensureAutoRefreshPolling()
            }
        }
    }

    /** 自动刷新轮询：仅在快闪可见且设置开启时每 60 秒检查一次（PeachFlashAutoRefreshHoursKey，0=关闭）。 */
    private fun ensureAutoRefreshPolling() {
        val hours = runCatching { repository.autoRefreshHours() }.getOrDefault(0)
        if (hours <= 0) return
        if (autoRefreshPollJob?.isActive == true) return
        autoRefreshPollJob = viewModelScope.launch {
            while (isActive && tabVisible) {
                delay(AUTO_REFRESH_POLL_MS)
                if (tabVisible) maybeAutoRefresh()
            }
        }
    }

    // ---- 与 ShellViewModel 的联动 ----

    fun onSelectedTabChanged(tab: ShellTab) {
        val visible = tab == ShellTab.Flash
        if (visible == tabVisible) return
        tabVisible = visible
        if (visible) enterFlash() else leaveFlash()
    }

    private fun enterFlash() {
        enterJob?.cancel()
        enterJob = viewModelScope.launch {
            val hadItems = engine.items.isNotEmpty()
            _uiState.update { it.copy(isLoading = !hadItems, errorText = null) }
            engine.hydrate()
            if (!hadItems) {
                publish(resetActive = true)
                engine.loadFirstPageIfNeeded()
                if (engine.items.isNotEmpty() && _uiState.value.items.firstOrNull()?.id != engine.items.firstOrNull()?.id) {
                    engine.reshuffle()
                }
                publish(resetActive = true)
            } else {
                // 保留启动时预加载并已 prepare 的首条顺序，不重新洗牌换走它；
                // 同时保留已缓存首帧与当前进度，避免进入页面时先闪空再等下一帧。
                publish(resetActive = false)
            }
            if (!tabVisible) return@launch
            prefetchThumbnails()
            syncPlayer(forceReload = false, autoPlay = true)
            ensureAutoRefreshPolling()
            maybeAutoRefresh()
        }
    }

    private fun preloadFirstItemForInstantOpen() {
        if (tabVisible || playerItemId != 0) return
        val state = _uiState.value
        val item = state.activeItem ?: return
        val entries = buildPlayerEntries(state.items, state.activeIndex).take(1)
        if (entries.isEmpty()) return
        playerItemId = item.id
        player.preload(entries, item.id, state.isMuted)
    }

    private fun leaveFlash() {
        enterJob?.cancel()
        enterJob = null
        autoRefreshPollJob?.cancel()
        autoRefreshPollJob = null
        autoRefreshJob?.cancel()
        autoRefreshJob = null
        // 只暂停不销毁：保留已 prepared 的当前条，再次进入快闪直接 resume（秒见视频）。
        player.pause()
        scrubbing = false
        clearFrame()
        cancelOverlayJobs(clearImages = true)
        _uiState.update {
            it.copy(
                isPaused = true,
                recognition = FlashRecognitionUiState(),
                search = FlashSearchUiState(),
            )
        }
    }

    // ---- native 用户事件 ----

    fun onActiveIndexChanged(index: Int) {
        val state = _uiState.value
        if (index !in state.items.indices || index == state.activeIndex) return
        val item = state.items[index]
        scrubbing = false
        clearFrame()
        cancelOverlayJobs(clearImages = true)
        _uiState.update { old ->
            val cleanedDownloads = old.downloadStates.filterNot { (id, value) ->
                id == item.id && value != FlashDownloadState.Downloading
            }
            old.copy(
                activeIndex = index,
                positionMs = 0L,
                durationMs = item.duration * 1000L,
                isPaused = true,
                downloadStates = cleanedDownloads,
                recognition = FlashRecognitionUiState(),
                search = FlashSearchUiState(),
                recognizedVisible = false,
                recognizedText = "",
            )
        }
        prefetchThumbnails()
        syncPlayer(forceReload = true, autoPlay = true)
        if (index >= state.items.size - LOAD_MORE_THRESHOLD) {
            loadMoreIfNeeded()
        }
    }

    /** 左上刷新胶囊：等价 0.12.1 refreshByShuffle——只打乱已加载条目并回到第 0 条，不重新请求网络。 */
    fun onRefresh() {
        if (engine.items.isEmpty()) {
            toast("暂无可播放的视频")
            return
        }
        engine.reshuffle()
        publish(resetActive = true)
        prefetchThumbnails()
        syncPlayer(forceReload = true, autoPlay = true)
    }

    fun onRetry() {
        viewModelScope.launch {
            _uiState.update { it.copy(isLoading = true, errorText = null) }
            engine.retry()
            publish(resetActive = false)
            engine.errorText?.let { toast(it) }
            prefetchThumbnails()
            syncPlayer(forceReload = playerItemId == 0, autoPlay = true)
        }
    }

    fun onMuteToggled() {
        val muted = !_uiState.value.isMuted
        player.setMuted(muted)
        _uiState.update { it.copy(isMuted = muted) }
    }

    fun onFavoriteToggled() {
        val item = _uiState.value.activeItem
        if (item == null) {
            toast("暂无可播放的视频")
            return
        }
        viewModelScope.launch {
            val updated = withContext(Dispatchers.IO) { repository.toggleFavorite(item.id) }
            _uiState.update { it.copy(favorites = updated) }
            toast(if (item.id in updated) "已收藏" else "已取消收藏")
        }
    }

    fun onDownloadClicked() {
        val item = _uiState.value.activeItem
        if (item == null) {
            toast("暂无可播放的视频")
            return
        }
        when (_uiState.value.downloadStates[item.id] ?: FlashDownloadState.Idle) {
            FlashDownloadState.Downloading -> {
                toast("正在下载中…")
                return
            }
            FlashDownloadState.Done -> {
                toast("已下载：mom/Downloads/${item.downloadTitle}.mp4")
                return
            }
            else -> Unit
        }
        _uiState.update {
            it.copy(downloadStates = it.downloadStates + (item.id to FlashDownloadState.Downloading))
        }
        viewModelScope.launch {
            try {
                val path = repository.downloadVideo(item.videoUrl, item.downloadTitle)
                _uiState.update {
                    it.copy(downloadStates = it.downloadStates + (item.id to FlashDownloadState.Done))
                }
                toast("已下载到 mom/Downloads：${path.substringAfterLast('/')}")
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                _uiState.update {
                    it.copy(downloadStates = it.downloadStates + (item.id to FlashDownloadState.Failed))
                }
                toast("下载失败：${error.message ?: "未知错误"}")
            }
        }
    }

    // ---- 识图半屏 Sheet（avscan）----

    fun onRecognizeClicked() {
        val item = _uiState.value.activeItem
        if (item == null) {
            toast("暂无可播放的视频")
            return
        }
        recognizeJob?.cancel()
        matchImageJob?.cancel()
        searchJavJob?.cancel()
        searchLtxJob?.cancel()
        cancelCoverJobs()
        // 与 Swift FlashPlaybackCenter 一致：只在当前激活播放器已就绪时取播放秒数；未就绪为 null，
        // 截帧回退到 1.0 秒，界面标题显示「当前播放帧」不带时间。
        val seconds = player.currentPositionMsOrNull()?.let { it / 1000.0 }
        val fallbackRgba = lastFrameRgba
        val fallbackWidth = lastFrameWidth
        val fallbackHeight = lastFrameHeight
        // 播放器帧缓冲走 3 帧轮转池复用；识图任务异步运行期间必须持有独立副本，避免被后续视频帧覆盖。
        val fallbackBytes = if (lastFrameItemId == item.id && fallbackWidth > 0 && fallbackHeight > 0) {
            fallbackRgba?.copyOf()
        } else {
            null
        }
        pushImage(KEY_RECOGNITION_LOCAL, ByteArray(0))
        pushImage(KEY_RECOGNITION_MATCH, ByteArray(0))
        _uiState.update {
            it.copy(
                recognition = FlashRecognitionUiState(
                    sheetVisible = true,
                    loading = true,
                    localSeconds = seconds ?: -1.0,
                ),
                search = FlashSearchUiState(),
                recognizedVisible = true,
                recognizedText = "",
            )
        }
        val targetId = item.id
        val videoUrl = item.videoUrl
        recognizeJob = viewModelScope.launch {
            try {
                // 主路径：按点击瞬间的播放时间精确抽帧（等价 FlashActions.captureRecognitionFrame）。
                var jpeg = repository.captureFrame(videoUrl, seconds)
                // 远端资源抽帧失败时回退到最近一帧已渲染画面，避免用户停在精确帧上却无法识图。
                if ((jpeg == null || jpeg.isEmpty()) && fallbackBytes != null) {
                    jpeg = withContext(Dispatchers.Default) {
                        frameToJpeg(fallbackWidth, fallbackHeight, fallbackBytes)
                    }
                }
                if (jpeg == null || jpeg.isEmpty()) {
                    failRecognition("取不到当前播放画面，无法识图")
                    return@launch
                }
                if (_uiState.value.activeItem?.id != targetId || !_uiState.value.recognition.sheetVisible) return@launch
                pushImage(KEY_RECOGNITION_LOCAL, jpeg)
                val results = repository.scanImage(jpeg)
                if (_uiState.value.activeItem?.id != targetId || !_uiState.value.recognition.sheetVisible) return@launch
                _uiState.update { state ->
                    if (state.activeItem?.id != targetId) return@update state
                    state.copy(
                        recognition = state.recognition.copy(
                            loading = false,
                            errorText = "",
                            results = results,
                            selectedIndex = 0,
                        ),
                        recognizedText = results.firstOrNull()?.videoCode.orEmpty(),
                    )
                }
                results.firstOrNull()?.let { loadMatchImage(it) }
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                failRecognition(error.message ?: "avscan 识图请求失败")
            }
        }
    }

    private suspend fun failRecognition(message: String) {
        withContext(Dispatchers.Main.immediate) {
            _uiState.update {
                it.copy(recognition = it.recognition.copy(loading = false, errorText = message))
            }
        }
    }

    fun onRecognizeSelected(index: Int) {
        val current = _uiState.value.recognition
        val result = current.results.getOrNull(index) ?: return
        if (!current.sheetVisible || index == current.selectedIndex) return
        _uiState.update {
            it.copy(
                recognition = it.recognition.copy(selectedIndex = index),
                recognizedText = result.videoCode,
            )
        }
        matchImageJob?.cancel()
        pushImage(KEY_RECOGNITION_MATCH, ByteArray(0))
        loadMatchImage(result)
    }

    private fun loadMatchImage(result: FlashAVScanResult) {
        val url = result.frames.firstOrNull()?.thumbUrl.orEmpty().trim()
        if (url.isEmpty()) return
        matchImageJob?.cancel()
        matchImageJob = viewModelScope.launch {
            val bytes = try {
                repository.fetchRemoteImage(url, AVSCAN_REFERER)
            } catch (error: CancellationException) {
                throw error
            } catch (_: Exception) {
                null
            }
            val selected = _uiState.value.recognition.selectedResult
            if (bytes != null && bytes.isNotEmpty() && selected?.videoCode == result.videoCode) {
                pushImage(KEY_RECOGNITION_MATCH, bytes)
            }
        }
    }

    /** 取消/关闭识图 Sheet：等价 Swift task.cancel() + 清空全部识图状态。 */
    fun onRecognizeClose() {
        recognizeJob?.cancel()
        matchImageJob?.cancel()
        searchJavJob?.cancel()
        searchLtxJob?.cancel()
        cancelCoverJobs()
        pushImage(KEY_RECOGNITION_LOCAL, ByteArray(0))
        pushImage(KEY_RECOGNITION_MATCH, ByteArray(0))
        _uiState.update {
            it.copy(
                recognition = FlashRecognitionUiState(),
                search = FlashSearchUiState(),
                recognizedVisible = false,
                recognizedText = "",
            )
        }
    }

    // ---- 识图搜索全屏页（JAV + LTX）----

    /**
     * Sheet 工具栏「搜索」：等价 Swift searchAcrossModules —— 先关闭识图 Sheet（showRecognition=false），
     * 再打开全屏搜索页；关闭搜索页后回到快闪主页面，而不是重新弹出识图 Sheet。
     */
    fun onRecognitionSearch(code: String? = null) {
        val state = _uiState.value
        if (!state.recognition.sheetVisible) return
        val query = (code ?: state.recognition.codeForSearch).trim()
        if (query.isEmpty() || state.recognition.loading) return
        performSearch(query, dismissRecognitionSheet = true)
    }

    fun onSearchInputChanged(text: String) {
        if (!_uiState.value.search.visible) return
        _uiState.update { it.copy(search = it.search.copy(input = text)) }
    }

    /** 搜索栏提交/键盘搜索键：以新关键词重新搜索，等价搜索栏 submit。 */
    fun onSearchSubmitted(text: String) {
        if (!_uiState.value.search.visible) return
        val query = text.trim()
        if (query.isEmpty()) {
            searchJavJob?.cancel()
            searchLtxJob?.cancel()
            cancelCoverJobs()
            searchSequence++
            _uiState.update { it.copy(search = FlashSearchUiState(visible = true)) }
            return
        }
        _uiState.update { it.copy(search = it.search.copy(input = query)) }
        performSearch(query)
    }

    /** 搜索栏显式清除按钮：等价 Swift `.searchable` 的清空输入，保留搜索页但清空关键词与结果。 */
    fun onSearchCleared() {
        if (!_uiState.value.search.visible) return
        searchJavJob?.cancel()
        searchLtxJob?.cancel()
        cancelCoverJobs()
        searchSequence++
        _uiState.update {
            it.copy(
                search = FlashSearchUiState(visible = true),
                recognition = it.recognition.copy(sheetVisible = false),
            )
        }
    }

    /** LTX 详情页资源链接「复制」：写入系统剪贴板并把当前资源标记为已复制（Swift quotedResourceID 语义）。 */
    fun onDetailCopyRequested(group: String, detailIndex: Int, resourceIndex: Int) {
        val search = _uiState.value.search
        if (!search.visible || group != "ltx") return
        val item = search.ltxItemAt(detailIndex) ?: return
        val resource = item.allResources.getOrNull(resourceIndex) ?: return
        val link = resource.link
        if (link.isBlank()) return
        if (!clipboard.copy("MOM ${item.code} 资源链接", link)) {
            toast("复制失败：系统剪贴板不可用")
            return
        }
        val copiedKey = "ltx|$detailIndex|$resourceIndex"
        _uiState.update { current ->
            if (!current.search.visible || current.search.ltxItemAt(detailIndex) != item) {
                return@update current
            }
            current.copy(search = current.search.copy(copiedDetail = copiedKey))
        }
    }

    /** 从详情页返回列表：清空详情页局部「已复制」标记（等价 Swift 详情视图销毁后 copiedResourceID 重置）。 */
    fun onDetailClosed() {
        _uiState.update { current ->
            if (current.search.copiedDetail.isEmpty()) current
            else current.copy(search = current.search.copy(copiedDetail = ""))
        }
    }

    fun onSearchLoadMore() {
        val state = _uiState.value
        val search = state.search
        if (!search.visible || search.javLoading || search.javLoadingMore || !search.javHasMore) return
        val keyword = search.keyword
        val nextPage = search.javPage + 1
        val sequence = searchSequence
        _uiState.update {
            it.copy(search = it.search.copy(javLoadingMore = true))
        }
        searchJavJob = viewModelScope.launch {
            try {
                val page = searchRepository.searchJav(keyword, nextPage)
                if (sequence != searchSequence || _uiState.value.search.keyword != keyword) return@launch
                _uiState.update { current ->
                    if (current.search.keyword != keyword) return@update current
                    current.copy(
                        search = current.search.copy(
                            javLoading = false,
                            javLoadingMore = false,
                            javError = "",
                            javHasMore = page.hasMore,
                            javPage = nextPage,
                            javItems = (current.search.javItems + page.items).distinctBy { it.id },
                        )
                    )
                }
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                if (sequence != searchSequence || _uiState.value.search.keyword != keyword) return@launch
                _uiState.update { current ->
                    if (current.search.keyword != keyword) return@update current
                    current.copy(
                        search = current.search.copy(
                            javLoadingMore = false,
                            javError = if (current.search.javItems.isEmpty()) {
                                error.message ?: "JavRanking 搜索失败"
                            } else {
                                ""
                            },
                        )
                    )
                }
                if (_uiState.value.search.javItems.isNotEmpty()) {
                    toast(error.message ?: "JavRanking 搜索失败")
                }
            }
        }
    }

    /** 关闭全屏搜索页，回到快闪主页面（识图 Sheet 已在进入搜索时关闭，不重新弹出）。 */
    fun onSearchClose() {
        searchJavJob?.cancel()
        searchLtxJob?.cancel()
        cancelCoverJobs()
        searchSequence++
        _uiState.update {
            it.copy(
                search = FlashSearchUiState(),
                recognition = it.recognition.copy(sheetVisible = false),
            )
        }
    }

    /**
     * 原生列表行首次展示时按需请求图片：
     *  - 搜索页行：`search:jav:<idx>` / `search:ltx:<idx>`；
     *  - 识图 Sheet 候选行：`search:avscan:<idx>`（对应 Swift FlashRecognitionSheet 的 52×34 缩略图）。
     */
    fun onSearchCoverRequested(group: String, index: Int) {
        val snapshot = _uiState.value
        val key: String
        val url: String
        val referer: String
        when (group) {
            "jav" -> {
                if (!snapshot.search.visible) return
                key = "search:jav:$index"
                url = snapshot.search.javItemAt(index)?.coverUrl.orEmpty().trim()
                referer = JAV_RANKING_REFERER
            }
            "ltx" -> {
                if (!snapshot.search.visible) return
                val rawUrl = snapshot.search.ltxItemAt(index)?.coverUrl.orEmpty().trim()
                if (rawUrl.isEmpty() || LtxCatalog.isPlaceholderCover(rawUrl)) return
                key = "search:ltx:$index"
                url = rawUrl
                referer = LTX_REFERER
            }
            "avscan" -> {
                if (!snapshot.recognition.sheetVisible || snapshot.search.visible) return
                key = "$KEY_AVSCAN_COVER_PREFIX$index"
                url = snapshot.recognition.results.getOrNull(index)
                    ?.frames?.firstOrNull()?.thumbUrl.orEmpty().trim()
                referer = AVSCAN_REFERER
            }
            else -> return
        }
        if (url.isEmpty() || !requestedCovers.add(key)) return
        val job = viewModelScope.launch {
            val bytes = try {
                repository.fetchRemoteImage(url, referer)
            } catch (error: CancellationException) {
                throw error
            } catch (_: Exception) {
                null
            } finally {
                coverJobs.remove(key)
            }
            val current = _uiState.value
            val stillWanted = if (group == "avscan") {
                current.recognition.sheetVisible && !current.search.visible
            } else {
                current.search.visible && current.search.keyword == snapshot.search.keyword
            }
            if (!requestedCovers.contains(key) || !stillWanted) return@launch
            if (bytes != null && bytes.isNotEmpty()) {
                pushImage(key, bytes)
            } else {
                // 失败时释放请求标记并通知原生清掉 coverRequested_，下一次重建可重试。
                requestedCovers.remove(key)
                pushImage(key, ByteArray(0))
            }
        }
        coverJobs[key] = job
    }

    private fun performSearch(query: String, dismissRecognitionSheet: Boolean = false) {
        searchJavJob?.cancel()
        searchLtxJob?.cancel()
        cancelCoverJobs()
        searchSequence++
        val sequence = searchSequence
        _uiState.update { current ->
            current.copy(
                recognition = if (dismissRecognitionSheet) {
                    current.recognition.copy(sheetVisible = false)
                } else {
                    current.recognition
                },
                search = FlashSearchUiState(
                    visible = true,
                    input = query,
                    keyword = query,
                    javLoading = true,
                    ltxLoading = true,
                ),
            )
        }
        // 等价 Swift FlashRecognitionSearchModel.search：先立即展示 LTX 内置目录离线结果，再等待 JAV 全站索引。
        searchLtxJob = viewModelScope.launch {
            var items: List<FlashLtxSearchItem>? = null
            var errorMessage = ""
            try {
                items = searchRepository.searchLtx(query, LTX_LIMIT)
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                errorMessage = error.message ?: "LTX 搜索失败"
            }
            if (sequence != searchSequence || _uiState.value.search.keyword != query) return@launch
            _uiState.update { current ->
                if (current.search.keyword != query) return@update current
                current.copy(
                    search = current.search.copy(
                        ltxLoading = false,
                        ltxError = errorMessage,
                        ltxItems = if (errorMessage.isEmpty()) items.orEmpty() else emptyList(),
                    )
                )
            }
            launchJavInitialSearch(query, sequence)
        }
    }

    private fun launchJavInitialSearch(query: String, sequence: Long) {
        searchJavJob?.cancel()
        searchJavJob = viewModelScope.launch {
            try {
                val page = searchRepository.searchJav(query, 1)
                if (sequence != searchSequence || _uiState.value.search.keyword != query) return@launch
                _uiState.update { current ->
                    if (current.search.keyword != query) return@update current
                    current.copy(
                        search = current.search.copy(
                            javLoading = false,
                            javLoadingMore = false,
                            javError = "",
                            javHasMore = page.hasMore,
                            javPage = 1,
                            javItems = page.items,
                        )
                    )
                }
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                if (sequence != searchSequence || _uiState.value.search.keyword != query) return@launch
                _uiState.update { current ->
                    if (current.search.keyword != query) return@update current
                    current.copy(
                        search = current.search.copy(
                            javLoading = false,
                            javLoadingMore = false,
                            javError = error.message ?: "JavRanking 搜索失败",
                            javHasMore = false,
                            javItems = emptyList(),
                        )
                    )
                }
            }
        }
    }

    private fun cancelCoverJobs() {
        coverJobs.values.forEach { it.cancel() }
        coverJobs.clear()
        requestedCovers.clear()
    }

    // ---- 播放/进度 ----

    fun onPlayPause() {
        if (_uiState.value.activeItem == null) {
            toast("暂无可播放的视频")
            return
        }
        if (playerItemId == 0) return
        if (_uiState.value.isPaused) {
            player.resume()
            _uiState.update { it.copy(isPaused = false) }
        } else {
            player.pause()
            _uiState.update { it.copy(isPaused = true) }
        }
    }

    fun onScrubBegan() {
        if (scrubbing) return
        scrubbing = true
        wasPlayingBeforeScrub = !_uiState.value.isPaused
        player.pause()
        _uiState.update { it.copy(isPaused = true) }
    }

    fun onScrub(targetMs: Long) {
        val state = _uiState.value
        val clamped = targetMs.coerceIn(0L, state.durationMs.coerceAtLeast(0L))
        player.seekTo(clamped.toInt())
        _uiState.update { it.copy(positionMs = clamped) }
    }

    fun onScrubEnded() {
        if (!scrubbing) return
        scrubbing = false
        if (wasPlayingBeforeScrub) {
            player.resume()
            _uiState.update { it.copy(isPaused = false) }
        }
    }

    /** 点击进度条跳转（不改变播放/暂停状态）。 */
    fun onSeek(targetMs: Long) {
        val state = _uiState.value
        val clamped = targetMs.coerceIn(0L, state.durationMs.coerceAtLeast(0L))
        player.seekTo(clamped.toInt())
        _uiState.update { it.copy(positionMs = clamped) }
    }

    override fun onCleared() {
        player.release()
        super.onCleared()
    }

    // ---- 内部 ----

    private fun publish(resetActive: Boolean = false) {
        val items = engine.items
        val loading = engine.isLoading
        if (resetActive) {
            clearFrame()
            cancelOverlayJobs(clearImages = true)
        }
        _uiState.update { old ->
            val target = when {
                items.isEmpty() -> 0
                resetActive -> 0
                else -> old.activeIndex.coerceIn(0, items.size - 1)
            }
            val sameItem = old.items.getOrNull(old.activeIndex)?.id == items.getOrNull(target)?.id
            old.copy(
                items = items,
                activeIndex = target,
                isLoading = loading && items.isEmpty(),
                isLoadingMore = loading && items.isNotEmpty(),
                errorText = if (items.isEmpty()) engine.errorText else null,
                durationMs = when {
                    items.isEmpty() -> 0L
                    resetActive -> items[target].duration * 1000L
                    sameItem && old.durationMs > 0L -> old.durationMs
                    else -> items[target].duration * 1000L
                },
                positionMs = if (resetActive) 0L else old.positionMs,
                isPaused = if (resetActive) true else old.isPaused,
                recognition = if (resetActive) FlashRecognitionUiState() else old.recognition,
                search = if (resetActive) FlashSearchUiState() else old.search,
                recognizedVisible = if (resetActive) false else old.recognizedVisible,
                recognizedText = if (resetActive) "" else old.recognizedText,
            )
        }
    }

    private fun syncPlayer(forceReload: Boolean = false, autoPlay: Boolean = true) {
        if (!tabVisible) return
        val state = _uiState.value
        val items = state.items
        val item = state.activeItem
        if (item == null) {
            if (playerItemId != 0) {
                playerItemId = 0
                player.stop()
            }
            return
        }
        val entries = buildPlayerEntries(items, state.activeIndex)
        if (item.id != playerItemId || forceReload) {
            playerItemId = item.id
            scrubbing = false
            if (forceReload) {
                _uiState.update {
                    it.copy(
                        isPaused = true,
                        positionMs = 0L,
                        durationMs = item.duration * 1000L,
                        recognizedVisible = false,
                        recognizedText = "",
                    )
                }
            }
            player.playAround(entries, item.id, state.isMuted, autoPlay)
        } else if (autoPlay) {
            // 已预加载/暂停的当前条：进入页面直接 resume；未 prepared 时 onPrepared 自动起播。
            player.playAround(entries, item.id, state.isMuted, autoPlay = true)
            _uiState.update { it.copy(isPaused = false, errorText = null) }
        } else {
            // 已加载更多条目：只补充预热池，不改变当前播放/暂停状态。
            player.playAround(entries, item.id, state.isMuted, autoPlay = false)
        }
    }

    private fun buildPlayerEntries(
        items: List<com.hzs.mo.domain.model.FlashItem>,
        activeIndex: Int,
    ): List<FlashPlayerEntry> {
        if (activeIndex !in items.indices) return emptyList()
        val order = listOf(activeIndex, activeIndex - 1, activeIndex + 1, activeIndex + 2)
        val seen = HashSet<Int>()
        val result = ArrayList<FlashPlayerEntry>(4)
        for (index in order) {
            if (index !in items.indices || !seen.add(index)) continue
            val item = items[index]
            if (item.videoUrl.isBlank()) continue
            result.add(FlashPlayerEntry(item.id, item.videoUrl))
            if (result.size >= MAX_PLAYERS) break
        }
        return result
    }

    private fun loadMoreIfNeeded() {
        if (loadMoreJob?.isActive == true || engine.isLoading || !engine.hasMore) return
        loadMoreJob = viewModelScope.launch {
            _uiState.update { it.copy(isLoadingMore = it.items.isNotEmpty(), isLoading = false) }
            engine.loadNext()
            publish(resetActive = false)
            if (engine.errorText != null && engine.items.isNotEmpty()) {
                toast(engine.errorText.orEmpty())
            }
            val state = _uiState.value
            val center = (state.activeIndex + 2).coerceIn(0, (state.items.size - 1).coerceAtLeast(0))
            prefetchThumbnails(centerOverride = center)
            syncPlayer(forceReload = false, autoPlay = false)
        }
    }

    private fun prefetchThumbnails(centerOverride: Int? = null) {
        val state = _uiState.value
        val items = state.items
        if (items.isEmpty()) return
        val center = (centerOverride ?: state.activeIndex).coerceIn(0, items.size - 1)
        for (index in (center - 1)..(center + 2)) {
            val item = items.getOrNull(index) ?: continue
            val url = item.thumbUrl ?: continue
            if (state.thumbnails.containsKey(item.id) || item.id in thumbRequests) continue
            thumbRequests.add(item.id)
            viewModelScope.launch {
                val bytes = try {
                    withContext(Dispatchers.IO) {
                        repository.fetchThumbnail(url)?.let { ThumbnailCodec.downscaleForNative(it) }
                    }
                } catch (error: CancellationException) {
                    throw error
                } catch (_: Exception) {
                    null
                }
                thumbRequests.remove(item.id)
                if (bytes == null || bytes.isEmpty()) return@launch
                _uiState.update { current ->
                    if (current.items.none { it.id == item.id }) return@update current
                    val updated = current.thumbnails + (item.id to bytes)
                    val active = current.activeIndex.coerceIn(0, (current.items.size - 1).coerceAtLeast(0))
                    val keep = HashSet<Int>()
                    for (j in (active - 3)..(active + 3)) {
                        current.items.getOrNull(j)?.let { keep.add(it.id) }
                    }
                    current.copy(thumbnails = updated.filterKeys { it in keep })
                }
            }
        }
    }

    /** 自动刷新（等价 0.12.1 的 60s 轮询）：首次只写当前时间，到期才从入口页重拉并回到第一条。 */
    private fun maybeAutoRefresh() {
        val hours = runCatching { repository.autoRefreshHours() }.getOrDefault(0)
        if (hours <= 0) return
        val last = runCatching { repository.lastAutoRefreshAtMs() }.getOrDefault(0L)
        val now = System.currentTimeMillis()
        if (last <= 0L) {
            runCatching { repository.setLastAutoRefreshAtMs(now) }
            return
        }
        if (now - last < hours * 60L * 60L * 1000L) return
        if (!tabVisible || engine.isLoading || autoRefreshJob?.isActive == true) return
        runCatching { repository.setLastAutoRefreshAtMs(now) }
        autoRefreshJob = viewModelScope.launch {
            _uiState.update { it.copy(isLoading = true, errorText = null) }
            engine.refreshFromScratch()
            publish(resetActive = true)
            if (engine.errorText == null) {
                prefetchThumbnails()
                syncPlayer(forceReload = true, autoPlay = true)
            }
        }
    }

    private fun cancelOverlayJobs(clearImages: Boolean) {
        recognizeJob?.cancel()
        recognizeJob = null
        matchImageJob?.cancel()
        matchImageJob = null
        searchJavJob?.cancel()
        searchJavJob = null
        searchLtxJob?.cancel()
        searchLtxJob = null
        searchSequence++
        cancelCoverJobs()
        if (clearImages) {
            pushImage(KEY_RECOGNITION_LOCAL, ByteArray(0))
            pushImage(KEY_RECOGNITION_MATCH, ByteArray(0))
        }
    }

    private fun clearFrame() {
        lastFrameItemId = 0
        lastFrameWidth = 0
        lastFrameHeight = 0
        lastFrameRgba = null
    }

    private fun pushImage(key: String, bytes: ByteArray) {
        imageListener?.invoke(key, bytes)
    }

    private fun toast(text: String) {
        if (text.isBlank()) return
        _uiState.update { it.copy(toast = text, toastId = it.toastId + 1) }
    }

    /** 把 GL 读回顺序（自下而上）的 RGBA 帧编码成 JPEG，用于 avscan 识图。 */
    private fun frameToJpeg(width: Int, height: Int, rgbaBottomUp: ByteArray): ByteArray? {
        if (width <= 0 || height <= 0 || rgbaBottomUp.size < width * height * 4) return null
        return try {
            val argb = IntArray(width * height)
            for (y in 0 until height) {
                val sourceRow = height - 1 - y
                val sourceBase = sourceRow * width * 4
                val destBase = y * width
                for (x in 0 until width) {
                    val i = sourceBase + x * 4
                    val r = rgbaBottomUp[i].toInt() and 0xFF
                    val g = rgbaBottomUp[i + 1].toInt() and 0xFF
                    val b = rgbaBottomUp[i + 2].toInt() and 0xFF
                    argb[destBase + x] = (0xFF shl 24) or (r shl 16) or (g shl 8) or b
                }
            }
            val bitmap = Bitmap.createBitmap(argb, width, height, Bitmap.Config.ARGB_8888)
            val output = ByteArrayOutputStream()
            val ok = bitmap.compress(Bitmap.CompressFormat.JPEG, 86, output)
            bitmap.recycle()
            if (ok) output.toByteArray() else null
        } catch (_: Throwable) {
            null
        }
    }

    private companion object {
        const val MAX_PLAYERS = 4
        const val LOAD_MORE_THRESHOLD = 4
        const val AUTO_REFRESH_POLL_MS = 60_000L
        const val LTX_LIMIT = 200
        const val KEY_RECOGNITION_LOCAL = "recognition:local"
        const val KEY_RECOGNITION_MATCH = "recognition:match"
        const val AVSCAN_REFERER = "https://www.avscan.cc/"
        const val JAV_RANKING_REFERER = "https://javranking.cc/zh-hans/"
        const val LTX_REFERER = "https://ltxlib.dpdns.org/"
        const val KEY_AVSCAN_COVER_PREFIX = "search:avscan:"
    }
}