package com.hzs.mo.ui

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** 第八十四轮源码装配契约；站点解析和自动优先级由 JavSourceSelectionAndParsingTest 承担行为验证。 */
class ProjectAuditRound84Test {
    private fun projectRoot(): File {
        for (candidate in listOf("../..", "..", ".")) {
            val dir = File(candidate)
            if (File(dir, "UiUiShell").exists() || File(dir, "UiUi").exists()) return dir
        }
        return File(".")
    }

    private fun rootFile(relative: String): File = File(projectRoot(), "UiUiShell/$relative")

    @Test
    fun javSourceSheetExposesPerSourceStatusQualityAndManualSelection() {
        val vm = rootFile("app/src/main/java/com/hzs/mo/ui/discover/DiscoverViewModel.kt").readText()
        val pages = rootFile("app/src/main/cpp/DiscoverSubscriptionPages.cpp").readText()
        val main = rootFile("app/src/main/java/com/hzs/mo/MainActivity.kt").readText()
        for (needle in listOf("startJavSources", "probeJavQualities", "publishJavSources", "javSourcePanelOpen", "javSelectedSource", "onJavSourceSelected")) {
            assertTrue("ViewModel 缺少 $needle", vm.contains(needle))
        }
        for (needle in listOf("oneSheetMode == \"javSources\"", "fullH * (javSourceSheet ? 0.82 : 0.72)", "titleText = \"播放线路\"", "清晰度 · ", "source.available", "emit(\"javSource|\" + sourceId)", "emit(\"javSourceClose\")")) {
            assertTrue("原生线路面板缺少 $needle", pages.contains(needle))
        }
        assertTrue(main.contains("event.startsWith(\"javSource|\")"))
        assertTrue(main.contains("event == \"javSourceClose\""))
    }

    @Test
    fun manualSourceSelectionCannotBeOverwrittenAndPlaybackUsesOnlyThatSource() {
        val vm = rootFile("app/src/main/java/com/hzs/mo/ui/discover/DiscoverViewModel.kt").readText()
        assertTrue(vm.contains("javManuallySelected = true"))
        assertTrue(vm.contains("if (javDidSelectSource || javManuallySelected) return"))
        assertTrue(vm.contains("val playback = javPlaybacks[selectedSource] ?: repository.javPlayback(code, selectedSource)"))
        assertTrue(vm.contains("JavPlaybackGateway.lease(variant.url, variant.headers)"))
        assertFalse("自动选源仍可能是首个成功即返回", vm.contains("completion.poll"))
    }

    @Test
    fun cloudOffStillResolvesAllFourLocalSources() {
        val source = rootFile("app/src/main/java/com/hzs/mo/data/discover/JavPlaybackSource.kt").readText()
        val local = rootFile("app/src/main/java/com/hzs/mo/data/discover/JavLocalSources.kt").readText()
        assertTrue(source.contains("if (!cloud.enabled) return JavLocalSources.resolve(normalized, sourceId)"))
        for (needle in listOf("resolve123AV", "parse123MasterPlaylist", "resolveJavDay", "parseJavDayStreams", "resolveJable", "extractJableMedia", "DomainHttp.get")) {
            assertTrue("本机四源缺少 $needle", local.contains(needle))
        }
        for (sourceId in listOf("javplaypro", "123av", "javday", "jable")) {
            assertTrue(source.contains("SourceSpec(\"$sourceId\""))
        }
        assertFalse(source.contains("本机直解尚未接通"))
    }

    @Test
    fun sourceTasksAreOwnedByDetailAndSheetRefreshDoesNotRebuildWholePage() {
        val vm = rootFile("app/src/main/java/com/hzs/mo/ui/discover/DiscoverViewModel.kt").readText()
        val pages = rootFile("app/src/main/cpp/DiscoverSubscriptionPages.cpp").readText()
        for (needle in listOf("generation != javSourceGeneration", "javSourceDetailId != detailId", "javSourcesJob?.cancel()", "fun clearJavSources()", "if (state.javSourcePanelOpen)")) {
            assertTrue("JAV 生命周期缺少 $needle", vm.contains(needle))
        }
        assertTrue(pages.contains("key.rfind(\"javSource\", 0) == 0"))
        assertTrue(pages.contains("if (!structureChanged && (oneSheetMode == \"javSources\" || javSourcePanelOpen)) rebuildOneSheet();"))
        assertFalse("宿主关闭状态时过早清理 Sheet 类型，会留下可见面板", pages.contains("else if (oneSheetMode == \"javSources\") oneSheetMode.clear();"))
        assertTrue(pages.contains("关闭时保留 javSources 类型"))
    }

    @Test
    fun jav115AndPikPakStayIndependentFromPrimarySourceOrder() {
        val source = rootFile("app/src/main/java/com/hzs/mo/data/discover/JavPlaybackSource.kt").readText()
        val vm = rootFile("app/src/main/java/com/hzs/mo/ui/discover/DiscoverViewModel.kt").readText()
        val pages = rootFile("app/src/main/cpp/DiscoverSubscriptionPages.cpp").readText()
        assertFalse(source.contains("SourceSpec(\"cloud115\""))
        assertFalse(source.contains("SourceSpec(\"pikpak\""))
        assertTrue(pages.contains("if (ltx || jav)"))
        assertTrue(vm.contains("state.selectedModuleId !in setOf(\"ltx\", \"jav\")"))
        assertTrue(vm.contains("fun onLtxCloudPlay"))
        assertTrue("云播完成回调仍可能丢弃 JAV 结果", vm.contains("_uiState.value.selectedModuleId !in setOf(\"ltx\", \"jav\") || _uiState.value.detail?.id != detailId"))
        assertTrue("JAV 登录弹层仍被原生条件隐藏", pages.contains("(selectedId == \"ltx\" || selectedId == \"jav\") && !onePlayerOpen"))
    }

    @Test
    fun everyLiteralDiscoverAndSubscriptionNativeEventHasAnExplicitOwner() {
        val pages = rootFile("app/src/main/cpp/DiscoverSubscriptionPages.cpp").readText()
        val main = rootFile("app/src/main/java/com/hzs/mo/MainActivity.kt").readText()
        val discover = rootFile("app/src/main/java/com/hzs/mo/ui/discover/DiscoverViewModel.kt").readText()
        val subscription = rootFile("app/src/main/java/com/hzs/mo/ui/subscription/SubscriptionViewModel.kt").readText()
        val tokens = Regex("""emit\(\"([A-Za-z][A-Za-z0-9]*\|?)""").findAll(pages).map { it.groupValues[1] }.toSet()
        assertTrue("事件扫描失效", tokens.size >= 70)
        val missing = tokens.filter { token ->
            val key = token.substringBefore('|')
            val probes = listOf("\"$key\"", "\"$key|\"", "\"$key|")
            listOf(main, discover, subscription).none { text -> probes.any(text::contains) }
        }
        assertTrue("未找到明确宿主处理的原生事件：$missing", missing.isEmpty())
    }

    @Test
    fun subscriptionCoverDecryptionGatewayAndPlaybackRegressionRemainWired() {
        val vm = rootFile("app/src/main/java/com/hzs/mo/ui/subscription/SubscriptionViewModel.kt").readText()
        val gateway = rootFile("app/src/main/java/com/hzs/mo/data/box/BoxMediaSupport.kt").readText()
        for (needle in listOf("BoxImageSupport.load", "BoxLoopbackGateway.register", "sourceDetail", "playBoxEpisode", "playEpisode")) {
            assertTrue("订阅宿主缺少 $needle", vm.contains(needle))
        }
        for (needle in listOf("AES/CBC/PKCS5Padding", "#EXT-X-KEY", "#EXT-X-MAP", "Content-Range", "fallbacks")) {
            assertTrue("订阅解密/回环网关缺少 $needle", gateway.contains(needle))
        }
        for (path in listOf(
            "app/src/test/java/com/hzs/mo/data/box/BoxLoopbackGatewayTest.kt",
            "app/src/test/java/com/hzs/mo/data/box/BoxCryptoTest.kt",
            "app/src/test/java/com/hzs/mo/domain/subscription/HubPlaybackParityTest.kt",
            "app/src/test/java/com/hzs/mo/domain/subscription/HubRuntimeParserTest.kt",
        )) assertTrue("缺少订阅行为回归 $path", rootFile(path).isFile)
    }

    @Test
    fun onePlayerLongPressActuallyRoutesAndUsesConfiguredHoldRate() {
        val vm = rootFile("app/src/main/java/com/hzs/mo/ui/discover/DiscoverViewModel.kt").readText()
        val main = rootFile("app/src/main/java/com/hzs/mo/MainActivity.kt").readText()
        val pages = rootFile("app/src/main/cpp/DiscoverSubscriptionPages.cpp").readText()
        assertTrue(main.contains("event == \"onePlayerLongPress|1\""))
        assertTrue(main.contains("event == \"onePlayerLongPress|0\""))
        assertTrue(vm.contains("fun onOnePlayerLongPress(active: Boolean)"))
        assertTrue(vm.contains("settingsRepository.settings.collect"))
        assertTrue(vm.contains("val holdRate = state.onePlayerHoldSpeedRate"))
        assertTrue(vm.contains("if (holdRate <= 0f) return"))
        assertTrue(vm.contains("onePlayerLongPressRestoreSpeed"))
        assertTrue(pages.contains("onePlayerHoldSpeedRate"))
        assertFalse(pages.contains("showOnePlayerHud(\"2x 倍速播放中\")"))
    }

    @Test
    fun round84DocsGateAndDeviceBoundaryAreRegistered() {
        val doc = rootFile("docs/ROUND84_JAV_SOURCE_PARITY.md")
        assertTrue("缺少第八十四轮审查文档", doc.isFile)
        if (doc.isFile) {
            val text = doc.readText()
            for (needle in listOf("第八十四轮", "BH100", "真机未验收", "模拟器未验收", "完全等价")) {
                assertTrue("第八十四轮文档缺少 $needle", text.contains(needle))
            }
        }
        for (path in listOf("docs/GATES.md", "docs/BUILD_REPORT.md", "AGENTS.md")) {
            assertTrue("$path 未登记 BH100", rootFile(path).readText().contains("BH100"))
        }
        val gates = rootFile("tools/gates/run_gates.py").readText()
        assertTrue(gates.contains("(\"BH100\", \"round84_jav_source_parity\", gate_round84)"))
    }
}
