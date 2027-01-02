package com.hzs.mo.domain.model

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * 第五十二轮静态契约单测（19:53 真机日志「7.6 秒 56 帧 / input=55 / tickAvg=4.75ms」卡死）：
 *  - native→Kotlin 事件回调统一 post 到下一轮主循环，禁止在触摸派发栈内同步触发 StateFlow 收集器整页重建；
 *  - 设置页主题/翻牌来源原地更新分段控件，不再 theme/flipSource 整页重建；
 *  - 发现/订阅结构签名跳过 theme，主题变化只动态换色/原地换模块标记，不重建 908 层隐藏页；
 *  - Android 触摸 ACTION_MOVE 合并历史采样只派最新坐标，避免慢帧批处理正反馈；派发超时写 INPUT_SLOW 诊断。
 */
class PerformanceRound52Test {

    private fun rootFile(relative: String): File {
        val candidates = listOf("../../$relative", "../$relative", relative)
        for (candidate in candidates) {
            val file = File(candidate)
            if (file.exists()) return file
        }
        return File(candidates.last())
    }

    private fun shellHost(): String =
        rootFile("UiUiShell/app/src/main/java/com/hzs/mo/ui/host/ShellHostView.kt").readText()

    private fun settingsPage(): String =
        rootFile("UiUiShell/app/src/main/cpp/SettingsPageView.cpp").readText()

    private fun discoverPages(): String =
        rootFile("UiUiShell/app/src/main/cpp/DiscoverSubscriptionPages.cpp").readText()

    private fun hostView(): String =
        rootFile("UiUi/Platform/Android/java/me/ktiays/uiui/UiUiHostView.java").readText()

    private fun androidHost(): String =
        rootFile("UiUiShell/uiui-overlay/Platform/Android/UiUiAndroidHost.cpp").readText()

    @Test
    fun nativeEventsAreDeferredToNextMainLoop() {
        val source = shellHost()
        assertTrue(source.contains("private val mainHandler = Handler(Looper.getMainLooper())"))
        assertTrue(source.contains("private fun postEvent(action: () -> Unit)"))
        for (call in listOf(
            "postEvent { tabSelectedListener(index) }",
            "postEvent { flashEventListener(event) }",
            "postEvent { settingsEventListener(event) }",
            "postEvent { discoverEventListener(event) }",
            "postEvent { subscriptionEventListener(event) }",
            "postEvent { storagePermissionEventListener(event) }",
        )) {
            assertTrue("缺少事件延后包装：$call", source.contains(call))
        }
        assertFalse(source.contains("    fun onSettingsEventFromNative(event: String) {\n        settingsEventListener(event)"))
        assertFalse(source.contains("    fun onDiscoverEventFromNative(event: String) {\n        discoverEventListener(event)"))
    }

    @Test
    fun settingsThemeAndFlipSourceUpdateInlineInsteadOfRebuild() {
        val source = settingsPage()
        assertTrue(source.contains("std::weak_ptr<SettingsSegmentedControl> mainThemeSegments;"))
        assertTrue(source.contains("std::weak_ptr<SettingsSegmentedControl> mainFlipSegments;"))
        assertTrue(source.contains("auto setSegment = [](const std::weak_ptr<SettingsSegmentedControl> &weak, size_t index)"))
        assertTrue(source.contains("ok = setSegment(mainThemeSegments, theme == \"dark\" ? 0 : (theme == \"light\" ? 1 : 2)) && ok;"))
        assertTrue(source.contains("ok = setSegment(mainFlipSegments, str(\"flipSource\", \"library\") == \"jav\" ? 1 : 0) && ok;"))
        assertTrue(source.contains("mainThemeSegments = segments;"))
        assertTrue(source.contains("mainFlipSegments = flipSegments;"))
        val inlineStart = source.indexOf("static const std::set<std::string> &mainInlineKeys()")
        val inlineEnd = source.indexOf("static const std::set<std::string> &mainKeys()", inlineStart)
        assertTrue(inlineStart > 0 && inlineEnd > inlineStart)
        val inlineBlock = source.substring(inlineStart, inlineEnd)
        assertTrue(inlineBlock.contains("\"theme\""))
        assertTrue(inlineBlock.contains("\"flipSource\""))
        assertFalse(source.contains("if (changed.count(\"theme\") > 0 || changed.count(\"flipSource\") > 0)"))
    }

    @Test
    fun discoverAndSubscriptionThemeChangeDoesNotRebuildPages() {
        val source = discoverPages()
        assertTrue(source.contains("key == \"query\" || key == \"theme\""))
        assertTrue(source.contains("key != \"sourceQuery\" && key != \"theme\""))
        assertTrue(source.contains("std::vector<std::pair<std::string, std::weak_ptr<ImageView>>> themeMarkViews;"))
        assertTrue(source.contains("if (theme != previousTheme) restyleThemeMarks();"))
        assertTrue(source.contains("void restyleThemeMarks()"))
        assertTrue(source.contains("if (id == \"jav\" || id == \"buygua\") themeMarkViews.emplace_back(id, imageView);"))
        assertTrue(source.contains("const bool dark = owner && owner->traitCollection().userInterfaceStyle == uiui::UserInterfaceStyle::Dark;"))
        assertTrue(source.contains("static const Color countColor = Color::dynamic([](const uiui::TraitCollection &traits)"))
        assertFalse(source.contains("theme == \"dark\" ? hexColor(0x8AB4FF)"))
        assertFalse(source.contains("theme == \"dark\" ||"))
        assertFalse(source.contains("const std::string previousTheme = theme;") && !source.contains("if (theme != previousTheme) restyleThemeMarks();"))
    }

    @Test
    fun touchMoveCoalescesHistoryAndLogsSlowDispatch() {
        val java = hostView()
        assertFalse(java.contains("getHistorySize()"))
        assertFalse(java.contains("getHistoricalX("))
        assertFalse(java.contains("getHistoricalY("))
        assertFalse(java.contains("getHistoricalPressure("))
        assertTrue(java.contains("只派发当前最新采样"))
        val host = androidHost()
        assertTrue(host.contains("double lastPointerSlowLogTime = -1.0;"))
        assertTrue(host.contains("const double inputStartTime = monotonicTimeSeconds();"))
        assertTrue(host.contains("const double inputCostMs = (monotonicTimeSeconds() - inputStartTime) * 1000.0;"))
        assertTrue(host.contains("\"INPUT_SLOW ms=%.1f phase=%d pointers=%zu contacts=%zu\""))
        assertTrue(host.contains("reportPerfLine(inputLine);"))
    }
}
