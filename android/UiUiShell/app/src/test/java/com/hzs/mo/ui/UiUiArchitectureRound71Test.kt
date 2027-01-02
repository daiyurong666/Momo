package com.hzs.mo.ui

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * 第七十一轮静态契约单测：
 *  - UiUi 核心 P0 组件（Checkbox / ButtonGroupView / TextInputView / ToastCenter / Popover）已落地；
 *  - 组件统一使用 uiui::SpringState 或 uiui::Spring，不引入旧动画曲线；
 *  - uiui-overlay 与 vendored UiUi 的新增/修改文件逐字节一致；
 *  - momui 动效参数与玻璃性能观测头文件齐全，且文档如实披露未接入项。
 */
class UiUiArchitectureRound71Test {

    private fun projectRoot(): File {
        val candidates = listOf("../..", "..", ".")
        for (candidate in candidates) {
            val dir = File(candidate)
            if (File(dir, "UiUiShell").exists() || File(dir, "UiUi").exists()) return dir
        }
        return File(candidates.last())
    }

    private fun uiui(relative: String): File = File(File(projectRoot(), "UiUi"), relative)

    private fun appCpp(name: String): File = File(projectRoot(), "UiUiShell/app/src/main/cpp/$name")

    private fun doc(name: String): File = File(projectRoot(), "UiUiShell/$name")

    private fun overlay(relative: String): File = File(File(projectRoot(), "UiUiShell/uiui-overlay"), relative)

    private fun assertContains(scope: String, needle: String, text: String) {
        assertTrue("$scope 缺少：$needle", text.contains(needle))
    }

    private fun assertMirrored(relative: String) {
        val source = uiui(relative)
        assertTrue("缺少 UiUi 源文件：$relative", source.exists())
        val mirrored = overlay(relative)
        assertTrue("uiui-overlay 缺少镜像：$relative", mirrored.exists())
        assertTrue("uiui-overlay 与 UiUi 不一致：$relative",
            source.readBytes().contentEquals(mirrored.readBytes()))
    }

    @Test
    fun p0ComponentsExistAndAreRegisteredInCmake() {
        val files = listOf(
            "include/UiUi/Views/Checkbox/Checkbox.h",
            "Source/Views/Checkbox/Checkbox.cpp",
            "include/UiUi/Views/ButtonGroup/ButtonGroupView.h",
            "Source/Views/ButtonGroup/ButtonGroupView.cpp",
            "include/UiUi/Views/TextInput/TextInputView.h",
            "Source/Views/TextInput/TextInputView.cpp",
            "include/UiUi/Views/Toast/ToastCenter.h",
            "Source/Views/Toast/ToastCenter.cpp",
            "include/UiUi/Controllers/Presentation/PopoverPresentationController.h",
            "Source/Controllers/Presentation/PopoverPresentationController.cpp",
            "include/UiUi/Controllers/Transition/TransitionTypes.h",
            "include/UiUi/Controllers/ViewController.h",
            "Source/Controllers/ViewController/ViewController.cpp",
        )
        files.forEach { assertMirrored(it) }
        val cmake = uiui("CMakeLists.txt").readText()
        for (needle in listOf(
            "Source/Views/Checkbox/Checkbox.cpp",
            "Source/Views/ButtonGroup/ButtonGroupView.cpp",
            "Source/Views/TextInput/TextInputView.cpp",
            "Source/Views/Toast/ToastCenter.cpp",
            "Source/Controllers/Presentation/PopoverPresentationController.cpp",
        )) {
            assertContains("UiUi CMakeLists", needle, cmake)
        }
        assertEquals("uiui-overlay CMakeLists 不一致", cmake, overlay("CMakeLists.txt").readText())
    }

    @Test
    fun checkboxAndButtonGroupUseSpringDrivenNativeGlass() {
        val checkboxH = uiui("include/UiUi/Views/Checkbox/Checkbox.h").readText()
        val checkboxCpp = uiui("Source/Views/Checkbox/Checkbox.cpp").readText()
        for (needle in listOf(
            "class Checkbox : public Control", "setChecked(bool", "setAllowsMixedState(bool",
            "SpringState checkProgress_", "Spring::fromResponse(0.28, 0.78)", "advanceAnimations(double timestamp)"
        )) {
            assertContains("Checkbox.h", needle, checkboxH)
        }
        for (needle in listOf(
            "ipr::ShapeLayer", "checkLayer_", "mixedLayer_", "applyPresentedProgress()",
            "ControlEvent::TouchUpInside", "ControlEvent::ValueChanged", "!mixed_"
        )) {
            assertContains("Checkbox.cpp", needle, checkboxCpp)
        }
        val groupH = uiui("include/UiUi/Views/ButtonGroup/ButtonGroupView.h").readText()
        val groupCpp = uiui("Source/Views/ButtonGroup/ButtonGroupView.cpp").readText()
        for (needle in listOf(
            "class ButtonGroupView : public View", "setSelectable(bool", "setSelectedIndex(std::optional<size_t>",
            "setOnItemActivated", "setOnSelectionChanged", "setShowsSeparators(bool", "setItemHeight(double",
            "setGlassStyle(GlassEffectStyle"
        )) {
            assertContains("ButtonGroupView.h", needle, groupH)
        }
        assertContains("ButtonGroupView.cpp", "VisualEffectView", groupCpp)
        assertContains("ButtonGroupView.cpp", "GlassEffect::effectWithStyle", groupCpp)
        assertEquals("ButtonGroupView 应只创建一块整组玻璃",
            1, Regex("make_shared<VisualEffectView>").findAll(groupCpp).count())
        val all = listOf(checkboxH, checkboxCpp, groupH, groupCpp).joinToString("\n")
        for (bad in listOf("AnimationCurve", "ViewAnimation::progress", "evaluateCubicBezier")) {
            assertFalse("第七十一轮控件仍包含旧动画曲线：$bad", all.contains(bad))
        }
    }

    @Test
    fun textInputAndToastCoverEditingAndStackingContracts() {
        val inputH = uiui("include/UiUi/Views/TextInput/TextInputView.h").readText()
        val inputCpp = uiui("Source/Views/TextInput/TextInputView.cpp").readText()
        for (needle in listOf(
            "class TextInputView : public Control", "insertText(const std::string", "deleteBackward()",
            "setMarkedText(std::string", "unmarkText()", "commitMarkedText()", "setSecureTextEntry(bool",
            "setShowsClearButton(bool", "shake()", "setOnBeginEditing", "setOnSubmit", "setOnClear",
            "SpringState shakeOffset_"
        )) {
            assertContains("TextInputView.h", needle, inputH)
        }
        for (needle in listOf("setMarkedText", "deleteBackward", "applyShakeTransform", "shakeOffset_.advance")) {
            assertContains("TextInputView.cpp", needle, inputCpp)
        }
        val toastH = uiui("include/UiUi/Views/Toast/ToastCenter.h").readText()
        val toastCpp = uiui("Source/Views/Toast/ToastCenter.cpp").readText()
        for (needle in listOf(
            "struct ToastOptions", "class ToastCenter", "static ToastCenter &shared()",
            "show(const std::shared_ptr<Window>", "show(const std::shared_ptr<ViewController>",
            "dismiss(const std::string", "dismissAll()", "visibleCount()"
        )) {
            assertContains("ToastCenter.h", needle, toastH)
        }
        for (needle in listOf(
            "class ToastHostView", "SpringState", "Timer::create", "hitTest(ipr::Point point)",
            "GlassEffect::effectWithStyle", "entries_.size() >= 3"
        )) {
            assertContains("ToastCenter.cpp", needle, toastCpp)
        }
        assertFalse("ToastCenter 不应包含旧曲线",
            toastCpp.contains("AnimationCurve") || toastCpp.contains("ViewAnimation::progress"))
    }

    @Test
    fun popoverPresentationIsWiredIntoUiUiRuntime() {
        val types = uiui("include/UiUi/Controllers/Transition/TransitionTypes.h").readText()
        assertContains("TransitionTypes.h", "Popover", types)
        val vcH = uiui("include/UiUi/Controllers/ViewController.h").readText()
        assertContains("ViewController.h", "popoverPresentationController()", vcH)
        val vcCpp = uiui("Source/Controllers/ViewController/ViewController.cpp").readText()
        for (needle in listOf("PopoverPresentationController", "PresentationStyle::Popover")) {
            assertContains("ViewController.cpp", needle, vcCpp)
        }
        val popH = uiui("include/UiUi/Controllers/Presentation/PopoverPresentationController.h").readText()
        val popCpp = uiui("Source/Controllers/Presentation/PopoverPresentationController.cpp").readText()
        for (needle in listOf(
            "class PopoverPresentationController final : public PresentationController",
            "PopoverArrowDirection", "setSourceView(", "setSourceRect(", "setPermittedArrowDirections(",
            "setPreferredContentSize(", "setDismissOnOutsideTap(", "preferredAnimationController(bool",
            "setCornerRadius(", "setArrowSize("
        )) {
            assertContains("PopoverPresentationController.h", needle, popH)
        }
        for (needle in listOf(
            "PopoverArrowView", "ipr::ShapeLayer", "Spring::fromResponse(0.3, 0.86)",
            "presentationTransitionWillBegin", "containerViewWillLayoutSubviews",
            "dismissalTransitionDidEnd", "overlay->addAction", "controller->dismiss(true)", "dismissOnOutsideTap_"
        )) {
            assertContains("PopoverPresentationController.cpp", needle, popCpp)
        }
        assertFalse("Popover 实现不应包含旧曲线",
            popCpp.contains("AnimationCurve") || popCpp.contains("ViewAnimation::progress"))
    }

    @Test
    fun motionTokensAndGlassPerfMonitorDisclosePendingIntegration() {
        val tokens = appCpp("momui/MotionTokens.h").readText()
        for (needle in listOf(
            "kPressResponse = 0.22", "kPressZeta = 0.72", "kPressOmega = 2.0 * kPi / kPressResponse", "kHoverXOmega = 17.0", "kHoverXZeta = 0.42",
            "kHoverYOmega = 12.0", "kHoverYZeta = 0.34", "kSlideOmega = 14.0", "kSlideZeta = 0.75",
            "kDragOmega = 40.0", "kDragZeta = 0.999", "kRubberBandCoefficient = 0.55",
            "kSheetResponse = 0.344", "kSheetDamping = 1.0", "kSheetFlickDamping = 0.8",
            "uiui::Spring press()", "hoverX()", "hoverY()", "slide()", "drag()", "sheet()", "sheetFlick()"
        )) {
            assertContains("MotionTokens.h", needle, tokens)
        }
        val perf = appCpp("momui/GlassPerfMonitor.h").readText()
        for (needle in listOf(
            "struct GlassPerfSample", "struct GlassPerfBudget", "struct GlassPerfSummary",
            "class GlassPerfMonitor", "backdropCaptures", "backdropCapturePixels",
            "offscreenGroups", "filterApplications", "drawCalls", "frameTimeMS", "encodeMS", "gpuMS",
            "fromFrameMetrics(const ipr::FrameMetrics &metrics)", "exceedsBudget(",
            "formatSummary(", "glassLayerCount", "nestedGlassCount", "offscreenGlassSkipped"
        )) {
            assertContains("GlassPerfMonitor.h", needle, perf)
        }
        assertTrue("GlassPerfMonitor 应披露未采集字段不编造",
            perf.contains("not collected") || perf.contains("未采集") || perf.contains("never fabricated"))
        val roundDoc = doc("docs/ROUND71_UIUI_P0_COMPONENTS.md").readText()
        for (needle in listOf(
            "第七十一轮", "Checkbox", "ButtonGroupView", "TextInputView", "ToastCenter",
            "PopoverPresentationController", "BH86", "真机未验收",
            "Android IME", "未接入", "FrameMetrics"
        )) {
            assertContains("ROUND71_UIUI_P0_COMPONENTS.md", needle, roundDoc)
        }
        val agents = doc("AGENTS.md").readText()
        assertTrue("AGENTS.md 未登记第七十一轮组件约束",
            agents.contains("第七十一轮") || agents.contains("ROUND71_UIUI_P0_COMPONENTS"))
    }
}
