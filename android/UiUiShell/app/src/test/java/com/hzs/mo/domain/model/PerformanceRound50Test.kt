package com.hzs.mo.domain.model

import com.hzs.mo.ui.settings.SettingsReducer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * 第五十轮静态契约单测：
 *  - MOM-Cloud 默认开启、可持久化关闭；
 *  - 播放器字幕按钮跟随控件显隐、网速行与进度条分离、播放器不再共享整屏玻璃背板组、打开时摘离底层发现页；
 *  - 发现模块卡片统一视口窗口挂载（已删除 LTX 专用重复实现）；
 *  - ONE 详情单飞/共享线程池/依赖错峰、JAV 首页请求去重、云端四源并发播放解析。
 */
class PerformanceRound50Test {

    private fun rootFile(relative: String): File {
        val candidates = listOf("../../$relative", "../$relative", relative)
        for (candidate in candidates) {
            val file = File(candidate)
            if (file.exists()) return file
        }
        return File(candidates.last())
    }

    private fun appFile(relativeToApp: String): File = rootFile("UiUiShell/app/$relativeToApp")

    private fun pages(): String = appFile("src/main/cpp/DiscoverSubscriptionPages.cpp").readText()
    private fun settingsPage(): String = appFile("src/main/cpp/SettingsPageView.cpp").readText()

    @Test
    fun cloudModeDefaultsOnAndPersistsOff() {
        val defaults = SettingsPersisted()
        assertTrue(defaults.cloudEnabled)
        assertTrue(defaults.encode().contains("cloudEnabled=1"))
        assertTrue(SettingsPersisted.decode(null).cloudEnabled)
        val off = SettingsReducer.reduce(defaults, "set|cloudEnabled|0")
        assertEquals(false, off?.cloudEnabled)
        assertTrue(off!!.encode().contains("cloudEnabled=0"))
        assertFalse(SettingsPersisted.decode(off.encode()).cloudEnabled)
        val models = appFile("src/main/java/com/hzs/mo/domain/model/SettingsModels.kt").readText()
        assertTrue(models.contains("val cloudEnabled: Boolean = true"))
        val prefs = appFile("src/main/java/com/hzs/mo/data/cloud/CloudModePrefs.kt").readText()
        assertTrue(prefs.contains("getBoolean(KEY_ENABLED, true)"))
        assertTrue(prefs.contains("const val BASE_URL = \"https://huzhongsha.ccwu.cc\""))
        val client = appFile("src/main/java/com/hzs/mo/data/cloud/MOMCloudClient.kt").readText()
        assertTrue(client.contains("CloudModePrefs.BASE_URL"))
        assertTrue(client.contains("/api/jav/relay?path="))
        assertTrue(client.contains("/api/jav/resolve/"))
        assertTrue(client.contains("/api/ltx/items"))
        assertFalse(client.contains("&refresh=1"))
        val settings = settingsPage()
        assertTrue(settings.contains("MOM-Cloud 云端聚合"))
        assertTrue(settings.contains("IconName::CloudDownload, Color::systemBlue(), \"MOM-Cloud 云端聚合\""))
        assertTrue(settings.contains("sendFlag(\"cloudEnabled\", on)"))
        assertTrue(settings.contains("setSwitch(mainRowCloud, flag(\"cloudEnabled\", true))"))
    }

    @Test
    fun cloudRoutesJavLtxAndPlaybackWithLocalFallback() {
        val ranking = appFile("src/main/java/com/hzs/mo/data/discover/JavRankingSource.kt").readText()
        assertTrue(ranking.contains("client.javRelay(target)"))
        assertTrue(ranking.contains("cloudDetail(client, derived, fallbackTitle, target)"))
        assertTrue(ranking.contains("client.javResolveItem(code, \"metadata\""))
        assertTrue(ranking.contains("runCatching {\n                val body = client.javRelay(target)"))
        val playback = appFile("src/main/java/com/hzs/mo/data/discover/JavPlaybackSource.kt").readText()
        assertTrue(playback.contains("resolveWithCloud(code: String"))
        assertTrue(playback.contains("val primarySources = listOf("))
        assertTrue(playback.contains("fun automaticSource("))
        val sourceOrder = listOf("javplaypro", "123av", "javday", "jable").map { playback.indexOf("SourceSpec(\"$it\"") }
        assertTrue("JAV 自动源必须保持 iOS 优先级顺序", sourceOrder.all { it >= 0 } && sourceOrder == sourceOrder.sorted())
        assertTrue(playback.contains("ExecutorCompletionService<Pair<String, Playback>>(cloudPool)"))
        assertTrue(playback.contains("automaticSource(pending, ready.keys)"))
        assertTrue(playback.contains("runCatching { return resolveJavPlayPro(normalized) }"))
        val ltx = appFile("src/main/java/com/hzs/mo/data/discover/LtxSource.kt").readText()
        assertTrue(ltx.contains("client.ltxItems(query = query, limit = PAGE_SIZE, offset = offset)"))
        assertTrue(ltx.contains("client.ltxItem(target, refresh = false)"))
        assertTrue(ltx.contains("detailFromItem(item, cloudSource = true)"))
        assertTrue(ltx.contains("catalog_live_total"))
        val repo = appFile("src/main/java/com/hzs/mo/data/discover/DiscoverRepository.kt").readText()
        assertTrue(repo.contains("MOMCloudClient(context)"))
        assertTrue(repo.contains("JavPlaybackSource.resolveWithCloud(code, cloud)"))
    }

    @Test
    fun playerSubtitleButtonFollowsControlsAndNetworkRowDoesNotOverlapProgress() {
        val source = pages()
        assertTrue(source.contains("if (onePlayerSubtitleButton) onePlayerSubtitleButton->setHidden(!show);"))
        assertTrue(source.contains("const double panelH = 128.0;"))
        assertTrue(source.contains("onePlayerNetworkLabel->setFrame({touchX, 63.0, std::min(touchW, 128.0), 16.0});"))
        assertTrue(source.contains("const double rowY = 85.0;"))
        assertFalse(source.contains("onePlayerNetworkLabel->setFrame({120.0, 36.0, 84.0, 18.0});"))
    }

    @Test
    fun playerDropsSharedGlassBackdropAndDetachesUnderlyingScroll() {
        val source = pages()
        assertFalse(source.contains("kPlayerBackdropGroup"))
        assertFalse(source.contains("mom.player.glass"))
        // 第五十五轮：播放器玻璃只使用 UiUi 官方 GlassEffect 材质。
        assertFalse(source.contains("GlassEffectStyle::Liquid"))
        assertTrue(source.contains("bool playerScrollDetached = false;"))
        assertTrue(source.contains("scroll->removeFromSuperview();"))
        assertTrue(source.contains("owner->insertSubview(scroll, 0);"))
    }

    @Test
    fun allDiscoverListsUseSharedCardWindowWithoutLegacyLtxSlot() {
        val source = pages()
        assertTrue(source.contains("struct CardWindowSlot"))
        assertTrue(source.contains("void syncCardWindow()"))
        assertTrue(source.contains("void addWindowedCard("))
        assertTrue(Regex("addWindowedCard\\(").findAll(source).count() >= 7)
        assertFalse(source.contains("LtxCardSlot"))
        assertFalse(source.contains("ltxCardSlots"))
        assertFalse(source.contains("syncLtxCardWindow"))
        assertFalse(source.contains("scheduleLtxCardWindowSync"))
        assertTrue(source.contains("if (stage == \"module\") syncCardWindow();"))
        assertTrue(source.contains("slot.top + slot.height >= low && slot.top <= high"))
    }

    @Test
    fun oneDetailUsesSingleFlightSharedPoolAndStaggeredDependencies() {
        val one = appFile("src/main/java/com/hzs/mo/data/discover/OneSource.kt").readText()
        assertTrue(one.contains("private val requestPool = Executors.newFixedThreadPool(8)"))
        assertTrue(one.contains("private val detailInFlight = ConcurrentHashMap<Int, CompletableFuture<OneDetail>>()"))
        assertTrue(one.contains("detailInFlight.putIfAbsent(articleId, future)"))
        assertFalse(one.contains("Executors.newFixedThreadPool(minOf(16"))
        val legacyStart = one.indexOf("private fun fetchLegacyDetail(")
        val legacyEnd = one.indexOf("private fun parseTags(", legacyStart)
        assertTrue(legacyStart > 0 && legacyEnd > legacyStart)
        val legacy = one.substring(legacyStart, legacyEnd)
        assertTrue(legacy.contains("for (attempt in 0 until 2)"))
        assertFalse(legacy.contains("until 3"))
        val vm = appFile("src/main/java/com/hzs/mo/ui/discover/DiscoverViewModel.kt").readText()
        assertTrue(vm.contains("private var oneDetailDepsKey = \"\""))
        assertTrue(vm.contains("scheduleOneLineProbe(detail, token)"))
        assertTrue(vm.contains("kernelDelay(180L)"))
        assertTrue(vm.contains("kernelDelay(1100L)"))
        assertTrue(vm.contains("OneDetail(\n                id = itemId.toIntOrNull() ?: 0,"))
        assertTrue(vm.contains("private var javHomeJob: Job? = null"))
        assertTrue(vm.contains("if (!force && javHomeJob?.isActive == true)"))
    }
}
