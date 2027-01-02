package com.hzs.mo.ui

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * 第七十九轮静态契约单测（2027-01-02 弹簧动效 / 发现页打开无反应 / iOS 交互对齐 / 液态玻璃性能）：
 *  - 定位并修复 SearchBarView 构造期 self setter 触发的 std::bad_weak_ptr（打断发现模块重建与加载态渲染）；
 *  - UiUi 动画 setter 的 lifetime 守卫改用 weak_from_this().lock()，未托管视图跳过轨道记录，不再抛异常；
 *  - 页面进入/退出弹簧同时驱动透明度与微小缩放，并在任何 setFrame 之前复位 transform；
 *  - 发现页卡片点击加入原位按压弹簧反馈；
 *  - 页面内容层玻璃卡共享视口内捕获组，动态背景按 30fps 时间门控，降低每帧背板拷贝次数；
 *  - 文档与 BH95 门禁登记齐全，真机验收项显式标注未验收。
 */
class UiUiArchitectureRound79Test {

    private fun projectRoot(): File {
        val candidates = listOf("../..", "..", ".")
        for (candidate in candidates) {
            val dir = File(candidate)
            if (File(dir, "UiUiShell").exists() || File(dir, "UiUi").exists()) return dir
        }
        return File(candidates.last())
    }

    private fun rootFile(relative: String): File = File(projectRoot(), "UiUiShell/$relative")
    private fun projectFile(relative: String): File = File(projectRoot(), relative)
    private fun cpp(name: String): String = rootFile("app/src/main/cpp/$name").readText()

    private fun assertContains(scope: String, needle: String, text: String) {
        assertTrue("$scope 缺少：$needle", text.contains(needle))
    }

    @Test
    fun searchBarConstructorDoesNotTriggerBadWeakPtr() {
        val search = cpp("momui/SearchBarView.cpp")
        val ctorStart = search.indexOf("SearchBarView::SearchBarView()")
        assertTrue("缺少 SearchBarView 构造函数", ctorStart >= 0)
        val ctorEnd = search.indexOf("\n}", ctorStart)
        val ctor = search.substring(ctorStart, ctorEnd)
        assertFalse("SearchBarView 构造期不得调用会走 shared_from_this 的 self setter", ctor.contains("\n    setBackgroundColor("))
        assertContains("SearchBarView.cpp", "surface_ = makeGlassSurface", search)
        val showcase = cpp("momui/ComponentShowcaseView.cpp")
        assertFalse("ComponentShowcaseView 构造期不得调用 setBackgroundColor", showcase.contains("setBackgroundColor(uiui::Color::systemBackground());"))
    }

    @Test
    fun animationSettersUseWeakLifetimeGuardAndStayMirrored() {
        val view = projectFile("UiUi/Source/Views/View/View.cpp").readText()
        assertContains("View.cpp", "const auto lifetime = weak_from_this().lock();", view)
        assertFalse("View.cpp 的 lifetime 守卫不得再使用 shared_from_this()", view.contains("const auto lifetime = shared_from_this();"))
        val source = projectFile("UiUi/Source/Animation/ViewAnimation/ViewAnimation.cpp").readText()
        val mirror = rootFile("uiui-overlay/Source/Animation/ViewAnimation/ViewAnimation.cpp").readText()
        assertEquals("ViewAnimation.cpp 的 overlay 镜像必须与 vendored UiUi 一致", source, mirror)
        for (needle in listOf(
            "const auto lifetime = weak_from_this().lock();",
            "view.weak_from_this().expired() || !view.shouldAnimateProperty(property);",
        )) {
            assertContains("ViewAnimation.cpp", needle, source)
        }
        val interaction = projectFile("UiUi/Source/Interactions/Interaction.cpp").readText()
        assertContains("Interaction.cpp", "const auto lifetime = weak_from_this().lock();", interaction)
    }

    @Test
    fun pageTransitionSpringsScaleAndResetsBeforeLayout() {
        val transition = cpp("momui/PageTransition.h")
        for (needle in listOf(
            "pageScaleTransform(0.975)",
            "animateSpring(\n        0.42, 0.12",
            "pageScaleTransform(0.985)",
            "inline void resetPageTransition",
            "v->setTransform(ipr::Transform3D::identity);",
        )) {
            assertContains("PageTransition.h", needle, transition)
        }
        val discover = cpp("DiscoverSubscriptionPages.cpp")
        assertEquals("发现页两处内容重建 setFrame 前均应复位页面过渡 transform", 2,
            Regex("momui::resetPageTransition\\(content\\);\\n\\s+content->setFrame").findAll(discover).count())
        val settings = cpp("SettingsPageView.cpp")
        assertContains("SettingsPageView.cpp", "momui::resetPageTransition(pageContent);", settings)
        val shell = cpp("ShellRootViewController.cpp")
        assertContains("ShellRootViewController.cpp", "momui::resetPageTransition(pages_[index]);", shell)
    }

    @Test
    fun discoverTapPressAndGlassPerformanceAreOptimized() {
        val discover = cpp("DiscoverSubscriptionPages.cpp")
        for (needle in listOf(
            "class RetainingTapGestureRecognizer final : public momui::PressFeedbackTapGestureRecognizer",
            "pageSharedGroup = \"mom.discover.shared\"",
            "return makeGlassCard(radius, interactive, style, pageSharedGroup);",
            "// 历史实现：return makeGlassCard(radius, interactive, style);",
        )) {
            assertContains("DiscoverSubscriptionPages.cpp", needle, discover)
        }
        val press = cpp("momui/PressFeedbackTapGestureRecognizer.h")
        for (needle in listOf("pressedScale = 0.96", "pressedAlpha = 0.78", "0.22, 0.28", "reduceMotion()", "touchesCancelled")) {
            assertContains("PressFeedbackTapGestureRecognizer.h", needle, press)
        }
        val bg = cpp("MOMDynamicBackground.cpp")
        for (needle in listOf(
            "constexpr double kFrameInterval = 1.0 / 30.0;",
            "timestamp - self->lastApplyTimestamp_ < kFrameInterval - 0.002",
            "self->lastApplyTimestamp_ = timestamp;",
        )) {
            assertContains("MOMDynamicBackground.cpp", needle, bg)
        }
        assertContains("MOMDynamicBackground.h", "double lastApplyTimestamp_ = 0.0;", cpp("MOMDynamicBackground.h"))
    }

    @Test
    fun docsAndGatesRegisterRound79WithDeviceBoundary() {
        val doc = rootFile("docs/ROUND79_SPRING_DISCOVER_PERF_PARITY.md")
        assertTrue("缺少 Round79 文档", doc.exists())
        val text = doc.readText()
        for (needle in listOf(
            "第七十九轮", "bad_weak_ptr", "SearchBarView", "shared_from_this",
            "PageTransition", "弹簧", "按压", "mom.discover.shared",
            "30fps", "背板", "BH95", "真机未验收", "无真机",
        )) {
            assertContains("ROUND79 doc", needle, text)
        }
        assertContains("GATES.md", "BH95", rootFile("docs/GATES.md").readText())
        assertContains("AGENTS.md", "BH95", rootFile("AGENTS.md").readText())
        assertContains("BUILD_REPORT.md", "第七十九轮", rootFile("docs/BUILD_REPORT.md").readText())
    }
}
