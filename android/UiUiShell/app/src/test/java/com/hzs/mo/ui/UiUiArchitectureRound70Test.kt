package com.hzs.mo.ui

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * 第七十轮静态契约单测：
 *  - 项目级 UIUi 强制规则文档与 AGENTS 强约束齐全；
 *  - UiUi 与 UiUiShell 已清理 AnimationCurve / ViewAnimation::progress 等旧曲线路径；
 *  - 发现/订阅、设置、识图 Sheet 统一使用 SpringSheetDrag（UiUi SpringState + PanGestureRecognizer）；
 *  - 设置分段控件使用 SpringState + 拖动选择，底栏仍为官方 TabBar。
 */
class UiUiArchitectureRound70Test {

    private fun projectRoot(): File {
        val candidates = listOf("../..", "..", ".")
        for (candidate in candidates) {
            val dir = File(candidate)
            if (File(dir, "UiUiShell").exists() || File(dir, "docs/UIUI_MANDATORY_RULES.md").exists()) return dir
        }
        return File(candidates.last())
    }

    private fun cpp(name: String): String = File(projectRoot(), "UiUiShell/app/src/main/cpp/$name").readText()

    private fun doc(name: String): String = File(projectRoot(), "UiUiShell/$name").readText()

    private fun uiui(relative: String): File {
        val root = File(projectRoot(), "UiUi")
        val direct = File(root, relative)
        if (direct.exists()) return direct
        return File(File(projectRoot().parentFile, "UiUi"), relative)
    }

    private fun allNativeSources(root: File): List<File> {
        if (!root.exists()) return emptyList()
        return root.walkTopDown()
            .filter { it.isFile && (it.extension == "cpp" || it.extension == "h") }
            .toList()
    }

    @Test
    fun mandatoryRulesDocumentAndAgentsContractArePresent() {
        val rules = doc("docs/UIUI_MANDATORY_RULES.md")
        for (needle in listOf(
            "所有权与线程", "std::make_shared", "弱引用", "UI 线程",
            "布局", "基于帧的直接布局", "sizeThatFits",
            "渲染边界", "IPR",
            "颜色与特征", "TraitCollection", "WindowScene",
            "事件与手势", "requireFailureOf", "gestureRecognizerShouldBegin", "setDesktopInteractionEnabled",
            "动画", "uiui::Spring", "SpringState", "fromSettlingDuration", "1.0 / 60.0",
            "BH85"
        )) {
            assertTrue("UIUI_MANDATORY_RULES 缺少：$needle", rules.contains(needle))
        }
        val agents = doc("AGENTS.md")
        assertTrue(agents.contains("docs/UIUI_MANDATORY_RULES.md"))
        assertTrue(agents.contains("UI 强制规则（第七十轮）"))
        assertFalse(agents.contains("AnimationOptions(Default"))
        assertTrue(agents.contains("AnimationOptions(1, false, false, false"))
    }

    @Test
    fun legacyAnimationCurvesAreRemovedFromRuntimeSources() {
        val appSources = File(projectRoot(), "UiUiShell/app/src/main/cpp").walkTopDown()
            .filter { it.isFile && (it.extension == "cpp" || it.extension == "h") }
            .toList()
        for (file in appSources) {
            val text = file.readText()
            for (bad in listOf("AnimationCurve", "ViewAnimation::progress", "View::animate(", "evaluateCubicBezier")) {
                assertFalse("${file.name} 仍包含旧曲线路径：$bad", text.contains(bad))
            }
        }
        val uiuiRoot = uiui("include/UiUi/Animation/Spring.h").parentFile!!.parentFile!!.parentFile!!.parentFile!!
        val runtimeSources = allNativeSources(File(uiuiRoot, "Source")) + allNativeSources(File(uiuiRoot, "include"))
        assertTrue("未找到 UiUi 源码", runtimeSources.isNotEmpty())
        for (file in runtimeSources) {
            val text = file.readText()
            for (bad in listOf("AnimationCurve", "ViewAnimation::progress", "evaluateCubicBezier")) {
                assertFalse("UiUi ${file.name} 仍包含旧曲线路径：$bad", text.contains(bad))
            }
        }
        val appAll = appSources.joinToString("\n") { it.readText() }
        assertTrue("UiUiShell 缺少显式 Spring 动画", appAll.contains("animateSpring("))
        val spring = uiui("include/UiUi/Animation/Spring.h").readText()
        assertTrue(spring.contains("fromSettlingDuration"))
    }

    @Test
    fun allSheetsUseSharedSpringSheetDrag() {
        val discover = cpp("DiscoverSubscriptionPages.cpp")
        val settings = cpp("SettingsPageView.cpp")
        val flashOverlay = cpp("FlashRecognitionOverlay.cpp")
        for ((name, text) in listOf(
            "DiscoverSubscriptionPages" to discover,
            "SettingsPageView" to settings,
            "FlashRecognitionOverlay" to flashOverlay
        )) {
            assertTrue("$name 未引入 SpringSheetDrag.h", text.contains("#include \"SpringSheetDrag.h\""))
            assertTrue("$name 未接入 SpringSheetDrag", text.contains("momui::SpringSheetDrag::attach("))
            assertFalse("$name 仍保留手写 attachPan Sheet 拖拽", text.contains("attachPan("))
        }
        assertTrue(discover.contains("SpringSheetDrag::attach(\n            owner->shared_from_this()"))
        assertTrue(settings.contains("sheetDrag->settleToFrame(") || settings.contains("drag->settleToFrame("))
        assertTrue(settings.contains("drag.settleToRest("))
        assertTrue(flashOverlay.contains("drag.settleToFrame("))
        val helper = cpp("SpringSheetDrag.h")
        for (needle in listOf(
            "SpringState", "PanGestureRecognizer", "settleToFrame(", "dismissAnimated(",
            "weak_ptr<uiui::View> owner_", "weak_ptr<uiui::VisualEffectView> panel_"
        )) {
            assertTrue("SpringSheetDrag.h 缺少：$needle", helper.contains(needle))
        }
    }

    @Test
    fun nativeControlsMaterialsAndSpringDragArePreserved() {
        val root = cpp("ShellRootViewController.cpp")
        assertTrue(root.contains("uiui::TabBar"))
        assertTrue(root.contains("animateSpring("))
        assertTrue(root.contains("kSpringOptions(1, false, false, false, true)"))
        assertTrue(cpp("FlashPageView.cpp").contains("1, false, false, false, true"))
        val settings = cpp("SettingsPageView.cpp")
        assertTrue(settings.contains("class SettingsSegmentedControl final : public uiui::SegmentedControl"))
        assertTrue(settings.contains("#include \"UiUi/Views/SegmentedControl/SegmentedControl.h\""))
        assertTrue(settings.contains("uiui::SegmentedControl::setSegments(std::move(segments))"))
        assertTrue(settings.contains("uiui::ControlEvent::ValueChanged"))
        assertTrue(settings.contains("SpringState"))
        val discover = cpp("DiscoverSubscriptionPages.cpp")
        assertTrue(discover.contains("GlassEffect::effectWithStyle"))
        assertTrue(discover.contains("VisualEffectView"))
        val rules = doc("docs/UIUI_MANDATORY_RULES.md")
        assertTrue(rules.contains("SettingsSegmentedControl"))
        assertTrue(rules.contains("Adreno"))
    }
}
