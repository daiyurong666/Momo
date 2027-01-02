package com.hzs.mo.ui.settings

import com.hzs.mo.domain.model.PlaybackSettings
import com.hzs.mo.domain.model.ScrapeSettings
import com.hzs.mo.domain.model.SettingsFormat
import com.hzs.mo.domain.model.SettingsPersisted
import com.hzs.mo.domain.model.ShellAppearance
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** 设置页 reducer / 持久化编解码 / 线协议的 JVM 单测（无 Android 依赖）。 */
class SettingsReducerTest {

    @Test
    fun defaultsMatchMomSettingsSection() {
        val state = SettingsPersisted()
        assertEquals(ShellAppearance.System, state.theme)
        assertFalse(state.privacyMode)
        assertTrue(state.onlineSubtitles)
        assertTrue(state.localMediaEnabled)
        assertEquals("default", state.localScanDirectory)
        assertEquals("cloudDownloads", state.offlineDirectory)
        assertEquals("dark", state.appIcon)
        assertEquals(90, state.playback.seekSeconds)
        assertEquals(0, state.playback.pipMode)
        assertEquals(0, state.playback.afterMode)
        assertEquals(2.0, state.playback.holdSpeed, 0.0001)
        assertEquals(3, state.playback.idleHideSeconds)
        assertEquals(0, state.playback.qualityCap)
        assertEquals(1080, state.playback.qualityGoal)
        assertFalse(state.playback.theaterMode)
        assertEquals("all", state.scrape.source)
        assertEquals(1, state.scrape.maxConcurrent)
        assertEquals(200, state.scrape.pageSize)
        assertEquals(20, state.scrape.qpsTenths)
        assertEquals(120, state.scrape.qpm)
        assertEquals(8, state.scrape.maxScanDepth)
        assertEquals(20, state.scrape.requestTimeoutSeconds)
        assertTrue(state.scrape.scrapeNfo)
        assertFalse(state.scrape.uploadNfo)
        assertEquals(2, state.scrape.maxUploadConcurrent)
        assertTrue(state.scrape.autoResumePendingUploads)
    }

    @Test
    fun themeAcceptsWireValuesAndFallsBackToSystem() {
        val base = SettingsPersisted()
        assertEquals(ShellAppearance.Dark, SettingsReducer.reduce(base, "set|theme|dark")?.theme)
        assertEquals(ShellAppearance.Light, SettingsReducer.reduce(base, "set|theme|light")?.theme)
        assertEquals(ShellAppearance.System, SettingsReducer.reduce(base, "set|theme|system")?.theme)
        assertEquals(ShellAppearance.System, SettingsReducer.reduce(base, "set|theme|unknown")?.theme)
    }

    @Test
    fun togglesUpdatePersistedBooleans() {
        val base = SettingsPersisted()
        assertTrue(SettingsReducer.reduce(base, "set|privacyMode|1")!!.privacyMode)
        assertFalse(SettingsReducer.reduce(base, "set|onlineSubtitles|0")!!.onlineSubtitles)
        assertFalse(SettingsReducer.reduce(base, "set|localMediaEnabled|0")!!.localMediaEnabled)
    }

    @Test
    fun directoriesAndIconUseWireValues() {
        val base = SettingsPersisted()
        assertEquals("media", SettingsReducer.reduce(base, "set|localScanDirectory|media")!!.localScanDirectory)
        assertEquals("cloud", SettingsReducer.reduce(base, "set|localScanDirectory|cloud")!!.localScanDirectory)
        assertEquals("offlineCache", SettingsReducer.reduce(base, "set|offlineDirectory|offlineCache")!!.offlineDirectory)
        assertEquals("movies", SettingsReducer.reduce(base, "set|offlineDirectory|movies")!!.offlineDirectory)
        assertEquals("light", SettingsReducer.reduce(base, "set|appIcon|light")!!.appIcon)
        assertEquals("dark", SettingsReducer.reduce(base, "set|appIcon|anything-else")!!.appIcon)
        // 非法目录值回退默认，不写入脏数据。
        assertEquals("default", SettingsReducer.reduce(base, "set|localScanDirectory|bogus")!!.localScanDirectory)
        assertEquals("cloudDownloads", SettingsReducer.reduce(base, "set|offlineDirectory|bogus")!!.offlineDirectory)
    }

    @Test
    fun playbackSettingsUpdateThroughReducer() {
        val base = SettingsPersisted()
        var s = SettingsReducer.reduce(base, "set|playbackSeek|120")!!
        assertEquals(120, s.playback.seekSeconds)
        s = SettingsReducer.reduce(s, "set|playbackPip|2")!!
        assertEquals(2, s.playback.pipMode)
        s = SettingsReducer.reduce(s, "set|playbackAfter|4")!!
        assertEquals(4, s.playback.afterMode)
        s = SettingsReducer.reduce(s, "set|playbackHoldSpeed|1.5")!!
        assertEquals(1.5, s.playback.holdSpeed, 0.0001)
        s = SettingsReducer.reduce(s, "set|playbackIdleHide|10")!!
        assertEquals(10, s.playback.idleHideSeconds)
        s = SettingsReducer.reduce(s, "set|playbackQualityCap|3")!!
        assertEquals(3, s.playback.qualityCap)
        s = SettingsReducer.reduce(s, "set|playbackQualityGoal|2160")!!
        assertEquals(2160, s.playback.qualityGoal)
        s = SettingsReducer.reduce(s, "set|playbackTheater|1")!!
        assertTrue(s.playback.theaterMode)
        assertEquals("横滑 120 秒 · 画中画 自动 · 播完 自动返回", s.playback.summary)
    }

    @Test
    fun playbackOutOfRangeValuesAreClampedOrFallback() {
        val base = SettingsPersisted(playback = PlaybackSettings(seekSeconds = 60, pipMode = 1, qualityGoal = 720))
        assertEquals(60, SettingsReducer.reduce(base, "set|playbackSeek|59")!!.playback.seekSeconds)
        assertEquals(2, SettingsReducer.reduce(base, "set|playbackPip|9")!!.playback.pipMode)
        assertEquals(720, SettingsReducer.reduce(base, "set|playbackQualityGoal|480p")!!.playback.qualityGoal)
        assertEquals(2.0, SettingsReducer.reduce(base, "set|playbackHoldSpeed|9.0")!!.playback.holdSpeed, 0.0001)
    }

    @Test
    fun scrapeSourceLimitsAndRulesUpdate() {
        val base = SettingsPersisted()
        var s = SettingsReducer.reduce(base, "set|scrapeSource|local")!!
        assertEquals("local", s.scrape.source)
        s = SettingsReducer.reduce(s, "set|scrapeSource|cloud115")!!
        assertEquals("cloud115", s.scrape.source)
        s = SettingsReducer.reduce(s, "set|scrapeSource|invalid")!!
        assertEquals("all", s.scrape.source)
        s = SettingsReducer.reduce(s, "set|scrapeAgeCheck|1")!!
        assertTrue(s.scrape.adultModeEnabled)
        s = SettingsReducer.reduce(s, "set|scrapeMaxConcurrent|2")!!
        assertEquals(2, s.scrape.maxConcurrent)
        s = SettingsReducer.reduce(s, "set|scrapePageSize|1000")!!
        assertEquals(1000, s.scrape.pageSize)
        s = SettingsReducer.reduce(s, "set|scrapeQpsTenths|50")!!
        assertEquals("5.0", s.scrape.qpsLabel)
        s = SettingsReducer.reduce(s, "set|scrapeQpm|600")!!
        assertEquals(600, s.scrape.qpm)
        s = SettingsReducer.reduce(s, "set|scrapeMaxScanDepth|16")!!
        assertEquals(16, s.scrape.maxScanDepth)
        s = SettingsReducer.reduce(s, "set|scrapeRequestTimeout|120")!!
        assertEquals(120, s.scrape.requestTimeoutSeconds)
        s = SettingsReducer.reduce(s, "set|scrapeExtractNfo|0")!!
        assertFalse(s.scrape.extractNFO)
        s = SettingsReducer.reduce(s, "set|scrapeKeepExisting|0")!!
        assertFalse(s.scrape.keepExistingArtifacts)
        s = SettingsReducer.reduce(s, "set|scrapeOrganizeFolder|0")!!
        assertFalse(s.scrape.organizeIntoCodeFolder)
    }

    @Test
    fun scrapeArtifactsAndUploadSwitchesUpdate() {
        val base = SettingsPersisted()
        var s = SettingsReducer.reduce(base, "set|scrapePoster|0")!!
        assertFalse(s.scrape.scrapePoster)
        s = SettingsReducer.reduce(s, "set|uploadPoster|1")!!
        assertTrue(s.scrape.uploadPoster)
        s = SettingsReducer.reduce(s, "set|scrapeStill|0")!!
        assertFalse(s.scrape.scrapeStill)
        s = SettingsReducer.reduce(s, "set|uploadStill|1")!!
        assertTrue(s.scrape.uploadStill)
        s = SettingsReducer.reduce(s, "set|scrapeSubtitle|0")!!
        assertFalse(s.scrape.scrapeSubtitle)
        s = SettingsReducer.reduce(s, "set|uploadSubtitle|1")!!
        assertTrue(s.scrape.uploadSubtitle)
        s = SettingsReducer.reduce(s, "set|uploadNfo|1")!!
        assertTrue(s.scrape.uploadNfo)
        s = SettingsReducer.reduce(s, "set|autoUploadArtifacts|1")!!
        assertTrue(s.scrape.autoUploadArtifacts)
        s = SettingsReducer.reduce(s, "set|maxUploadConcurrent|6")!!
        assertEquals(6, s.scrape.maxUploadConcurrent)
        s = SettingsReducer.reduce(s, "set|autoResumeUploads|0")!!
        assertFalse(s.scrape.autoResumePendingUploads)
    }

    @Test
    fun scrapeInvalidValuesAreClampedOrIgnored() {
        val base = SettingsPersisted(scrape = ScrapeSettings(maxConcurrent = 1, pageSize = 200, qpm = 120, maxUploadConcurrent = 2))
        assertEquals(1, SettingsReducer.reduce(base, "set|scrapeMaxConcurrent|0")!!.scrape.maxConcurrent)
        assertEquals(2, SettingsReducer.reduce(base, "set|scrapeMaxConcurrent|99")!!.scrape.maxConcurrent)
        assertEquals(200, SettingsReducer.reduce(base, "set|scrapePageSize|999")!!.scrape.pageSize)
        assertEquals(120, SettingsReducer.reduce(base, "set|scrapeQpm|999")!!.scrape.qpm)
        assertEquals(6, SettingsReducer.reduce(base, "set|maxUploadConcurrent|99")!!.scrape.maxUploadConcurrent)
    }

    @Test
    fun nonSetAndMalformedEventsReturnNull() {
        val base = SettingsPersisted()
        assertNull(SettingsReducer.reduce(base, "taskScan"))
        assertNull(SettingsReducer.reduce(base, "info|hello"))
        assertNull(SettingsReducer.reduce(base, "set|theme"))
        assertNull(SettingsReducer.reduce(base, "set|"))
        assertNull(SettingsReducer.reduce(base, "set|unknownKey|1"))
        val off = SettingsReducer.reduce(base, "set|dynamicBackground|0")
        assertEquals(false, off?.dynamicBackground)
        val style = SettingsReducer.reduce(base, "set|dynamicBackgroundStyle|northernLights")
        assertEquals("northernLights", style?.dynamicBackgroundStyle)
        val invalidStyle = SettingsReducer.reduce(base, "set|dynamicBackgroundStyle|unknown")
        assertEquals("flowingGradient", invalidStyle?.dynamicBackgroundStyle)
        assertNull(SettingsReducer.reduce(base, ""))
    }

    @Test
    fun encodeDecodeRoundTripPreservesAllSettings() {
        val original = SettingsPersisted(
            theme = ShellAppearance.Dark,
            privacyMode = true,
            onlineSubtitles = false,
            localMediaEnabled = false,
            localScanDirectory = "media",
            offlineDirectory = "movies",
            appIcon = "light",
            playback = PlaybackSettings(120, 2, 3, 3.0, 10, 4, 720, true),
            scrape = ScrapeSettings(
                source = "cloud115", customProviderBaseURL = "https://example.test/api",
                personAvatarURLTemplate = "https://example.test/{id}.jpg", adultModeEnabled = true,
                maxConcurrent = 2, pageSize = 500, qpsTenths = 50, qpm = 300, maxScanDepth = 16,
                requestTimeoutSeconds = 60, extractNFO = false, keepExistingArtifacts = false,
                organizeIntoCodeFolder = false, scrapeNfo = false, uploadNfo = true,
                scrapePoster = false, uploadPoster = true, scrapeStill = false, uploadStill = true,
                scrapeSubtitle = false, uploadSubtitle = true, autoUploadArtifacts = true,
                maxUploadConcurrent = 6, autoResumePendingUploads = false,
            ),
            scanCount = 12, libraryCount = 8, unscrapedCount = 3, importedCount = 8, inboxCount = 2,
            scrapeCount = 5, syncCount = 4, strmCount = 7, recognitionCount = 1, duplicateGroups = 2,
            downloadTaskCount = 3, trafficMonth = "2026-12", trafficBytes = 1048576L,
            trafficRows = "2026-12-25\t1048576", credentialsCount = 0,
            lastBackupAt = "2026-12-25 10:00", lastCredentialExportAt = "2026-12-25 09:00",
        )
        val decoded = SettingsPersisted.decode(original.encode())
        assertEquals(original, decoded)
    }

    @Test
    fun decodeHandlesBlankAndInvalidValuesWithSafeFallbacks() {
        assertEquals(SettingsPersisted(), SettingsPersisted.decode(null))
        assertEquals(SettingsPersisted(), SettingsPersisted.decode("   "))
        val decoded = SettingsPersisted.decode(
            "theme=NOPE\nplaybackSeek=61\nplaybackPip=7\n" +
                "scrapeSource=other\nscrapePageSize=777\nmaxUploadConcurrent=99\ntrafficBytes=-5\nlibraryCount=-1"
        )
        assertEquals(ShellAppearance.System, decoded.theme)
        assertEquals(90, decoded.playback.seekSeconds)
        assertEquals(2, decoded.playback.pipMode)
        assertEquals("all", decoded.scrape.source)
        assertEquals(200, decoded.scrape.pageSize)
        assertEquals(6, decoded.scrape.maxUploadConcurrent)
        assertEquals(0L, decoded.trafficBytes)
        assertEquals(0, decoded.libraryCount)
    }

    @Test
    fun playbackLabelsFollowSelectedOptions() {
        val played = PlaybackSettings(seekSeconds = 60, pipMode = 2, afterMode = 3, holdSpeed = 0.0, idleHideSeconds = 5, qualityCap = 2, qualityGoal = 720, theaterMode = true).let { p ->
            listOf(p.seekLabel, p.pipLabel, p.afterLabel, p.holdSpeedLabel, p.idleHideLabel, p.qualityCapLabel, p.qualityGoalLabel, p.summary)
        }
        assertEquals("60 秒", played[0])
        assertEquals("自动 · 退后台缩小", played[1])
        assertEquals("播列表下一条", played[2])
        assertEquals("关", played[3])
        assertEquals("5 秒", played[4])
        assertEquals("最高 720p", played[5])
        assertEquals("高清 720p", played[6])
        assertEquals("横滑 60 秒 · 画中画 自动 · 播完 播列表下一条", played[7])
        assertEquals("3×", PlaybackSettings(holdSpeed = 3.0).holdSpeedLabel)
        assertEquals("最高 1080p", PlaybackSettings(qualityCap = 1).qualityCapLabel)
        assertEquals("4K 2160p", PlaybackSettings(qualityGoal = 2160).qualityGoalLabel)
    }

    @Test
    fun settingsFormatHelpersAreStable() {
        assertEquals("0 B", SettingsFormat.bytes(-1))
        assertEquals("512 B", SettingsFormat.bytes(512))
        assertEquals("1.0 KB", SettingsFormat.bytes(1024))
        assertEquals("1.5 MB", SettingsFormat.bytes(1024L * 1536L))
        assertEquals("2.00 GB", SettingsFormat.bytes(1024L * 1024L * 2048L))
        assertTrue(SettingsFormat.compareVersion("0.4.3", "0.4.2") > 0)
        assertTrue(SettingsFormat.compareVersion("0.4.3", "0.4.3") == 0)
        assertTrue(SettingsFormat.compareVersion("0.4", "0.4.3") == 0)
        assertEquals(1.5, SettingsFormat.parsePlaybackHoldSpeed("1.5", 2.0), 0.0001)
        assertEquals(2.0, SettingsFormat.parsePlaybackHoldSpeed("bogus", 2.0), 0.0001)
        val rows = listOf("2026-12-24" to 100L, "2026-12-25" to 200L)
        val encoded = SettingsFormat.trafficRowsEncoded(rows)
        assertEquals(rows, SettingsFormat.trafficRowsDecoded(encoded))
        assertEquals("1. 修复闪退;2. 新增设置页", SettingsFormat.notesNumbered("1. 修复闪退\n新增设置页\n"))
    }

    @Test
    fun nativePayloadCarriesSettingsAndRuntimeKeys() {
        val state = SettingsUiState(
            persisted = SettingsPersisted(
                theme = ShellAppearance.Dark,
                localScanDirectory = "media",
                offlineDirectory = "movies",
                appIcon = "light",
                scrape = ScrapeSettings(source = "local", maxConcurrent = 2),
            ),
            scanFileNames = listOf("a.mp4", "b;evil.mp4"),
            taskStatus = "扫描完成\n第二行",
            versionName = "0.4.3",
            versionCode = 7,
            toast = "提示\n换行",
            toastId = 12L,
        )
        val payload = state.toNativePayload()
        val keys = payload.lineSequence().mapNotNull { line ->
            line.substringBefore('=', "").takeIf { it.isNotEmpty() }
        }.toSet()
        val expected = setOf(
            "theme", "privacyMode", "onlineSubtitles",
            "localMediaEnabled", "localScanDirectoryText", "offlineDirectoryText", "appIcon",
            "appIconLabel", "playbackSeek", "playbackSeekLabel", "playbackTheater", "scrapeSource",
            "scrapeSourceLabel", "scrapeAdultEnabled", "scrapeMaxConcurrent", "scrapeQpsLabel",
            "scrapeNfo", "uploadNfo", "maxUploadConcurrent", "taskStatus", "scanFiles",
            "cacheTotalText", "backupExists", "trafficRows", "credentialCount", "logsCount",
            "diagnosticsDir", "updateStatusText", "memoryReason", "versionName", "versionCode",
            "toast", "toastId", "dynamicBackground", "dynamicBackgroundStyle",
        )
        for (key in expected) {
            assertTrue("payload 缺少 key=$key", key in keys)
        }
        assertTrue(payload.contains("theme=dark"))
        assertTrue(payload.contains("dynamicBackground=1"))
        assertTrue(payload.contains("dynamicBackgroundStyle=flowingGradient"))
        assertTrue(SettingsPersisted().encode().contains("dynamicBackground=1"))
        assertTrue(SettingsPersisted().encode().contains("dynamicBackgroundStyle=flowingGradient"))
        val disabled = SettingsPersisted(dynamicBackground = false, dynamicBackgroundStyle = "northernLights")
        val roundTrip = SettingsPersisted.decode(disabled.encode())
        assertEquals(false, roundTrip.dynamicBackground)
        assertEquals("northernLights", roundTrip.dynamicBackgroundStyle)
        val invalidDecoded = SettingsPersisted.decode("dynamicBackgroundStyle=neon")
        assertEquals("flowingGradient", invalidDecoded.dynamicBackgroundStyle)
        assertEquals("theme=dark", SettingsUiState(persisted = SettingsPersisted(theme = ShellAppearance.Dark)).appearancePayload())
        assertTrue(payload.contains("scrapeMaxConcurrent=2"))
        assertTrue(payload.contains("scanFiles=a.mp4;b,evil.mp4"))
        assertTrue(payload.contains("taskStatus=扫描完成 第二行"))
        assertTrue(payload.contains("toast=提示 换行"))
        assertTrue(payload.contains("toastId=12"))
        assertTrue(payload.contains("versionName=0.4.3"))
    }

    @Test
    fun updateManifestUsesDedicatedUiUiShellChannel() {
        assertEquals(
            "https://raw.githubusercontent.com/daiyurong666/Momo/main/UiUiShellUpdate.json",
            SettingsFormat.UI_UI_SHELL_UPDATE_MANIFEST_URL,
        )
        assertFalse(SettingsFormat.UI_UI_SHELL_UPDATE_MANIFEST_URL.endsWith("/MOMUpdate.json"))
        // 根目录 MOMUpdate.json 是 iOS 清单 0.12.0，对 0.4.3 会误判为「有新版本」；专用清单必须是 0.4.3 才判定最新。
        assertTrue(SettingsFormat.compareVersion("0.4.3", "0.12.0") < 0)
        assertEquals(0, SettingsFormat.compareVersion("0.4.3", "0.4.3"))
        assertTrue(SettingsFormat.compareVersion("0.4.4", "0.4.3") > 0)
    }
}