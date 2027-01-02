package com.hzs.mo.ui.settings

import com.hzs.mo.domain.model.OfflineDirectoryOption
import com.hzs.mo.domain.model.LocalScanDirectoryOption
import com.hzs.mo.domain.model.MpvHwdec
import com.hzs.mo.domain.model.PlaybackKernel
import com.hzs.mo.domain.model.SettingsPersisted
import com.hzs.mo.domain.model.ShellAppearance

/**
 * 设置页事件 → 持久化状态的纯函数 reducer（无 Android 依赖，供 JVM 单测直接覆盖）。
 *
 * native 事件线协议：
 *   set|theme|dark
 *   set|playbackSeek|120
 *   set|scrapeSource|local
 * 非 set| 前缀的事件返回 null，由 SettingsViewModel 作为动作（扫描/备份/更新等）处理。
 */
object SettingsReducer {

    fun reduce(state: SettingsPersisted, event: String): SettingsPersisted? {
        val parts = event.split('|')
        if (parts.size < 2 || parts[0] != "set") return null
        val key = parts[1]
        val value = parts.getOrNull(2) ?: return null
        val flag = value == "1" || value == "true"
        return when (key) {
            "theme" -> state.copy(
                theme = when (value) {
                    "dark", "Dark" -> ShellAppearance.Dark
                    "light", "Light" -> ShellAppearance.Light
                    else -> ShellAppearance.System
                }
            )
            "privacyMode" -> state.copy(privacyMode = flag)
            "onlineSubtitles" -> state.copy(onlineSubtitles = flag)
            "cloudEnabled" -> state.copy(cloudEnabled = flag)
            "flipSource" -> state.copy(flipSource = if (value == "jav") "jav" else "library")
            "localMediaEnabled" -> state.copy(localMediaEnabled = flag)
            "localScanDirectory" -> state.copy(localScanDirectory = LocalScanDirectoryOption.fromWire(value).wire)
            "offlineDirectory" -> state.copy(offlineDirectory = OfflineDirectoryOption.fromWire(value).wire)
            "appIcon" -> state.copy(appIcon = if (value == "light") "light" else "dark")
            "dynamicBackground" -> state.copy(dynamicBackground = flag)
            "dynamicBackgroundStyle" -> state.copy(
                dynamicBackgroundStyle = value.takeIf {
                    it in listOf("flowingGradient", "iridescence", "northernLights")
                } ?: "flowingGradient"
            )

            "playbackSeek" -> state.copy(playback = state.playback.copy(seekSeconds = value.toIntOrNull()?.takeIf { it in listOf(60, 90, 120) } ?: state.playback.seekSeconds))
            "playbackPip" -> state.copy(playback = state.playback.copy(pipMode = value.toIntOrNull()?.coerceIn(0, 2) ?: state.playback.pipMode))
            "playbackAfter" -> state.copy(playback = state.playback.copy(afterMode = value.toIntOrNull()?.coerceIn(0, 4) ?: state.playback.afterMode))
            "playbackHoldSpeed" -> state.copy(
                playback = state.playback.copy(
                    holdSpeed = value.toDoubleOrNull()?.takeIf { v -> listOf(0.0, 1.5, 2.0, 3.0).any { kotlin.math.abs(it - v) < 0.01 } }
                        ?: state.playback.holdSpeed
                )
            )
            "playbackIdleHide" -> state.copy(playback = state.playback.copy(idleHideSeconds = value.toIntOrNull()?.takeIf { it in listOf(3, 5, 10) } ?: state.playback.idleHideSeconds))
            "playbackQualityCap" -> state.copy(playback = state.playback.copy(qualityCap = value.toIntOrNull()?.coerceIn(0, 4) ?: state.playback.qualityCap))
            "playbackQualityGoal" -> state.copy(playback = state.playback.copy(qualityGoal = value.toIntOrNull()?.takeIf { it in listOf(480, 720, 1080, 2160) } ?: state.playback.qualityGoal))
            "playbackTheater" -> state.copy(playback = state.playback.copy(theaterMode = flag))
            "playbackKernel" -> state.copy(playback = state.playback.copy(kernel = PlaybackKernel.fromWire(value)))
            "playbackMpvHwdec" -> state.copy(playback = state.playback.copy(mpvHwdec = MpvHwdec.fromWire(value)))

            "scrapeSource" -> state.copy(scrape = state.scrape.copy(source = value.takeIf { it in listOf("all", "local", "cloud115") } ?: "all"))
            "scrapeAgeCheck" -> state.copy(scrape = state.scrape.copy(adultModeEnabled = flag))
            "scrapeMaxConcurrent" -> state.copy(scrape = state.scrape.copy(maxConcurrent = value.toIntOrNull()?.coerceIn(1, 2) ?: state.scrape.maxConcurrent))
            "scrapePageSize" -> state.copy(scrape = state.scrape.copy(pageSize = value.toIntOrNull()?.takeIf { it in listOf(20, 50, 100, 200, 500, 1000) } ?: state.scrape.pageSize))
            "scrapeQpsTenths" -> state.copy(scrape = state.scrape.copy(qpsTenths = value.toIntOrNull()?.coerceIn(1, 100) ?: state.scrape.qpsTenths))
            "scrapeQpm" -> state.copy(scrape = state.scrape.copy(qpm = value.toIntOrNull()?.takeIf { it in listOf(60, 120, 300, 600) } ?: state.scrape.qpm))
            "scrapeMaxScanDepth" -> state.copy(scrape = state.scrape.copy(maxScanDepth = value.toIntOrNull()?.takeIf { it in listOf(4, 8, 12, 16) } ?: state.scrape.maxScanDepth))
            "scrapeRequestTimeout" -> state.copy(scrape = state.scrape.copy(requestTimeoutSeconds = value.toIntOrNull()?.takeIf { it in listOf(5, 10, 15, 20, 30, 60, 120) } ?: state.scrape.requestTimeoutSeconds))
            "scrapeExtractNfo" -> state.copy(scrape = state.scrape.copy(extractNFO = flag))
            "scrapeKeepExisting" -> state.copy(scrape = state.scrape.copy(keepExistingArtifacts = flag))
            "scrapeOrganizeFolder" -> state.copy(scrape = state.scrape.copy(organizeIntoCodeFolder = flag))
            "scrapeNfo" -> state.copy(scrape = state.scrape.copy(scrapeNfo = flag))
            "uploadNfo" -> state.copy(scrape = state.scrape.copy(uploadNfo = flag))
            "scrapePoster" -> state.copy(scrape = state.scrape.copy(scrapePoster = flag))
            "uploadPoster" -> state.copy(scrape = state.scrape.copy(uploadPoster = flag))
            "scrapeStill" -> state.copy(scrape = state.scrape.copy(scrapeStill = flag))
            "uploadStill" -> state.copy(scrape = state.scrape.copy(uploadStill = flag))
            "scrapeSubtitle" -> state.copy(scrape = state.scrape.copy(scrapeSubtitle = flag))
            "uploadSubtitle" -> state.copy(scrape = state.scrape.copy(uploadSubtitle = flag))
            "autoUploadArtifacts" -> state.copy(scrape = state.scrape.copy(autoUploadArtifacts = flag))
            "maxUploadConcurrent" -> state.copy(scrape = state.scrape.copy(maxUploadConcurrent = value.toIntOrNull()?.coerceIn(1, 6) ?: state.scrape.maxUploadConcurrent))
            "autoResumeUploads" -> state.copy(scrape = state.scrape.copy(autoResumePendingUploads = flag))

            // 文本项当前由本机固定选项控制；若后续扩展输入，可直接透传。
            "scrapeCustomProvider" -> state.copy(scrape = state.scrape.copy(customProviderBaseURL = value.takeUnless { it == "默认路线" } ?: ""))
            "scrapeAvatarTemplate" -> state.copy(scrape = state.scrape.copy(personAvatarURLTemplate = value.takeUnless { it == "未设置" } ?: ""))
            else -> null
        }
    }
}