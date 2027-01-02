package com.hzs.mo.domain.model

/**
 * 设置页持久化模型（MOM 0.12.0 SettingsSection 的空壳等价实现）。
 *
 * 只包含可在本机独立工作的配置与本地统计；115 / PikPak 云端账号链路不在空壳工程范围内，
 * 对应页面明确显示未登录态，不伪造云端能力。
 */
data class PlaybackSettings(
    val seekSeconds: Int = 90,
    val pipMode: Int = 0,
    val afterMode: Int = 0,
    val holdSpeed: Double = 2.0,
    val idleHideSeconds: Int = 3,
    val qualityCap: Int = 0,
    val qualityGoal: Int = 1080,
    val theaterMode: Boolean = false,
    /** 播放内核：system=系统 MediaPlayer（默认）/ exo=ExoPlayer Media3 1.11.1 / mpv=WeBox libmpv。 */
    val kernel: PlaybackKernel = PlaybackKernel.System,
    /** MPV 硬件解码模式（仅 kernel=mpv 时生效）。 */
    val mpvHwdec: MpvHwdec = MpvHwdec.Copy,
) {
    val seekLabel: String
        get() = "$seekSeconds 秒"

    val pipLabel: String
        get() = listOf("关", "开 · 顶栏按钮", "自动 · 退后台缩小").getOrElse(pipMode.coerceIn(0, 2)) { "关" }

    val afterLabel: String
        get() = listOf("停下", "循环播放", "播下一集", "播列表下一条", "自动返回")
            .getOrElse(afterMode.coerceIn(0, 4)) { "停下" }

    val holdSpeedLabel: String
        get() = if (holdSpeed <= 0.0) "关" else (if (holdSpeed == holdSpeed.toInt().toDouble()) "${holdSpeed.toInt()}×" else "${holdSpeed}×")

    val idleHideLabel: String
        get() = "$idleHideSeconds 秒"

    val qualityCapLabel: String
        get() = when (qualityCap) {
            1 -> "最高 1080p"
            2 -> "最高 720p"
            3 -> "最高 480p"
            4 -> "省流 360p"
            else -> "自动（不限制）"
        }

    val qualityGoalLabel: String
        get() = when (qualityGoal) {
            480 -> "标清 480p"
            720 -> "高清 720p"
            2160 -> "4K 2160p"
            else -> "全高清 1080p"
        }

    val summary: String
        get() = "横滑 $seekSeconds 秒 · 画中画 ${if (pipMode == 1) "开" else if (pipMode == 2) "自动" else "关"} · 播完 $afterLabel"

    val kernelLabel: String
        get() = kernel.title

    val mpvHwdecLabel: String
        get() = mpvHwdec.label

    val kernelSummary: String
        get() = "${kernel.title} · $summary"

    val kernelDetail: String
        get() = if (kernel == PlaybackKernel.Mpv) "${kernel.detail} · ${mpvHwdec.label}" else kernel.detail
}

data class ScrapeSettings(
    val source: String = "all",
    val customProviderBaseURL: String = "",
    val personAvatarURLTemplate: String = "",
    val adultModeEnabled: Boolean = false,
    val maxConcurrent: Int = 1,
    val pageSize: Int = 200,
    val qpsTenths: Int = 20,
    val qpm: Int = 120,
    val maxScanDepth: Int = 8,
    val requestTimeoutSeconds: Int = 20,
    val extractNFO: Boolean = true,
    val keepExistingArtifacts: Boolean = true,
    val organizeIntoCodeFolder: Boolean = true,
    val scrapeNfo: Boolean = true,
    val uploadNfo: Boolean = false,
    val scrapePoster: Boolean = true,
    val uploadPoster: Boolean = false,
    val scrapeStill: Boolean = true,
    val uploadStill: Boolean = false,
    val scrapeSubtitle: Boolean = true,
    val uploadSubtitle: Boolean = false,
    val autoUploadArtifacts: Boolean = false,
    val maxUploadConcurrent: Int = 2,
    val autoResumePendingUploads: Boolean = true,
) {
    val sourceLabel: String
        get() = when (source) {
            "local" -> "仅本地"
            "cloud115" -> "仅 115"
            else -> "全部"
        }

    val qpsLabel: String
        get() = String.format(java.util.Locale.US, "%.1f", qpsTenths / 10.0)

    val customProviderLabel: String
        get() = customProviderBaseURL.ifBlank { "默认路线" }

    val avatarTemplateLabel: String
        get() = personAvatarURLTemplate.ifBlank { "未设置" }
}

data class SettingsPersisted(
    val theme: ShellAppearance = ShellAppearance.System,
    val privacyMode: Boolean = false,
    val onlineSubtitles: Boolean = true,
    /** MOM-Cloud 云端聚合（JAV / LTX 目录、详情与播放解析），默认开启。 */
    val cloudEnabled: Boolean = true,
    val flipSource: String = "library",
    val localMediaEnabled: Boolean = true,
    val localScanDirectory: String = "default",
    val offlineDirectory: String = "cloudDownloads",
    val appIcon: String = "dark",
    /** iOS DynamicBackground 同款：默认开启流动渐变，可选 iridescence / northernLights。 */
    val dynamicBackground: Boolean = true,
    val dynamicBackgroundStyle: String = "flowingGradient",
    val playback: PlaybackSettings = PlaybackSettings(),
    val scrape: ScrapeSettings = ScrapeSettings(),
    val scanCount: Int = 0,
    val libraryCount: Int = 0,
    val unscrapedCount: Int = 0,
    val importedCount: Int = 0,
    val inboxCount: Int = 0,
    val scrapeCount: Int = 0,
    val syncCount: Int = 0,
    val strmCount: Int = 0,
    val recognitionCount: Int = 0,
    val duplicateGroups: Int = 0,
    val downloadTaskCount: Int = 0,
    val trafficMonth: String = "",
    val trafficBytes: Long = 0L,
    val trafficRows: String = "",
    val credentialsCount: Int = 0,
    val lastBackupAt: String = "",
    val lastCredentialExportAt: String = "",
) {
    val localScanDirectoryLabel: String
        get() = LocalScanDirectoryOption.fromWire(localScanDirectory).title

    val offlineDirectoryLabel: String
        get() = OfflineDirectoryOption.fromWire(offlineDirectory).title

    val appIconLabel: String
        get() = if (appIcon == "light") "浅色模式" else "深色模式"

    val flipSourceIsJav: Boolean
        get() = flipSource == "jav"

    val flipSourceLabel: String
        get() = if (flipSourceIsJav) "JAV" else "媒体库"

    /**
     * 线协议编码：key=value 行，供 DataStore 与设置备份共用。
     * 值均为内部枚举/数字/时间戳，不含换行；自定义 URL 模板若出现换行会被替换成空格。
     */
    fun encode(): String = buildList {
        add("v=1")
        add("theme=${theme.name}")
        add("privacyMode=${privacyMode.asFlag()}")
        add("onlineSubtitles=${onlineSubtitles.asFlag()}")
        add("cloudEnabled=${cloudEnabled.asFlag()}")
        add("flipSource=$flipSource")
        add("localMediaEnabled=${localMediaEnabled.asFlag()}")
        add("localScanDirectory=$localScanDirectory")
        add("offlineDirectory=$offlineDirectory")
        add("appIcon=$appIcon")
        add("dynamicBackground=${dynamicBackground.asFlag()}")
        add("dynamicBackgroundStyle=$dynamicBackgroundStyle")
        add("playbackSeek=${playback.seekSeconds}")
        add("playbackPip=${playback.pipMode}")
        add("playbackAfter=${playback.afterMode}")
        add("playbackHoldSpeed=${playback.holdSpeed}")
        add("playbackIdleHide=${playback.idleHideSeconds}")
        add("playbackQualityCap=${playback.qualityCap}")
        add("playbackQualityGoal=${playback.qualityGoal}")
        add("playbackTheater=${playback.theaterMode.asFlag()}")
        add("playbackKernel=${playback.kernel.wire}")
        add("playbackMpvHwdec=${playback.mpvHwdec.wire}")
        add("scrapeSource=${scrape.source}")
        add("scrapeCustomProvider=${scrape.customProviderBaseURL.oneLine()}")
        add("scrapeAvatarTemplate=${scrape.personAvatarURLTemplate.oneLine()}")
        add("scrapeAdultEnabled=${scrape.adultModeEnabled.asFlag()}")
        add("scrapeMaxConcurrent=${scrape.maxConcurrent}")
        add("scrapePageSize=${scrape.pageSize}")
        add("scrapeQpsTenths=${scrape.qpsTenths}")
        add("scrapeQpm=${scrape.qpm}")
        add("scrapeMaxScanDepth=${scrape.maxScanDepth}")
        add("scrapeRequestTimeout=${scrape.requestTimeoutSeconds}")
        add("scrapeExtractNfo=${scrape.extractNFO.asFlag()}")
        add("scrapeKeepExisting=${scrape.keepExistingArtifacts.asFlag()}")
        add("scrapeOrganizeFolder=${scrape.organizeIntoCodeFolder.asFlag()}")
        add("scrapeNfo=${scrape.scrapeNfo.asFlag()}")
        add("uploadNfo=${scrape.uploadNfo.asFlag()}")
        add("scrapePoster=${scrape.scrapePoster.asFlag()}")
        add("uploadPoster=${scrape.uploadPoster.asFlag()}")
        add("scrapeStill=${scrape.scrapeStill.asFlag()}")
        add("uploadStill=${scrape.uploadStill.asFlag()}")
        add("scrapeSubtitle=${scrape.scrapeSubtitle.asFlag()}")
        add("uploadSubtitle=${scrape.uploadSubtitle.asFlag()}")
        add("autoUploadArtifacts=${scrape.autoUploadArtifacts.asFlag()}")
        add("maxUploadConcurrent=${scrape.maxUploadConcurrent}")
        add("autoResumeUploads=${scrape.autoResumePendingUploads.asFlag()}")
        add("scanCount=$scanCount")
        add("libraryCount=$libraryCount")
        add("unscrapedCount=$unscrapedCount")
        add("importedCount=$importedCount")
        add("inboxCount=$inboxCount")
        add("scrapeCount=$scrapeCount")
        add("syncCount=$syncCount")
        add("strmCount=$strmCount")
        add("recognitionCount=$recognitionCount")
        add("duplicateGroups=$duplicateGroups")
        add("downloadTaskCount=$downloadTaskCount")
        add("trafficMonth=${trafficMonth.oneLine()}")
        add("trafficBytes=$trafficBytes")
        add("trafficRows=${trafficRows.oneLine()}")
        add("credentialsCount=$credentialsCount")
        add("lastBackupAt=${lastBackupAt.oneLine()}")
        add("lastCredentialExportAt=${lastCredentialExportAt.oneLine()}")
    }.joinToString("\n")

    companion object {
        fun decode(raw: String?): SettingsPersisted {
            if (raw.isNullOrBlank()) return SettingsPersisted()
            val map = HashMap<String, String>()
            raw.lineSequence().forEach { line ->
                val eq = line.indexOf('=')
                if (eq > 0) map[line.substring(0, eq)] = line.substring(eq + 1)
            }
            val d = SettingsPersisted()
            fun str(key: String, fallback: String) = map[key]?.takeIf { it.isNotBlank() } ?: fallback
            fun flag(key: String, fallback: Boolean) = map[key]?.let { it == "1" || it == "true" } ?: fallback
            fun int(key: String, fallback: Int) = map[key]?.toIntOrNull() ?: fallback
            fun long(key: String, fallback: Long) = map[key]?.toLongOrNull() ?: fallback
            fun dbl(key: String, fallback: Double) = map[key]?.toDoubleOrNull() ?: fallback
            val playback = PlaybackSettings(
                seekSeconds = listOf(60, 90, 120).let { v -> int("playbackSeek", d.playback.seekSeconds).takeIf { it in v } ?: 90 },
                pipMode = int("playbackPip", d.playback.pipMode).coerceIn(0, 2),
                afterMode = int("playbackAfter", d.playback.afterMode).coerceIn(0, 4),
                holdSpeed = listOf(0.0, 1.5, 2.0, 3.0).let { v ->
                    dbl("playbackHoldSpeed", d.playback.holdSpeed).takeIf { n -> v.any { kotlin.math.abs(it - n) < 0.01 } } ?: 2.0
                },
                idleHideSeconds = listOf(3, 5, 10).let { v -> int("playbackIdleHide", 3).takeIf { it in v } ?: 3 },
                qualityCap = int("playbackQualityCap", 0).coerceIn(0, 4),
                qualityGoal = listOf(480, 720, 1080, 2160).let { v -> int("playbackQualityGoal", 1080).takeIf { it in v } ?: 1080 },
                theaterMode = flag("playbackTheater", false),
                kernel = PlaybackKernel.fromWire(str("playbackKernel", PlaybackKernel.System.wire)),
                mpvHwdec = MpvHwdec.fromWire(str("playbackMpvHwdec", MpvHwdec.Copy.wire)),
            )
            val scrape = ScrapeSettings(
                source = str("scrapeSource", "all").let { if (it in listOf("all", "local", "cloud115")) it else "all" },
                customProviderBaseURL = str("scrapeCustomProvider", "").takeUnless { it == "默认路线" } ?: "",
                personAvatarURLTemplate = str("scrapeAvatarTemplate", "").takeUnless { it == "未设置" } ?: "",
                adultModeEnabled = flag("scrapeAdultEnabled", false),
                maxConcurrent = int("scrapeMaxConcurrent", 1).coerceIn(1, 2),
                pageSize = listOf(20, 50, 100, 200, 500, 1000).let { v -> int("scrapePageSize", 200).takeIf { it in v } ?: 200 },
                qpsTenths = int("scrapeQpsTenths", 20).coerceIn(1, 100),
                qpm = listOf(60, 120, 300, 600).let { v -> int("scrapeQpm", 120).takeIf { it in v } ?: 120 },
                maxScanDepth = int("scrapeMaxScanDepth", 8).coerceIn(1, 16),
                requestTimeoutSeconds = listOf(5, 10, 15, 20, 30, 60, 120).let { v -> int("scrapeRequestTimeout", 20).takeIf { it in v } ?: 20 },
                extractNFO = flag("scrapeExtractNfo", true),
                keepExistingArtifacts = flag("scrapeKeepExisting", true),
                organizeIntoCodeFolder = flag("scrapeOrganizeFolder", true),
                scrapeNfo = flag("scrapeNfo", true),
                uploadNfo = flag("uploadNfo", false),
                scrapePoster = flag("scrapePoster", true),
                uploadPoster = flag("uploadPoster", false),
                scrapeStill = flag("scrapeStill", true),
                uploadStill = flag("uploadStill", false),
                scrapeSubtitle = flag("scrapeSubtitle", true),
                uploadSubtitle = flag("uploadSubtitle", false),
                autoUploadArtifacts = flag("autoUploadArtifacts", false),
                maxUploadConcurrent = int("maxUploadConcurrent", 2).coerceIn(1, 6),
                autoResumePendingUploads = flag("autoResumeUploads", true),
            )
            return SettingsPersisted(
                theme = ShellAppearance.fromName(str("theme", ShellAppearance.System.name)),
                privacyMode = flag("privacyMode", false),
                onlineSubtitles = flag("onlineSubtitles", true),
                cloudEnabled = flag("cloudEnabled", true),
                flipSource = if (str("flipSource", "library") == "jav") "jav" else "library",
                // 旧版 follow/client/server 在 decode 时落到 library（媒体库），保持向后兼容。
                localMediaEnabled = flag("localMediaEnabled", true),
                localScanDirectory = LocalScanDirectoryOption.fromWire(str("localScanDirectory", "default")).wire,
                offlineDirectory = OfflineDirectoryOption.fromWire(str("offlineDirectory", "cloudDownloads")).wire,
                appIcon = if (str("appIcon", "dark") == "light") "light" else "dark",
                dynamicBackground = flag("dynamicBackground", true),
                dynamicBackgroundStyle = str("dynamicBackgroundStyle", "flowingGradient").let {
                    if (it in listOf("flowingGradient", "iridescence", "northernLights")) it else "flowingGradient"
                },
                playback = playback,
                scrape = scrape,
                scanCount = int("scanCount", 0).coerceAtLeast(0),
                libraryCount = int("libraryCount", 0).coerceAtLeast(0),
                unscrapedCount = int("unscrapedCount", 0).coerceAtLeast(0),
                importedCount = int("importedCount", 0).coerceAtLeast(0),
                inboxCount = int("inboxCount", 0).coerceAtLeast(0),
                scrapeCount = int("scrapeCount", 0).coerceAtLeast(0),
                syncCount = int("syncCount", 0).coerceAtLeast(0),
                strmCount = int("strmCount", 0).coerceAtLeast(0),
                recognitionCount = int("recognitionCount", 0).coerceAtLeast(0),
                duplicateGroups = int("duplicateGroups", 0).coerceAtLeast(0),
                downloadTaskCount = int("downloadTaskCount", 0).coerceAtLeast(0),
                trafficMonth = str("trafficMonth", ""),
                trafficBytes = long("trafficBytes", 0L).coerceAtLeast(0L),
                trafficRows = str("trafficRows", ""),
                credentialsCount = int("credentialsCount", 0).coerceAtLeast(0),
                lastBackupAt = str("lastBackupAt", ""),
                lastCredentialExportAt = str("lastCredentialExportAt", ""),
            )
        }
    }
}

enum class LocalScanDirectoryOption(val wire: String, val title: String, val relativePath: String) {
    Default("default", "默认目录（mom/Downloads）", "Downloads"),
    Media("media", "媒体目录（mom/Media）", "Media"),
    Cloud("cloud", "云下载目录（mom/Downloads/云下载）", "Downloads/云下载"),
    ;

    companion object {
        fun fromWire(wire: String): LocalScanDirectoryOption = entries.firstOrNull { it.wire == wire } ?: Default
    }
}

enum class OfflineDirectoryOption(val wire: String, val title: String, val relativePath: String) {
    CloudDownloads("cloudDownloads", "mom/Downloads/云下载", "Downloads/云下载"),
    OfflineCache("offlineCache", "mom/Downloads/离线缓存", "Downloads/离线缓存"),
    Movies("movies", "mom/Movies", "Movies"),
    ;

    companion object {
        fun fromWire(wire: String): OfflineDirectoryOption = entries.firstOrNull { it.wire == wire } ?: CloudDownloads
    }
}

private fun Boolean.asFlag(): String = if (this) "1" else "0"

private fun String.oneLine(): String = replace('\n', ' ').replace('\r', ' ')