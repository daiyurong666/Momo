package com.hzs.mo.ui

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * 第八十一轮静态契约单测（UiUi 审查 P0/P1/P2 修复）：
 *  - 快速切页取消动画不再隐藏/移除当前页；页面布局尺寸未变不再每帧 reset/重排；
 *  - 布局写 frame 时取消 Transform 轨道并通知交互复位；
 *  - 帧循环/触摸异常退避限流并清理指针状态；
 *  - 玻璃渲染预算运行期接入，持续超限时动态背景 30fps→12fps 降载，嵌套玻璃/背板组预算低频审计；
 *  - 发现页/订阅页卡片原位展开与返回锚点 zoom；SelectButton 生命周期安全、SelectListPanel 过滤后重排且可滚动。
 */
class UiUiArchitectureRound81Test {

    private fun projectRoot(): File {
        val candidates = listOf("../..", "..", ".")
        for (candidate in candidates) {
            val dir = File(candidate)
            if (File(dir, "UiUiShell").exists() || File(dir, "UiUi").exists()) return dir
        }
        return File(candidates.last())
    }

    private fun projectFile(relative: String): File = File(projectRoot(), relative)
    private fun cpp(name: String): String = projectFile("UiUiShell/app/src/main/cpp/$name").readText()
    private fun uiui(relative: String): String = projectFile("UiUi/$relative").readText()

    private fun assertContains(scope: String, needle: String, text: String) {
        assertTrue("$scope 缺少：$needle", text.contains(needle))
    }

    @Test
    fun pageTransitionCancelAndZoomAnchorContract() {
        val transition = cpp("momui/PageTransition.h")
        for (needle in listOf(
            "pageRectOfViewInContainer", "pageZoomTransformFromSource",
            "animatePageInFromSource", "animatePageOutToSource"
        )) {
            assertContains("PageTransition.h", needle, transition)
        }
        assertTrue("PageTransition 取消回调必须检查 finished", transition.split("if (!finished)").size - 1 >= 3)
        val shell = cpp("ShellRootViewController.cpp")
        assertContains("ShellRootViewController.cpp", "outgoing.get() != selected.get()", shell)
        assertContains("ShellRootViewController.cpp", "if (sizeChanged)", shell)

        val discover = cpp("DiscoverSubscriptionPages.cpp")
        for (needle in listOf(
            "makePageBadgeView", "attachCardTap", "zoomStageAnchors", "stageScrollOffsets",
            "momui::animatePageInFromSource(page, container, zoomAnchor->rect",
            "momui::animatePageOutToSource(outgoingScroll, page, localAnchor",
            "convertPointFromSuperview", "owner->insertSubview(scroll, 0)"
        )) {
            assertContains("DiscoverSubscriptionPages.cpp", needle, discover)
        }
        assertTrue("发现/订阅列表卡片点击须走 attachCardTap 记录 zoom 锚点",
            discover.split("attachCardTap(card,").size - 1 >= 16)
        assertEquals("发现页和订阅页都必须保留旧详情并执行 zoom 返回", 2,
            discover.split("momui::animatePageOutToSource(outgoingScroll, page, localAnchor").size - 1)
        assertEquals("发现页和订阅页都必须接入左缘交互返回", 2,
            discover.split("momui::InteractiveEdgeBackController::attach(page").size - 1)
        assertTrue("订阅 zoom 锚点必须与转场统一使用父视图坐标",
            discover.split("pageRectOfViewInContainer(source, container, rect)").size - 1 >= 2)
        assertFalse("玻璃卡内部角标不得再嵌套 makePageGlassCard(11.0, false)",
            discover.contains("const auto pill = makePageGlassCard(11.0, false);"))
        assertFalse("玻璃卡内部操作胶囊不得再嵌套 makePageGlassCard(12.0",
            discover.contains("makePageGlassCard(12.0, copyable || playable)"))
    }

    @Test
    fun viewAnimationCancelAndImmediateWithoutAnimationContract() {
        val stateH = uiui("Source/Animation/ViewAnimation/Internal/ViewAnimationState.h")
        assertContains("ViewAnimationState.h", "cancelProperty(View &view, AnimatedProperty property)", stateH)
        val animation = uiui("Source/Animation/ViewAnimation/ViewAnimation.cpp")
        for (needle in listOf(
            "ViewAnimationState::cancelProperty", "immediateWithoutAnimation",
            "if (disabled && immediateWithoutAnimation)", "cancelProperty(view, property);"
        )) {
            assertContains("ViewAnimation.cpp", needle, animation)
        }
        val viewH = uiui("include/UiUi/Views/View/View.h")
        assertContains("View.h", "void cancelTransformAnimation();", viewH)
        val viewCpp = uiui("Source/Views/View/View.cpp")
        for (needle in listOf(
            "cancelTransformAnimation();", "interactionTransforms_.clear();",
            "interaction->hostDidResetTransform();"
        )) {
            assertContains("View.cpp", needle, viewCpp)
        }
        val interactionCpp = uiui("Source/Interactions/Interaction.cpp")
        assertContains("Interaction.cpp", "View::cancelTransformAnimation()", interactionCpp)
        val flexH = uiui("include/UiUi/Interactions/FlexInteraction/FlexInteraction.h")
        assertContains("FlexInteraction.h", "hostDidResetTransform() override", flexH)
        val flexCpp = uiui("Source/Interactions/FlexInteraction/FlexInteraction.cpp")
        assertContains("FlexInteraction.cpp", "FlexInteraction::hostDidResetTransform()", flexCpp)
        val cancelStart = animation.indexOf("void ViewAnimationState::cancelProperty")
        val cancelEnd = animation.indexOf("void ViewAnimationState::record", cancelStart)
        assertTrue("找不到 cancelProperty 实现", cancelStart >= 0 && cancelEnd > cancelStart)
        assertFalse("取消加性 Transform 不得停止同组 alpha 动画",
            animation.substring(cancelStart, cancelEnd).contains("\n            state->stop(false);\n"))
        assertContains("cancelProperty", "additiveDisplayed", animation.substring(cancelStart, cancelEnd))
        assertEquals("ViewAnimation.cpp overlay 镜像必须与 vendored UiUi 一致",
            animation,
            projectFile("UiUiShell/uiui-overlay/Source/Animation/ViewAnimation/ViewAnimation.cpp").readText()
        )
        assertEquals("View.cpp overlay 镜像必须与 vendored UiUi 一致",
            viewCpp,
            projectFile("UiUiShell/uiui-overlay/Source/Views/View/View.cpp").readText()
        )
        assertEquals("ViewAnimationState.h overlay 镜像必须与 vendored UiUi 一致",
            stateH,
            projectFile("UiUiShell/uiui-overlay/Source/Animation/ViewAnimation/Internal/ViewAnimationState.h").readText()
        )
        val nativeTest = uiui("Tests/Animation/ViewAnimation/Round81AnimationTests.cpp")
        assertContains("UiUi CMake", "UiUiRound81AnimationTests", uiui("CMakeLists.txt"))
        for (needle in listOf(
            "round81CancellationRegressions", "cancelling transform must preserve the alpha animation",
            "setFrame must not cancel unrelated alpha", "withoutAnimation applies immediately",
            "multiple additive cancellation is continuous", "replaced spring must complete as cancelled"
        )) {
            assertContains("UiUi 原生行为测试", needle, nativeTest)
        }
        assertEquals("Interaction.cpp overlay 镜像必须与 vendored UiUi 一致",
            interactionCpp,
            projectFile("UiUiShell/uiui-overlay/Source/Interactions/Interaction.cpp").readText()
        )
    }

    @Test
    fun hostTickAndTouchExceptionIsolationContract() {
        val host = uiui("Platform/Android/UiUiAndroidHost.cpp")
        for (needle in listOf(
            "consecutiveTickFailures", "tickFailureBackoffUntil", "suppressedTickFailures",
            "Frame tick failed: ", "backoffMs=", "cancelAllPointers();",
            "dispatchFailed", "isEndingPhase", "suppressedTouchFailures",
            "Touch dispatch failed: ", "state.contacts.clear();"
        )) {
            assertContains("UiUiAndroidHost.cpp", needle, host)
        }
        val start = host.indexOf("const bool isEndingPhase")
        val end = host.indexOf("const double inputCostMs", start)
        assertTrue("触摸结束阶段删除 contact 必须位于 sendEvent 成功之后", start >= 0 && end > start)
        val block = host.substring(start, end)
        assertTrue("contact 删除不得早于 sendEvent", block.indexOf("sendEvent(frame)") < block.indexOf("std::erase_if(state.contacts"))
        assertEquals("AndroidHost overlay 镜像必须与 vendored UiUi 一致",
            host,
            projectFile("UiUiShell/uiui-overlay/Platform/Android/UiUiAndroidHost.cpp").readText()
        )
    }

    @Test
    fun glassBudgetAdaptiveAuditAndSelectComponentsContract() {
        val policyH = cpp("momui/GlassRenderPolicy.h")
        for (needle in listOf("noteBudgetOutcome(", "ambientThrottled()", "ambientFrameIntervalSeconds()")) {
            assertContains("GlassRenderPolicy.h", needle, policyH)
        }
        val policyCpp = cpp("momui/GlassRenderPolicy.cpp")
        for (needle in listOf(
            "GlassRenderScheduler::noteBudgetOutcome", "1.0 / 12.0", "1.0 / 30.0",
            "ambientThrottleEpisodes_", "budgetFailureStreak_"
        )) {
            assertContains("GlassRenderPolicy.cpp", needle, policyCpp)
        }
        val shell = cpp("UiUiShell.cpp")
        for (needle in listOf(
            "scheduler.noteBudgetOutcome(budgetReport, sample.frameTimeMS)",
            "momui::NestedGlassAudit::countViolations(window)",
            "momui::BackdropGroupBudget groupBudget",
            "throttleEpisodes=", "unionMpx="
        )) {
            assertContains("UiUiShell.cpp", needle, shell)
        }
        val background = cpp("MOMDynamicBackground.cpp")
        for (needle in listOf(
            "constexpr double kFrameInterval = 1.0 / 30.0;",
            "adaptiveInterval", "ambientFrameIntervalSeconds()"
        )) {
            assertContains("MOMDynamicBackground.cpp", needle, background)
        }
        val sampler = cpp("momui/GlassPerfSampler.h")
        assertContains("GlassPerfSampler.h", "visibleGlassFrames.push_back", sampler)

        val selectButton = cpp("momui/SelectButton.cpp")
        for (needle in listOf(
            "SelectButton::~SelectButton()", "weakButton", "setOnSelectionChanged(nullptr)",
            "setOnDismiss(nullptr)", "syncPanelConfiguration"
        )) {
            assertContains("SelectButton.cpp", needle, selectButton)
        }
        val panelCpp = cpp("momui/SelectListPanel.cpp")
        for (needle in listOf(
            "std::make_shared<uiui::ScrollView>()", "layoutPanelFrame()",
            "preferredContentHeight()", "rowsLayoutWidth_", "setContentSize"
        )) {
            assertContains("SelectListPanel.cpp", needle, panelCpp)
        }
        val panelH = cpp("momui/SelectListPanel.h")
        assertContains("SelectListPanel.h", "std::shared_ptr<uiui::ScrollView> rowsContainer_;", panelH)
        val zoom = cpp("momui/ZoomTransitionController.cpp")
        assertContains("ZoomTransitionController.cpp", "pageZoomTransformFromSource(heroRect, toFinal)", zoom)
        assertContains("ZoomTransitionController.cpp", "避免整页每帧 setFrame 重排", zoom)
    }

    @Test
    fun round81DocAndGatesRegistered() {
        val doc = projectFile("UiUiShell/docs/ROUND81_UIUI_REVIEW_FIX.md")
        assertTrue("缺少 Round81 文档", doc.exists())
        val text = doc.readText()
        for (needle in listOf(
            "第八十一轮", "P0", "P1", "P2", "BH97", "真机未验收", "无真机"
        )) {
            assertContains("ROUND81 doc", needle, text)
        }
        val gates = projectFile("UiUiShell/tools/gates/run_gates.py").readText()
        for (needle in listOf(
            "ROUND81_PATHS", "def scan_round81", "def gate_round81",
            "(\"BH97\", \"round81_uiui_review_fix\", gate_round81)",
            "\"com.hzs.mo.ui.UiUiArchitectureRound81Test\": 5"
        )) {
            assertContains("run_gates.py", needle, gates)
        }
        assertContains("GATES.md", "BH97", projectFile("UiUiShell/docs/GATES.md").readText())
        assertContains("AGENTS.md", "BH97", projectFile("UiUiShell/AGENTS.md").readText())
        assertContains("BUILD_REPORT.md", "BH97", projectFile("UiUiShell/docs/BUILD_REPORT.md").readText())
    }
}
