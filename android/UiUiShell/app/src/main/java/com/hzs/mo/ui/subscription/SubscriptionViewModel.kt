package com.hzs.mo.ui.subscription

import android.content.Context
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.hzs.mo.data.DiagnosticsLogger
import com.hzs.mo.data.SubscriptionStore
import com.hzs.mo.data.discover.CoverCache
import com.hzs.mo.data.box.BoxCatalogItem
import com.hzs.mo.data.box.BoxEpisode
import com.hzs.mo.data.box.BoxModuleManifest
import com.hzs.mo.data.box.BoxValueParser
import com.hzs.mo.data.box.BoxCollectionInstaller
import com.hzs.mo.data.box.BoxImageSupport
import com.hzs.mo.data.box.BoxLoopbackGateway
import com.hzs.mo.data.box.BoxWebRuntime
import com.hzs.mo.data.subscription.HubCatalogClient
import com.hzs.mo.data.subscription.HubCookieJar
import com.hzs.mo.data.subscription.HubWatchStore
import com.hzs.mo.data.subscription.HubWebRuntime
import com.hzs.mo.data.subscription.SubscriptionPackageDecoder
import com.hzs.mo.domain.gate.GateUiState
import com.hzs.mo.domain.model.ShellTab
import com.hzs.mo.domain.subscription.DecodedBoxPackage
import com.hzs.mo.domain.subscription.DecodedHubPackage
import com.hzs.mo.domain.subscription.HubCatalogEntry
import com.hzs.mo.domain.subscription.HubDetail
import com.hzs.mo.domain.subscription.HubItem
import com.hzs.mo.domain.subscription.HubValueParser
import com.hzs.mo.domain.subscription.SubscriptionCodec
import com.hzs.mo.domain.subscription.SubscriptionImportResult
import com.hzs.mo.domain.subscription.SubscriptionKind
import com.hzs.mo.domain.subscription.SubscriptionParser
import com.hzs.mo.domain.subscription.SubscriptionRecord
import com.hzs.mo.ui.flash.FlashPlayerController
import com.hzs.mo.ui.flash.FlashPlayerEntry
import com.hzs.mo.ui.player.VideoPlaybackController
import dagger.hilt.android.lifecycle.HiltViewModel
import dagger.hilt.android.qualifiers.ApplicationContext
import java.net.HttpURLConnection
import java.net.URL
import java.util.Locale
import javax.inject.Inject
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.json.JSONObject

/**
 * 订阅页状态（MOM 0.12.1 SubscriptionSection + HubSection + BOXSection 完整页面流）：
 *  - list：Hub/BOX 双区、订阅广场入口、导入/过门/刷新；
 *  - catalog：Hub 订阅广场（key 登录、目录、导入）；
 *  - detail：订阅包详情（Hub 频道/网络/能力；BOX 来源列表）；
 *  - source：Hub 来源页（首页/分类/搜索/分页，走 HubWebRuntime 执行订阅 JS）；
 *  - sourceDetail：Hub 详情（简介、分集、播放地址解析并交给系统播放器/浏览器打开）；
 *  - BOX 详情页展示全部来源并支持跳转原来源地址（WeBox JS 原生桥在 Android 侧以独立运行时隔离，不污染 Hub）。
 */
@HiltViewModel
class SubscriptionViewModel @Inject constructor(
    @param:ApplicationContext private val context: Context,
    private val store: SubscriptionStore,
    private val logger: DiagnosticsLogger,
    private val coverCache: CoverCache,
) : ViewModel() {
    /** 第三十七轮：封面落盘回调（主线程），交给壳层直推 native 解码贴图。 */
    var coverListener: ((path: String) -> Unit)? = null
    /** 第六十四轮：订阅内置播放器 RGBA 帧 / 进度直推 native（不经 StateFlow，避免整页重排）。 */
    var playerFrameListener: ((width: Int, height: Int, rgba: ByteArray) -> Unit)? = null
    var playerProgressListener: ((positionMs: Long, durationMs: Long, paused: Boolean) -> Unit)? = null

    private fun notifyCoverReady(path: String) {
        if (path.isBlank()) return
        viewModelScope.launch(Dispatchers.Main) { coverListener?.invoke(path) }
    }


    data class UiState(
        val records: List<SubscriptionRecord> = emptyList(),
        val notice: String = "",
        val selectedId: String = "",
        val gate: GateUiState = GateUiState(),
        val busy: Boolean = false,
        val loaded: Boolean = false,
        val importOpen: Boolean = false,
        val importUrl: String = "",
        val importError: String = "",
        val importBusy: Boolean = false,
        val stage: String = "list",
        val catalogEntries: List<HubCatalogEntry> = emptyList(),
        val catalogLoading: Boolean = false,
        val catalogError: String = "",
        val catalogAccount: String = "",
        val catalogNickname: String = "",
        val catalogChannelFrozen: Boolean = false,
        val catalogChannelChecked: Boolean = false,
        val catalogAuthBusy: Boolean = false,
        val catalogAuthMessage: String = "",
        val detailKind: SubscriptionKind? = null,
        val detailRecordId: String = "",
        val detailTitle: String = "",
        val detailMeta: String = "",
        val detailSummary: String = "",
        val detailSynopsis: String = "",
        val detailTags: List<String> = emptyList(),
        val detailChannels: List<String> = emptyList(),
        val detailSources: List<Pair<String, String>> = emptyList(),
        val detailBoxSourceIndex: Int = -1,
        val sourceRecordId: String = "",
        val sourceTitle: String = "",
        val sourceSubtitle: String = "",
        val sourceLoading: Boolean = false,
        val sourceLoadingMore: Boolean = false,
        val sourceError: String = "",
        val sourceQuery: String = "",
        val sourceChannels: List<Pair<String, String>> = emptyList(),
        val sourceSelectedChannelId: String = "",
        val sourceItems: List<HubItem> = emptyList(),
        val sourcePage: Int = 1,
        val sourceHasMore: Boolean = false,
        val sourceTotalLabel: String = "",
        val sourceCoverRevision: Int = 0,
        val sourceFilterRevision: Int = 0,
        val sourceDetailLoading: Boolean = false,
        val sourceDetailError: String = "",
        val sourceDetail: HubDetail? = null,
        val sourceDetailPlaying: Boolean = false,
        val sourceDetailMessage: String = "",
        val sourceDetailLiked: Boolean = false,
        val sourceDetailActiveEpisode: Int = 0,
        val sourceDetailResumeText: String = "",
        val cookiePanelOpen: Boolean = false,
        val cookieOrigins: List<String> = emptyList(),
        val cookieDomains: List<String> = emptyList(),
        val cookieCount: Int = 0,
        val cookieMessage: String = "",
        // 第六十四轮：订阅页内置播放器（Hub / BOX 播放链路对齐 iOS HubPlayerView，不再跳出外部播放器）。
        val playerOpen: Boolean = false,
        val playerTitle: String = "",
        val playerSubtitle: String = "",
        val playerPaused: Boolean = false,
        val playerLoading: Boolean = false,
        val playerError: String = "",
    ) {
        val hubRecords: List<SubscriptionRecord> get() = records.filter { it.kind == SubscriptionKind.Hub }
        val boxRecords: List<SubscriptionRecord> get() = records.filter { it.kind == SubscriptionKind.Box }
    }

    private val _uiState = MutableStateFlow(UiState())
    val uiState: StateFlow<UiState> = _uiState.asStateFlow()
    private val _openUrl = MutableSharedFlow<String>(extraBufferCapacity = 4)
    val openUrl: SharedFlow<String> = _openUrl.asSharedFlow()
    private val _copyText = MutableSharedFlow<String>(extraBufferCapacity = 4)
    val copyText: SharedFlow<String> = _copyText.asSharedFlow()
    private val _shareFile = MutableSharedFlow<SharePayload>(extraBufferCapacity = 4)
    val shareFile: SharedFlow<SharePayload> = _shareFile.asSharedFlow()
    private val ioMutex = Mutex()
    private val favoritePrefs by lazy { context.getSharedPreferences(PREFS_HUB_FAVORITES, Context.MODE_PRIVATE) }
    private val catalogClient = HubCatalogClient(context)
    private var player: VideoPlaybackController? = null
    private var playerGeneration = 0
    private var playerCandidates: List<String> = emptyList()
    private var playerCandidateIndex = 0
    private var playerLastPositionMs = 0L
    private var playerLastDurationMs = 0L
    private var hubRuntime: HubWebRuntime? = null
    private var activeDetailRecordId = ""
    private var activeDetailKind: SubscriptionKind? = null
    private var activeHubPackage: DecodedHubPackage? = null
    private var activeBoxPackage: DecodedBoxPackage? = null
    private var boxCollectionModules: List<BoxCollectionInstaller.InstalledModule> = emptyList()
    private var boxRuntime: BoxWebRuntime? = null
    private var activeBoxManifest: BoxModuleManifest? = null
    private var boxSourceMode = false
    private var boxNextCursor: String? = null
    private var boxCatalogItems: Map<String, BoxCatalogItem> = emptyMap()
    private var boxFilters: List<BoxSelectFilter> = emptyList()
    private var boxSelectedFilters: MutableMap<String, String> = linkedMapOf()
    private var boxFiltersLoaded = false
    private var activeBoxDetailItem: BoxCatalogItem? = null
    private var activeBoxEpisodes: List<BoxEpisode> = emptyList()
    private var requestedChannelId = ""
    private var sourceGeneration = 0
    private var detailGeneration = 0
    private var sourceDetailItem: HubItem? = null
    private var catalogSyncing = false
    private var lastCatalogSyncAt = 0L

    data class SharePayload(val path: String, val mimeType: String, val title: String)

    init {
        reload()
        _uiState.value = _uiState.value.copy(catalogAccount = catalogClient.savedAccount())
        // 对齐 HubSection.task / Timer.publish(every: 180) / scenePhase.active：自动同步订阅广场。
        viewModelScope.launch {
            delay(900L)
            syncCatalogFromPlaza()
        }
        viewModelScope.launch {
            while (isActive) {
                delay(180_000L)
                syncCatalogFromPlaza()
            }
        }
    }

    fun reload() {
        viewModelScope.launch(Dispatchers.IO) {
            ioMutex.withLock {
                val loaded = store.load()
                _uiState.value = _uiState.value.copy(
                    records = loaded.records.sortedByDescending { it.importedAt },
                    notice = loaded.recoveryNotice ?: _uiState.value.notice,
                    loaded = true,
                )
                loaded.recoveryNotice?.let { logger.log("订阅索引恢复：$it") }
            }
        }
    }

    /** 对应 HubSection 的每 180 秒/进入任务时自动同步：本地 Hub 订阅若有新版本则静默更新。 */
    private fun syncCatalogFromPlaza() {
        if (catalogSyncing) return
        val now = System.currentTimeMillis()
        if (now - lastCatalogSyncAt < 8_000L) return
        val hubRecords = _uiState.value.records.filter { it.kind == SubscriptionKind.Hub }
        if (hubRecords.isEmpty()) return
        lastCatalogSyncAt = now
        catalogSyncing = true
        viewModelScope.launch(Dispatchers.IO) {
            try {
                val entries = runCatching { catalogClient.fetchCatalog() }.getOrNull().orEmpty()
                if (entries.isEmpty()) return@launch
                var updated = 0
                var changed = false
                ioMutex.withLock {
                    val current = _uiState.value.records.toMutableList()
                    for (entry in entries) {
                        val local = current.firstOrNull { it.kind == SubscriptionKind.Hub && catalogEntryMatches(entry, it) } ?: continue
                        val remoteVersion = entry.version.trim()
                        if (remoteVersion.isNotEmpty() && remoteVersion == local.version.trim()) continue
                        val bytes = runCatching { catalogClient.downloadPackage(entry) }.getOrNull() ?: continue
                        if (bytes.size > MAX_SUBSCRIPTION_BYTES) continue
                        val safeName = entry.path.substringAfterLast('/').substringBefore('?').ifBlank { "${entry.id}.json" }
                        val parsed = SubscriptionParser.parse(bytes, safeName)
                        if (parsed !is SubscriptionImportResult.Success) continue
                        val fresh = parsed.record
                        if (fresh.kind != SubscriptionKind.Hub) continue
                        val merged = fresh.copy(importedAt = local.importedAt)
                        store.savePackage(merged, bytes)
                        current.removeAll { it.kind == SubscriptionKind.Hub && it.id == local.id }
                        if (local.id != merged.id) store.deletePackage(SubscriptionKind.Hub.wireName, local.id)
                        current.add(0, merged)
                        updated += 1
                        changed = true
                    }
                    if (changed) {
                        val sorted = current.sortedByDescending { it.importedAt }
                        store.save(sorted)
                        _uiState.value = _uiState.value.copy(
                            records = sorted,
                            notice = "已自动更新 $updated 个 Hub 订阅",
                        )
                    }
                }
                if (updated > 0) {
                    logger.log("Hub 订阅广场自动同步：更新 $updated 个")
                    if (_uiState.value.stage == "catalog") loadCatalog()
                }
            } finally {
                catalogSyncing = false
            }
        }
    }

    private fun catalogEntryMatches(entry: HubCatalogEntry, record: SubscriptionRecord): Boolean {
        if (entry.id.isNotBlank() && entry.id == record.id) return true
        val base = entry.path.substringAfterLast('/').substringBefore('?')
        val recordBase = record.fileName.substringAfterLast('/')
        if (base.isNotBlank() && (base == recordBase || base == record.fileName)) return true
        return entry.id.isNotBlank() && record.id.equals(entry.id, ignoreCase = true)
    }

    /** 系统文件选择器/分享入口统一走这里：先识别 BOX，未命中再按 Hub JSON 导入。 */
    fun importBytes(bytes: ByteArray, fileName: String, fromUrl: Boolean = false) {
        val safeName = fileName.trim().ifBlank { "subscription" }.take(120)
        val validation = validateImportBytes(bytes, safeName, fromUrl)
        if (validation != null) {
            onImportFailed(validation)
            return
        }
        viewModelScope.launch(Dispatchers.IO) {
            ioMutex.withLock {
                _uiState.value = _uiState.value.copy(busy = true, importBusy = true, importError = "")
                val error = finalizeImportLocked(bytes, safeName)
                if (error != null) failImport(error)
            }
        }
    }

    fun showImport() {
        _uiState.value = _uiState.value.copy(importOpen = true, importUrl = "", importError = "", importBusy = false)
    }

    fun closeImport() {
        if (_uiState.value.importBusy) return
        _uiState.value = _uiState.value.copy(importOpen = false, importUrl = "", importError = "", importBusy = false)
    }

    fun onImportUrlChanged(text: String) {
        if (!_uiState.value.importOpen) return
        _uiState.value = _uiState.value.copy(importUrl = text.take(2048), importError = "")
    }

    /** 对应 HubImportView 的剪贴板按钮：只把剪贴板文本填入订阅地址输入框。 */
    fun onImportPaste(text: String?) {
        if (!_uiState.value.importOpen) return
        val clean = text?.trim().orEmpty()
        if (clean.isEmpty()) {
            _uiState.value = _uiState.value.copy(importError = "剪贴板为空")
        } else {
            _uiState.value = _uiState.value.copy(importUrl = clean.take(2048), importError = "")
        }
    }

    fun submitImportUrl() {
        val state = _uiState.value
        if (state.importBusy) return
        val trimmed = state.importUrl.trim()
        val url = runCatching { URL(trimmed) }.getOrNull()
        val scheme = url?.protocol?.lowercase(Locale.ROOT).orEmpty()
        if (url == null || url.host.isNullOrBlank() || (scheme != "http" && scheme != "https")) {
            _uiState.value = state.copy(importError = "请输入完整的 http(s) 地址")
            return
        }
        _uiState.value = state.copy(importBusy = true, busy = true, importError = "")
        viewModelScope.launch(Dispatchers.IO) {
            val downloaded = runCatching { downloadSubscriptionBytes(trimmed) }
            val failure = downloaded.exceptionOrNull()
            if (failure != null) {
                val message = failure.message?.takeIf { it.isNotBlank() } ?: "订阅地址下载失败"
                ioMutex.withLock { failImport(message) }
                return@launch
            }
            val bytes = downloaded.getOrThrow()
            val hint = trimmed.substringAfterLast('/').substringBefore('?').ifBlank { "subscription" }
            val safeName = hint.take(120)
            val validation = validateImportBytes(bytes, safeName, fromUrl = true)
            if (validation != null) {
                ioMutex.withLock { failImport(validation) }
                return@launch
            }
            ioMutex.withLock {
                val error = finalizeImportLocked(bytes, safeName)
                if (error != null) failImport(error)
            }
        }
    }

    private fun validateImportBytes(bytes: ByteArray, fileName: String, fromUrl: Boolean): String? {
        if (bytes.isEmpty()) return "订阅文件为空"
        if (bytes.size > MAX_SUBSCRIPTION_BYTES) return "订阅包超过 3 MB 限制"
        if (!fromUrl) {
            val ext = fileName.substringAfterLast('.', "").lowercase(Locale.ROOT)
            if (ext !in ALLOWED_SUBSCRIPTION_EXTENSIONS) return "仅支持 .json、.enc、.js 订阅文件"
        }
        return null
    }

    /** 在 ioMutex 内解析并落盘；成功返回 null 并关闭导入面板，失败返回中文错误。 */
    private fun finalizeImportLocked(bytes: ByteArray, safeName: String): String? {
        return when (val result = SubscriptionParser.parse(bytes, safeName)) {
            is SubscriptionImportResult.Failure -> result.message
            is SubscriptionImportResult.Success -> {
                val record = result.record
                store.savePackage(record, bytes)
                val next = _uiState.value.records.toMutableList()
                next.removeAll { it.kind == record.kind && it.id == record.id }
                next.add(0, record)
                val sorted = next.sortedByDescending { it.importedAt }
                val saved = store.save(sorted)
                _uiState.value = _uiState.value.copy(
                    records = sorted,
                    busy = false,
                    importBusy = false,
                    importOpen = false,
                    importUrl = "",
                    importError = "",
                    selectedId = wireId(record.id),
                    notice = if (saved) {
                        "已导入 ${record.kind.formatLabel} 订阅「${record.name}」" +
                            if (record.kind == SubscriptionKind.Box) "（${record.sourceCount} 个内容源）" else ""
                    } else {
                        "已解析「${record.name}」，但写入订阅索引失败，请检查存储空间"
                    },
                )
                logger.log("订阅导入成功：${record.kind.wireName}/${record.id}（$safeName）")
                null
            }
        }
    }

    private fun failImport(message: String) {
        val current = _uiState.value
        _uiState.value = current.copy(
            busy = false,
            importBusy = false,
            importError = if (current.importOpen) message else current.importError,
            notice = "导入失败：$message",
        )
        viewModelScope.launch(Dispatchers.IO) { logger.log("订阅导入失败（${current.importUrl.take(100)}）：$message") }
    }

    fun onImportFailed(message: String) {
        val current = _uiState.value
        _uiState.value = current.copy(
            notice = "导入失败：$message",
            busy = false,
            importBusy = false,
            importError = if (current.importOpen) message else current.importError,
        )
        viewModelScope.launch(Dispatchers.IO) { logger.log("订阅文件读取失败：$message") }
    }

    private fun downloadSubscriptionBytes(url: String): ByteArray {
        val connection = (URL(url).openConnection() as HttpURLConnection).apply {
            requestMethod = "GET"
            connectTimeout = 25_000
            readTimeout = 30_000
            instanceFollowRedirects = true
            useCaches = false
            setRequestProperty("User-Agent", "MOM/1.0 (Android)")
            setRequestProperty("Accept", "application/json, text/plain, application/javascript, */*")
        }
        try {
            val code = connection.responseCode
            if (code == 401 || code == 403) throw IllegalStateException("HTTP $code，订阅地址拒绝访问")
            if (code !in 200..299) throw IllegalStateException("HTTP $code")
            val input = connection.inputStream
            val out = java.io.ByteArrayOutputStream()
            input.use { stream ->
                val buffer = ByteArray(16 * 1024)
                while (true) {
                    val read = stream.read(buffer)
                    if (read < 0) break
                    out.write(buffer, 0, read)
                    if (out.size() > MAX_SUBSCRIPTION_BYTES) throw IllegalStateException("订阅包超过 3 MB 限制")
                }
            }
            return out.toByteArray()
        } catch (e: IllegalStateException) {
            throw e
        } catch (e: Exception) {
            throw IllegalStateException(e.message?.takeIf { it.isNotBlank() } ?: "网络请求失败")
        } finally {
            connection.disconnect()
        }
    }

    /** Hub 卡片长按「分享 JSON」：把本机订阅包复制到 cache 后交给系统分享面板。 */
    fun sharePackage(kind: SubscriptionKind, wireId: String) {
        val id = decodeWireId(wireId) ?: return
        viewModelScope.launch(Dispatchers.IO) {
            val bytes = store.readPackage(kind.wireName, id)
            if (bytes == null) {
                _uiState.value = _uiState.value.copy(notice = "分享失败：订阅包文件缺失或已损坏")
                return@launch
            }
            val record = _uiState.value.records.firstOrNull { it.kind == kind && it.id == id }
            val safe = id.replace(Regex("[^A-Za-z0-9._-]"), "_").take(80).ifBlank { "subscription" }
            val dir = java.io.File(context.cacheDir, "subscription_share").apply { mkdirs() }
            val file = java.io.File(dir, "$safe.json")
            runCatching { file.writeBytes(bytes) }.onSuccess {
                _shareFile.tryEmit(SharePayload(file.absolutePath, "application/json", "${record?.name ?: safe}.json"))
            }.onFailure {
                _uiState.value = _uiState.value.copy(notice = "分享失败：${it.message ?: "无法写入临时文件"}")
            }
        }
    }

    fun delete(kind: SubscriptionKind, wireId: String) {
        val id = decodeWireId(wireId) ?: return
        viewModelScope.launch(Dispatchers.IO) {
            ioMutex.withLock {
                val current = _uiState.value.records
                val target = current.firstOrNull { it.kind == kind && it.id == id } ?: return@withLock
                val next = current.filterNot { it.kind == kind && it.id == id }
                val saved = store.save(next)
                if (saved) store.deletePackage(kind.wireName, id)
                _uiState.value = _uiState.value.copy(
                    records = if (saved) next else current,
                    selectedId = if (_uiState.value.selectedId == wireId) "" else _uiState.value.selectedId,
                    notice = if (saved) "已删除 ${kind.formatLabel} 订阅「${target.name}」" else "删除「${target.name}」失败：写入订阅索引失败",
                )
                if (saved && _uiState.value.detailRecordId == id) closeSubPage()
            }
        }
    }

    fun select(kind: SubscriptionKind, wireId: String) {
        val id = decodeWireId(wireId) ?: return
        openRecordDetail(kind, id)
    }

    /** 中央事件入口：native 页所有按钮/卡片事件都落到这里，MainActivity 只处理系统选择器/剪切板/外链。 */
    fun handleEvent(event: String) {
        val parts = event.split('|')
        when (parts.firstOrNull().orEmpty()) {
            "import" -> showImport()
            "importClose" -> closeImport()
            "importSubmit" -> submitImportUrl()
            "importFile" -> Unit // MainActivity 调起系统 OpenDocument，回调 importBytes
            "deleteCancel" -> Unit
            "share" -> {
                val kind = SubscriptionKind.fromWireName(parts.getOrNull(1))
                val wire = parts.getOrNull(2).orEmpty()
                if (kind != null && wire.isNotEmpty()) sharePackage(kind, wire)
            }
            "gate" -> Unit
            "refresh" -> reload()
            "catalog" -> openCatalog()
            "catalogRefresh" -> loadCatalog()
            "catalogChannelRefresh" -> refreshCatalogChannelAuth()
            "catalogImport" -> importCatalogIndex(parts.getOrNull(1)?.toIntOrNull() ?: -1)
            "selectClear", "detailClose", "sourceBack", "catalogBack" -> handleBack()
            "select", "delete", "deleteConfirm" -> {
                val kind = SubscriptionKind.fromWireName(parts.getOrNull(1))
                val wire = parts.getOrNull(2).orEmpty()
                if (parts[0] == "select" && kind != null) select(kind, wire)
                if ((parts[0] == "delete" || parts[0] == "deleteConfirm") && kind != null) delete(kind, wire)
            }
            "sourceOpen" -> openSource(parts.getOrNull(1)?.toIntOrNull() ?: 0)
            "sourceChannel" -> selectSourceChannel(parts.getOrNull(1)?.toIntOrNull() ?: -1)
            "boxFilter" -> {
                val key = boxFilterDecode(parts.getOrNull(1).orEmpty())
                val value = boxFilterDecode(parts.getOrNull(2).orEmpty())
                if (key.isNotBlank()) {
                    if (value.isBlank()) boxSelectedFilters.remove(key) else boxSelectedFilters[key] = value
                    loadBoxPage(reset = true)
                }
            }
            "boxFilterClear" -> {
                if (boxSelectedFilters.isNotEmpty()) {
                    boxSelectedFilters.clear()
                    loadBoxPage(reset = true)
                }
            }
            "sourceMore" -> loadSourcePage(reset = false)
            "sourceRefresh" -> loadSourcePage(reset = true)
            "sourceItem" -> openSourceItem(parts.getOrNull(1)?.toIntOrNull() ?: -1)
            "sourceRetry" -> retrySource()
            "sourceDetailRetry" -> sourceDetailItem?.let { openSourceItemByItem(it) }
            "sourceDetailLike" -> toggleSourceDetailFavorite()
            "sourceDetailPlay" -> playEpisode(0)
            "sourceEpisode" -> playEpisode(parts.getOrNull(1)?.toIntOrNull() ?: 0)
            "sourceSeason" -> {
                val index = parts.getOrNull(1)?.toIntOrNull() ?: -1
                val detail = _uiState.value.sourceDetail
                val target = detail?.let { displayHubSeasons(it).getOrNull(index) }
                if (detail != null && target != null && target.id != detail.item.id) {
                    if (_uiState.value.playerOpen) onPlayerClose()
                    openSourceItemByItem(target)
                }
            }
            "playerClose" -> onPlayerClose()
            "playerTogglePause" -> onPlayerTogglePause()
            "playerSeek" -> onPlayerSeek(parts.getOrNull(1)?.toLongOrNull() ?: 0L)
            "playerRetry" -> onPlayerRetry()
            "openSourceUrl" -> {
                val index = parts.getOrNull(1)?.toIntOrNull() ?: -1
                _uiState.value.detailSources.getOrNull(index)?.second?.let { url ->
                    if (url.startsWith("http")) _openUrl.tryEmit(url)
                }
            }
        }
    }

    fun onSearchInputChanged(text: String) {
        if (_uiState.value.stage == "source") {
            _uiState.value = _uiState.value.copy(sourceQuery = text.take(80))
        }
    }

    fun onSearchSubmitted(text: String) {
        if (_uiState.value.stage != "source") return
        _uiState.value = _uiState.value.copy(sourceQuery = text.trim().take(80), sourceItems = emptyList(), sourcePage = 1, sourceHasMore = false)
        loadSourcePage(reset = true)
    }

    fun onSearchCleared() {
        if (_uiState.value.stage != "source") return
        _uiState.value = _uiState.value.copy(sourceQuery = "", sourceItems = emptyList(), sourcePage = 1, sourceHasMore = false)
        loadSourcePage(reset = true)
    }

    fun onBack(): Boolean {
        if (_uiState.value.playerOpen) {
            onPlayerClose()
            return true
        }
        if (_uiState.value.importOpen) {
            closeImport()
            return true
        }
        val stage = _uiState.value.stage
        if (stage == "list") return false
        handleBack()
        return true
    }

    private fun handleBack() {
        if (_uiState.value.playerOpen) onPlayerClose()
        when (_uiState.value.stage) {
            "sourceDetail" -> {
                _uiState.value = _uiState.value.copy(stage = "source", sourceDetail = null, sourceDetailError = "", sourceDetailMessage = "")
            }
            "source" -> {
                sourceGeneration += 1
                _uiState.value = _uiState.value.copy(stage = "detail", sourceItems = emptyList(), sourceError = "", sourceDetail = null)
            }
            "catalog" -> _uiState.value = _uiState.value.copy(stage = "list", catalogError = "")
            "detail" -> closeSubPage()
        }
    }

    private fun closeSubPage() {
        sourceGeneration += 1
        detailGeneration += 1
        closeBoxRuntime()
        boxSourceMode = false
        boxNextCursor = null
        boxCatalogItems = emptyMap()
        _uiState.value = _uiState.value.copy(
            stage = "list",
            detailKind = null,
            detailRecordId = "",
            detailTitle = "",
            detailMeta = "",
            detailSummary = "",
            detailSynopsis = "",
            detailTags = emptyList(),
            detailChannels = emptyList(),
            detailSources = emptyList(),
            detailBoxSourceIndex = -1,
            sourceRecordId = "",
            sourceTitle = "",
            sourceSubtitle = "",
            sourceItems = emptyList(),
            sourceError = "",
            sourceLoading = false,
            sourceLoadingMore = false,
            sourceDetail = null,
            sourceDetailError = "",
            sourceDetailMessage = "",
            sourceDetailLiked = false,
            sourceChannels = emptyList(),
            sourceSelectedChannelId = "",
            sourceQuery = "",
            sourceCoverRevision = 0,
        )
    }

    // ---------------------------------------------------------------------------------------------
    // Hub 订阅广场
    // ---------------------------------------------------------------------------------------------

    fun openCatalog() {
        _uiState.value = _uiState.value.copy(
            stage = "catalog",
            catalogError = "",
            catalogAccount = catalogClient.savedAccount(),
            catalogNickname = catalogClient.savedNickname(),
            catalogChannelFrozen = catalogClient.savedChannelFrozen(),
            catalogChannelChecked = catalogClient.hasChannelStatus(),
            catalogAuthMessage = catalogClient.savedAuthMessage(),
        )
        loadCatalog()
    }

    private fun loadCatalog() {
        if (_uiState.value.catalogLoading) return
        _uiState.value = _uiState.value.copy(catalogLoading = true, catalogError = "")
        viewModelScope.launch(Dispatchers.IO) {
            val result = runCatching { catalogClient.fetchCatalog() }
            result.onSuccess { entries ->
                val installedIds = _uiState.value.records.map { it.id }.toHashSet()
                val marked = entries.map { entry ->
                    entry.copy(installed = entry.id in installedIds || entry.path.substringAfterLast('/').substringBeforeLast('.') in installedIds)
                }
                _uiState.value = _uiState.value.copy(
                    stage = "catalog",
                    catalogEntries = marked,
                    catalogLoading = false,
                    catalogError = "",
                    catalogAccount = catalogClient.savedAccount(),
                    catalogNickname = catalogClient.savedNickname(),
                    catalogChannelFrozen = catalogClient.savedChannelFrozen(),
                    catalogChannelChecked = catalogClient.hasChannelStatus(),
                    catalogAuthMessage = catalogClient.savedAuthMessage(),
                    notice = "订阅广场已同步 ${marked.size} 个订阅",
                )
                logger.log("Hub 广场同步成功：${marked.size} 条（账号 ${catalogClient.savedNickname()}/${catalogClient.savedAccount()} channelFrozen=${catalogClient.savedChannelFrozen()}）")
            }.onFailure { error ->
                val message = error.message ?: "订阅广场加载失败"
                _uiState.value = _uiState.value.copy(
                    stage = "catalog",
                    catalogEntries = emptyList(),
                    catalogLoading = false,
                    catalogError = message,
                    catalogAccount = catalogClient.savedAccount(),
                    catalogNickname = catalogClient.savedNickname(),
                    catalogChannelFrozen = catalogClient.savedChannelFrozen(),
                    catalogChannelChecked = catalogClient.hasChannelStatus(),
                    catalogAuthMessage = catalogClient.savedAuthMessage(),
                    notice = message,
                )
                logger.log("Hub 广场同步失败：$message")
            }
        }
    }

    /** 对齐官网顶层「刷新认证状态」：POST /api/authors/me/channel-refresh，检测 @HGhubX 关注状态。 */
    private fun refreshCatalogChannelAuth() {
        if (_uiState.value.catalogAuthBusy) return
        _uiState.value = _uiState.value.copy(
            catalogAuthBusy = true,
            catalogAuthMessage = "正在检测官方频道 @HGhubX 关注状态…",
        )
        viewModelScope.launch(Dispatchers.IO) {
            val result = runCatching { catalogClient.refreshChannelAuth() }
            result.onSuccess { refresh ->
                _uiState.value = _uiState.value.copy(
                    catalogAuthBusy = false,
                    catalogAccount = catalogClient.savedAccount(),
                    catalogNickname = catalogClient.savedNickname(),
                    catalogChannelFrozen = refresh.channelFrozen,
                    catalogChannelChecked = true,
                    catalogAuthMessage = refresh.message,
                    notice = refresh.message,
                )
                logger.log("Hub 频道认证刷新：ok=${refresh.ok} frozen=${refresh.channelFrozen} message=${refresh.message}")
            }.onFailure { error ->
                val message = error.message ?: "刷新频道关注状态失败，请稍后重试"
                _uiState.value = _uiState.value.copy(
                    catalogAuthBusy = false,
                    catalogChannelFrozen = catalogClient.savedChannelFrozen(),
                    catalogChannelChecked = true,
                    catalogAuthMessage = message,
                    notice = message,
                )
                logger.log("Hub 频道认证刷新失败：$message")
            }
        }
    }

    private fun importCatalogIndex(index: Int) {
        val entry = _uiState.value.catalogEntries.getOrNull(index) ?: return
        if (_uiState.value.busy) return
        _uiState.value = _uiState.value.copy(busy = true, notice = "正在下载「${entry.name}」订阅包…")
        viewModelScope.launch(Dispatchers.IO) {
            val download = runCatching { catalogClient.downloadPackage(entry) }
            download.onSuccess { bytes ->
                val pointsMessage = catalogClient.lastPointsMessage()
                ioMutex.withLock {
                    _uiState.value = _uiState.value.copy(
                        busy = false,
                        catalogAuthMessage = pointsMessage.ifBlank { _uiState.value.catalogAuthMessage },
                        notice = pointsMessage.ifBlank { _uiState.value.notice },
                    )
                }
                importBytes(bytes, "${entry.id}.json")
                viewModelScope.launch {
                    kotlinx.coroutines.delay(400)
                    val updated = _uiState.value
                    if (updated.stage == "catalog") {
                        _uiState.value = updated.copy(catalogEntries = updated.catalogEntries.mapIndexed { i, item ->
                            if (i == index) item.copy(installed = true) else item
                        })
                    }
                }
            }.onFailure { error ->
                val message = error.message ?: "订阅包下载失败"
                _uiState.value = _uiState.value.copy(
                    busy = false,
                    notice = "导入失败：$message",
                    catalogChannelFrozen = catalogClient.savedChannelFrozen(),
                    catalogChannelChecked = catalogClient.hasChannelStatus(),
                    catalogAuthMessage = message,
                )
                logger.log("Hub 广场下载失败（${entry.id}）：$message")
            }
        }
    }

    // ---------------------------------------------------------------------------------------------
    // 订阅详情
    // ---------------------------------------------------------------------------------------------

    private fun openRecordDetail(kind: SubscriptionKind, id: String) {
        val record = _uiState.value.records.firstOrNull { it.kind == kind && it.id == id } ?: return
        val token = ++detailGeneration
        closeBoxRuntime()
        boxCollectionModules = emptyList()
        boxSourceMode = false
        boxNextCursor = null
        boxCatalogItems = emptyMap()
        _uiState.value = _uiState.value.copy(
            stage = "detail",
            selectedId = wireId(id),
            detailKind = kind,
            detailRecordId = id,
            detailTitle = record.name,
            detailMeta = "${kind.formatLabel} · v${record.version} · ${record.author}",
            detailSummary = record.summary,
            detailSynopsis = "",
            detailTags = record.tags,
            detailChannels = emptyList(),
            detailSources = record.sources.map { it.name to it.url },
            detailBoxSourceIndex = -1,
            sourceRecordId = id,
            sourceItems = emptyList(),
            sourceError = "",
            sourceDetail = null,
            notice = "",
        )
        viewModelScope.launch(Dispatchers.IO) {
            val bytes = store.readPackage(kind.wireName, id)
            if (bytes == null) {
                if (token == detailGeneration) {
                    _uiState.value = _uiState.value.copy(detailSynopsis = "包文件缺失或已损坏，请重新导入该订阅。")
                }
                return@launch
            }
            runCatching {
                if (kind == SubscriptionKind.Hub) {
                    val pkg = SubscriptionPackageDecoder.decodeHub(bytes)
                    if (token != detailGeneration) return@runCatching
                    _uiState.value = _uiState.value.copy(
                        detailTitle = pkg.name,
                        detailMeta = "Hub · v${pkg.version} · ${pkg.author.ifBlank { "未署名" }} · API v${pkg.apiVersion}",
                        detailSummary = pkg.description.ifBlank { record.summary },
                        detailSynopsis = buildString {
                            if (pkg.baseUrl.isNotBlank()) append("主域：${pkg.baseUrl}\n")
                            append("网络模式：${pkg.networkMode}\n")
                            append("运行时：WebView JS 宿主（兼容 QuickJS host 契约）\n")
                            append("能力：${if (pkg.supportsSearch) "搜索" else "无搜索"}${if (pkg.supportsPosts) " · 图文" else ""}${if (pkg.isPostFirstSource) " · 图文优先" else ""}")
                        },
                        detailChannels = pkg.channels.map { "${it.id} · ${it.name}${if (it.kind == "post") "（图文）" else ""}" },
                        detailSources = (pkg.origins + pkg.mediaOrigins + pkg.publishOrigins).distinct().map { "Hub 网络来源" to it },
                    )
                } else {
                    val pkg = SubscriptionPackageDecoder.decodeBox(context, bytes, record.fileName)
                    if (token != detailGeneration) return@runCatching
                    when (pkg) {
                        is DecodedBoxPackage.SingleSource -> {
                            activeBoxPackage = pkg
                            _uiState.value = _uiState.value.copy(
                                detailTitle = pkg.title,
                                detailMeta = "BOX · 单 JS 内容源 · 模块 ${pkg.moduleId}",
                                detailSummary = record.summary,
                                detailSynopsis = "WeBox JS 内容源已保存（${pkg.code.length} 字符），正在启动官方 WeBox JS 运行时…",
                                detailChannels = emptyList(),
                                detailSources = listOf("BOX 内容源" to "box://runtime/${pkg.moduleId}"),
                                detailBoxSourceIndex = 0,
                            )
                            startBoxRuntime(token, record.id, pkg)
                        }
                        is DecodedBoxPackage.Collection -> {
                            activeBoxPackage = pkg
                            boxCollectionModules = emptyList()
                            _uiState.value = _uiState.value.copy(
                                detailTitle = pkg.name,
                                detailMeta = "BOX · 来源合集 · ${pkg.sources.size} 个内容源",
                                detailSummary = record.summary,
                                detailSynopsis = "正在安装 WeBox 来源合集（最多 6 路并发下载 JS、3 MB 上限、独立 BOX 模块 ID），安装首个内容源后直接进入封面列表。",
                                detailSources = pkg.sources.map { "${it.name} · ${it.type.uppercase(Locale.ROOT)}" to it.url },
                            )
                            startBoxCollectionRuntime(token, record.id, pkg)
                        }
                    }
                }
            }.onFailure { error ->
                if (token == detailGeneration) {
                    _uiState.value = _uiState.value.copy(detailSynopsis = "订阅包解析失败：${error.message ?: "格式异常"}")
                }
            }
        }
    }

    private fun openSource(sourceIndex: Int) {
        val kind = _uiState.value.detailKind ?: return
        val recordId = _uiState.value.detailRecordId
        val record = _uiState.value.records.firstOrNull { it.kind == kind && it.id == recordId } ?: return
        if (kind == SubscriptionKind.Box) {
            val sources = _uiState.value.detailSources
            val source = sources.getOrNull(sourceIndex) ?: sources.firstOrNull() ?: return
            if (source.second.startsWith("box://collection/")) {
                val index = source.second.substringAfterLast('/').toIntOrNull() ?: -1
                val module = boxCollectionModules.firstOrNull { it.index == index }
                if (module == null) {
                    _uiState.value = _uiState.value.copy(notice = "该 BOX 内容源尚未安装或本地缓存缺失，请重新导入合集")
                    return
                }
                if (activeBoxManifest?.id?.equals(module.moduleId, ignoreCase = true) == true && boxRuntime != null) {
                    enterBoxSourcePage(record.id, module.name)
                } else {
                    activateBoxCollectionModule(detailGeneration, record.id, module, autoEnter = true)
                }
            } else if (source.second.startsWith("box://runtime/")) {
                val runtime = boxRuntime
                if (runtime == null) {
                    val detail = _uiState.value.detailSynopsis
                    _uiState.value = _uiState.value.copy(notice = "BOX 运行时尚未就绪${if (detail.isNotBlank()) "：$detail" else ""}")
                    return
                }
                activeDetailKind = SubscriptionKind.Box
                boxSourceMode = true
                boxNextCursor = null
                boxCatalogItems = emptyMap()
                boxFilters = emptyList()
                boxSelectedFilters = linkedMapOf()
                boxFiltersLoaded = false
                sourceGeneration += 1
                _uiState.value = _uiState.value.copy(
                    stage = "source",
                    sourceRecordId = record.id,
                    sourceTitle = activeBoxManifest?.title?.ifBlank { record.name } ?: record.name,
                    sourceSubtitle = activeBoxManifest?.let { "BOX · v${it.version} · WeBox API ${it.apiVersion}" } ?: "BOX · WeBox JS 运行时",
                    sourceLoading = true,
                    sourceLoadingMore = false,
                    sourceError = "",
                    sourceQuery = "",
                    sourceChannels = emptyList(),
                    sourceSelectedChannelId = "",
                    sourceItems = emptyList(),
                    sourcePage = 1,
                    sourceHasMore = false,
                    sourceTotalLabel = "",
                    sourceDetail = null,
                    sourceDetailError = "",
                    sourceDetailMessage = "",
                    detailBoxSourceIndex = -1,
                )
                loadBoxPage(reset = true)
            } else if (!source.second.startsWith("http")) {
                _uiState.value = _uiState.value.copy(notice = "该 BOX 来源没有可直连的远程 URL")
            } else {
                _openUrl.tryEmit(source.second)
                _uiState.value = _uiState.value.copy(notice = "已打开 BOX 来源地址：${source.first}")
            }
            return
        }
        if (_uiState.value.detailChannels.isEmpty() && _uiState.value.detailSources.isEmpty() && _uiState.value.detailSummary.isBlank()) return
        _uiState.value = _uiState.value.copy(
            stage = "source",
            sourceRecordId = record.id,
            sourceTitle = _uiState.value.detailTitle.ifBlank { record.name },
            sourceSubtitle = "Hub · JS 来源页",
            sourceLoading = true,
            sourceLoadingMore = false,
            sourceError = "",
            sourceQuery = "",
            sourceChannels = emptyList(),
            sourceSelectedChannelId = "",
            sourceItems = emptyList(),
            sourcePage = 1,
            sourceHasMore = false,
            sourceTotalLabel = "",
            sourceDetail = null,
            sourceDetailError = "",
            sourceDetailMessage = "",
            detailBoxSourceIndex = -1,
        )
        requestedChannelId = ""
        val token = ++sourceGeneration
        viewModelScope.launch {
            val initFailure = withContext(Dispatchers.IO) { prepareHubRuntime(record) }
            if (token != sourceGeneration) return@launch
            if (initFailure != null) {
                _uiState.value = _uiState.value.copy(sourceLoading = false, sourceError = initFailure)
                return@launch
            }
            val pkg = activeHubPackage
            if (pkg != null) {
                _uiState.value = _uiState.value.copy(
                    sourceChannels = pkg.channels.map { it.id to it.name + if (it.kind == "post") " · 图文" else "" },
                    sourceTitle = pkg.name.ifBlank { _uiState.value.sourceTitle },
                    sourceSubtitle = "Hub · ${pkg.baseUrl.ifBlank { "本地脚本" }}",
                )
            }
            loadSourcePage(reset = true)
        }
    }

    // ---------------------------------------------------------------------------------------------
    // BOX 内嵌 WeBox JS 运行时（与 Hub 状态复用来源/详情页，但运行时与存储完全隔离）
    // ---------------------------------------------------------------------------------------------

    private fun closeBoxRuntime() {
        boxRuntime?.close()
        boxRuntime = null
        activeBoxManifest = null
        activeBoxDetailItem = null
        activeBoxEpisodes = emptyList()
    }

    /**
     * BOX 来源合集：下载并校验 JS 来源（等价 Swift BOXStore.installCollection），
     * 安装成功后直接进入首个内容源的封面列表；右上来源切换通过 detailSources 重新调用本方法。
     */
    private fun startBoxCollectionRuntime(
        token: Int,
        recordId: String,
        pkg: DecodedBoxPackage.Collection,
        autoEnter: Boolean = true,
    ) {
        viewModelScope.launch {
            val prepared = withContext(Dispatchers.IO) { runCatching { BoxCollectionInstaller.prepare(context, recordId, pkg.sources) } }
            if (token != detailGeneration) return@launch
            prepared.onFailure { error ->
                _uiState.value = _uiState.value.copy(
                    detailSynopsis = "BOX 来源合集安装失败：${error.message ?: error.javaClass.simpleName}",
                    notice = "BOX 来源合集安装失败",
                )
                return@launch
            }
            val result = prepared.getOrThrow()
            boxCollectionModules = result.modules
            val skippedText = if (result.skipped.isNotEmpty()) " · 跳过 ${result.skipped.size} 个：${result.skipped.take(3).joinToString("；")}" else ""
            if (boxCollectionModules.isEmpty()) {
                _uiState.value = _uiState.value.copy(
                    detailSynopsis = "没有可安装的 JS 内容源$skippedText",
                    notice = "BOX 来源合集没有可用 JS 内容源",
                )
                return@launch
            }
            val installedIndexes = boxCollectionModules.map { it.index }.toSet()
            val sourceRows = boxCollectionModules.map { "${it.name} · JS" to "box://collection/$recordId/${it.index}" } +
                pkg.sources.filterIndexed { index, _ -> index !in installedIndexes }
                    .map { "${it.name} · ${it.type.uppercase(Locale.ROOT)}（未安装）" to it.url }
            _uiState.value = _uiState.value.copy(
                detailMeta = "BOX · 来源合集 · 已安装 ${boxCollectionModules.size} / ${pkg.sources.size} 个内容源",
                detailSynopsis = "已安装 ${boxCollectionModules.size} 个 WeBox JS 内容源（${if (result.fromCache) "本地缓存" else "本次下载"}）。每个来源使用独立 BOX 模块 ID 与独立存储，不进入 Hub 存储与 Hub 运行时。$skippedText",
                detailSources = sourceRows,
            )
            withContext(Dispatchers.IO) {
                logger.log("BOX 合集安装完成 record=$recordId installed=${boxCollectionModules.size} skipped=${result.skipped.size} cache=${result.fromCache}")
            }
            if (autoEnter) {
                activateBoxCollectionModule(token, recordId, boxCollectionModules.first(), autoEnter = true)
            }
        }
    }

    private fun activateBoxCollectionModule(
        token: Int,
        recordId: String,
        module: BoxCollectionInstaller.InstalledModule,
        autoEnter: Boolean,
    ) {
        viewModelScope.launch {
            val source = withContext(Dispatchers.IO) { BoxCollectionInstaller.readSource(module) }
            if (source.isBlank()) {
                _uiState.value = _uiState.value.copy(notice = "BOX 内容源 ${module.name} 本地文件缺失，请重新导入合集")
                return@launch
            }
            val runtime = BoxWebRuntime.launch(context, module.moduleId, source)
            if (token != detailGeneration) {
                runtime.close()
                return@launch
            }
            closeBoxRuntime()
            boxRuntime = runtime
            val initError = withContext(Dispatchers.IO) { runtime.initialize() }
            if (token != detailGeneration) {
                if (boxRuntime === runtime) closeBoxRuntime()
                return@launch
            }
            if (initError != null) {
                _uiState.value = _uiState.value.copy(
                    detailSynopsis = "WeBox JS 运行时初始化失败：$initError",
                    notice = "BOX 运行时初始化失败：${module.name}",
                )
                withContext(Dispatchers.IO) { logger.log("BOX 合集运行时初始化失败 ${module.moduleId}：$initError") }
                return@launch
            }
            val manifest = withContext(Dispatchers.IO) { runCatching { runtime.manifest() } }.getOrNull()
            activeBoxManifest = manifest
            _uiState.value = _uiState.value.copy(
                notice = "BOX 内容源已就绪：${manifest?.title?.ifBlank { module.name } ?: module.name}",
            )
            if (autoEnter) {
                enterBoxSourcePage(recordId, module.name)
            }
        }
    }

    private fun enterBoxSourcePage(recordId: String, titleHint: String) {
        val record = _uiState.value.records.firstOrNull { it.kind == SubscriptionKind.Box && it.id == recordId }
            ?: _uiState.value.records.firstOrNull { it.id == recordId }
        activeDetailKind = SubscriptionKind.Box
        boxSourceMode = true
        boxNextCursor = null
        boxCatalogItems = emptyMap()
        boxFilters = emptyList()
        boxSelectedFilters = linkedMapOf()
        boxFiltersLoaded = false
        sourceGeneration += 1
        _uiState.value = _uiState.value.copy(
            stage = "source",
            sourceRecordId = recordId,
            sourceTitle = activeBoxManifest?.title?.ifBlank { titleHint } ?: titleHint.ifBlank { record?.name ?: "BOX" },
            sourceSubtitle = activeBoxManifest?.let { "BOX · v${it.version} · WeBox API ${it.apiVersion}" } ?: "BOX · WeBox JS 运行时",
            sourceLoading = true,
            sourceLoadingMore = false,
            sourceError = "",
            sourceQuery = "",
            sourceChannels = emptyList(),
            sourceSelectedChannelId = "",
            sourceItems = emptyList(),
            sourcePage = 1,
            sourceHasMore = false,
            sourceTotalLabel = "",
            sourceDetail = null,
            sourceDetailError = "",
            sourceDetailMessage = "",
            detailBoxSourceIndex = -1,
        )
        loadBoxPage(reset = true)
    }

    private fun startBoxRuntime(token: Int, recordId: String, pkg: DecodedBoxPackage.SingleSource) {
        viewModelScope.launch {
            val runtime = BoxWebRuntime.launch(context, pkg.moduleId, pkg.code)
            if (token != detailGeneration || _uiState.value.detailRecordId != recordId) {
                runtime.close()
                return@launch
            }
            closeBoxRuntime()
            boxRuntime = runtime
            val initError = withContext(Dispatchers.IO) { runtime.initialize() }
            if (token != detailGeneration) {
                if (boxRuntime === runtime) closeBoxRuntime()
                return@launch
            }
            if (initError != null) {
                _uiState.value = _uiState.value.copy(
                    detailSynopsis = "WeBox JS 运行时初始化失败：$initError",
                    notice = "BOX 运行时初始化失败",
                )
                withContext(Dispatchers.IO) { logger.log("BOX 运行时初始化失败 ${pkg.moduleId}：$initError") }
                return@launch
            }
            val manifestResult = withContext(Dispatchers.IO) { runCatching { runtime.manifest() } }
            manifestResult.onSuccess { manifest ->
                activeBoxManifest = manifest
                if (token != detailGeneration) return@onSuccess
                _uiState.value = _uiState.value.copy(
                    detailTitle = manifest.title.ifBlank { pkg.title },
                    detailMeta = "BOX · v${manifest.version} · WeBox API ${manifest.apiVersion} · 模块 ${manifest.id}",
                    detailSynopsis = buildString {
                        append("WeBox JS 运行时就绪（官方 webox.js / widget.js / cheerio.js 宿主）。\n")
                        append("内容源：${manifest.title}（${manifest.id}）\n")
                        append("版本：v${manifest.version} · WeBox API ${manifest.apiVersion} · 类别 ${manifest.category}\n")
                        append("能力：${if (manifest.hasSearch) "搜索" else "无搜索"} · 详情 · 播放 · ${if (manifest.supportsLogin) "登录" else "免登录"}\n")
                        if (manifest.requires.isNotEmpty()) append("声明能力：${manifest.requires.joinToString("、")}\n")
                        append("网络：${if (manifest.allowHttp) "允许 HTTP / HTTPS" else "仅 HTTPS"}\n")
                        append("点击下方「BOX 内容源」即可进入 WeBox 列表、详情与线路解析；存储与 Hub 完全隔离。")
                    },
                    detailSources = listOf("BOX 内容源" to "box://runtime/${manifest.id}"),
                    detailBoxSourceIndex = 0,
                    notice = "BOX 运行时就绪：${manifest.title}",
                )
                withContext(Dispatchers.IO) { logger.log("BOX 运行时就绪 ${manifest.id} v${manifest.version} api=${manifest.apiVersion}") }
            }.onFailure { error ->
                val message = error.message ?: "无法读取 WeBox 清单"
                _uiState.value = _uiState.value.copy(
                    detailSynopsis = "WeBox JS 运行时已装载，但读取清单失败：$message",
                    notice = "BOX 清单读取失败",
                )
                withContext(Dispatchers.IO) { logger.log("BOX 清单读取失败 ${pkg.moduleId}：$message") }
            }
        }
    }

    private fun loadBoxPage(reset: Boolean) {
        val runtime = boxRuntime ?: run {
            _uiState.value = _uiState.value.copy(sourceLoading = false, sourceError = "BOX 运行时尚未就绪")
            return
        }
        val state = _uiState.value
        val token = ++sourceGeneration
        val requestedPage = if (reset) 1 else state.sourcePage + 1
        val cursor = if (reset) null else boxNextCursor
        val query = state.sourceQuery.trim()
        _uiState.value = if (reset) {
            state.copy(sourceLoading = true, sourceLoadingMore = false, sourceError = "")
        } else {
            state.copy(sourceLoadingMore = true)
        }
        viewModelScope.launch {
            var filtersLoadedNow = false
            val result = withContext(Dispatchers.IO) {
                if (reset && !boxFiltersLoaded) {
                    // 对齐上游 BOXCatalogViewModel.start：分类定义失败不应阻断封面列表，先取筛选定义再刷新列表。
                    val rawFilters = runCatching { runtime.filters() }.getOrElse { emptyList() }
                    boxFilters = BoxFilterParser.parse(rawFilters)
                    boxFiltersLoaded = true
                    filtersLoadedNow = true
                }
                val filterRequest = BoxFilterParser.toRequestObject(boxFilters, boxSelectedFilters)
                val hasFilters = filterRequest.length() > 0
                runCatching {
                    if (query.isNotBlank()) {
                        if (hasFilters) runtime.search(query, cursor, filterRequest)
                        else runtime.search(query, cursor, JSONObject())
                    } else {
                        if (hasFilters) runtime.list(cursor, filterRequest, reset)
                        else runtime.list(cursor, JSONObject(), reset)
                    }
                }
            }
            if (token != sourceGeneration) return@launch
            val current = _uiState.value
            result.onSuccess { page ->
                val mappedPage = page.items.map(::boxItemToHub)
                val merged = if (reset) mappedPage else {
                    val known = current.sourceItems.map { it.uid }.toHashSet()
                    current.sourceItems + mappedPage.filter { known.add(it.uid) }
                }
                val catalogMap = LinkedHashMap(boxCatalogItems)
                for (raw in page.items) catalogMap[raw.id] = raw
                boxCatalogItems = catalogMap
                boxNextCursor = page.nextCursor
                val filterSuffix = if (boxSelectedFilters.isNotEmpty()) " · 已筛选 ${boxSelectedFilters.size} 项" else ""
                _uiState.value = current.copy(
                    sourceItems = merged,
                    sourcePage = requestedPage,
                    sourceHasMore = !page.nextCursor.isNullOrBlank(),
                    sourceLoading = false,
                    sourceLoadingMore = false,
                    sourceError = "",
                    sourceTotalLabel = "BOX 内容源 · 已加载 ${merged.size} 条" + (if (query.isNotBlank()) " · 搜索「$query」" else "") + filterSuffix,
                    sourceCoverRevision = current.sourceCoverRevision + 1,
                    sourceFilterRevision = current.sourceFilterRevision + if (filtersLoadedNow) 1 else 0,
                )
                val boxRefs = merged.map { it.cover }.filter { it.isNotBlank() }
                if (boxRefs.isNotEmpty()) {
                    viewModelScope.launch(Dispatchers.IO) {
                        val downloaded = prefetchSubscriptionCovers(boxRefs, limit = 16)
                        if (downloaded > 0 && token == sourceGeneration) {
                            _uiState.value = _uiState.value.copy(sourceCoverRevision = _uiState.value.sourceCoverRevision + 1)
                        }
                    }
                }
                viewModelScope.launch(Dispatchers.IO) {
                    logger.log("BOX ${activeBoxManifest?.id ?: "module"} ${if (query.isNotBlank()) "search" else "list"} p$requestedPage items=${page.items.size} next=${page.nextCursor != null}")
                }
            }.onFailure { error ->
                val message = "BOX 来源加载失败：${error.message ?: error.javaClass.simpleName}"
                _uiState.value = current.copy(
                    sourceLoading = false,
                    sourceLoadingMore = false,
                    sourceError = message,
                    sourceFilterRevision = current.sourceFilterRevision + if (filtersLoadedNow) 1 else 0,
                )
                viewModelScope.launch(Dispatchers.IO) { logger.log(message) }
            }
        }
    }

    private fun boxItemToHub(item: BoxCatalogItem): HubItem {
        val tags = ArrayList<String>()
        if (item.kind.isNotBlank() && item.kind != "unknown") tags.add(item.kind)
        if (item.ratingText.isNotBlank()) tags.add(item.ratingText)
        return HubItem(
            id = item.id,
            title = item.title,
            cover = boxCoverUrl(item.poster),
            tags = tags,
            subtitle = item.subtitle.ifBlank { item.summary.take(80) },
            metricLabel = if (item.ratingText.isNotBlank()) "评分" else "",
            metricValue = item.ratingText,
            kind = "video",
        )
    }

    private fun boxCoverUrl(raw: String): String {
        val value = raw.trim()
        if (BoxImageSupport.isBoxImage(value)) return value
        if (value.startsWith("data:image/")) return value
        return if (value.startsWith("http")) value else ""
    }

    /** BOX 图片桥（headers/fallbacks/AES-CBC）与普通 http 封面统一预取到 CoverCache 磁盘文件。 */
    private suspend fun prefetchSubscriptionCovers(refs: List<String>, limit: Int): Int = withContext(Dispatchers.IO) {
        val distinct = refs.filter { it.isNotBlank() }.distinct().take(limit)
        var downloaded = 0
        val plain = ArrayList<String>()
        for (ref in distinct) {
            if (BoxImageSupport.isBoxImage(ref) || ref.startsWith("data:image/")) {
                val target = coverCache.cachedFile(ref)
                if (BoxImageSupport.load(context, ref, target)) downloaded += 1
            } else if (ref.startsWith("http")) {
                plain.add(ref)
            }
        }
        if (plain.isNotEmpty()) downloaded += coverCache.prefetch(plain, limit = plain.size, onFile = { notifyCoverReady(it) })
        downloaded
    }

    private fun openBoxDetail(item: HubItem) {
        val runtime = boxRuntime ?: return
        val fallback = boxCatalogItems[item.id] ?: BoxCatalogItem(
            id = item.id,
            title = item.title,
            poster = item.cover,
            subtitle = item.subtitle,
            kind = "unknown",
        )
        activeBoxDetailItem = fallback
        val token = ++sourceGeneration
        _uiState.value = _uiState.value.copy(
            stage = "sourceDetail",
            sourceDetailLoading = true,
            sourceDetailError = "",
            sourceDetail = null,
            sourceDetailMessage = "",
            sourceDetailPlaying = false,
            sourceDetailLiked = isFavorite(_uiState.value.sourceRecordId, item),
        )
        viewModelScope.launch {
            val result = withContext(Dispatchers.IO) { runCatching { runtime.detail(item.id, fallback) } }
            if (token != sourceGeneration) return@launch
            result.onSuccess { detail ->
                activeBoxDetailItem = detail.item
                activeBoxEpisodes = detail.episodes
                val detailCover = boxCoverUrl(detail.item.poster)
                if (detailCover.isNotBlank()) {
                    viewModelScope.launch(Dispatchers.IO) {
                        if (prefetchSubscriptionCovers(listOf(detailCover), 1) > 0 && token == sourceGeneration) {
                            _uiState.value = _uiState.value.copy(sourceCoverRevision = _uiState.value.sourceCoverRevision + 1)
                        }
                    }
                }
                val mapped = HubDetail(
                    item = boxItemToHub(detail.item).copy(cover = detailCover.ifBlank { boxItemToHub(detail.item).cover }, subtitle = detail.item.subtitle.ifBlank { detail.summary.take(120) }),
                    description = detail.summary,
                    episodes = detail.episodes.mapIndexed { index, episode -> (index + 1) to episode.name },
                    ratingText = detail.item.ratingText,
                    kind = "video",
                )
                _uiState.value = _uiState.value.copy(
                    sourceDetail = mapped,
                    sourceDetailLoading = false,
                    sourceDetailError = "",
                    sourceDetailMessage = "共 ${detail.episodes.size} 集，点按分集解析播放地址",
                )
            }.onFailure { error ->
                _uiState.value = _uiState.value.copy(
                    sourceDetailLoading = false,
                    sourceDetailError = "BOX 详情加载失败：${error.message ?: error.javaClass.simpleName}",
                )
            }
        }
    }

    private fun playBoxEpisode(index: Int) {
        val runtime = boxRuntime ?: return
        val item = activeBoxDetailItem ?: return
        if (_uiState.value.sourceDetailPlaying) return
        val episode = activeBoxEpisodes.getOrNull(index)
            ?: BoxEpisode(id = "", name = "正片", groupId = "default", groupName = "默认")
        val episodeNumber = index + 1
        _uiState.value = _uiState.value.copy(
            sourceDetailPlaying = true,
            sourceDetailMessage = "正在解析第 $episodeNumber 集 BOX 播放线路…",
            sourceDetailError = "",
        )
        viewModelScope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    val sources = runtime.play(
                        contentId = item.id,
                        groupId = episode.groupId.ifBlank { "default" },
                        episodeId = episode.id,
                        refresh = false,
                    )
                    val candidates = ArrayList<Pair<String, String>>()
                    for (source in sources) {
                        if (source.urlString.isBlank() && source.manifest.isBlank()) continue
                        val playable = BoxLoopbackGateway.register(
                            url = source.urlString,
                            manifest = source.manifest,
                            baseUrl = source.baseUrl.ifBlank { source.urlString },
                            headers = source.headers,
                        )
                        if (playable.isNotBlank()) candidates.add(source.name.ifBlank { "线路 ${candidates.size + 1}" } to playable)
                    }
                    if (candidates.isEmpty()) throw IllegalStateException("播放接口未返回可用线路")
                    candidates
                }
            }
            result.onSuccess { candidates ->
                val firstName = candidates.first().first
                val hlsNote = if (candidates.size > 1) " · ${candidates.size} 条备用线路" else " · HLS/请求头回环"
                _uiState.value = _uiState.value.copy(
                    sourceDetailPlaying = false,
                    sourceDetailMessage = "正在内置播放器播放第 $episodeNumber 集 · $firstName$hlsNote",
                    sourceDetailActiveEpisode = index + 1,
                    sourceDetailResumeText = "最近观看 · 第 ${index + 1} 集",
                )
                startInAppPlayback(
                    title = item.title.ifBlank { "BOX 播放" },
                    subtitle = "第 $episodeNumber 集" + episode.name.takeIf { it.isNotBlank() }?.let { " · $it" }.orEmpty(),
                    candidates = candidates.map { it.second },
                )
                viewModelScope.launch(Dispatchers.IO) {
                    logger.log("BOX 内置播放启动：${item.id} ep=${episode.id.ifBlank { "default" }} 线路=${candidates.size}")
                }
            }.onFailure { error ->
                _uiState.value = _uiState.value.copy(
                    sourceDetailPlaying = false,
                    sourceDetailError = "BOX 播放地址解析失败：${error.message ?: error.javaClass.simpleName}",
                    sourceDetailMessage = "",
                )
            }
        }
    }

    private suspend fun prepareHubRuntime(record: SubscriptionRecord): String? {
        if (activeDetailRecordId == record.id && hubRuntime != null && activeDetailKind == SubscriptionKind.Hub) {
            val existing = hubRuntime?.initialize()
            if (existing == null) return null
        }
        hubRuntime?.close()
        hubRuntime = null
        activeDetailRecordId = record.id
        activeDetailKind = record.kind
        activeHubPackage = null
        val bytes = withContext(Dispatchers.IO) { store.readPackage(record.kind.wireName, record.id) }
            ?: return "订阅包文件缺失或损坏，请重新导入"
        val pkg = withContext(Dispatchers.IO) {
            runCatching { SubscriptionPackageDecoder.decodeHub(bytes) }.getOrElse { return@withContext null }
        } ?: return "Hub 订阅包解析失败"
        activeHubPackage = pkg
        val runtime = HubWebRuntime(
            context = context,
            packageId = pkg.id,
            packageName = pkg.name,
            packageVersion = pkg.version,
            apiVersion = pkg.apiVersion,
            baseUrl = pkg.baseUrl,
            origins = pkg.origins,
            mediaOrigins = pkg.mediaOrigins,
            publishOrigins = pkg.publishOrigins,
            networkMode = pkg.networkMode,
            code = pkg.code,
        )
        hubRuntime = runtime
        return runtime.initialize()
    }

    private fun selectSourceChannel(index: Int) {
        val state = _uiState.value
        val channel = state.sourceChannels.getOrNull(index)
        val fallback = if (state.detailKind == SubscriptionKind.Hub && state.sourceChannels.isEmpty() && index >= 0) {
            listOf("latest", "hot", "recommend").getOrNull(index)
        } else {
            null
        }
        val nextId = if (channel == null) fallback.orEmpty() else channel.first
        if (nextId.isEmpty() && index >= 0) return
        if (nextId == state.sourceSelectedChannelId && state.sourceQuery.isBlank()) return
        requestedChannelId = nextId
        _uiState.value = _uiState.value.copy(
            sourceSelectedChannelId = nextId,
            sourceQuery = "",
            sourceItems = emptyList(),
            sourcePage = 1,
            sourceHasMore = false,
            sourceError = "",
        )
        loadSourcePage(reset = true)
    }

    private fun loadSourcePage(reset: Boolean) {
        if (activeDetailKind == SubscriptionKind.Box && boxSourceMode) {
            loadBoxPage(reset)
            return
        }
        val pkg = activeHubPackage ?: run {
            _uiState.value = _uiState.value.copy(sourceLoading = false, sourceError = "Hub 运行时尚未初始化")
            return
        }
        val runtime = hubRuntime ?: return
        val state = _uiState.value
        val token = ++sourceGeneration
        val requestedPage = if (reset) 1 else state.sourcePage + 1
        val keyword = state.sourceQuery.trim()
        val channelId = requestedChannelId
        val method: String
        val input = JSONObject()
        if (keyword.isNotBlank()) {
            method = "search"
            input.put("q", keyword).put("keyword", keyword).put("page", requestedPage).put("size", 24)
            if (pkg.supportsPosts) input.put("kind", if (pkg.isPostFirstSource) "post" else "video")
        } else if (channelId.isNotBlank()) {
            method = "category"
            input.put("cate", channelId).put("sort", "").put("page", requestedPage).put("size", 24)
            if (pkg.channels.firstOrNull { it.id == channelId }?.kind == "post") input.put("kind", "post")
        } else {
            method = "home"
            input.put("page", requestedPage).put("size", 24)
        }
        _uiState.value = if (reset) {
            state.copy(sourceLoading = true, sourceLoadingMore = false, sourceError = "")
        } else {
            state.copy(sourceLoadingMore = true)
        }
        viewModelScope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    val defaultKind = when {
                        method == "search" -> if (pkg.isPostFirstSource) "post" else null
                        method == "category" -> if (pkg.channels.firstOrNull { it.id == channelId }?.kind == "post") "post" else null
                        else -> null
                    }
                    var raw = runtime.call(method, input.toString())
                    var parsed = HubValueParser.page(raw, requestedPage, 24, defaultKind)
                    if (reset && parsed.items.isEmpty() && keyword.isBlank() && channelId.isBlank()) {
                        raw = runtime.call("rank", JSONObject().put("kind", "hot").toString())
                        parsed = HubValueParser.page(raw, 1, 24, null)
                    }
                    parsed
                }
            }
            if (token != sourceGeneration) return@launch
            val current = _uiState.value
            result.onSuccess { page ->
                val merged = if (reset) page.items else {
                    val known = current.sourceItems.map { it.uid }.toHashSet()
                    current.sourceItems + page.items.filter { known.add(it.uid) }
                }
                _uiState.value = current.copy(
                    sourceItems = merged,
                    sourcePage = maxOf(page.page, requestedPage),
                    sourceHasMore = page.hasMore && page.items.isNotEmpty(),
                    sourceLoading = false,
                    sourceLoadingMore = false,
                    sourceError = "",
                    sourceTotalLabel = "Hub 来源 · ${merged.size} 条" + if (page.total > 0) " · 共 ${page.total}" else "",
                    sourceCoverRevision = current.sourceCoverRevision + 1,
                )
                viewModelScope.launch(Dispatchers.IO) {
                    val downloaded = coverCache.prefetch(merged.map { it.cover }, limit = 16, onFile = { notifyCoverReady(it) })
                    if (downloaded > 0 && token == sourceGeneration) {
                        _uiState.value = _uiState.value.copy(sourceCoverRevision = _uiState.value.sourceCoverRevision + 1)
                    }
                }
                viewModelScope.launch(Dispatchers.IO) { logger.log("Hub ${pkg.id} $method p$requestedPage items=${page.items.size}") }
            }.onFailure { error ->
                val message = describeHubError(error.message ?: "来源加载失败")
                _uiState.value = current.copy(
                    sourceLoading = false,
                    sourceLoadingMore = false,
                    sourceError = message,
                )
                viewModelScope.launch(Dispatchers.IO) { logger.log("Hub ${pkg.id} $method 失败：$message") }
            }
        }
    }

    private fun retrySource() {
        if (_uiState.value.sourceError.isNotBlank() && _uiState.value.sourceChannels.isEmpty() && hubRuntime == null) {
            val record = _uiState.value.records.firstOrNull { it.id == _uiState.value.sourceRecordId } ?: return
            openSource(0)
            record.id.let { logger.log("重试 Hub 来源：$it") }
            return
        }
        loadSourcePage(reset = true)
    }

    private fun describeHubError(raw: String): String {
        val lower = raw.lowercase()
        return when {
            lower.contains("just a moment") || lower.contains("cf-chl") || lower.contains("challenge") || lower.contains("403") || lower.contains("captcha") -> "来源站点要求人机/过门验证，已停止加载；请稍后重试"
            lower.contains("timeout") || lower.contains("超时") -> "来源脚本请求超时，请检查网络后重试"
            else -> raw
        }
    }

    // ---------------------------------------------------------------------------------------------
    // Hub 详情与播放
    // ---------------------------------------------------------------------------------------------

    private fun openSourceItem(index: Int) {
        val item = _uiState.value.sourceItems.getOrNull(index) ?: return
        openSourceItemByItem(item)
    }

    /** 对齐 HubDetailView.displaySeasons：源声明季列表 + 当前条目，去重；全部有季号时按季号升序。 */
    private fun displayHubSeasons(detail: HubDetail): List<HubItem> {
        val list = ArrayList<HubItem>(detail.seasons)
        val currentIndex = list.indexOfFirst { it.id == detail.item.id }
        if (currentIndex >= 0) list[currentIndex] = detail.item else list.add(0, detail.item)
        val seen = HashSet<String>()
        val deduped = list.filter { seen.add(it.id) }
        if (deduped.size > 1 && deduped.all { it.season > 0 }) return deduped.sortedBy { it.season }
        return deduped
    }

    private fun seasonChipTitle(item: HubItem, index: Int, total: Int): String {
        if (item.season > 0) return "第 ${item.season} 季"
        if (total > 1) return item.title
        return "第 1 季"
    }

    private fun openSourceItemByItem(item: HubItem) {
        if (activeDetailKind == SubscriptionKind.Box && boxSourceMode) {
            openBoxDetail(item)
            return
        }
        val runtime = hubRuntime ?: return
        sourceDetailItem = item
        val token = ++sourceGeneration
        _uiState.value = _uiState.value.copy(
            stage = "sourceDetail",
            sourceDetailLoading = true,
            sourceDetailError = "",
            sourceDetail = null,
            sourceDetailMessage = "",
            sourceDetailPlaying = false,
            sourceDetailActiveEpisode = 0,
            sourceDetailResumeText = "",
        )
        viewModelScope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    val idValue: Any = item.id.toLongOrNull()?.takeIf { it.toString() == item.id } ?: item.id
                    val input = JSONObject().put("id", idValue)
                    val raw = runtime.call(if (item.isPost) "post" else "detail", input.toString())
                    var parsed = if (item.isPost) HubValueParser.post(raw, item) else HubValueParser.detail(raw, item)
                    val relatedRaw = runCatching { runtime.call("related", input.toString()) }.getOrNull()
                    val related = if (relatedRaw != null) HubValueParser.related(relatedRaw) else emptyList()
                    if (related.isNotEmpty()) parsed = parsed.copy(related = related.take(12))
                    if (parsed.images.isNotEmpty()) {
                        // 预取图文正文图片到本地封面缓存；C++ 侧仅读磁盘文件渲染，不在 native 线程发网络请求。
                        coverCache.prefetch(parsed.images.take(40), limit = 40, onFile = { notifyCoverReady(it) })
                    }
                    val relatedCovers = parsed.related.map { it.cover }.filter { it.startsWith("http") }
                    if (relatedCovers.isNotEmpty()) coverCache.prefetch(relatedCovers, limit = 12, onFile = { notifyCoverReady(it) })
                    val watch = HubWatchStore.record(
                        context = context,
                        sourceId = _uiState.value.sourceRecordId,
                        itemId = item.id,
                        seriesId = item.seriesId,
                        season = item.season,
                    )
                    parsed to watch
                }
            }
            if (token != sourceGeneration) return@launch
            result.onSuccess { (detail, watch) ->
                val resumeText = if (watch != null && watch.episode > 0) {
                    "继续第 ${watch.episode} 集" + if (watch.finished) "（已看完）" else if (watch.position >= 3.0) " · ${clockText(watch.position)}" else ""
                } else ""
                _uiState.value = _uiState.value.copy(
                    sourceDetail = detail,
                    sourceDetailLoading = false,
                    sourceDetailError = "",
                    sourceDetailMessage = detail.episodes.size.takeIf { it > 0 }?.let { "共 $it 集，点按分集解析播放地址" }.orEmpty(),
                    sourceDetailActiveEpisode = watch?.episode ?: 0,
                    sourceDetailResumeText = resumeText,
                )
            }.onFailure { error ->
                val message = describeHubError(error.message ?: "详情加载失败")
                _uiState.value = _uiState.value.copy(sourceDetailLoading = false, sourceDetailError = message)
            }
        }
    }

    /** 对齐 HubFavoritesStore：按「订阅 ID + 条目 uid」持久化喜欢状态，独立于 BOX 运行时。 */
    private fun isFavorite(recordId: String, item: HubItem): Boolean {
        if (recordId.isBlank() || item.uid.isBlank()) return false
        return favoritePrefs.getStringSet(KEY_HUB_FAVORITES, emptySet()).orEmpty().contains(favoriteKey(recordId, item))
    }

    private fun favoriteKey(recordId: String, item: HubItem): String = "$recordId|${item.uid}"

    private fun toggleSourceDetailFavorite() {
        val state = _uiState.value
        val item = state.sourceDetail?.item ?: return
        val recordId = state.sourceRecordId
        if (recordId.isBlank() || item.uid.isBlank()) return
        val key = favoriteKey(recordId, item)
        val next = favoritePrefs.getStringSet(KEY_HUB_FAVORITES, emptySet()).orEmpty().toMutableSet()
        val liked = if (key in next) {
            next.remove(key)
            false
        } else {
            next.add(key)
            true
        }
        favoritePrefs.edit().putStringSet(KEY_HUB_FAVORITES, next).apply()
        _uiState.value = state.copy(
            sourceDetailLiked = liked,
            notice = if (liked) "已喜欢「${item.title}」" else "已取消喜欢「${item.title}」",
        )
    }

    private fun playEpisode(index: Int) {
        if (activeDetailKind == SubscriptionKind.Box && boxSourceMode) {
            playBoxEpisode(index)
            return
        }
        val detail = _uiState.value.sourceDetail ?: return
        val runtime = hubRuntime ?: return
        if (_uiState.value.sourceDetailPlaying) return
        val (episode, _) = detail.episodes.getOrNull(index) ?: (index + 1 to "")
        val item = detail.item
        val siteReferer = activeHubPackage?.let { pkg ->
            pkg.origins.firstOrNull()?.let { origin ->
                if (origin.endsWith("/")) origin else "$origin/"
            }.orEmpty()
        }.orEmpty()
        _uiState.value = _uiState.value.copy(sourceDetailPlaying = true, sourceDetailMessage = "正在解析第 $episode 集播放地址…", sourceDetailError = "")
        viewModelScope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    val idValue: Any = item.id.toLongOrNull()?.takeIf { it.toString() == item.id } ?: item.id
                    val input = JSONObject().put("id", idValue).put("ep", episode)
                    if (item.season > 0) input.put("season", item.season)
                    val raw = try {
                        runtime.call("playback", input.toString())
                    } catch (first: Exception) {
                        if (first.message.orEmpty().contains("未实现") || first.message.orEmpty().contains("源未实现方法")) {
                            runtime.call("play", input.toString())
                        } else {
                            throw first
                        }
                    }
                    HubValueParser.playback(raw, item.title, episode, siteReferer)
                        ?: throw IllegalStateException("未解析到可用播放地址")
                }
            }
            result.onSuccess { playback ->
                val recordId = _uiState.value.sourceRecordId
                val watch = HubWatchStore.save(
                    context = context,
                    sourceId = recordId,
                    itemId = item.id,
                    seriesId = item.seriesId,
                    season = item.season,
                    episode = episode,
                    position = 0.0,
                    finished = false,
                )
                // 第六十四轮：对齐 iOS HubDetailViewModel.play（HubDetailView.swift）：
                //  - headers 保留源返回的 Referer/Cookie；仅 HLS/内联播放列表在缺 Referer 时补站点 Referer 兜底；
                //  - 缺 User-Agent 时补移动 Safari UA；
                //  - 内联 m3u8（playlist/playlistHevc）与 streams 多码率全部注册到回环网关，主地址优先、其余作为失败线路兜底；
                //  - 统一交给订阅页内置播放器，不再交外部播放器打开。
                val headers = LinkedHashMap<String, String>()
                for ((key, value) in playback.headers) if (key.isNotBlank() && value.isNotBlank()) headers[key] = value
                val inline = playback.inlinePlaylist
                val videoUrl = playback.videoUrl.trim()
                val lower = videoUrl.lowercase()
                val isHls = inline.isNotBlank() || lower.contains(".m3u8") || lower.contains(".m3u") || lower.contains("/hls/")
                if (isHls && headers.keys.none { it.equals("Referer", ignoreCase = true) } && siteReferer.isNotBlank()) {
                    headers["Referer"] = siteReferer
                }
                if (headers.keys.none { it.equals("User-Agent", ignoreCase = true) }) {
                    headers["User-Agent"] = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 Mobile/15E148 Safari/604.1"
                }
                val registered = ArrayList<String>()
                if (inline.isNotBlank()) {
                    val inlineBase = playback.inlineBaseUrl.ifBlank { siteReferer }
                    val inlineUrl = BoxLoopbackGateway.register(videoUrl, inline, inlineBase, headers)
                    if (inlineUrl.isNotBlank()) registered.add(inlineUrl)
                }
                if (videoUrl.isNotBlank()) {
                    val url = videoUrl
                    val playable = BoxLoopbackGateway.register(url, "", url, headers)
                    if (playable.isNotBlank()) registered.add(playable)
                }
                for ((streamName, streamUrl) in playback.streams) {
                    val clean = streamUrl.trim()
                    if (clean.isBlank() || clean == videoUrl) continue
                    val streamHeaders = LinkedHashMap(headers)
                    if (streamName == "main" && streamHeaders.keys.none { it.equals("Referer", ignoreCase = true) } && siteReferer.isNotBlank()) {
                        streamHeaders["Referer"] = siteReferer
                    }
                    val playable = BoxLoopbackGateway.register(clean, "", clean, streamHeaders)
                    if (playable.isNotBlank()) registered.add(playable)
                }
                if (registered.isEmpty()) throw IllegalStateException("播放接口未返回可用线路")
                val distinctCandidates = registered.distinct()
                _uiState.value = _uiState.value.copy(
                    sourceDetailPlaying = false,
                    sourceDetailMessage = "正在内置播放器播放第 $episode 集" +
                        if (distinctCandidates.size > 1) " · ${distinctCandidates.size} 条线路" else "",
                    sourceDetailActiveEpisode = episode,
                    sourceDetailResumeText = "最近观看 · 第 $episode 集",
                )
                startInAppPlayback(
                    title = playback.title.ifBlank { item.title.ifBlank { "Hub 播放" } },
                    subtitle = "第 $episode 集" + detail.episodes.getOrNull(index)?.second?.takeIf { it.isNotBlank() }?.let { " · $it" }.orEmpty(),
                    candidates = distinctCandidates,
                )
                viewModelScope.launch(Dispatchers.IO) { logger.log("Hub 内置播放启动：${item.id} ep$episode headers=${headers.size} inline=${inline.isNotBlank()} lines=${distinctCandidates.size}") }
            }.onFailure { error ->
                val message = describeHubError(error.message ?: "播放地址解析失败")
                _uiState.value = _uiState.value.copy(sourceDetailPlaying = false, sourceDetailError = message, sourceDetailMessage = "")
            }
        }
    }

    /** 相关推荐点击：切换详情到该条目（对齐 HubDetailView 内嵌 HubDetailView 导航）。 */
    fun openSourceDetailRelated(index: Int) {
        val related = _uiState.value.sourceDetail?.related?.getOrNull(index) ?: return
        openSourceItemByItem(related)
    }

    /** 图文详情内嵌视频：打开正文中的第一个/指定视频地址。 */
    fun playEmbeddedVideo(index: Int = 0) {
        val detail = _uiState.value.sourceDetail ?: return
        val url = detail.videos.getOrNull(index) ?: return
        _uiState.value = _uiState.value.copy(
            sourceDetailMessage = "正在内置播放器播放正文内嵌视频 ${index + 1}",
            notice = "正在播放内嵌视频",
        )
        startInAppPlayback(
            title = detail.item.title.ifBlank { "内嵌视频" },
            subtitle = "正文内嵌视频 ${index + 1}",
            candidates = listOf(BoxLoopbackGateway.register(url, "", url, emptyMap())),
        )
    }

    // ---- 站点验证 Cookie 面板（HubDetailView siteAccess + HubSiteAccessPanel） ----

    private fun refreshCookieState(message: String = "") {
        val state = _uiState.value
        val recordId = state.sourceRecordId
        val origins = activeHubPackage?.origins.orEmpty()
        val cookies = if (recordId.isBlank()) emptyList() else HubCookieJar.all(context, recordId)
        _uiState.value = state.copy(
            cookieOrigins = origins,
            cookieDomains = cookies.map { it.domain }.distinct().sorted(),
            cookieCount = cookies.size,
            cookieMessage = message.ifBlank { state.cookieMessage },
        )
    }

    fun onCookiePanelOpen() {
        refreshCookieState("")
        _uiState.value = _uiState.value.copy(cookiePanelOpen = true)
    }

    fun onCookiePanelClose() {
        _uiState.value = _uiState.value.copy(cookiePanelOpen = false)
    }

    fun hubSiteVerifyUrl(): String = activeHubPackage?.origins?.firstOrNull().orEmpty()

    fun onHubCookieImported(text: String) {
        val state = _uiState.value
        val recordId = state.sourceRecordId
        val origins = activeHubPackage?.origins.orEmpty()
        if (recordId.isBlank() || origins.isEmpty()) {
            _uiState.value = state.copy(cookieMessage = "该源未声明授权域名，无法导入 Cookie")
            return
        }
        val result = runCatching { HubCookieJar.importText(context, recordId, text, origins) }
        result.onSuccess { count ->
            refreshCookieState("已导入 $count 条 Cookie，将立即重试访问")
            _uiState.value = _uiState.value.copy(notice = "已保存 $count 条 Cookie")
        }.onFailure { error ->
            _uiState.value = state.copy(cookieMessage = error.message ?: "Cookie 导入失败")
        }
    }

    fun onHubSiteVerified(cookieHeader: String, url: String) {
        val state = _uiState.value
        val recordId = state.sourceRecordId
        val origins = activeHubPackage?.origins.orEmpty()
        if (recordId.isBlank() || origins.isEmpty()) return
        val count = HubCookieJar.saveFromWebView(context, recordId, url.ifBlank { origins.first() }, cookieHeader, origins)
        if (count > 0) {
            refreshCookieState("已保存 $count 条站点 Cookie，将立即重试访问")
            _uiState.value = _uiState.value.copy(notice = "已保存 $count 条站点 Cookie")
            sourceDetailItem?.let { openSourceItemByItem(it) }
        } else {
            refreshCookieState("没有捕获到属于授权域名的 Cookie，请先在页面完成登录或验证")
        }
    }

    fun onHubCookieClear() {
        val state = _uiState.value
        if (state.sourceRecordId.isNotBlank()) HubCookieJar.clear(context, state.sourceRecordId)
        refreshCookieState("已清空该源 Cookie")
    }

    private fun clockText(seconds: Double): String {
        val total = seconds.toLong().coerceAtLeast(0L)
        return "%02d:%02d:%02d".format(total / 3600, (total % 3600) / 60, total % 60)
    }

    fun onGateState(gate: GateUiState) {
        _uiState.value = _uiState.value.copy(gate = gate)
    }

    fun onNotice(message: String) {
        _uiState.value = _uiState.value.copy(notice = message)
    }

    fun clearNotice() {
        _uiState.value = _uiState.value.copy(notice = "")
    }

    fun clearSelection() {
        if (_uiState.value.stage == "list") {
            _uiState.value = _uiState.value.copy(selectedId = "")
        } else {
            handleBack()
        }
    }

    override fun onCleared() {
        playerGeneration += 1
        runCatching { player?.release() }
        player = null
        hubRuntime?.close()
        hubRuntime = null
        closeBoxRuntime()
        super.onCleared()
    }

    /** 生成 native 行协议 payload（与 DiscoverSubscriptionPages.cpp 的 SubscriptionPageView 对齐）。 */
    fun toNativePayload(state: UiState = _uiState.value): String {
        val gate = state.gate
        return buildString {
            appendLine("stage=${wire(state.stage)}")
            appendLine("notice=${wire(state.notice)}")
            appendLine("selected=${wire(state.selectedId)}")
            appendLine("gatePhase=${gate.phase.wireValue}")
            appendLine("gateStatus=${wire(gate.message)}")
            appendLine("gateUrl=${wire(gate.url)}")
            appendLine("busy=${if (state.busy) 1 else 0}")
            appendLine("loaded=${if (state.loaded) 1 else 0}")
            appendLine("importOpen=${if (state.importOpen) 1 else 0}")
            appendLine("importUrl=${wire(state.importUrl, 2048)}")
            appendLine("importError=${wire(state.importError)}")
            appendLine("importBusy=${if (state.importBusy) 1 else 0}")
            appendLine("hubCount=${state.hubRecords.size}")
            state.hubRecords.forEachIndexed { index, record ->
                val prefix = "hub.$index."
                appendLine("${prefix}id=${wire(wireId(record.id))}")
                appendLine("${prefix}name=${wire(record.name)}")
                appendLine("${prefix}version=${wire(record.version)}")
                appendLine("${prefix}summary=${wire(record.summary)}")
                appendLine("${prefix}format=JSON")
                appendLine("${prefix}author=${wire(record.author)}")
                appendLine("${prefix}fileName=${wire(record.fileName)}")
                appendLine("${prefix}tagCount=${record.tags.size}")
                appendLine("${prefix}meta=${wire("v${record.version} · ${record.author} · ${record.tags.joinToString(" ")}")}")
                appendLine("${prefix}sources=${wire("${record.tags.joinToString(" · ")}")}")
                appendLine("${prefix}selected=${if (state.selectedId == wireId(record.id)) 1 else 0}")
            }
            appendLine("boxCount=${state.boxRecords.size}")
            state.boxRecords.forEachIndexed { index, record ->
                val prefix = "box.$index."
                appendLine("${prefix}id=${wire(wireId(record.id))}")
                appendLine("${prefix}name=${wire(record.name)}")
                appendLine("${prefix}version=${wire(record.version)}")
                appendLine("${prefix}summary=${wire(record.summary)}")
                appendLine("${prefix}format=BOX")
                appendLine("${prefix}fileName=${wire(record.fileName)}")
                appendLine("${prefix}meta=${wire("${record.sourceCount} 个已安装内容源 · 独立 BOX 运行时")}")
                appendLine("${prefix}detail=${wire("BOX · ${record.tags.joinToString(" · ")}")}")
                appendLine("${prefix}selected=${if (state.selectedId == wireId(record.id)) 1 else 0}")
            }
            // 订阅广场
            appendLine("catalogLoading=${if (state.catalogLoading) 1 else 0}")
            appendLine("catalogError=${wire(state.catalogError)}")
            appendLine("catalogAccount=${wire(state.catalogAccount)}")
            appendLine("catalogNickname=${wire(state.catalogNickname)}")
            appendLine("catalogChannelFrozen=${if (state.catalogChannelFrozen) 1 else 0}")
            appendLine("catalogChannelChecked=${if (state.catalogChannelChecked) 1 else 0}")
            appendLine("catalogAuthBusy=${if (state.catalogAuthBusy) 1 else 0}")
            appendLine("catalogAuthMessage=${wire(state.catalogAuthMessage)}")
            appendLine("catalogCount=${state.catalogEntries.size}")
            state.catalogEntries.forEachIndexed { index, entry ->
                val prefix = "catalog.$index."
                appendLine("${prefix}name=${wire(entry.name)}")
                appendLine("${prefix}author=${wire(entry.author)}")
                appendLine("${prefix}version=${wire(entry.version)}")
                appendLine("${prefix}summary=${wire(entry.summary)}")
                appendLine("${prefix}tags=${wire(entry.tags.joinToString(" · "))}")
                appendLine("${prefix}installed=${if (entry.installed) 1 else 0}")
            }
            // 订阅详情
            appendLine("detailKind=${wire(state.detailKind?.wireName.orEmpty())}")
            appendLine("detailTitle=${wire(state.detailTitle)}")
            appendLine("detailMeta=${wire(state.detailMeta)}")
            appendLine("detailSummary=${wire(state.detailSummary)}")
            appendLine("detailSynopsis=${wireLong(state.detailSynopsis, 1200)}")
            appendLine("detailTagCount=${state.detailTags.size}")
            state.detailTags.forEachIndexed { i, tag -> appendLine("detailTag.$i=${wire(tag)}") }
            appendLine("detailChannelCount=${state.detailChannels.size}")
            state.detailChannels.forEachIndexed { i, channel -> appendLine("detailChannel.$i=${wire(channel)}") }
            appendLine("detailSourceCount=${state.detailSources.size}")
            state.detailSources.forEachIndexed { i, source ->
                appendLine("detailSource.$i.name=${wire(source.first)}")
                appendLine("detailSource.$i.url=${wire(source.second, 500)}")
            }
            // Hub 来源页
            appendLine("sourceLoading=${if (state.sourceLoading) 1 else 0}")
            appendLine("sourceLoadingMore=${if (state.sourceLoadingMore) 1 else 0}")
            appendLine("sourceError=${wire(state.sourceError)}")
            appendLine("sourceTitle=${wire(state.sourceTitle)}")
            appendLine("sourceSubtitle=${wire(state.sourceSubtitle)}")
            appendLine("sourceQuery=${wire(state.sourceQuery)}")
            appendLine("sourceSelectedChannel=${wire(state.sourceSelectedChannelId)}")
            // 对齐 HubSourceView.channelMenu：Hub 包未声明频道时回退 最新/热门/推荐。
            val fallbackChannels = state.detailKind == SubscriptionKind.Hub && state.sourceChannels.isEmpty()
            val payloadChannels = if (fallbackChannels) {
                listOf("latest" to "最新", "hot" to "热门", "recommend" to "推荐")
            } else {
                state.sourceChannels
            }
            appendLine("sourceChannelFallback=${if (fallbackChannels) 1 else 0}")
            appendLine("sourceChannelCount=${payloadChannels.size}")
            payloadChannels.forEachIndexed { i, channel ->
                appendLine("sourceChannel.$i.id=${wire(channel.first)}")
                appendLine("sourceChannel.$i.label=${wire(channel.second)}")
            }
            // 对齐上游 BOXCatalogViewModel.selectFilters：BOX 来源页可按内容源声明的 select 筛选器过滤列表。
            val activeFilters = if (state.detailKind == SubscriptionKind.Box && boxSourceMode) boxFilters else emptyList()
            appendLine("boxFilterCount=${activeFilters.size}")
            appendLine("boxFilterSelectedCount=${BoxFilterParser.selectedCount(activeFilters, boxSelectedFilters)}")
            activeFilters.forEachIndexed { i, filter ->
                val prefix = "boxFilter.$i."
                appendLine("${prefix}key=${wire(boxFilterEncode(filter.key))}")
                appendLine("${prefix}label=${wire(filter.label)}")
                appendLine("${prefix}selected=${wire(boxFilterEncode(boxSelectedFilters[filter.key].orEmpty()))}")
                appendLine("${prefix}optionCount=${filter.options.size}")
                filter.options.forEachIndexed { j, option ->
                    appendLine("${prefix}option.$j.label=${wire(option.label)}")
                    appendLine("${prefix}option.$j.value=${wire(boxFilterEncode(option.value))}")
                    appendLine("${prefix}option.$j.selected=${if (boxSelectedFilters[filter.key] == option.value) 1 else 0}")
                }
            }
            appendLine("sourceItemCount=${state.sourceItems.size}")
            state.sourceItems.forEachIndexed { i, item ->
                val local = coverCache.localPath(item.cover)
                val prefix = "sourceItem.$i."
                appendLine("${prefix}id=${wire(item.id)}")
                appendLine("${prefix}title=${wire(item.title)}")
                appendLine("${prefix}subtitle=${wire(listOf(item.subtitle, item.cateName, item.author).filter { it.isNotBlank() }.joinToString(" · "))}")
                appendLine("${prefix}badge=${wire(if (item.isPost) "图文" else if (item.episodeCount > 1) "${item.episodeCount} 集" else "")}")
                appendLine("${prefix}tags=${wire(item.tags.take(4).joinToString(" · "))}")
                appendLine("${prefix}cover=${wire(local, 600)}")
            }
            appendLine("sourceHasMore=${if (state.sourceHasMore) 1 else 0}")
            appendLine("sourceTotalLabel=${wire(state.sourceTotalLabel)}")
            appendLine("sourceDetailLoading=${if (state.sourceDetailLoading) 1 else 0}")
            appendLine("sourceDetailError=${wire(state.sourceDetailError)}")
            appendLine("sourceDetailMessage=${wire(state.sourceDetailMessage)}")
            appendLine("sourceDetailPlaying=${if (state.sourceDetailPlaying) 1 else 0}")
            appendLine("sourceDetailLiked=${if (state.sourceDetailLiked) 1 else 0}")
            appendLine("sourceDetailCount=${if (state.sourceDetail != null) 1 else 0}")
            appendLine("sourceDetailActiveEpisode=${state.sourceDetailActiveEpisode}")
            appendLine("sourceDetailResumeText=${wire(state.sourceDetailResumeText)}")
            appendLine("cookiePanelOpen=${if (state.cookiePanelOpen) 1 else 0}")
            appendLine("cookieCount=${state.cookieCount}")
            appendLine("cookieOrigins=${wire(state.cookieOrigins.joinToString("、"), 400)}")
            appendLine("cookieMessage=${wire(state.cookieMessage, 300)}")
            appendLine("cookieDomainCount=${state.cookieDomains.size}")
            state.cookieDomains.forEachIndexed { i, domain -> appendLine("cookieDomain.$i=${wire(domain)}") }
            // 第六十四轮：订阅内置播放器状态
            appendLine("playerOpen=${if (state.playerOpen) 1 else 0}")
            appendLine("playerTitle=${wire(state.playerTitle, 240)}")
            appendLine("playerSubtitle=${wire(state.playerSubtitle, 300)}")
            appendLine("playerPaused=${if (state.playerPaused) 1 else 0}")
            appendLine("playerLoading=${if (state.playerLoading) 1 else 0}")
            appendLine("playerError=${wire(state.playerError, 300)}")
            state.sourceDetail?.let { detail ->
                appendLine("sourceDetail.id=${wire(detail.item.id)}")
                appendLine("sourceDetail.title=${wire(detail.item.title, 500)}")
                appendLine("sourceDetail.kind=${wire(detail.kind)}")
                appendLine("sourceDetail.cate=${wire(detail.item.cateName)}")
                appendLine("sourceDetail.author=${wire(detail.item.author)}")
                appendLine("sourceDetail.createdAt=${wire(detail.createdAt.take(19))}")
                appendLine("sourceDetail.rating=${wire(detail.ratingText)}")
                val seasonsForDisplay = displayHubSeasons(detail)
                val metaParts = listOf(
                    detail.item.cateName,
                    seasonsForDisplay.size.takeIf { it > 1 }?.let { "共 $it 季" }.orEmpty(),
                    detail.episodes.size.takeIf { detail.kind != "post" }?.let { "共 $it 集" }.orEmpty(),
                    detail.ratingText.takeIf { it.isNotBlank() }?.let { "评分 $it" }.orEmpty(),
                    detail.createdAt.take(10),
                    detail.item.author,
                ).filter { it.isNotBlank() }
                appendLine("sourceDetail.meta=${wire(metaParts.joinToString(" · "), 500)}")
                appendLine("sourceDetail.seasonCount=${seasonsForDisplay.size}")
                seasonsForDisplay.forEachIndexed { i, season ->
                    appendLine("sourceDetail.season.$i.title=${wire(seasonChipTitle(season, i, seasonsForDisplay.size), 80)}")
                    appendLine("sourceDetail.season.$i.selected=${if (season.id == detail.item.id) 1 else 0}")
                }
                appendLine("sourceDetail.cover=${wire(coverCache.localPath(detail.item.cover), 600)}")
                appendLine("sourceDetail.description=${wireLong(detail.description, 1600)}")
                appendLine("sourceDetail.imageCount=${detail.images.size}")
                detail.images.forEachIndexed { i, url ->
                    appendLine("sourceDetail.image.$i=${wire(coverCache.localPath(url), 600)}")
                    appendLine("sourceDetail.imageUrl.$i=${wire(url, 600)}")
                }
                appendLine("sourceDetail.tagCount=${detail.item.tags.size}")
                detail.item.tags.forEachIndexed { i, tag -> appendLine("sourceDetail.tag.$i=${wire(tag, 80)}") }
                appendLine("sourceDetail.videoCount=${detail.videos.size}")
                detail.videos.forEachIndexed { i, url -> appendLine("sourceDetail.video.$i=${wire(url, 600)}") }
                appendLine("sourceDetail.relatedCount=${detail.related.size}")
                detail.related.forEachIndexed { i, related ->
                    val prefix = "sourceDetail.related.$i."
                    appendLine("${prefix}id=${wire(related.id)}")
                    appendLine("${prefix}title=${wire(related.title, 160)}")
                    appendLine("${prefix}subtitle=${wire(listOf(related.subtitle, related.cateName, related.author).filter { it.isNotBlank() }.joinToString(" · "))}")
                    appendLine("${prefix}cover=${wire(coverCache.localPath(related.cover), 600)}")
                    appendLine("${prefix}badge=${wire(if (related.isPost) "图文" else if (related.episodeCount > 1) "${related.episodeCount} 集" else "")}")
                }
                appendLine("sourceDetail.episodeCount=${detail.episodes.size}")
                detail.episodes.forEachIndexed { i, episode ->
                    val label = "第 ${episode.first} 集" + if (episode.second.isNotBlank()) " · ${episode.second}" else ""
                    val short = episode.second.trim().takeIf { it.isNotBlank() }?.let { it.take(8) } ?: "第 ${episode.first} 集"
                    appendLine("sourceDetail.episode.$i=${wire(label, 200)}")
                    appendLine("sourceDetail.episodeShort.$i=${wire(short, 80)}")
                    appendLine("sourceDetail.episodeNumber.$i=${episode.first}")
                }
            }
        }
    }

    // ================================================================================
    // 第六十四轮：订阅页内置播放器（Hub / BOX 共用；复现 iOS HubPlayerView 的播放/暂停/拖动/重试/切线路）
    // ================================================================================

    private fun ensurePlayer(): VideoPlaybackController {
        player?.let { return it }
        val onFrame: (Int, Int, Int, ByteArray) -> Unit = frame@{ _, width, height, rgba ->
            if (!_uiState.value.playerOpen) return@frame
            playerFrameListener?.invoke(width, height, rgba)
        }
        val controller = FlashPlayerController(
            onFrame = onFrame,
            onPrepared = { _, durationMs, _, _ ->
                if (_uiState.value.playerOpen) {
                    playerLastDurationMs = durationMs.coerceAtLeast(0).toLong()
                    val state = _uiState.value
                    if (state.playerLoading || state.playerError.isNotEmpty() || state.playerPaused) {
                        _uiState.value = state.copy(playerLoading = false, playerError = "", playerPaused = false)
                    }
                    playerProgressListener?.invoke(playerLastPositionMs, playerLastDurationMs, false)
                }
            },
            onPosition = { positionMs, durationMs, paused ->
                if (_uiState.value.playerOpen) {
                    playerLastPositionMs = positionMs.coerceAtLeast(0).toLong()
                    if (durationMs > 0) playerLastDurationMs = durationMs.toLong()
                    playerProgressListener?.invoke(playerLastPositionMs, playerLastDurationMs, paused)
                    if (_uiState.value.playerPaused != paused) {
                        _uiState.value = _uiState.value.copy(playerPaused = paused)
                    }
                }
            },
            onError = { message ->
                if (_uiState.value.playerOpen) handlePlayerError(message)
            },
            onFinished = {
                if (_uiState.value.playerOpen) {
                    _uiState.value = _uiState.value.copy(playerPaused = true)
                }
            },
            onNetworkSpeed = {},
            options = FlashPlayerController.Options(
                loop = false,
                maxPlayers = 1,
                maxFrameLongSide = 640.0,
                frameIntervalMs = 33L,
                prewarm = false,
                context = context,
            ),
        )
        player = controller
        return controller
    }

    private fun startInAppPlayback(title: String, subtitle: String, candidates: List<String>) {
        val playable = candidates.filter { it.isNotBlank() }.distinct()
        if (playable.isEmpty()) {
            _uiState.value = _uiState.value.copy(playerOpen = false, playerError = "没有可用播放地址")
            return
        }
        playerGeneration += 1
        playerCandidates = playable
        playerCandidateIndex = 0
        playerLastPositionMs = 0L
        playerLastDurationMs = 0L
        _uiState.value = _uiState.value.copy(
            playerOpen = true,
            playerTitle = title,
            playerSubtitle = subtitle,
            playerPaused = false,
            playerLoading = true,
            playerError = "",
        )
        val controller = ensurePlayer()
        controller.configureSinglePlayback(emptyMap(), 0)
        controller.setPlaybackSpeed(1f)
        controller.playAround(
            listOf(FlashPlayerEntry(0, playable.first())),
            activeId = 0,
            muted = false,
            autoPlay = true,
        )
    }

    private fun handlePlayerError(message: String) {
        if (playerCandidateIndex + 1 < playerCandidates.size) {
            playerCandidateIndex += 1
            _uiState.value = _uiState.value.copy(playerLoading = true, playerError = "", playerPaused = false)
            playerLastPositionMs = 0L
            ensurePlayer().playAround(
                listOf(FlashPlayerEntry(0, playerCandidates[playerCandidateIndex])),
                activeId = 0,
                muted = false,
                autoPlay = true,
            )
            return
        }
        _uiState.value = _uiState.value.copy(
            playerLoading = false,
            playerPaused = true,
            playerError = message.ifBlank { "播放失败，请重试或切换其他线路" },
        )
    }

    fun onPlayerClose() {
        if (!_uiState.value.playerOpen && player == null) return
        playerGeneration += 1
        playerCandidates = emptyList()
        playerCandidateIndex = 0
        runCatching { player?.stop() }
        _uiState.value = _uiState.value.copy(
            playerOpen = false,
            playerTitle = "",
            playerSubtitle = "",
            playerPaused = false,
            playerLoading = false,
            playerError = "",
        )
    }

    fun onPlayerTogglePause() {
        val state = _uiState.value
        if (!state.playerOpen) return
        if (state.playerError.isNotBlank()) {
            onPlayerRetry()
            return
        }
        if (state.playerPaused) {
            player?.resume()
            _uiState.value = state.copy(playerPaused = false)
        } else {
            player?.pause()
            _uiState.value = state.copy(playerPaused = true)
        }
    }

    fun onPlayerSeek(positionMs: Long) {
        if (!_uiState.value.playerOpen) return
        val duration = if (playerLastDurationMs > 0) playerLastDurationMs else Long.MAX_VALUE
        val target = positionMs.coerceIn(0L, duration)
        playerLastPositionMs = target
        player?.seekTo(target.toInt())
        playerProgressListener?.invoke(target, playerLastDurationMs, _uiState.value.playerPaused)
    }

    fun onPlayerRetry() {
        val state = _uiState.value
        if (!state.playerOpen || playerCandidates.isEmpty()) return
        val target = playerCandidates.getOrNull(playerCandidateIndex) ?: playerCandidates.first()
        _uiState.value = state.copy(playerLoading = true, playerError = "", playerPaused = false)
        playerLastPositionMs = 0L
        ensurePlayer().playAround(
            listOf(FlashPlayerEntry(0, target)),
            activeId = 0,
            muted = false,
            autoPlay = true,
        )
    }

    fun onSelectedTabChanged(tab: ShellTab) {
        if (tab != ShellTab.Subscriptions && _uiState.value.playerOpen) onPlayerClose()
    }

    private fun boxFilterEncode(value: String): String =
        runCatching { java.net.URLEncoder.encode(value, "UTF-8") }.getOrDefault(value)

    private fun boxFilterDecode(value: String): String =
        runCatching { java.net.URLDecoder.decode(value, "UTF-8") }.getOrDefault(value)

    private fun wire(value: String, limit: Int = 360): String =
        value.replace('\n', ' ').replace('\r', ' ').replace("=", "＝").take(limit)

    private fun wireLong(value: String, limit: Int): String =
        value.replace("\n", " ⏎ ").replace('\r', ' ').replace("=", "＝").take(limit)

    companion object {
        private const val MAX_SUBSCRIPTION_BYTES = 3 * 1024 * 1024
        private const val PREFS_HUB_FAVORITES = "mom_hub_favorites"
        private const val KEY_HUB_FAVORITES = "keys"
        private val ALLOWED_SUBSCRIPTION_EXTENSIONS = setOf("json", "enc", "js")

        fun wireId(id: String): String = SubscriptionCodec.wireId(id)

        fun decodeWireId(wireId: String): String? = SubscriptionCodec.decodeWireId(wireId)
    }
}