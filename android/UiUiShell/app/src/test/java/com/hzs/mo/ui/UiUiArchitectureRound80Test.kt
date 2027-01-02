package com.hzs.mo.ui

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * 第八十轮静态契约单测（2027-01-02 安装第七十九轮构建后整机卡死）：
 *  - 根因：按压/页面过渡给视图施加非 identity transform 后，回调同步触发重建/布局调用 setFrame 抛
 *    std::invalid_argument("frame can only be set with an identity transform")，异常被 UiUiAndroidHost
 *    每帧捕获但不恢复 needsLayout，导致 tick/touch 持续失败、界面冻结；
 *  - 修复：View::setFrame 遇非 identity transform 时复位交互变换与呈现层 transform 并继续布局；
 *  - 发现页按压在 touchesEnded/touchesCancelled 中先松手再派发点按回调，避免布局读到按下态缩放；
 *  - 文档与 BH96 门禁登记齐全，真机验收项显式标注未验收。
 */
class UiUiArchitectureRound80Test {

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

    private fun assertContains(scope: String, needle: String, text: String) {
        assertTrue("$scope 缺少：$needle", text.contains(needle))
    }

    @Test
    fun viewSetFrameResetsTransformInsteadOfThrowing() {
        val view = projectFile("UiUi/Source/Views/View/View.cpp").readText()
        assertFalse("View::setFrame 不得再抛 identity transform 异常导致整帧循环卡死",
            view.contains("throw std::invalid_argument(\"frame can only be set with an identity transform\");"))
        assertContains("View.cpp", "interactionBaseTransform_.reset();", view)
        assertContains("View.cpp", "interactionTransforms_.clear();", view)
        assertContains("View.cpp", "outermostLayer()->setTransform(ipr::Transform3D::identity);", view)
    }

    @Test
    fun pressReleaseRunsBeforeTapCallbackDispatch() {
        val press = cpp("momui/PressFeedbackTapGestureRecognizer.h")
        val ended = press.indexOf("void touchesEnded(const uiui::Touches &touches, const uiui::Event &event) override")
        assertTrue("缺少公共 PressFeedbackTapGestureRecognizer::touchesEnded", ended >= 0)
        val endedBlock = press.substring(ended, press.indexOf("void touchesCancelled", ended))
        val releaseAt = endedBlock.indexOf("setPressed(view(), false);")
        val dispatchAt = endedBlock.indexOf("uiui::TapGestureRecognizer::touchesEnded")
        assertTrue("touchesEnded 必须先松手复位再派发点按回调", releaseAt >= 0 && dispatchAt > releaseAt)
        val cancelled = press.indexOf("void touchesCancelled(const uiui::Touches &touches, const uiui::Event &event) override")
        val cancelledBlock = press.substring(cancelled, press.indexOf("\n    }", cancelled) + 6)
        val cancelReleaseAt = cancelledBlock.indexOf("setPressed(view(), false);")
        val cancelDispatchAt = cancelledBlock.indexOf("uiui::TapGestureRecognizer::touchesCancelled")
        assertTrue("touchesCancelled 必须先松手复位再派发取消", cancelReleaseAt >= 0 && cancelDispatchAt > cancelReleaseAt)
    }

    @Test
    fun pageTransitionAndRound79ContractsStayIntact() {
        val transition = cpp("momui/PageTransition.h")
        for (needle in listOf(
            "pageScaleTransform(0.975)",
            "pageScaleTransform(0.985)",
            "inline void resetPageTransition",
        )) {
            assertContains("PageTransition.h", needle, transition)
        }
        val view = projectFile("UiUi/Source/Views/View/View.cpp").readText()
        assertContains("View.cpp", "const auto lifetime = weak_from_this().lock();", view)
        val source = projectFile("UiUi/Source/Animation/ViewAnimation/ViewAnimation.cpp").readText()
        val mirror = projectFile("UiUiShell/uiui-overlay/Source/Animation/ViewAnimation/ViewAnimation.cpp").readText()
        assertEquals("ViewAnimation.cpp 的 overlay 镜像必须与 vendored UiUi 一致", source, mirror)
    }

    @Test
    fun round80DocRecordsRootCauseAndBoundary() {
        val doc = projectFile("UiUiShell/docs/ROUND80_FRAME_TRANSFORM_FREEZE.md")
        assertTrue("缺少 Round80 文档", doc.exists())
        val text = doc.readText()
        for (needle in listOf(
            "第八十轮", "frame can only be set with an identity transform", "View::setFrame",
            "interactionBaseTransform_", "RetainingTapGestureRecognizer", "press(false)",
            "touchesEnded", "BH96", "真机未验收", "无真机",
        )) {
            assertContains("ROUND80 doc", needle, text)
        }
    }

    @Test
    fun gatesRegisterRound80AndKeepRound79() {
        val gates = projectFile("UiUiShell/tools/gates/run_gates.py").readText()
        assertContains("run_gates.py", "ROUND80_PATHS", gates)
        assertContains("run_gates.py", "def scan_round80", gates)
        assertContains("run_gates.py", "def gate_round80", gates)
        assertContains("run_gates.py", "(\"BH96\", \"round80_frame_transform_freeze\", gate_round80)", gates)
        assertContains("run_gates.py", "\"com.hzs.mo.ui.UiUiArchitectureRound80Test\": 5", gates)
        assertContains("GATES.md", "BH96", projectFile("UiUiShell/docs/GATES.md").readText())
        assertContains("AGENTS.md", "BH96", projectFile("UiUiShell/AGENTS.md").readText())
    }
}
