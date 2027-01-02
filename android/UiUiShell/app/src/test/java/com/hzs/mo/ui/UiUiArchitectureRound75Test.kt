package com.hzs.mo.ui

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * 第七十五轮静态契约单测（规划收口）：
 *  - 组件演示页与根控制器 Overlay、PixelCopy 截图事件链路存在（第七十八轮起删除设置页入口）；
 *  - GlassOptics 通过 GlassStyleKit → GlassEffect → GlassMaterialProvider 真正接入 UiUi 渲染解析；
 *  - GlassRenderScheduler 运行期接入帧观察、预算日志与滚动期间动态背景解耦；
 *  - Phase 0 性能基线 / 冻结帧像素 diff / 截图脚本存在且带自检；
 *  - 真机项（小米 15 基线、截图验收）在文档中显式标记未验收。
 */
class UiUiArchitectureRound75Test {

    private fun projectRoot(): File {
        val candidates = listOf("../..", "..", ".")
        for (candidate in candidates) {
            val dir = File(candidate)
            if (File(dir, "UiUiShell").exists() || File(dir, "UiUi").exists()) return dir
        }
        return File(candidates.last())
    }

    private fun rootFile(relative: String): File = File(projectRoot(), "UiUiShell/$relative")
    private fun momui(name: String): File = File(projectRoot(), "UiUiShell/app/src/main/cpp/momui/$name")

    private fun assertContains(scope: String, needle: String, text: String) {
        assertTrue("$scope 缺少：$needle", text.contains(needle))
    }

    @Test
    fun componentShowcaseAndScreenshotEntryAreWired() {
        val cmake = rootFile("app/src/main/cpp/CMakeLists.txt").readText()
        assertContains("CMakeLists.txt", "momui/ComponentShowcaseView.cpp", cmake)
        val header = momui("ComponentShowcaseView.h").readText()
        val source = momui("ComponentShowcaseView.cpp").readText()
        for (needle in listOf(
            "class ComponentShowcaseView final : public uiui::View", "sectionCount()", "presentInteractiveDialog",
            "componentShowcaseScreenshot", "componentShowcaseClose"
        )) {
            assertContains("ComponentShowcaseView.h/cpp", needle, header + source)
        }
        for (name in listOf(
            "SearchFieldView.h", "SelectButton.h", "SelectListPanel.h", "SlideToConfirmView.h",
            "ActionButtonView.h", "AccordionView.h", "DateReelView.h", "CounterView.h", "CarouselView.h",
            "GlassCardView.h", "BadgeView.h", "GlassDialogController.h", "GlassTextSwap.h",
            "GlassRevealView.h", "MenuPresentationAnimator.h", "SweepTransitionAnimator.h",
            "ZoomTransitionController.h", "GlassPressEffect.h", "GlassPullStretch.h",
            "DropletMorph.h", "GlassEnvironment.h", "GlassOptics.h",
            "UiUi/Views/TextInput/TextInputView.h", "UiUi/Views/Checkbox/Checkbox.h",
            "UiUi/Views/ButtonGroup/ButtonGroupView.h", "UiUi/Views/Toast/ToastCenter.h",
            "UiUi/Controllers/Presentation/PopoverPresentationController.h"
        )) {
            assertContains("ComponentShowcaseView.cpp", "#include \"$name\"", source)
        }
        val settings = rootFile("app/src/main/cpp/SettingsPageView.cpp").readText()
        // 第七十八轮按用户要求删除设置页「更新与诊断 → 组件演示」入口；组件页源码与根控制器通道保留。
        assertFalse("SettingsPageView.cpp 不应再包含组件演示入口：\"组件演示\"", settings.contains("\"组件演示\""))
        assertFalse("SettingsPageView.cpp 不应再发出 componentShowcase 事件", settings.contains("send(\"componentShowcase\")"))
        val root = rootFile("app/src/main/cpp/ShellRootViewController.cpp").readText()
        assertContains("ShellRootViewController.cpp", "showComponentShowcase()", root)
        assertContains("ShellRootViewController.cpp", "hideComponentShowcase()", root)
        assertContains("ShellRootViewController.cpp", "event == \"componentShowcase\"", root)
        assertContains("ShellRootViewController.cpp", "componentShowcaseScreenshot", root)
        val activity = rootFile("app/src/main/java/com/hzs/mo/MainActivity.kt").readText()
        for (needle in listOf(
            "event == \"componentShowcaseScreenshot\"", "captureComponentShowcaseScreenshot()",
            "PixelCopy.request(window, bitmap", "Exports/Screenshots", "Bitmap.CompressFormat.PNG"
        )) {
            assertContains("MainActivity.kt", needle, activity)
        }
    }

    @Test
    fun glassOpticsIsAppliedToRealUiUiResolveChain() {
        val effect = File(projectRoot(), "UiUi/include/UiUi/VisualEffects/GlassEffect.h").readText()
        for (needle in listOf(
            "struct GlassOpticOverride", "bool enabled = false", "double refraction", "double dispersion",
            "double rimIntensity", "double topReflection", "double causticStrength",
            "setOpticOverride", "opticOverride()"
        )) {
            assertContains("GlassEffect.h", needle, effect)
        }
        val providerH = File(projectRoot(), "UiUi/Source/Glass/GlassMaterialProvider/GlassMaterialProvider.h").readText()
        assertContains("GlassMaterialProvider.h", "std::optional<uiui::GlassOpticOverride> opticOverride", providerH)
        val providerCpp = File(projectRoot(), "UiUi/Source/Glass/GlassMaterialProvider/GlassMaterialProvider.cpp").readText()
        for (needle in listOf(
            "applyOpticOverride", "optics.refraction", "optics.dispersion",
            "glass.aberrationAmount", "glass.lightingAmount", "return applyOpticOverride(resolved, configuration.opticOverride)"
        )) {
            assertContains("GlassMaterialProvider.cpp", needle, providerCpp)
        }
        val vevH = File(projectRoot(), "UiUi/include/UiUi/Views/VisualEffectView/VisualEffectView.h").readText()
        assertContains("VisualEffectView.h", "setGlassOpticOverride", vevH)
        val vevCpp = File(projectRoot(), "UiUi/Source/Views/VisualEffectView/VisualEffectView.cpp").readText()
        assertContains("VisualEffectView.cpp", "VisualEffectView::setGlassOpticOverride", vevCpp)
        assertContains("VisualEffectView.cpp", "std::optional<GlassOpticOverride> opticOverride = std::nullopt", vevCpp)
        val kit = momui("GlassStyleKit.h").readText()
        for (needle in listOf(
            "GlassEnvironment::shared().effectiveOptics()", "overrideValue.enabled = true",
            "effect->setOpticOverride(overrideValue)"
        )) {
            assertContains("GlassStyleKit.h", needle, kit)
        }
        val pairs = listOf(
            "include/UiUi/VisualEffects/GlassEffect.h",
            "include/UiUi/Views/VisualEffectView/VisualEffectView.h",
            "Source/Views/VisualEffectView/VisualEffectView.cpp",
            "Source/Glass/GlassMaterialProvider/GlassMaterialProvider.h",
            "Source/Glass/GlassMaterialProvider/GlassMaterialProvider.cpp"
        )
        for (relative in pairs) {
            val source = File(projectRoot(), "UiUi/$relative").readText()
            val mirror = rootFile("uiui-overlay/$relative")
            assertTrue("uiui-overlay 缺少镜像：$relative", mirror.exists())
            assertEquals("uiui-overlay 与 UiUi 不一致：$relative", source, mirror.readText())
        }
    }

    @Test
    fun glassRenderSchedulerIsWiredIntoRuntimeFrames() {
        val policyH = momui("GlassRenderPolicy.h").readText()
        for (needle in listOf("noteScrollActivity()", "tickScrollIdle()", "kScrollIdleTimeout")) {
            assertContains("GlassRenderPolicy.h", needle, policyH)
        }
        val policyCpp = momui("GlassRenderPolicy.cpp").readText()
        for (needle in listOf(
            "GlassRenderScheduler::noteScrollActivity", "GlassRenderScheduler::tickScrollIdle",
            "steady_clock", "GlassEnvironment::shared().setScrollActive"
        )) {
            assertContains("GlassRenderPolicy.cpp", needle, policyCpp)
        }
        val root = rootFile("app/src/main/cpp/ShellRootViewController.cpp").readText()
        assertContains("ShellRootViewController.cpp", "GlassRenderScheduler::shared().noteScrollActivity()", root)
        val shell = rootFile("app/src/main/cpp/UiUiShell.cpp").readText()
        for (needle in listOf(
            "scheduler.tickScrollIdle()", "scheduler.beginGlassFrame(sample.frameSequence)",
            "scheduler.appendGlassSubmission", "scheduler.evaluateSample(sample)",
            "budgetReport.passed ? \"PASS\" : \"FAIL\"", "\" scroll=\""
        )) {
            assertContains("UiUiShell.cpp", needle, shell)
        }
        val bg = rootFile("app/src/main/cpp/MOMDynamicBackground.cpp").readText()
        for (needle in listOf(
            "GlassRenderScheduler::shared().shouldAnimateAmbientBackground()",
            "滚动期间暂停动态背景重绘"
        )) {
            assertContains("MOMDynamicBackground.cpp", needle, bg)
        }
    }

    @Test
    fun phase0PerfToolingExistsWithSelfTestsAndNoFakeData() {
        val baseline = rootFile("tools/perf/glass_baseline.py").readText()
        for (needle in listOf(
            "--selftest", "GLASS", "frameP95", "evaluate_budget", "ab_compare",
            "at least 12 rounds", "3.0 * max(bmad, cmad)", "no numbers invented"
        )) {
            assertContains("glass_baseline.py", needle, baseline)
        }
        val diff = rootFile("tools/perf/glass_pixel_diff.py").readText()
        for (needle in listOf("--selftest", "ImageChops.difference", "changedRatio", "maxChannelDelta", "not run")) {
            assertContains("glass_pixel_diff.py", needle, diff)
        }
        val capture = rootFile("tools/perf/frozen_frame_capture.py").readText()
        for (needle in listOf("NO_DEVICE", "screencap", "uiautomator", "--list-devices")) {
            assertContains("frozen_frame_capture.py", needle, capture)
        }
        assertTrue("缺少基线脚本", rootFile("tools/perf/glass_baseline.py").exists())
        assertTrue("缺少像素 diff 脚本", rootFile("tools/perf/glass_pixel_diff.py").exists())
        assertTrue("缺少截图脚本", rootFile("tools/perf/frozen_frame_capture.py").exists())
    }

    @Test
    fun round75DocsGateAndUpdateManifestAreConsistent() {
        val round = rootFile("docs/ROUND75_UIUI_CLOSEOUT.md").readText()
        for (needle in listOf(
            "ROUND 75", "ComponentShowcaseView", "GlassOpticOverride", "GlassRenderScheduler",
            "tools/perf/glass_baseline.py", "tools/perf/glass_pixel_diff.py",
            "真机未验收"
        )) {
            assertContains("ROUND75_UIUI_CLOSEOUT.md", needle, round)
        }
        val gates = rootFile("tools/gates/run_gates.py").readText()
        assertContains("run_gates.py", "BH90", gates)
        assertContains("run_gates.py", "UiUiArchitectureRound75Test", gates)
        for (manifest in listOf(
            File(projectRoot(), "UiUiShellUpdate.json"),
            File(projectRoot(), "dist/UiUiShellUpdate.json"),
            rootFile("docs/UiUiShellUpdate.json")
        )) {
            val text = manifest.readText()
            assertContains(manifest.name, "\"version\": \"0.4.4\"", text)
            assertContains(manifest.name, "\"build\": 8", text)
        }
    }

    @Test
    fun realDeviceItemsAreExplicitlyMarkedUnverified() {
        val round = rootFile("docs/ROUND75_UIUI_CLOSEOUT.md").readText()
        for (needle in listOf(
            "未真机验收", "小米 15", "真机", "无真机", "冻结帧"
        )) {
            assertContains("ROUND75_UIUI_CLOSEOUT.md", needle, round)
        }
    }
}
