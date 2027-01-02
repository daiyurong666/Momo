package com.hzs.mo.ui.settings

import com.hzs.mo.data.BackupSnapshot
import com.hzs.mo.data.CacheSnapshot
import com.hzs.mo.domain.gate.GateHostStatus
import com.hzs.mo.domain.gate.GateScrapeStatus
import com.hzs.mo.domain.model.OfflineDirectoryOption
import com.hzs.mo.domain.model.SettingsFormat
import com.hzs.mo.domain.model.SettingsPersisted
import com.hzs.mo.domain.model.ShellAppearance

/** 设置页展示态：持久化配置 + 运行期统计（扫描结果、缓存、备份、诊断、内存、更新等）。 */
data class SettingsUiState(
    val persisted: SettingsPersisted = SettingsPersisted(),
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
    val toast: String = "",
    val toastId: Long = 0L,
) {
    val themeWire: String
        get() = when (persisted.theme) {
            ShellAppearance.Dark -> "dark"
            ShellAppearance.Light -> "light"
            ShellAppearance.System -> "system"
        }

    /** 发现 / 订阅页共用的外观字段：仅深浅主题。 */
    fun appearancePayload(): String = buildList {
        add("theme=$themeWire")
    }.joinToString("\n")

    val updateStatusText: String
        get() = when {
            updateDownloading -> "正在下载安装包 ${updateProgress.coerceIn(0, 100)}%"
            updateReady -> "安装包已下载并通过 SHA-256 校验"
            updateStatus == "checking" -> "正在检查更新…"
            updateStatus == "latest" -> "当前已是最新版本"
            updateStatus == "available" -> "发现新版本 $updateVersion"
            updateStatus == "error" -> "检查更新失败：${updateError.ifBlank { "网络不可达" }}"
            else -> "当前版本 $versionName（$versionCode）"
        }

    val updateProgressText: String
        get() = when {
            updateDownloading -> "下载进度：${updateProgress.coerceIn(0, 100)}%"
            updateReady -> "下载完成，校验通过，可立即安装"
            else -> ""
        }

    val updateSizeText: String
        get() = if (updateApkSize > 0L) SettingsFormat.bytes(updateApkSize) else "—"

    val updateSourceText: String
        get() = updateManifestSource.ifBlank { "未检查" }

    val updateCanDownload: Boolean
        get() = updateApkUrl.isNotBlank() && updateApkSha256.isNotBlank()

    val cacheTotalText: String get() = SettingsFormat.bytes(cache.totalBytes)
    val cacheImageText: String get() = SettingsFormat.bytes(cache.imageBytes)
    val cacheVideoText: String get() = SettingsFormat.bytes(cache.videoBytes)
    val cacheOtherText: String get() = SettingsFormat.bytes(cache.otherBytes)
    val backupTimeText: String get() = if (backup.exists) backup.modifiedAt.ifBlank { persisted.lastBackupAt } else "未备份"
    val backupSizeText: String get() = if (backup.exists) SettingsFormat.bytes(backup.sizeBytes) else "—"
    val trafficText: String get() = SettingsFormat.bytes(persisted.trafficBytes)
    val trafficMonthText: String get() = persisted.trafficMonth.ifBlank { "本月" }
    val libraryText: String get() = "${persisted.libraryCount} 部作品 · ${persisted.scanCount} 个视频源"
    val credentialExportText: String
        get() = persisted.lastCredentialExportAt.ifBlank { credentialExportAt }.ifBlank { "未导出" }

    /**
     * 线协议：key=value 行（与 FlashUiState 相同的扁平协议），native 侧逐行解析。
     * 列表值用 `;` 连接，值内换行/分号会先被替换，避免破坏协议。
     */
    fun toNativePayload(): String = buildList {
        add("theme=$themeWire")
        add("privacyMode=${persisted.privacyMode.asFlag()}")
        add("onlineSubtitles=${persisted.onlineSubtitles.asFlag()}")
        add("cloudEnabled=${persisted.cloudEnabled.asFlag()}")
        add("flipSource=${persisted.flipSource}")
        add("localMediaEnabled=${persisted.localMediaEnabled.asFlag()}")
        add("localScanDirectoryText=${persisted.localScanDirectoryLabel.oneLine()}")
        add("offlineDirectoryText=${persisted.offlineDirectoryLabel.oneLine()}")
        add("appIcon=${persisted.appIcon}")
        add("appIconLabel=${persisted.appIconLabel.oneLine()}")
        add("dynamicBackground=${persisted.dynamicBackground.asFlag()}")
        add("dynamicBackgroundStyle=${persisted.dynamicBackgroundStyle}")

        val p = persisted.playback
        add("playbackSeek=${p.seekSeconds}")
        add("playbackPip=${p.pipMode}")
        add("playbackAfter=${p.afterMode}")
        add("playbackHoldSpeed=${p.holdSpeed}")
        add("playbackIdleHide=${p.idleHideSeconds}")
        add("playbackQualityCap=${p.qualityCap}")
        add("playbackQualityGoal=${p.qualityGoal}")
        add("playbackTheater=${p.theaterMode.asFlag()}")
        add("playbackKernel=${p.kernel.wire}")
        add("playbackMpvHwdec=${p.mpvHwdec.wire}")
        add("playbackKernelLabel=${p.kernelLabel.oneLine()}")
        add("playbackMpvHwdecLabel=${p.mpvHwdecLabel.oneLine()}")
        add("playbackKernelDetail=${p.kernelDetail.oneLine()}")
        add("playbackKernelSummary=${p.kernelSummary.oneLine()}")
        add("playbackSeekLabel=${p.seekLabel.oneLine()}")
        add("playbackPipLabel=${p.pipLabel.oneLine()}")
        add("playbackAfterLabel=${p.afterLabel.oneLine()}")
        add("playbackHoldSpeedLabel=${p.holdSpeedLabel.oneLine()}")
        add("playbackIdleHideLabel=${p.idleHideLabel.oneLine()}")
        add("playbackQualityCapLabel=${p.qualityCapLabel.oneLine()}")
        add("playbackQualityGoalLabel=${p.qualityGoalLabel.oneLine()}")
        add("playbackSummary=${p.summary.oneLine()}")

        val s = persisted.scrape
        add("scrapeSource=${s.source}")
        add("scrapeSourceLabel=${s.sourceLabel.oneLine()}")
        add("scrapeCustomProviderLabel=${s.customProviderLabel.oneLine()}")
        add("scrapeAvatarTemplateLabel=${s.avatarTemplateLabel.oneLine()}")
        add("scrapeAdultEnabled=${s.adultModeEnabled.asFlag()}")
        add("scrapeMaxConcurrent=${s.maxConcurrent}")
        add("scrapePageSize=${s.pageSize}")
        add("scrapeQpsTenths=${s.qpsTenths}")
        add("scrapeQpsLabel=${s.qpsLabel.oneLine()}")
        add("scrapeQpm=${s.qpm}")
        add("scrapeMaxScanDepth=${s.maxScanDepth}")
        add("scrapeRequestTimeout=${s.requestTimeoutSeconds}")
        add("scrapeExtractNfo=${s.extractNFO.asFlag()}")
        add("scrapeKeepExisting=${s.keepExistingArtifacts.asFlag()}")
        add("scrapeOrganizeFolder=${s.organizeIntoCodeFolder.asFlag()}")
        add("scrapeNfo=${s.scrapeNfo.asFlag()}")
        add("uploadNfo=${s.uploadNfo.asFlag()}")
        add("scrapePoster=${s.scrapePoster.asFlag()}")
        add("uploadPoster=${s.uploadPoster.asFlag()}")
        add("scrapeStill=${s.scrapeStill.asFlag()}")
        add("uploadStill=${s.uploadStill.asFlag()}")
        add("scrapeSubtitle=${s.scrapeSubtitle.asFlag()}")
        add("uploadSubtitle=${s.uploadSubtitle.asFlag()}")
        add("autoUploadArtifacts=${s.autoUploadArtifacts.asFlag()}")
        add("maxUploadConcurrent=${s.maxUploadConcurrent}")
        add("autoResumeUploads=${s.autoResumePendingUploads.asFlag()}")

        add("taskStatus=${taskStatus.oneLine()}")
        add("taskBusy=${taskBusy.asFlag()}")
        add("scanCount=${persisted.scanCount}")
        add("libraryCount=${persisted.libraryCount}")
        add("unscrapedCount=${persisted.unscrapedCount}")
        add("importedCount=${persisted.importedCount}")
        add("inboxCount=${persisted.inboxCount}")
        add("scrapeCount=${persisted.scrapeCount}")
        add("syncCount=${persisted.syncCount}")
        add("strmCount=${persisted.strmCount}")
        add("recognitionCount=${persisted.recognitionCount}")
        add("duplicateGroups=${persisted.duplicateGroups}")
        add("downloadTaskCount=${persisted.downloadTaskCount}")
        add("libraryBytesText=${SettingsFormat.bytes(libraryBytes).oneLine()}")
        add("scanFiles=${scanFileNames.joinToString(";") { it.listToken() }}")
        add("localDownloads=${downloadFileNames.joinToString(";") { it.listToken() }}")

        add("cacheTotalText=${cacheTotalText.oneLine()}")
        add("cacheImageText=${cacheImageText.oneLine()}")
        add("cacheVideoText=${cacheVideoText.oneLine()}")
        add("cacheOtherText=${cacheOtherText.oneLine()}")
        add("cacheFileCount=${cache.fileCount}")

        add("backupExists=${backup.exists.asFlag()}")
        add("backupTime=${backupTimeText.oneLine()}")
        add("backupSizeText=${backupSizeText.oneLine()}")

        add("trafficMonth=${trafficMonthText.oneLine()}")
        add("trafficText=${trafficText.oneLine()}")
        add("trafficRows=${SettingsFormat.trafficRowsEncoded(trafficRows).oneLine()}")

        add("credentialCount=${persisted.credentialsCount}")
        add("credentialExportTime=${credentialExportText.oneLine()}")

        add("logsCount=$logsCount")
        add("crashesCount=$crashesCount")
        add("diagnosticsDir=${diagnosticsDir.oneLine()}")
        add("diagnosticsExportPath=${diagnosticsExportPath.oneLine()}")
        add("diagnosticsExportTime=${diagnosticsExportTime.oneLine()}")
        add("updateStatus=${updateStatus.oneLine()}")
        add("updateManifestSource=${updateManifestSource.oneLine()}")
        add("updateStatusText=${updateStatusText.oneLine()}")
        add("updateVersion=${updateVersion.oneLine()}")
        add("updateNotes=${updateNotes.joinToString(";") { it.listToken() }}")
        add("updateError=${updateError.oneLine()}")
        add("updateSourceText=${updateSourceText.oneLine()}")
        add("updateSizeText=${updateSizeText.oneLine()}")
        add("updateCanDownload=${updateCanDownload.asFlag()}")
        add("updateDownloading=${updateDownloading.asFlag()}")
        add("updateReady=${updateReady.asFlag()}")
        add("updateProgress=$updateProgress")
        add("updateProgressText=${updateProgressText.oneLine()}")
        add("updateDownloadError=${updateDownloadError.oneLine()}")

        add("memoryAvailableMB=$memoryAvailableMB")
        add("memoryTotalMB=$memoryTotalMB")
        add("memoryProcessMB=$memoryProcessMB")
        add("memoryConcurrency=$memoryConcurrency")
        add("memoryUploadConcurrency=$memoryUploadConcurrency")
        add("memoryStillMaxEdge=$memoryStillMaxEdge")
        add("memoryReason=${memoryReason.oneLine()}")
        add("watchdogTimeouts=$watchdogTimeouts")

        add("gateHostCount=${gateHosts.size}")
        gateHosts.forEachIndexed { index, host ->
            val p = "gateHost.$index."
            add("${p}host=${host.host.oneLine()}")
            add("${p}title=${host.title.oneLine()}")
            add("${p}detail=${host.detail.oneLine()}")
            add("${p}initialUrl=${host.initialUrl.oneLine()}")
            add("${p}statusLabel=${host.statusLabel.oneLine()}")
            add("${p}statusText=${host.statusText.oneLine()}")
            add("${p}valid=${host.valid.asFlag()}")
            add("${p}hasClearance=${host.hasClearance.asFlag()}")
            add("${p}remainingMinutes=${host.remainingMinutes}")
            add("${p}skipAutomaticPass=${host.skipAutomaticPass.asFlag()}")
            add("${p}needsCredential=${host.needsCredential.asFlag()}")
            add("${p}canOpen=${host.canOpen.asFlag()}")
            add("${p}canClear=${host.canClear.asFlag()}")
        }
        add("gateScrapeCount=${gateScrapes.size}")
        gateScrapes.forEachIndexed { index, source ->
            val p = "gateScrape.$index."
            add("${p}id=${source.id.oneLine()}")
            add("${p}title=${source.title.oneLine()}")
            add("${p}baseUrl=${source.baseUrl.oneLine()}")
            add("${p}host=${source.host.oneLine()}")
            add("${p}category=${source.category.oneLine()}")
            add("${p}categoryTitle=${source.categoryTitle.oneLine()}")
            add("${p}detail=${source.detail.oneLine()}")
            add("${p}needsCredential=${source.needsCredential.asFlag()}")
            add("${p}statusLabel=${source.statusLabel.oneLine()}")
            add("${p}statusText=${source.statusText.oneLine()}")
            add("${p}valid=${source.valid.asFlag()}")
            add("${p}remainingMinutes=${source.remainingMinutes}")
            add("${p}skipAutomaticPass=${source.skipAutomaticPass.asFlag()}")
            add("${p}canOpen=${source.canOpen.asFlag()}")
            add("${p}canClear=${source.canClear.asFlag()}")
        }

        add("versionName=${versionName.oneLine()}")
        add("versionCode=$versionCode")
        add("toast=${toast.oneLine()}")
        add("toastId=$toastId")
    }.joinToString("\n")
}

private fun Boolean.asFlag(): String = if (this) "1" else "0"

private fun String.oneLine(): String = replace('\n', ' ').replace('\r', ' ')

private fun String.listToken(): String = oneLine().replace(';', ',').replace('|', '/')

/** 离线目录枚举标题的便利访问（native 页面使用）。 */
internal fun OfflineDirectoryOption.label(): String = title