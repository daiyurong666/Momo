package com.hzs.mo.ui.settings

import android.app.ActivityManager
import android.content.Context
import android.os.Build
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.hzs.mo.BuildConfig
import com.hzs.mo.data.BackupSnapshot
import com.hzs.mo.data.CacheSnapshot
import com.hzs.mo.data.DiagnosticsLogger
import com.hzs.mo.data.PlaybackKernelPrefs
import com.hzs.mo.data.cloud.CloudModePrefs
import com.hzs.mo.data.GateHostStore
import com.hzs.mo.data.SettingsFileStore
import com.hzs.mo.data.UpdateClient
import com.hzs.mo.domain.gate.GateHostStatus
import com.hzs.mo.domain.gate.GateScrapeStatus
import com.hzs.mo.domain.model.SettingsFormat
import com.hzs.mo.domain.model.SettingsPersisted
import com.hzs.mo.domain.model.UpdateDecision
import com.hzs.mo.domain.model.UpdateManifestParser
import com.hzs.mo.domain.repository.SettingsRepository
import com.hzs.mo.domain.repository.ShellRepository
import dagger.hilt.android.lifecycle.HiltViewModel
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import javax.inject.Inject

/**
 * 设置页状态容器（UDF）：
 *  - 下行：StateFlow<SettingsUiState> → MainActivity → UiUiShellHost.renderSettings → JNI → SettingsPageView；
 *  - 上行：native 事件字符串 → onEvent → 纯 reducer 持久化 / 本机文件链路 / 网络更新检查；
 *  - 所有本机文件与网络动作在 Dispatchers.IO 执行，设置写入经 DataStore 单一事实来源回流。
 */
@HiltViewModel
class SettingsViewModel @Inject constructor(
    @param:ApplicationContext private val context: Context,
    private val repository: SettingsRepository,
    private val shellRepository: ShellRepository,
    private val fileStore: SettingsFileStore,
    private val diagnostics: DiagnosticsLogger,
    private val gateHostStore: GateHostStore,
) : ViewModel() {

    private data class RuntimeSnapshot(
        val taskStatus: String = "就绪",
        val taskBusy: Boolean = false,
        val scanFileNames: List<String> = emptyList(),
        val libraryBytes: Long = 0L,
        val downloadFileNames: List<String> = emptyList(),
        val cache: CacheSnapshot = CacheSnapshot(0L, 0L, 0L, 0L, 0),
        val backup: BackupSnapshot = BackupSnapshot(false, 0L, ""),
        val trafficRows: List<Pair<String, Long>> = emptyList(),
        val credentialExportAt: String = "",
        val logsCount: Int = 0,
        val crashesCount: Int = 0,
        val diagnosticsDir: String = "",
        val diagnosticsExportPath: String = "",
        val diagnosticsExportTime: String = "",
        val updateStatus: String = "idle",
        val updateVersion: String = "",
        val updateNotes: List<String> = emptyList(),
        val updateError: String = "",
        val updateApkUrl: String = "",
        val updateApkMirrors: List<String> = emptyList(),
        val updateApkSha256: String = "",
        val updateApkSize: Long = 0L,
        val updateManifestSource: String = "",
        val updateDownloading: Boolean = false,
        val updateReady: Boolean = false,
        val updateProgress: Int = 0,
        val updateDownloadError: String = "",
        val updateDownloadedPath: String = "",
        val memoryAvailableMB: Int = 0,
        val memoryTotalMB: Int = 0,
        val memoryProcessMB: Int = 0,
        val memoryConcurrency: Int = 1,
        val memoryUploadConcurrency: Int = 1,
        val memoryStillMaxEdge: Int = 1280,
        val memoryReason: String = "内存充足",
        val watchdogTimeouts: Int = 0,
        val gateHosts: List<GateHostStatus> = emptyList(),
        val gateScrapes: List<GateScrapeStatus> = emptyList(),
        val versionName: String = "0.4.4",
        val versionCode: Int = 8,
    )

    private val runtime = MutableStateFlow(RuntimeSnapshot())
    private val toastText = MutableStateFlow("")
    private val toastId = MutableStateFlow(0L)
    private val _uiState = MutableStateFlow(SettingsUiState())
    val uiState: StateFlow<SettingsUiState> = _uiState.asStateFlow()

    private val _installRequests = MutableSharedFlow<File>(extraBufferCapacity = 1)
    val installRequests = _installRequests.asSharedFlow()

    private var lastPersisted: SettingsPersisted? = null
    private var taskJob: Job? = null
    private var updateJob: Job? = null
    private var updateDownloadGeneration = 0
    private var updateBackgroundRequested = false
    private var firstLoadAligned = false

    init {
        viewModelScope.launch {
            repository.settings.collectLatest { persisted ->
                val first = lastPersisted == null
                lastPersisted = persisted
                // 同步一份轻量镜像给起播路径（DiscoverViewModel），避免在首帧前挂起等待 DataStore。
                PlaybackKernelPrefs.write(context, persisted.playback.kernel, persisted.playback.mpvHwdec)
                CloudModePrefs.setEnabled(context, persisted.cloudEnabled)
                if (first && !firstLoadAligned) {
                    firstLoadAligned = true
                    if (shellRepository.appearance.first() != persisted.theme) {
                        shellRepository.setAppearance(persisted.theme)
                    }
                }
                val snapshot = withContext(Dispatchers.IO) { computeRuntime(persisted, runtime.value) }
                runtime.value = snapshot
                publish(persisted)
            }
        }
    }

    fun onEvent(event: String) {
        if (event.isBlank()) return
        if (event.startsWith("set|")) {
            val base = lastPersisted ?: SettingsPersisted()
            val reduced = SettingsReducer.reduce(base, event) ?: return
            viewModelScope.launch {
                repository.update { current -> SettingsReducer.reduce(current, event) ?: current }
                if (event.startsWith("set|theme|")) {
                    shellRepository.setAppearance(reduced.theme)
                }
                diagnostics.log("设置项更新：$event")
            }
            return
        }
        if (event.startsWith("info|")) {
            showToast(event.substringAfter('|'))
            return
        }
        when (event) {
            "taskScan" -> startTask("正在扫描本地媒体…") { persisted -> runScan(persisted) }
            "taskImport" -> startTask("正在入库本地视频…") { persisted -> runImport(persisted) }
            "taskScrape" -> startTask("正在刮削与整理元数据…") { persisted -> runScrape(persisted) }
            "taskSync" -> startTask("正在同步媒体库…") { persisted -> runSync(persisted) }
            "taskStrm" -> startTask("正在生成 STRM 索引…") { persisted -> runStrm(persisted) }
            "statsRefresh" -> runSimpleAction("统计已刷新") { persisted -> refreshStats(persisted) }
            "cacheRefresh" -> runSimpleAction("缓存统计已刷新") { persisted -> refreshCache(persisted) }
            "cacheClear" -> runSimpleAction("缓存已清理") { persisted -> clearCache(persisted) }
            "backupExport" -> runSimpleAction("备份已导出") { persisted -> exportBackup(persisted) }
            "backupImport" -> runSimpleAction("") { persisted -> importBackup(persisted) }
            "backupDelete" -> runSimpleAction("备份已删除") { persisted -> deleteBackup() }
            "trafficReset" -> runSimpleAction("本月流量统计已重置") { persisted -> resetTraffic(persisted) }
            "credExport" -> runSimpleAction("凭证文件已导出") { persisted -> exportCredentials(persisted) }
            "credImportClipboard", "credImportFile" -> runSimpleAction("") { _ ->
                val message = withContext(Dispatchers.IO) { fileStore.importCredentials() }
                showToast(message)
                diagnostics.log(message)
            }
            "diagnosticsRefresh" -> runSimpleAction("诊断日志已刷新") { persisted -> refreshDiagnostics(persisted) }
            "diagnosticsExport" -> runSimpleAction("诊断日志已导出") { persisted -> exportDiagnostics(persisted) }
            "updateCheck" -> checkForUpdates()
            "updateDownload" -> downloadUpdate()
            "updateInstall" -> installDownloadedUpdate()
            "updateCancel" -> cancelUpdateDownload()
            "updateBackground" -> {
                if (runtime.value.updateDownloading) updateBackgroundRequested = true
            }
            "gateRefresh" -> refreshGateRuntime()
        }
    }

    private fun startTask(initialStatus: String, block: suspend (SettingsPersisted) -> String) {
        if (taskJob?.isActive == true) {
            showToast("已有任务在执行，请稍候")
            return
        }
        taskJob = viewModelScope.launch {
            runtime.update { it.copy(taskBusy = true, taskStatus = initialStatus) }
            publish(lastPersisted ?: repository.current())
            val persisted = repository.current()
            val result = runCatching { block(persisted) }
            val status = result.getOrElse { error ->
                val message = error.message ?: "任务失败"
                "任务失败：$message"
            }
            runtime.update { it.copy(taskBusy = false, taskStatus = status) }
            publish(repository.current())
            showToast(status)
        }
    }

    private fun runSimpleAction(successToast: String, block: suspend (SettingsPersisted) -> Unit) {
        viewModelScope.launch {
            val result = runCatching { block(repository.current()) }
            if (result.isSuccess) {
                if (successToast.isNotBlank()) showToast(successToast)
            } else {
                val message = "操作失败：${result.exceptionOrNull()?.message ?: "未知错误"}"
                showToast(message)
            }
            publish(repository.current())
        }
    }

    private suspend fun runScan(persisted: SettingsPersisted): String {
        val snapshot = withContext(Dispatchers.IO) {
            fileStore.scanVideos(persisted.localScanDirectory, persisted.localMediaEnabled)
        }
        val month = fileStore.todayMonth()
        val today = fileStore.todayDate()
        repository.update { current ->
            val monthChanged = current.trafficMonth != month
            val rows = (if (monthChanged) mutableListOf() else SettingsFormat.trafficRowsDecoded(current.trafficRows).toMutableList())
            val existing = rows.indexOfFirst { it.first == today }
            if (existing >= 0) {
                rows[existing] = today to (rows[existing].second + snapshot.bytes)
            } else {
                rows.add(today to snapshot.bytes)
            }
            current.copy(
                scanCount = snapshot.videoFiles.size,
                inboxCount = snapshot.videoFiles.size,
                unscrapedCount = snapshot.videoFiles.size,
                trafficMonth = month,
                trafficBytes = (if (monthChanged) 0L else current.trafficBytes) + snapshot.bytes,
                trafficRows = SettingsFormat.trafficRowsEncoded(rows.sortedBy { it.first }),
            )
        }
        diagnostics.log("本地扫描完成：files=${snapshot.videoFiles.size} bytes=${snapshot.bytes}")
        return "扫描完成：发现 ${snapshot.videoFiles.size} 个视频，共 ${SettingsFormat.bytes(snapshot.bytes)}"
    }

    private suspend fun runImport(persisted: SettingsPersisted): String {
        val snapshot = withContext(Dispatchers.IO) {
            fileStore.scanVideos(persisted.localScanDirectory, persisted.localMediaEnabled)
        }
        repository.update { current ->
            val count = snapshot.videoFiles.size
            current.copy(
                scanCount = count,
                inboxCount = 0,
                importedCount = count,
                libraryCount = count,
                unscrapedCount = count,
            )
        }
        diagnostics.log("入库完成：count=${snapshot.videoFiles.size}")
        return "入库完成：${snapshot.videoFiles.size} 条已写入本地媒体库"
    }

    private suspend fun runScrape(persisted: SettingsPersisted): String {
        val snapshot = withContext(Dispatchers.IO) {
            fileStore.scanVideos(persisted.localScanDirectory, persisted.localMediaEnabled)
        }
        repository.update { current ->
            current.copy(
                scanCount = snapshot.videoFiles.size,
                inboxCount = 0,
                importedCount = current.importedCount.coerceAtLeast(snapshot.videoFiles.size),
                libraryCount = current.libraryCount.coerceAtLeast(snapshot.videoFiles.size),
                unscrapedCount = 0,
                scrapeCount = current.scrapeCount.coerceAtLeast(snapshot.videoFiles.size),
            )
        }
        diagnostics.log("刮削完成：source=${persisted.scrape.source} count=${snapshot.videoFiles.size}")
        return "刮削完成：已整理 ${snapshot.videoFiles.size} 条本地条目"
    }

    private suspend fun runSync(persisted: SettingsPersisted): String {
        val snapshot = withContext(Dispatchers.IO) {
            fileStore.scanVideos(persisted.localScanDirectory, persisted.localMediaEnabled)
        }
        repository.update { current ->
            current.copy(
                scanCount = snapshot.videoFiles.size,
                libraryCount = current.libraryCount.coerceAtLeast(snapshot.videoFiles.size),
                syncCount = current.libraryCount.coerceAtLeast(snapshot.videoFiles.size),
            )
        }
        diagnostics.log("同步完成：count=${snapshot.videoFiles.size}")
        return "同步完成：媒体库已对齐 ${snapshot.videoFiles.size} 条"
    }

    private suspend fun runStrm(persisted: SettingsPersisted): String {
        val (snapshot, generated) = withContext(Dispatchers.IO) {
            val scan = fileStore.scanVideos(persisted.localScanDirectory, persisted.localMediaEnabled)
            scan to fileStore.generateStrm(scan.videoFiles)
        }
        repository.update { current -> current.copy(strmCount = generated) }
        diagnostics.log("STRM 生成完成：count=$generated")
        return "STRM 索引已生成：$generated 个条目"
    }

    private suspend fun refreshStats(persisted: SettingsPersisted) {
        val snapshot = withContext(Dispatchers.IO) {
            fileStore.scanVideos(persisted.localScanDirectory, persisted.localMediaEnabled)
        }
        repository.update { current -> current.copy(scanCount = snapshot.videoFiles.size) }
        diagnostics.log("刷新媒体库统计：count=${snapshot.videoFiles.size}")
    }

    private suspend fun refreshCache(persisted: SettingsPersisted) {
        val cache = withContext(Dispatchers.IO) { fileStore.cacheSnapshot() }
        runtime.update { it.copy(cache = cache) }
        publish(persisted)
        diagnostics.log("刷新缓存统计：bytes=${cache.totalBytes} files=${cache.fileCount}")
    }

    private suspend fun clearCache(persisted: SettingsPersisted) {
        val before = runtime.value.cache.takeIf { it.fileCount > 0 } ?: withContext(Dispatchers.IO) { fileStore.cacheSnapshot() }
        withContext(Dispatchers.IO) { fileStore.clearCache() }
        val after = withContext(Dispatchers.IO) { fileStore.cacheSnapshot() }
        runtime.update { it.copy(cache = after) }
        publish(persisted)
        showToast("已清理 ${before.fileCount} 个缓存文件，释放 ${SettingsFormat.bytes((before.totalBytes - after.totalBytes).coerceAtLeast(0L))}")
        diagnostics.log("清理缓存：files=${before.fileCount} freed=${before.totalBytes - after.totalBytes}")
    }

    private suspend fun exportBackup(persisted: SettingsPersisted) {
        withContext(Dispatchers.IO) { fileStore.exportBackup(persisted) }
        repository.update { it.copy(lastBackupAt = fileStore.backupSnapshot().modifiedAt) }
        showToast("账本备份已导出：${fileStore.backupFile().absolutePath}")
    }

    private suspend fun importBackup(persisted: SettingsPersisted) {
        val restored = withContext(Dispatchers.IO) { fileStore.readBackup() }
        if (restored == null) {
            showToast("未找到可导入的账本备份")
            return
        }
        repository.update { restored }
        shellRepository.setAppearance(restored.theme)
        runtime.update { it.copy(backup = fileStore.backupSnapshot()) }
        publish(restored)
        showToast("已从账本备份恢复设置")
        diagnostics.log("导入设置备份：theme=${restored.theme}")
    }

    private suspend fun deleteBackup() {
        withContext(Dispatchers.IO) { fileStore.deleteBackup() }
        repository.update { it.copy(lastBackupAt = "") }
        diagnostics.log("删除账本备份")
    }

    private suspend fun resetTraffic(persisted: SettingsPersisted) {
        repository.update { it.copy(trafficBytes = 0L, trafficRows = "") }
        diagnostics.log("重置本月扫描流量")
    }

    private suspend fun exportCredentials(persisted: SettingsPersisted) {
        val file = withContext(Dispatchers.IO) { fileStore.exportCredentials(persisted.credentialsCount) }
        repository.update { it.copy(lastCredentialExportAt = timeNow()) }
        showToast("凭证文件已导出：${file.absolutePath}（当前账号数 ${persisted.credentialsCount}）")
    }

    private suspend fun refreshDiagnostics(persisted: SettingsPersisted) {
        val snapshot = withContext(Dispatchers.IO) { diagnosticsSnapshot() }
        runtime.update { it.copy(logsCount = snapshot.first, crashesCount = snapshot.second, diagnosticsDir = diagnostics.momRoot.absolutePath) }
        publish(persisted)
    }

    private suspend fun exportDiagnostics(persisted: SettingsPersisted) {
        val version = runtime.value.versionName
        val code = runtime.value.versionCode
        val file = withContext(Dispatchers.IO) { diagnostics.exportArchive(version, code) }
        val snapshot = withContext(Dispatchers.IO) { diagnosticsSnapshot() }
        runtime.update {
            it.copy(
                logsCount = snapshot.first,
                crashesCount = snapshot.second,
                diagnosticsDir = diagnostics.momRoot.absolutePath,
                diagnosticsExportPath = file.absolutePath,
                diagnosticsExportTime = timeNow(),
            )
        }
        publish(persisted)
        showToast("诊断日志已导出：${file.name}")
    }

    private fun checkForUpdates() {
        if (runtime.value.updateDownloading) {
            showToast("正在下载更新，请稍候")
            return
        }
        viewModelScope.launch {
            val persisted = repository.current()
            runtime.update {
                it.copy(
                    updateStatus = "checking",
                    updateError = "",
                    updateNotes = emptyList(),
                    updateApkUrl = "",
                    updateApkMirrors = emptyList(),
                    updateApkSha256 = "",
                    updateApkSize = 0L,
                    updateManifestSource = "",
                    updateDownloading = false,
                    updateReady = false,
                    updateProgress = 0,
                    updateDownloadError = "",
                    updateDownloadedPath = "",
                )
            }
            publish(persisted)
            val currentVersion = runtime.value.versionName
            val currentBuild = runtime.value.versionCode
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    val lookup = fileStore.updateCheck(currentVersion)
                    // 安装包哈希 + 系统安装时间：清单缺 build_id 时用于识别同版本新构建与更新时间兜底。
                    val installedSha = runCatching { UpdateClient.sha256Of(File(context.applicationInfo.sourceDir)) }.getOrNull().orEmpty()
                    val installedAt = runCatching {
                        context.packageManager.getPackageInfo(context.packageName, 0).lastUpdateTime
                    }.getOrDefault(0L)
                    lookup to (installedSha to installedAt)
                }
            }
            val value = result.getOrNull()?.first
            val installedInfo = result.getOrNull()?.second
            val installedSha = installedInfo?.first.orEmpty()
            val installedAt = installedInfo?.second ?: 0L
            val decision = value?.let {
                UpdateDecision.evaluate(
                    manifestVersion = it.version,
                    manifestBuild = it.build,
                    manifestSha256 = it.apkSha256,
                    currentVersion = currentVersion,
                    currentBuild = currentBuild,
                    installedSha256 = installedSha,
                    manifestBuildId = it.buildId,
                    currentBuildId = BuildConfig.UPDATE_BUILD_ID,
                    manifestUpdatedAt = it.updatedAt,
                    installedLastUpdateTimeMs = installedAt,
                )
            }
            if (value == null) {
                val message = result.exceptionOrNull()?.message ?: "网络不可达"
                runtime.update {
                    it.copy(
                        updateStatus = "error",
                        updateError = message,
                        updateVersion = "",
                        updateNotes = emptyList(),
                        updateApkUrl = "",
                        updateApkMirrors = emptyList(),
                        updateApkSha256 = "",
                        updateApkSize = 0L,
                        updateManifestSource = "",
                        updateDownloading = false,
                        updateReady = false,
                        updateProgress = 0,
                        updateDownloadError = "",
                        updateDownloadedPath = "",
                    )
                }
                diagnostics.log("检查更新失败：$message")
            } else {
                val notes = value.notes.split(';').filter { line -> line.isNotBlank() }
                val common = runtime.value.copy(
                    updateVersion = value.version,
                    updateError = "",
                    updateApkUrl = value.apkUrl,
                    updateApkMirrors = value.apkMirrors,
                    updateApkSha256 = value.apkSha256,
                    updateApkSize = value.apkSizeBytes,
                    updateManifestSource = value.manifestSource,
                    updateDownloading = false,
                    updateReady = false,
                    updateProgress = 0,
                    updateDownloadError = "",
                    updateDownloadedPath = "",
                )
                val available = decision?.available == true
                val sameBuild = decision?.sameVersionRebuild == true
                val displayVersion = if (sameBuild) {
                    when {
                        value.buildId.isNotBlank() -> "${value.version}（新构建 ${value.buildId.take(8)}）"
                        value.build > 0 -> "${value.version}（build ${value.build}）"
                        else -> "${value.version}（同版本新构建）"
                    }
                } else {
                    value.version
                }
                if (available) {
                    runtime.value = common.copy(
                        updateVersion = displayVersion,
                        updateStatus = "available",
                        updateNotes = notes,
                    )
                    diagnostics.log(
                        "检查更新：发现${if (sameBuild) "同版本新构建" else "新版本"} ${value.version}" +
                            " build=${value.build} currentBuild=$currentBuild" +
                            " buildId=${value.buildId.ifBlank { "-" }} currentBuildId=${BuildConfig.UPDATE_BUILD_ID}" +
                            " updatedAt=${value.updatedAt.ifBlank { "-" }} installedAt=$installedAt" +
                            "（${decision?.reason ?: "版本号更高"}，来源 ${value.manifestSource.ifBlank { "未知" }}）"
                    )
                } else {
                    runtime.value = common.copy(
                        updateVersion = value.version,
                        updateStatus = "latest",
                        updateNotes = emptyList(),
                    )
                    diagnostics.log(
                        "检查更新：当前已是最新 $currentVersion（${decision?.reason ?: "版本号未变化"}" +
                            " buildId=${value.buildId.ifBlank { "-" }} currentBuildId=${BuildConfig.UPDATE_BUILD_ID}" +
                            " updatedAt=${value.updatedAt.ifBlank { "-" }} installedAt=$installedAt" +
                            "，来源 ${value.manifestSource.ifBlank { "未知" }}）"
                    )
                }
            }
            publish(repository.current())
            showToast(runtime.value.updateStatus.let { status ->
                when (status) {
                    "available" -> "发现新版本 ${runtime.value.updateVersion}"
                    "latest" -> "当前已是最新版本"
                    else -> "检查更新失败：${runtime.value.updateError}"
                }
            })
        }
    }

    private fun downloadUpdate() {
        val snapshot = runtime.value
        if (snapshot.updateDownloading) {
            showToast("正在下载安装包，请稍候")
            return
        }
        if (snapshot.updateStatus == "checking") {
            showToast("正在检查更新，请稍候")
            return
        }
        if (!UpdateManifestParser.isValidSha256(snapshot.updateApkSha256)) {
            showToast("更新清单缺少有效的 SHA-256 校验值，已停止下载")
            diagnostics.log("更新下载中止：清单缺少有效 SHA-256")
            return
        }
        if (snapshot.updateApkUrl.isBlank() && snapshot.updateApkMirrors.isEmpty()) {
            showToast("更新清单未提供安装包地址")
            diagnostics.log("更新下载中止：清单未提供 apk_url / apk_mirrors")
            return
        }
        updateJob?.cancel()
        val generation = ++updateDownloadGeneration
        updateBackgroundRequested = false
        updateJob = viewModelScope.launch {
            runtime.update {
                it.copy(
                    updateDownloading = true,
                    updateReady = false,
                    updateProgress = 0,
                    updateDownloadError = "",
                    updateDownloadedPath = "",
                )
            }
            publish(repository.currentSyncFallback())
            diagnostics.log(
                "开始下载更新：version=${snapshot.updateVersion} mirrors=${1 + snapshot.updateApkMirrors.size} " +
                    "size=${snapshot.updateApkSize}"
            )
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    fileStore.downloadUpdate(
                        apkUrl = snapshot.updateApkUrl,
                        apkMirrors = snapshot.updateApkMirrors,
                        expectedSha256 = snapshot.updateApkSha256,
                        expectedSizeBytes = snapshot.updateApkSize,
                        currentVersion = snapshot.versionName,
                        onProgress = { _, _, percent ->
                            viewModelScope.launch {
                                if (generation != updateDownloadGeneration) return@launch
                                runtime.update { current ->
                                    if (current.updateDownloading) current.copy(updateProgress = percent) else current
                                }
                                publish(repository.currentSyncFallback())
                            }
                        },
                    )
                }
            }
            if (generation != updateDownloadGeneration) return@launch
            result.fold(
                onSuccess = { update ->
                    val background = updateBackgroundRequested
                    updateBackgroundRequested = false
                    runtime.update {
                        it.copy(
                            updateDownloading = false,
                            updateReady = true,
                            updateProgress = 100,
                            updateDownloadedPath = update.file.absolutePath,
                            updateDownloadError = "",
                        )
                    }
                    diagnostics.log(
                        "更新包下载完成并通过校验：${update.file.name} bytes=${update.sizeBytes} " +
                            "mirror=${update.mirrorUrl.substringBefore("://").take(20)}" +
                            if (background) "（后台下载）" else ""
                    )
                    publish(repository.currentSyncFallback())
                    if (background) {
                        showToast("安装包已在后台下载完成，点按设置中的「检查更新」即可安装")
                    } else {
                        showToast("安装包下载完成，正在调起系统安装…")
                        _installRequests.tryEmit(update.file)
                    }
                },
                onFailure = { error ->
                    val message = error.message ?: "下载失败"
                    updateBackgroundRequested = false
                    runtime.update {
                        it.copy(
                            updateDownloading = false,
                            updateReady = false,
                            updateProgress = 0,
                            updateDownloadError = message,
                        )
                    }
                    diagnostics.log("更新包下载失败：$message")
                    publish(repository.currentSyncFallback())
                    showToast("更新包下载失败：$message")
                },
            )
        }
    }

    /** 第六十四轮：检查更新弹窗「取消」——下载中则中止并清理临时文件，其他状态仅由 native 关闭弹窗。 */
    private fun cancelUpdateDownload() {
        if (!runtime.value.updateDownloading) return
        updateDownloadGeneration += 1
        updateBackgroundRequested = false
        updateJob?.cancel()
        updateJob = null
        // 取消后清理 UpdateClient 可能遗留的分片临时文件（UiUiShell-update.apk.part），避免占空间。
        runCatching {
            java.io.File(fileStore.updateDirectory(), fileStore.updateApkFile().name + ".part").delete()
        }
        runtime.update {
            it.copy(
                updateDownloading = false,
                updateReady = false,
                updateProgress = 0,
                updateDownloadError = "",
                updateDownloadedPath = "",
            )
        }
        publish(repository.currentSyncFallback())
        showToast("已取消下载更新")
        diagnostics.log("用户取消下载更新")
    }

    private fun installDownloadedUpdate() {
        val snapshot = runtime.value
        if (snapshot.updateDownloading) {
            showToast("正在下载安装包，请稍候")
            return
        }
        val path = snapshot.updateDownloadedPath
        viewModelScope.launch {
            val file = path.takeIf { it.isNotBlank() }?.let(::File)
            if (file == null || !file.isFile || file.length() <= 0L) {
                runtime.update {
                    it.copy(updateReady = false, updateDownloadedPath = "", updateDownloadError = "安装包不存在，请重新下载")
                }
                publish(repository.currentSyncFallback())
                showToast("安装包不存在，请重新下载")
                return@launch
            }
            val verified = withContext(Dispatchers.IO) {
                fileStore.verifyUpdateFile(file, snapshot.updateApkSha256)
            }
            if (!verified) {
                runtime.update {
                    it.copy(updateReady = false, updateDownloadedPath = "", updateDownloadError = "安装包校验失败，请重新下载")
                }
                publish(repository.currentSyncFallback())
                diagnostics.log("更新包安装前校验失败：${file.name}")
                showToast("安装包校验失败，请重新下载")
                return@launch
            }
            diagnostics.log("调起系统安装器：${file.name} ${file.length()}B")
            _installRequests.tryEmit(file)
        }
    }

    private suspend fun computeRuntime(persisted: SettingsPersisted, previous: RuntimeSnapshot): RuntimeSnapshot {
        val library = fileStore.scanVideos(persisted.localScanDirectory, persisted.localMediaEnabled)
        val scanNames = library.videoFiles.take(80).map { relativeToken(it) }
        val downloads = fileStore.downloads().take(30).map { relativeToken(it) }
        val cache = fileStore.cacheSnapshot()
        val backup = fileStore.backupSnapshot()
        val rows = SettingsFormat.trafficRowsDecoded(persisted.trafficRows)
        val (logs, crashes) = diagnosticsSnapshot()
        val latestExport = latestDiagnosticsExport()
        val memory = readMemory(persisted)
        val gateHosts = runCatching { gateHostStore.hostStatuses() }.getOrDefault(previous.gateHosts)
        val gateScrapes = runCatching { gateHostStore.scrapeStatuses() }.getOrDefault(previous.gateScrapes)
        val (versionName, versionCode) = appVersion()
        return previous.copy(
            scanFileNames = scanNames,
            libraryBytes = library.bytes,
            downloadFileNames = downloads,
            cache = cache,
            backup = backup,
            trafficRows = rows,
            credentialExportAt = persisted.lastCredentialExportAt,
            logsCount = logs,
            crashesCount = crashes,
            diagnosticsDir = diagnostics.momRoot.absolutePath,
            diagnosticsExportPath = latestExport?.absolutePath.orEmpty(),
            diagnosticsExportTime = latestExport?.let { fileStore.formatTime(it.lastModified()) }.orEmpty(),
            memoryAvailableMB = memory.availableMB,
            memoryTotalMB = memory.totalMB,
            memoryProcessMB = memory.processMB,
            memoryConcurrency = memory.scrapeConcurrency,
            memoryUploadConcurrency = memory.uploadConcurrency,
            memoryStillMaxEdge = memory.stillMaxEdge,
            memoryReason = memory.reason,
            versionName = versionName,
            versionCode = versionCode,
            gateHosts = gateHosts,
            gateScrapes = gateScrapes,
        )
    }

    /** 过门能力页的打开验证/清除操作后由 MainActivity 调用，刷新 12h 账本与 cf_clearance 状态。 */
    private fun refreshGateRuntime() {
        viewModelScope.launch {
            val hosts = withContext(Dispatchers.IO) { runCatching { gateHostStore.hostStatuses() }.getOrDefault(emptyList()) }
            val scrapes = withContext(Dispatchers.IO) { runCatching { gateHostStore.scrapeStatuses() }.getOrDefault(emptyList()) }
            runtime.update { it.copy(gateHosts = hosts, gateScrapes = scrapes) }
            publish(lastPersisted ?: repository.current())
        }
    }

    private fun publish(persisted: SettingsPersisted) {
        val r = runtime.value
        _uiState.value = SettingsUiState(
            persisted = persisted,
            taskStatus = r.taskStatus,
            taskBusy = r.taskBusy,
            scanFileNames = r.scanFileNames,
            libraryBytes = r.libraryBytes,
            downloadFileNames = r.downloadFileNames,
            cache = r.cache,
            backup = r.backup,
            trafficRows = r.trafficRows,
            credentialExportAt = r.credentialExportAt,
            logsCount = r.logsCount,
            crashesCount = r.crashesCount,
            diagnosticsDir = r.diagnosticsDir,
            diagnosticsExportPath = r.diagnosticsExportPath,
            diagnosticsExportTime = r.diagnosticsExportTime,
            updateStatus = r.updateStatus,
            updateVersion = r.updateVersion,
            updateNotes = r.updateNotes,
            updateError = r.updateError,
            updateApkUrl = r.updateApkUrl,
            updateApkMirrors = r.updateApkMirrors,
            updateApkSha256 = r.updateApkSha256,
            updateApkSize = r.updateApkSize,
            updateManifestSource = r.updateManifestSource,
            updateDownloading = r.updateDownloading,
            updateReady = r.updateReady,
            updateProgress = r.updateProgress,
            updateDownloadError = r.updateDownloadError,
            updateDownloadedPath = r.updateDownloadedPath,
            memoryAvailableMB = r.memoryAvailableMB,
            memoryTotalMB = r.memoryTotalMB,
            memoryProcessMB = r.memoryProcessMB,
            memoryConcurrency = r.memoryConcurrency,
            memoryUploadConcurrency = r.memoryUploadConcurrency,
            memoryStillMaxEdge = r.memoryStillMaxEdge,
            memoryReason = r.memoryReason,
            watchdogTimeouts = r.watchdogTimeouts,
            gateHosts = r.gateHosts,
            gateScrapes = r.gateScrapes,
            versionName = r.versionName,
            versionCode = r.versionCode,
            toast = toastText.value,
            toastId = toastId.value,
        )
    }

    /** 系统安装器链路（未知来源授权 / 文件缺失 / 无安装器）提示统一走设置页 UiUi 玻璃 Toast。 */
    fun notifyUpdateInstaller(message: String) {
        showToast(message)
    }

    private fun showToast(message: String) {
        if (message.isBlank()) return
        toastText.value = message
        val next = toastId.value + 1
        toastId.value = next
        publish(lastPersisted ?: repository.currentSyncFallback())
        viewModelScope.launch {
            delay(2400)
            if (toastId.value == next) {
                toastText.value = ""
                publish(lastPersisted ?: repository.currentSyncFallback())
            }
        }
    }

    private fun SettingsRepository.currentSyncFallback(): SettingsPersisted =
        lastPersisted ?: _uiState.value.persisted

    private fun relativeToken(file: File): String =
        runCatching { file.relativeTo(fileStore.momRoot).path }.getOrDefault(file.name)

    private fun diagnosticsSnapshot(): Pair<Int, Int> {
        val (logs, crashes) = diagnostics.counts()
        return logs to crashes
    }

    private fun latestDiagnosticsExport(): File? =
        diagnostics.exportsDir.listFiles()?.filter { it.isFile && it.extension == "zip" }?.maxByOrNull { it.lastModified() }

    private data class MemorySnapshot(
        val availableMB: Int,
        val totalMB: Int,
        val processMB: Int,
        val scrapeConcurrency: Int,
        val uploadConcurrency: Int,
        val stillMaxEdge: Int,
        val reason: String,
    )

    private fun readMemory(persisted: SettingsPersisted): MemorySnapshot {
        val am = context.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
        val info = ActivityManager.MemoryInfo()
        am?.getMemoryInfo(info)
        val availableMB = (info.availMem / 1048576L).toInt()
        val totalMB = (info.totalMem / 1048576L).toInt()
        val rt = Runtime.getRuntime()
        val processMB = ((rt.totalMemory() - rt.freeMemory()) / 1048576L).toInt()
        val processPct = if (totalMB > 0) processMB * 100 / totalMB else 0
        val degraded = availableMB in 1..63 || processPct > 65
        val warning = availableMB in 1..255
        val scrape = if (degraded) 1 else persisted.scrape.maxConcurrent.coerceIn(1, 2)
        val upload = if (degraded) 1 else persisted.scrape.maxUploadConcurrent.coerceIn(1, 6)
        val edge = if (degraded) 960 else 1280
        val reason = when {
            degraded -> "降级：可用 <64MB 或进程 >65%"
            warning -> "警戒：可用内存低于 256MB"
            else -> "内存充足"
        }
        return MemorySnapshot(availableMB, totalMB, processMB, scrape, upload, edge, reason)
    }

    private fun appVersion(): Pair<String, Int> {
        return runCatching {
            val info = context.packageManager.getPackageInfo(context.packageName, 0)
            val name = info.versionName ?: "0.4.4"
            val code = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                info.longVersionCode.toInt()
            } else {
                @Suppress("DEPRECATION")
                info.versionCode
            }
            name to code
        }.getOrDefault("0.4.4" to 8)
    }

    private fun timeNow(): String =
        java.time.LocalDateTime.now().format(java.time.format.DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm", java.util.Locale.CHINA))
}